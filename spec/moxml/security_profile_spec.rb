# frozen_string_literal: true

require "spec_helper"
require "tempfile"

# Processing model §Security: the untrusted-document profile (normative):
# the Ruby API, the guard boundaries, and the attack-corpus decisions.
RSpec.describe "the untrusted-document profile" do
  let(:adapters) { AttackCorpus.adapters }
  let(:doctype_xml) { "<!DOCTYPE html><html><body>hi</body></html>" }
  let(:entity_xml) { '<!DOCTYPE r [<!ENTITY x "v">]><r>&x;</r>' }

  def laughs(levels)
    parts = ['<!ENTITY lol "lol">']
    (1..levels).each do |level|
      previous = level == 1 ? "lol" : "lol#{level - 1}"
      refs = "&#{previous};" * 10
      parts << "<!ENTITY lol#{level} \"#{refs}\">"
    end
    "<!DOCTYPE lolz [#{parts.join}]><lolz>&lol#{levels};</lolz>"
  end

  describe Moxml::ParsePolicy do
    it "ships the untrusted defaults aligned with moxml-rs and moxml-py" do
      policy = described_class::UNTRUSTED
      expect(policy.allow_doctype).to be(false)
      expect(policy.max_entity_expansion).to eq(1_048_576)
      expect(policy.max_depth).to eq(256)
      expect(policy).to be_frozen
      expect(described_class.new).to eq(policy)
    end

    it "builds overrides without mutating UNTRUSTED" do
      tighter = described_class.untrusted(max_depth: 64, allow_doctype: true)
      expect(tighter.max_depth).to eq(64)
      expect(tighter.allow_doctype).to be(true)
      expect(tighter.max_entity_expansion).to eq(1_048_576)
      expect(described_class::UNTRUSTED.max_depth).to eq(256)
      expect(described_class::UNTRUSTED.allow_doctype).to be(false)
    end

    it "rejects unknown options and invalid values" do
      expect { described_class.new(unknown: 1) }
        .to raise_error(ArgumentError, /unknown keyword/)
      expect { described_class.new(allow_doctype: "yes") }
        .to raise_error(ArgumentError, /allow_doctype/)
      expect { described_class.new(max_depth: -1) }
        .to raise_error(ArgumentError, /max_depth/)
      expect { described_class.new(max_entity_expansion: 1.5) }
        .to raise_error(ArgumentError, /max_entity_expansion/)
      expect { described_class.untrusted(profile: :other) }
        .to raise_error(ArgumentError, /Unknown parse policy option/)
    end

    it "resolves :untrusted, ParsePolicy values and hashes" do
      expect(described_class.resolve(:untrusted)).to eq(described_class::UNTRUSTED)
      expect(described_class.resolve("untrusted")).to eq(described_class::UNTRUSTED)
      expect(described_class.resolve(nil)).to be_nil
      expect { described_class.resolve(max_doctype: true) }
        .to raise_error(ArgumentError, /Unknown parse policy option/)
      expect { described_class.resolve(:strict) }
        .to raise_error(ArgumentError, /Unknown parse policy profile/)
      expect { described_class.resolve(42) }
        .to raise_error(ArgumentError, /Invalid parse policy/)
    end

    it "returns nil from from_options when no policy key is present" do
      expect(described_class.from_options({})).to be_nil
      expect(described_class.from_options({ strict: true, noblanks: true })).to be_nil
      expect(described_class.from_options({ policy: nil })).to be_nil
    end

    it "enables the untrusted defaults when only an explicit override is passed" do
      policy = described_class.from_options({ max_depth: 4 })
      expect(policy).to eq(described_class.untrusted(max_depth: 4))
      expect(policy.allow_doctype).to be(false)
      expect(policy.max_entity_expansion).to eq(1_048_576)
    end

    it "layers explicit keys over policy: and policy: over the default profile" do
      policy = described_class.from_options(
        { policy: { max_depth: 8 }, allow_doctype: true, max_entity_expansion: 10 },
      )
      expect(policy.max_depth).to eq(8)
      expect(policy.allow_doctype).to be(true)
      expect(policy.max_entity_expansion).to eq(10)
    end
  end

  describe "Moxml.parse policy surface" do
    it "accepts policy: :untrusted, a ParsePolicy and a Hash on every adapter" do
      adapters.each do |name|
        [":untrusted", Moxml::ParsePolicy::UNTRUSTED,
         { allow_doctype: false, max_depth: 256 }].each do |policy|
          policy = :untrusted if policy == ":untrusted"
          doc = Moxml.new(name).parse("<r><a/></r>", policy: policy)
          expect(doc.root.name).to eq("r")
        end
      end
    end

    it "rejects DOCTYPE when any policy option is present" do
      adapters.each do |name|
        expect { Moxml.new(name).parse(doctype_xml, policy: :untrusted) }
          .to raise_error(Moxml::DoctypeForbiddenError) { |error|
            expect(error.reason).to eq(:doctype_forbidden)
          }
        expect { Moxml.new(name).parse(doctype_xml, allow_doctype: false) }
          .to raise_error(Moxml::DoctypeForbiddenError)
      end
    end

    it "accepts a benign DOCTYPE when allow_doctype: true is requested" do
      adapters.each do |name|
        doc = Moxml.new(name).parse(entity_xml, policy: :untrusted,
                                                allow_doctype: true)
        expect(doc.root.name).to eq("r")
        expect(doc.to_xml(indent: 0)).to include("&x;")
      end
    end

    it "preserves the legacy default parse when no policy option is passed" do
      adapters.each do |name|
        ctx = Moxml.new(name)
        html = ctx.parse(doctype_xml)
        expect(html.root.name).to eq("html")
        expect(html.root.text).to eq("hi")

        entity = ctx.parse(entity_xml)
        expect(entity.root.text).to eq("&x;")
        expect(entity.to_xml(indent: 0)).to include("<!ENTITY x")
        expect(entity.to_xml(indent: 0)).to include("&x;")

        undefined = ctx.parse("<r>&foo;</r>")
        expect(undefined.root.text).to eq("&foo;")
      end
    end

    it "forces strict parsing and never materializes DTD ATTLIST defaults" do
      adapters.each do |name|
        expect { Moxml.new(name).parse("<r>", policy: :untrusted) }
          .to raise_error(Moxml::ParseError)

        attlist = '<!DOCTYPE r [<!ENTITY x "v">' \
                  '<!ATTLIST r b CDATA "&x;">]><r/>'
        doc = Moxml.new(name).parse(attlist, policy: :untrusted,
                                             allow_doctype: true,
                                             dtdattr: true, recover: true)
        expect(doc.root.attributes.map(&:name)).to eq([])
      end
    end
  end

  describe "entity-expansion budget" do
    it "bounds expansion at max_entity_expansion" do
      xml = '<!DOCTYPE r [<!ENTITY a "0123456789">]><r>&a;&a;</r>'
      adapters.each do |name|
        expect do
          Moxml.new(name).parse(xml, policy: :untrusted,
                                     allow_doctype: true,
                                     max_entity_expansion: 19)
        end.to raise_error(Moxml::EntityLimitError) { |error|
          expect(error.reason).to eq(:entity_limit)
          expect(error.limit).to eq(19)
        }
        doc = Moxml.new(name).parse(xml, policy: :untrusted,
                                         allow_doctype: true,
                                         max_entity_expansion: 20)
        expect(doc.root.name).to eq("r")
      end
    end

    it "stops billion laughs and quadratic blowups when DOCTYPE is allowed" do
      adapters.each do |name|
        ctx = Moxml.new(name)
        expect do
          ctx.parse(laughs(9), policy: :untrusted, allow_doctype: true)
        end.to raise_error(Moxml::EntityLimitError)

        value = "x" * 8000
        quadratic = "<!DOCTYPE r [<!ENTITY a \"#{value}\">]><r>#{'&a;' * 140}</r>"
        expect do
          ctx.parse(quadratic, policy: :untrusted, allow_doctype: true)
        end.to raise_error(Moxml::EntityLimitError)
      end
    end

    it "rejects recursive entity definitions and excessive nesting" do
      adapters.each do |name|
        ctx = Moxml.new(name)
        recursive = '<!DOCTYPE r [<!ENTITY a "&b;"><!ENTITY b "&a;">]>' \
                    "<r>&a;</r>"
        expect do
          ctx.parse(recursive, policy: :untrusted, allow_doctype: true)
        end.to raise_error(Moxml::EntityLimitError)

        parts = ['<!ENTITY e0 "x">']
        (1..17).each do |level|
          parts << "<!ENTITY e#{level} \"&e#{level - 1};\">"
        end
        nested = "<!DOCTYPE r [#{parts.join}]><r>&e17;</r>"
        expect do
          ctx.parse(nested, policy: :untrusted, allow_doctype: true)
        end.to raise_error(Moxml::EntityLimitError)
      end
    end
  end

  describe "external resources are never resolved" do
    it "never reads a local file named by an external entity" do
      Tempfile.create(["moxml-xxe", ".txt"]) do |file|
        file.write("MOXML-XXE-SECRET-7f3a")
        file.flush
        xml = "<!DOCTYPE r [<!ENTITY xxe SYSTEM " \
              "\"file://#{file.path}\">]><r>&xxe;</r>"
        adapters.each do |name|
          ctx = Moxml.new(name)
          expect do
            ctx.parse(xml, policy: :untrusted, allow_doctype: true)
          end.to raise_error(Moxml::ExternalEntityError) { |error|
            expect(error.reason).to eq(:external_entity)
            expect(error.to_s).not_to include("MOXML-XXE-SECRET-7f3a")
          }
          # The default lane never resolves the entity either.
          default_doc = ctx.parse(xml)
          expect(default_doc.to_xml).not_to include("MOXML-XXE-SECRET-7f3a")
        end
      end
    end

    it "rejects external subsets and parameter entities whatever allow_doctype says" do
      inputs = [
        '<!DOCTYPE r SYSTEM "file:///etc/hostname"><r/>',
        '<!DOCTYPE r PUBLIC "-//moxml//DTD//EN" "http://example.invalid/r.dtd"><r/>',
        '<!DOCTYPE r [<!ENTITY % pe "x"> %pe;]><r/>',
      ]
      adapters.each do |name|
        ctx = Moxml.new(name)
        inputs.each do |xml|
          expect { ctx.parse(xml, policy: :untrusted, allow_doctype: true) }
            .to raise_error(Moxml::ExternalEntityError) { |error|
              expect(error.reason).to eq(:external_entity)
            }
        end
      end
    end

    it "never processes XInclude" do
      xml = '<r xmlns:xi="http://www.w3.org/2001/XInclude">' \
            '<xi:include href="file:///etc/hostname" parse="text"/></r>'
      adapters.each do |name|
        doc = Moxml.new(name).parse(xml, policy: :untrusted)
        expect(doc.root.text).to eq("")
        expect(AttackCorpus.element_count(doc.root)).to eq(2)
      end
    end
  end

  describe "malformed encodings" do
    it "rejects invalid UTF-8 bytes with InvalidEncodingError" do
      bad = '<?xml version="1.0" encoding="UTF-8"?><r>'.b + "\xFF\xFE".b +
        "</r>".b
      adapters.each do |name|
        expect { Moxml.new(name).parse(bad, policy: :untrusted) }
          .to raise_error(Moxml::InvalidEncodingError) { |error|
            expect(error.reason).to eq(:invalid_encoding)
          }
      end
    end

    it "accepts a valid string in its declared non-UTF-8 encoding" do
      latin1 = '<?xml version="1.0" encoding="ISO-8859-1"?><r>caf'.b +
        "\xE9".b + "</r>".b
      latin1.force_encoding(Encoding::ISO_8859_1)
      adapters.each do |name|
        doc = Moxml.new(name).parse(latin1, policy: :untrusted)
        expect(doc.root.text).to eq("café")
      end
    end
  end

  describe "depth limit" do
    def nested(levels)
      "<a>#{'<d>' * (levels - 1)}x#{'</d>' * (levels - 1)}</a>"
    end

    it "accepts exactly max_depth element levels and rejects one more" do
      adapters.each do |name|
        ctx = Moxml.new(name)
        expect(ctx.parse(nested(256), policy: :untrusted).root.name).to eq("a")
        expect { ctx.parse(nested(257), policy: :untrusted) }
          .to raise_error(Moxml::DepthLimitError) { |error|
            expect(error.reason).to eq(:depth_limit)
            expect(error.limit).to eq(256)
          }
      end
    end

    it "honours a tighter max_depth override" do
      adapters.each do |name|
        ctx = Moxml.new(name)
        expect(ctx.parse("<a><b><c/></b></a>", policy: :untrusted,
                                               max_depth: 3).root.name).to eq("a")
        expect { ctx.parse("<a><b><c/></b></a>", policy: :untrusted, max_depth: 2) }
          .to raise_error(Moxml::DepthLimitError)
      end
    end
  end

  describe "namespace and entity false positives" do
    it "accepts legal namespace rebinding, xml:lang and predefined entities" do
      xml = '<r xmlns:p="urn:a" xml:lang="en">' \
            '<p:c xmlns:p="urn:b">&amp;&#65;</p:c><!-- &undefined; -->' \
            "<![CDATA[&also-undefined;]]><?pi &ignored;?></r>"
      adapters.each do |name|
        doc = Moxml.new(name).parse(xml, policy: :untrusted)
        expect(doc.root.name).to eq("r")
        expect(AttackCorpus.element_count(doc.root)).to eq(2)
      end
    end

    it "rejects undefined entity references on every adapter" do
      adapters.each do |name|
        expect { Moxml.new(name).parse("<r>&undeclared;</r>", policy: :untrusted) }
          .to raise_error(Moxml::UndefinedEntityError) { |error|
            expect(error.reason).to eq(:undefined_entity)
          }
      end
    end

    it "does not mistake DOCTYPE text in CDATA, comments or PIs for a declaration" do
      xml = "<r><![CDATA[<!DOCTYPE x>]]><!-- <!DOCTYPE x> -->" \
            "<?pi <!DOCTYPE x>?></r>"
      adapters.each do |name|
        doc = Moxml.new(name).parse(xml, policy: :untrusted)
        expect(doc.root.name).to eq("r")
      end
    end
  end

  describe "attack corpus" do
    it "pins the untrusted profile defaults in conformance/attack-corpus.json" do
      profile = AttackCorpus.document.fetch("profile")
      policy = Moxml::ParsePolicy::UNTRUSTED
      expect(profile["allow_doctype"]).to eq(policy.allow_doctype)
      expect(profile["max_entity_expansion"]).to eq(policy.max_entity_expansion)
      expect(profile["max_depth"]).to eq(policy.max_depth)
    end

    it "gives every reject row a mapped typed error class" do
      AttackCorpus.cases.each do |test_case|
        case test_case["decision"]
        when "reject"
          error = AttackCorpus.error_class_for(test_case["reason"])
          expect(error).to be < Moxml::ParsePolicyError
        when "allow"
          expect(test_case["reason"]).to be_nil
        else
          raise "unknown decision in #{test_case['id']}"
        end
      end
    end

    it "covers every attack kind the model names" do
      kinds = AttackCorpus.cases.map { |test_case| test_case["kind"] }.uniq
      expect(kinds).to include(
        "billion_laughs", "quadratic_blowup", "xxe", "parameter_entity",
        "dtd_attlist_bomb", "deep_nesting", "huge_attribute_count",
        "huge_text", "malformed_encoding", "namespace_confusion", "xinclude"
      )
    end
  end
end
