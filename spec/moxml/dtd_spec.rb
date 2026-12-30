# frozen_string_literal: true

require "spec_helper"
require "precono"
require "tmpdir"

# DTD validation facade (issue #917): content-model and attribute
# validation, defaults materialization, diagnostics codes and positions,
# and standalone document-type constraints. Real documents throughout —
# no doubles.
RSpec.describe Moxml::DTD do
  def parse(xml, **options)
    Moxml.parse(xml, **options)
  end

  def errors_for(xml, **options)
    parse(xml, **options).dtd_errors
  end

  describe "public API" do
    let(:valid_xml) do
      "<!DOCTYPE r [<!ELEMENT r (a)><!ELEMENT a EMPTY>]><r><a/></r>"
    end
    let(:invalid_xml) do
      "<!DOCTYPE r [<!ELEMENT r (a)><!ELEMENT a EMPTY>]><r><a/><a/></r>"
    end

    it "answers dtd_valid? and validate_dtd! on a valid document" do
      doc = parse(valid_xml)
      expect(doc.dtd_valid?).to be(true)
      expect(doc.validate_dtd!).to be(doc)
      expect(doc.dtd_errors).to eq([])
    end

    it "raises Moxml::DTD::ValidationError with findings on invalid" do
      doc = parse(invalid_xml)
      expect(doc.dtd_valid?).to be(false)
      expect { doc.validate_dtd! }
        .to raise_error(Moxml::DTD::ValidationError) do |error|
          expect(error).to be_a(Moxml::ValidationError)
          expect(error.code).to eq("MOXML_DTD_VALIDITY_ERROR")
          expect(error.findings).not_to be_empty
          expect(error.message).to include("content does not follow the DTD")
          expect(error.line).to be_a(Integer)
          expect(error.column).to be_a(Integer)
        end
    end

    it "exposes findings through validate(:dtd)" do
      doc = parse(invalid_xml)
      findings = doc.validate(:dtd)
      expect(findings).to all(be_a(Moxml::DTD::ValidationError))
      finding = findings.first
      expect(finding.code).to eq("MOXML_DTD_VALIDITY_ERROR")
      expect(finding.message).to be_a(String)
      expect(finding.path).to eq("/r")
      expect(finding.element).to eq("r")
      expect(finding.to_s).to include(finding.line.to_s)
      expect { doc.validate(:unknown) }.to raise_error(ArgumentError)
      expect { doc.validate }.to raise_error(ArgumentError)
    end

    it "offers module-level validate and valid?" do
      expect(described_class.valid?(parse(valid_xml))).to be(true)
      expect(described_class.valid?(parse(invalid_xml))).to be(false)
      expect(described_class.validate(parse(invalid_xml))).not_to be_empty
    end

    it "rejects a document without a DTD with 'no DTD found'" do
      doc = parse("<root><a/></root>")
      expect(doc.dtd_valid?).to be(false)
      finding = doc.dtd_errors.first
      expect(finding.message).to include("no DTD found")
      expect(finding.code).to eq("MOXML_DTD_VALIDITY_ERROR")
      expect(finding.line).to eq(1)
    end

    it "checks the DOCTYPE name against the root element" do
      xml = "<!DOCTYPE tiger [<!ELEMENT tiger EMPTY>]><animal/>"
      findings = errors_for(xml)
      expect(findings.map(&:message)).to include(
        "root and DTD name do not match 'animal' and 'tiger'",
      )
      expect(findings.map(&:message)).to include(
        "No declaration for element 'animal'",
      )
    end

    it "reports DTD syntax findings with their own code" do
      xml = "<!DOCTYPE r [<!ELEMENT r (#PCDATA|a|a)*>]><r/>"
      finding = errors_for(xml).first
      expect(finding.code).to eq("MOXML_DTD_VALIDITY_ERROR")
      expect(finding.message).to include("duplicate references to 'a'")
    end
  end

  describe "diagnostics codes" do
    let(:syntax_dtd) { "<!ELEMENT r (%e;)><!ENTITY % e \"EMPTY\">" }

    it "declares both DTD codes in the Precono profile" do
      codes = Moxml.precono_profile["codes"]
      expect(codes.keys).to include(
        "MOXML_DTD_SYNTAX_ERROR", "MOXML_DTD_VALIDITY_ERROR"
      )
      expect(Precono.validate_profile(Moxml.precono_profile)).to be_empty
    end

    it "maps findings to declared diagnostics with locations" do
      finding = Moxml::DTD::ValidationError.new(
        code: Moxml::DTD::ValidationError::SYNTAX_CODE,
        message: "bad DTD", line: 4, column: 7
      )
      expect(Moxml::Diagnostics.error_code(finding))
        .to eq("MOXML_DTD_SYNTAX_ERROR")
      diagnostic = finding.to_diagnostic(adapter: :leptris)
      expect(diagnostic.code).to eq("MOXML_DTD_SYNTAX_ERROR")
      expect(diagnostic.location.to_h["range"]["start"])
        .to eq({ "line" => 4, "column" => 7 })
      expect(diagnostic.metadata).to eq({ "moxml.adapter" => "leptris" })
      expect(
        Precono.validate_with_registry(
          "diagnostic", diagnostic.to_h, [Moxml.precono_profile]
        ),
      ).to be_empty
    end

    it "reports internal-subset PE references with the syntax code" do
      model, = described_class.parse(syntax_dtd)
      finding = model.findings.first
      expect(finding.code).to eq("MOXML_DTD_SYNTAX_ERROR")
      expect(finding.message).to include("internal DTD subset")
      expect(finding.line).to eq(1)
      expect(finding.column).to be_a(Integer)
    end

    it "compares findings fieldwise and formats with the position" do
      a = Moxml::DTD::ValidationError.new(message: "boom", line: 3,
                                          column: 2)
      b = Moxml::DTD::ValidationError.new(message: "boom", line: 3,
                                          column: 2)
      c = Moxml::DTD::ValidationError.new(message: "boom", line: 4)
      expect(a).to eq(b)
      expect(a).not_to eq(c)
      expect(a.to_s).to eq("3:2: boom")
    end
  end

  describe "content models" do
    it "validates EMPTY elements against any content" do
      dtd = "<!DOCTYPE r [<!ELEMENT r EMPTY>]>"
      expect(errors_for("#{dtd}<r/>")).to eq([])
      [
        "#{dtd}<r> </r>",
        "#{dtd}<r>text</r>",
        "#{dtd}<r><!-- c --></r>",
        "#{dtd}<r><?pi x?></r>",
        "#{dtd}<r><![CDATA[]]></r>",
        "#{dtd}<r>&empty;</r>",
      ].each do |xml|
        ns = if xml.include?("&empty;")
               xml.sub("<!DOCTYPE r [", '<!DOCTYPE r [<!ENTITY empty "">')
             else
               xml
             end
        expect(errors_for(ns).map(&:message))
          .to include("Element 'r' was declared EMPTY this one has content")
      end
    end

    it "validates ANY content but still requires declarations" do
      dtd = "<!DOCTYPE r [<!ELEMENT r ANY><!ELEMENT a EMPTY>]>"
      expect(errors_for("#{dtd}<r>text<a/></r>")).to eq([])
      expect(errors_for("#{dtd}<r><undeclared/></r>").map(&:message))
        .to include("No declaration for element 'undeclared'")
    end

    it "validates mixed content and rejects undeclared children" do
      dtd = "<!DOCTYPE r [<!ELEMENT r (#PCDATA|a)*><!ELEMENT a EMPTY>]>"
      expect(errors_for("#{dtd}<r>t<a/><![CDATA[x]]><!--c--></r>"))
        .to eq([])
      expect(errors_for("#{dtd}<r><b/></r>").map(&:message))
        .to include(
          "Element 'b' is not declared in 'r' list of possible children",
        )
    end

    it "validates #PCDATA-only models" do
      dtd = "<!DOCTYPE r [<!ELEMENT r (#PCDATA)>]>"
      expect(errors_for("#{dtd}<r>text</r>")).to eq([])
      expect(errors_for("#{dtd}<r><a/></r>").first.message)
        .to include("is not declared in 'r' list of possible children")
    end

    it "validates sequences, choices, nesting and occurrence indicators" do
      dtd = <<~DTD.gsub("\n", "")
        <!DOCTYPE r [
        <!ELEMENT r ((a,b)? | (c+,d*))>
        <!ELEMENT a EMPTY><!ELEMENT b EMPTY>
        <!ELEMENT c EMPTY><!ELEMENT d EMPTY>
        ]>
      DTD
      expect(errors_for("#{dtd}<r/>")).to eq([])
      expect(errors_for("#{dtd}<r><a/><b/></r>")).to eq([])
      expect(errors_for("#{dtd}<r><c/><c/><d/></r>")).to eq([])
      expect(errors_for("#{dtd}<r><b/><a/></r>")).not_to be_empty
      expect(errors_for("#{dtd}<r><d/></r>")).not_to be_empty
      expect(errors_for("#{dtd}<r><a/></r>")).not_to be_empty
    end

    it "validates once-or-twice occurrence combinations" do
      dtd = <<~DTD.gsub("\n", "")
        <!DOCTYPE r [
        <!ELEMENT r (pair)>
        <!ELEMENT pair (e, (e)?)>
        <!ELEMENT e EMPTY>
        ]>
      DTD
      expect(errors_for("#{dtd}<r><pair><e/></pair></r>")).to eq([])
      expect(errors_for("#{dtd}<r><pair><e/><e/></pair></r>")).to eq([])
      expect(errors_for("#{dtd}<r><pair/></r>")).not_to be_empty
      expect(errors_for("#{dtd}<r><pair><e/><e/><e/></pair></r>"))
        .not_to be_empty
    end

    it "rejects non-deterministic content models" do
      [
        ["(a|a)", "not deterministic"],
        ["(a?,a)", "not deterministic"],
        ["(a*,a)", "not deterministic"],
      ].each do |model, message|
        xml = "<!DOCTYPE r [<!ELEMENT r #{model}><!ELEMENT a EMPTY>]>" \
              "<r/>"
        expect(errors_for(xml).map(&:message).join)
          .to include(message)
      end
    end

    it "rejects duplicate types in mixed content declarations" do
      xml = "<!DOCTYPE r [<!ELEMENT r (#PCDATA|a|a)*>" \
            "<!ELEMENT a EMPTY>]><r/>"
      expect(errors_for(xml).map(&:message))
        .to include("Definition of 'r' has duplicate references to 'a'")
    end

    it "allows literal whitespace and comments/PIs in element-only content" do
      dtd = "<!DOCTYPE r [<!ELEMENT r (a*)><!ELEMENT a EMPTY>]>"
      expect(errors_for("#{dtd}<r> \n<a/><!--c--><?p x?></r>")).to eq([])
    end

    it "rejects character-reference whitespace in element-only content" do
      dtd = "<!DOCTYPE r [<!ELEMENT r (a*)><!ELEMENT a EMPTY>]>"
      expect(errors_for("#{dtd}<r><a/>&#32;<a/></r>").first.message)
        .to include("content does not follow the DTD")
    end

    it "distinguishes entity replacement whitespace from a charref" do
      dtd = "<!DOCTYPE r [<!ELEMENT r (a*)><!ELEMENT a EMPTY>" \
            '<!ENTITY s " "><!ENTITY h "&#38;#32;">]>'
      expect(errors_for("#{dtd}<r><a/>&s;<a/></r>")).to eq([])
      expect(errors_for("#{dtd}<r><a/>&h;<a/></r>")).not_to be_empty
    end

    it "rejects CDATA sections in element-only content but allows mixed" do
      elem = "<!DOCTYPE r [<!ELEMENT r (a*)><!ELEMENT a EMPTY>]>" \
             "<r><![CDATA[ ]]><a/></r>"
      mixed = "<!DOCTYPE r [<!ELEMENT r (#PCDATA|a)*>" \
              "<!ELEMENT a EMPTY>]><r><![CDATA[x]]><a/></r>"
      expect(errors_for(elem).map(&:message).join).to include("CDATA")
      expect(errors_for(mixed)).to eq([])
    end

    it "expands internal entity markup inside content" do
      dtd = "<!DOCTYPE r [<!ELEMENT r (p)><!ELEMENT p (#PCDATA)>" \
            '<!ENTITY e "<p>hi</p>">]>'
      expect(errors_for("#{dtd}<r>&e;</r>")).to eq([])
      bad = "<!DOCTYPE r [<!ELEMENT r (p)><!ELEMENT p (#PCDATA)>" \
            '<!ENTITY e "<q/>">]>'
      expect(errors_for("#{bad}<r>&e;</r>").map(&:message))
        .to include("No declaration for element 'q'")
    end

    it "accepts XML 1.1 NEL whitespace and rejects its character reference" do
      literal = "<?xml version=\"1.1\"?>" \
                "<!DOCTYPE r [<!ELEMENT r (a*)><!ELEMENT a EMPTY>]>" \
                "<r>\u0085<a/></r>"
      charref = "<?xml version=\"1.1\"?>" \
                "<!DOCTYPE r [<!ELEMENT r (a*)><!ELEMENT a EMPTY>]>" \
                "<r>&#x85;<a/></r>"
      expect(errors_for(literal)).to eq([])
      expect(errors_for(charref)).not_to be_empty
    end
  end

  describe "attribute validation" do
    it "requires declared attributes and #REQUIRED ones" do
      xml = "<!DOCTYPE r [<!ELEMENT r EMPTY>" \
            "<!ATTLIST r a CDATA #REQUIRED>]><r/>"
      expect(errors_for(xml).map(&:message))
        .to include("Element 'r' does not carry attribute 'a'")
      undeclared = "<!DOCTYPE r [<!ELEMENT r EMPTY>]><r b=\"x\"/>"
      expect(errors_for(undeclared).map(&:message))
        .to include("No declaration for attribute 'b' of element 'r'")
    end

    it "checks #FIXED values and default-values" do
      dtd = "<!DOCTYPE r [<!ELEMENT r EMPTY>" \
            '<!ATTLIST r a CDATA #FIXED "f" b CDATA "d">]>'
      expect(errors_for("#{dtd}<r a=\"f\"/>")).to eq([])
      expect(errors_for("#{dtd}<r a=\"g\"/>").map(&:message).join)
        .to include("different from default 'f'")
    end

    it "validates ID syntax, uniqueness and IDREF resolution" do
      dtd = "<!DOCTYPE r [<!ELEMENT r (a,b)><!ELEMENT a EMPTY>" \
            "<!ELEMENT b EMPTY><!ATTLIST a id ID #IMPLIED>" \
            "<!ATTLIST b ref IDREF #IMPLIED refs IDREFS #IMPLIED>]>"
      ok = "#{dtd}<r><a id=\"x\"/><b ref=\"x\" refs=\"x x\"/></r>"
      expect(errors_for(ok)).to eq([])
      missing = "#{dtd}<r><a/><b ref=\"x\"/></r>"
      expect(errors_for(missing).map(&:message))
        .to include("IDREF attribute 'ref' references an unknown ID 'x'")
      dup_dtd = "<!DOCTYPE r [<!ELEMENT r (a,b)><!ELEMENT a EMPTY>" \
                "<!ELEMENT b EMPTY><!ATTLIST a id ID #IMPLIED>" \
                "<!ATTLIST b id ID #IMPLIED>]>"
      dup = "#{dup_dtd}<r><a id=\"x\"/><b id=\"x\"/></r>"
      expect(errors_for(dup).map(&:message))
        .to include("ID 'x' already defined")
      colon = "<!DOCTYPE r [<!ELEMENT r EMPTY>" \
              "<!ATTLIST r id ID #IMPLIED>]><r id=\"a:b\"/>"
      expect(errors_for(colon).first.message).to include("Syntax of value")
    end

    it "validates NMTOKEN/NMTOKENS and tokenized normalization" do
      dtd = "<!DOCTYPE r [<!ELEMENT r EMPTY>" \
            "<!ATTLIST r t NMTOKEN #IMPLIED s NMTOKENS #IMPLIED>]>"
      expect(errors_for("#{dtd}<r t=\"a:b\" s=\"a b\"/>")).to eq([])
      expect(errors_for("#{dtd}<r t=\"a b\"/>")).not_to be_empty
      expect(errors_for("#{dtd}<r s=\"\"/>")).not_to be_empty
      charref_tab = "<!DOCTYPE r [<!ELEMENT r EMPTY>" \
                    "<!ATTLIST r s NMTOKENS #IMPLIED>]>" \
                    '<r s="abc&#9;def"/>'
      expect(errors_for(charref_tab).first.message)
        .to include("Syntax of value")
      entity_tab = "<!DOCTYPE r [<!ELEMENT r EMPTY>" \
                   "<!ATTLIST r s NMTOKENS #IMPLIED>" \
                   '<!ENTITY t "&#9;">]><r s="abc&t;def"/>'
      expect(errors_for(entity_tab)).to eq([])
    end

    it "validates ENTITY/ENTITIES against unparsed entity declarations" do
      dtd = '<!DOCTYPE r [<!ELEMENT r EMPTY><!NOTATION n SYSTEM "n">' \
            '<!ENTITY u SYSTEM "u" NDATA n><!ENTITY p SYSTEM "p">' \
            "<!ATTLIST r e ENTITY #IMPLIED es ENTITIES #IMPLIED>]>"
      expect(errors_for("#{dtd}<r e=\"u\" es=\"u u\"/>")).to eq([])
      expect(errors_for("#{dtd}<r e=\"p\"/>").map(&:message).join)
        .to include("wrong type")
      expect(errors_for("#{dtd}<r e=\"missing\"/>").map(&:message).join)
        .to include("unknown entity")
      undeclared_notation = "<!DOCTYPE r [<!ELEMENT r EMPTY>" \
                            '<!ENTITY u SYSTEM "u" NDATA n>]>'
      expect(errors_for("#{undeclared_notation}<r/>").map(&:message).join)
        .to include("Notation 'n' is not declared")
    end

    it "validates NOTATION attributes and enumerations" do
      dtd = "<!DOCTYPE r [<!ELEMENT r EMPTY>" \
            '<!NOTATION g SYSTEM "g"><!ATTLIST r n NOTATION (g) #IMPLIED ' \
            "e (x|y) #IMPLIED>]>"
      expect(errors_for("#{dtd}<r n=\"g\" e=\"x\"/>")).to eq([])
      expect(errors_for("#{dtd}<r n=\"h\"/>").map(&:message).join)
        .to include("not among the enumerated notations")
      expect(errors_for("#{dtd}<r e=\"z\"/>").map(&:message))
        .to include("Value 'z' for attribute 'e' of 'r' is not among the " \
                    "enumerated set")
      bad_enum_dtd = "<!DOCTYPE r [<!ELEMENT r EMPTY>" \
                     "<!ATTLIST r e (x|y) \"z\">]><r/>"
      bad_messages = errors_for(bad_enum_dtd).map(&:message).join
      expect(bad_messages).to(
        include("invalid default value")
          .or(include("not among the enumerated set")),
      )
    end

    it "enforces ID default, one-ID-per-element and duplicate binding rules" do
      id_default = "<!DOCTYPE r [<!ELEMENT r EMPTY>" \
                   "<!ATTLIST r a ID \"x\">]><r/>"
      expect(errors_for(id_default).map(&:message).join)
        .to include("#IMPLIED or #REQUIRED")
      two_ids = "<!DOCTYPE r [<!ELEMENT r EMPTY>" \
                "<!ATTLIST r a ID #IMPLIED b ID #IMPLIED>]><r/>"
      expect(errors_for(two_ids).map(&:message).join)
        .to include("more than one ID attribute")
      first_binding = "<!DOCTYPE r [<!ELEMENT r EMPTY>" \
                      '<!ATTLIST r a CDATA "one">' \
                      "<!ATTLIST r a NMTOKENS #REQUIRED>]><r/>"
      expect(errors_for(first_binding)).to eq([])
      duplicate_attr = "<!DOCTYPE r [<!ELEMENT r EMPTY>" \
                       "<!ATTLIST r a CDATA #IMPLIED a CDATA #IMPLIED>]>" \
                       "<r/>"
      expect(errors_for(duplicate_attr)).to eq([])
    end

    it "validates defaulted values when an element omits the attribute" do
      dtd = '<!DOCTYPE r [<!ELEMENT r EMPTY><!NOTATION n SYSTEM "n">' \
            '<!ATTLIST r e ENTITY "undeclared">]>'
      expect(errors_for("#{dtd}<r/>").map(&:message).join)
        .to include("unknown entity")
      explicit = "<!DOCTYPE r [<!ELEMENT r EMPTY>" \
                 '<!NOTATION n SYSTEM "n">' \
                 '<!ENTITY declared SYSTEM "u" NDATA n>' \
                 '<!ATTLIST r e ENTITY "undeclared">]><r e="declared"/>'
      expect(errors_for(explicit)).to eq([])
    end

    it "materializes default and #FIXED attributes on request" do
      xml = "<!DOCTYPE r [<!ELEMENT r EMPTY>" \
            '<!ATTLIST r a CDATA "def" b CDATA #FIXED "fix" ' \
            "c CDATA #REQUIRED>]><r c=\"x\"/>"
      doc = parse(xml)
      doc.apply_dtd_defaults!
      pairs = doc.root.attributes.to_h do |attr|
        [attr.qualified_name, attr.value]
      end
      expect(pairs).to include("a" => "def", "b" => "fix", "c" => "x")
      expect(doc.dtd_valid?).to be(true)

      second = parse(xml)
      second.validate_dtd!(materialize_defaults: true)
      expect(second.root["a"]).to eq("def")
    end

    it "resolves entity references in attribute values" do
      dtd = '<!DOCTYPE r [<!ELEMENT r EMPTY><!ENTITY e "x">' \
            "<!ATTLIST r a CDATA #IMPLIED b NMTOKENS #IMPLIED>]>"
      expect(errors_for("#{dtd}<r a=\"&e;\" b=\"p &e;\"/>")).to eq([])
    end
  end

  describe "standalone document declarations" do
    it "keeps internal-subset declarations standalone" do
      xml = "<?xml version=\"1.0\" standalone=\"yes\"?>" \
            '<!DOCTYPE r [<!ELEMENT r EMPTY><!ATTLIST r a CDATA "x">]>' \
            "<r/>"
      expect(errors_for(xml)).to eq([])
    end

    it "flags defaults and normalized values from the external subset" do
      Dir.mktmpdir do |dir|
        dtd = "<!ELEMENT r EMPTY>\n<!ATTLIST r a CDATA \"x\" b NMTOKEN " \
              "#IMPLIED>"
        File.write(File.join(dir, "d.dtd"), dtd)
        defaulted = "<?xml version=\"1.0\" standalone=\"yes\"?>" \
                    "<!DOCTYPE r SYSTEM \"d.dtd\"><r/>"
        normalized = "<?xml version=\"1.0\" standalone=\"yes\"?>" \
                     "<!DOCTYPE r SYSTEM \"d.dtd\"><r a=\"y\" b=\" a \"/>"
        relaxed = "<?xml version=\"1.0\" standalone=\"no\"?>" \
                  "<!DOCTYPE r SYSTEM \"d.dtd\"><r/>"
        main = File.join(dir, "main.xml")
        File.write(main, defaulted)
        expect(parse(File.binread(main), base_uri: main).dtd_errors
          .map(&:message).join).to include("defaulted from external subset")
        File.write(main, normalized)
        expect(parse(File.binread(main), base_uri: main).dtd_errors
          .map(&:message).join).to include("needs normalization")
        File.write(main, relaxed)
        expect(parse(File.binread(main), base_uri: main).dtd_errors).to eq([])
      end
    end

    it "flags external-subset element-content whitespace" do
      Dir.mktmpdir do |dir|
        File.write(File.join(dir, "d.dtd"),
                   "<!ELEMENT r (a*)><!ELEMENT a EMPTY>")
        main = File.join(dir, "main.xml")
        xml = "<?xml version=\"1.0\" standalone=\"yes\"?>" \
              "<!DOCTYPE r SYSTEM \"d.dtd\"><r> </r>"
        File.write(main, xml)
        expect(parse(File.binread(main), base_uri: main).dtd_errors
          .map(&:message).join).to include("white space nodes")
      end
    end

    it "flags references to entities declared in the external subset" do
      Dir.mktmpdir do |dir|
        File.write(File.join(dir, "d.dtd"),
                   "<!ELEMENT r (#PCDATA)><!ENTITY e \"x\">")
        main = File.join(dir, "main.xml")
        xml = "<?xml version=\"1.0\" standalone=\"yes\"?>" \
              "<!DOCTYPE r SYSTEM \"d.dtd\"><r>&e;</r>"
        File.write(main, xml)
        expect(parse(File.binread(main), base_uri: main).dtd_errors
          .map(&:message).join).to include("declared in the external subset")
      end
    end
  end

  describe "adapters and mutations" do
    Moxml::Adapter::AVAILABLE_ADAPTERS.each do |adapter_name|
      it "validates valid and invalid documents on #{adapter_name}" do
        valid = parse(
          "<!DOCTYPE r [<!ELEMENT r (a)><!ELEMENT a EMPTY>]>" \
          "<r><a/></r>", adapter: adapter_name
        )
        invalid = parse(
          "<!DOCTYPE r [<!ELEMENT r (a)><!ELEMENT a EMPTY>]>" \
          "<r><a/><a/></r>", adapter: adapter_name
        )
        expect(valid.dtd_valid?).to be(true)
        expect(invalid.dtd_valid?).to be(false)
      end
    end

    it "validates the DOM when the document was mutated after parsing" do
      doc = parse(
        "<!DOCTYPE r [<!ELEMENT r (a)><!ELEMENT a EMPTY>]>" \
        "<r><a/></r>",
      )
      expect(doc.dtd_valid?).to be(true)
      doc.root.add_child(doc.create_element("b"))
      expect(doc.dtd_valid?).to be(false)
      expect(doc.dtd_errors.map(&:message))
        .to include("No declaration for element 'b'")
    end
  end
end
