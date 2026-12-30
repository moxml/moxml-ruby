# frozen_string_literal: true

require "spec_helper"
require "tmpdir"
require "fileutils"

# DTD syntax and validity constraints (issue #917): declaration grammar,
# duplicates, parameter entities, conditional sections, external subsets
# and circular entity references. Parser-level cases call
# Moxml::DTD.parse directly (the engine's well-formedness parser may
# reject malformed DTDs before a document exists).
RSpec.describe "Moxml::DTD DTD parsing" do
  def dtd_errors(dtd)
    _model, findings = Moxml::DTD.parse(dtd)
    findings
  end

  def validation_errors(xml, files = {})
    Dir.mktmpdir do |dir|
      files.each do |name, content|
        path = File.join(dir, name)
        FileUtils.mkdir_p(File.dirname(path))
        File.write(path, content)
      end
      main = File.join(dir, "main.xml")
      File.write(main, xml)
      Moxml.parse(File.binread(main), base_uri: main).dtd_errors
    end
  end

  describe "declaration grammar" do
    it "rejects malformed element declarations" do
      expect(dtd_errors("<!ELEMENT r (a")).not_to be_empty
      expect(dtd_errors("<!ELEMENT r FOO>")).not_to be_empty
      expect(dtd_errors("<!ELEMENT r (a,)>")).not_to be_empty
      expect(dtd_errors("<!ELEMENT r (a,b|c)>")).not_to be_empty
      expect(dtd_errors("<!ELEMENT r (a**)>")).not_to be_empty
      expect(dtd_errors("<!ELEMENT r (#PCDATA|a)>")).not_to be_empty
      expect(dtd_errors("<!ELEMENT r (#PCDATA|a|a)*>")).not_to be_empty
    end

    it "rejects malformed attribute declarations" do
      expect(dtd_errors("<!ELEMENT r EMPTY><!ATTLIST r a>"))
        .not_to be_empty
      expect(dtd_errors("<!ELEMENT r EMPTY><!ATTLIST r a FOO #IMPLIED>"))
        .not_to be_empty
      expect(dtd_errors("<!ELEMENT r EMPTY><!ATTLIST r a () #IMPLIED>"))
        .not_to be_empty
      expect(dtd_errors("<!ELEMENT r EMPTY><!ATTLIST r a NOTATION #IMPLIED>"))
        .not_to be_empty
      expect(dtd_errors("<!ELEMENT r EMPTY><!ATTLIST r a (x|x) #IMPLIED>"))
        .not_to be_empty
      expect(dtd_errors("<!ELEMENT r EMPTY><!NOTATION n SYSTEM \"n\">" \
                        "<!ATTLIST r a NOTATION (n|n) #IMPLIED>"))
        .not_to be_empty
    end

    it "rejects malformed entity declarations" do
      expect(dtd_errors("<!ELEMENT r EMPTY><!ENTITY e>")).not_to be_empty
      expect(dtd_errors("<!ELEMENT r EMPTY><!ENTITY e SYSTEM>"))
        .not_to be_empty
      expect(dtd_errors("<!ELEMENT r EMPTY><!ENTITY e PUBLIC \"pub\">"))
        .not_to be_empty
      expect(dtd_errors("<!ELEMENT r EMPTY><!ENTITY e \"x\" NDATA n>"))
        .not_to be_empty
      expect(dtd_errors("<!ELEMENT r EMPTY><!ENTITY e \"100%\">"))
        .not_to be_empty
      expect(dtd_errors("<!ELEMENT r EMPTY><!ENTITY e \"&#0;\">"))
        .not_to be_empty
    end

    it "rejects malformed notation declarations" do
      expect(dtd_errors("<!ELEMENT r EMPTY><!NOTATION n>")).not_to be_empty
      expect(dtd_errors("<!ELEMENT r EMPTY><!NOTATION n BOGUS \"x\">"))
        .not_to be_empty
      expect(dtd_errors("<!ELEMENT r EMPTY><!NOTATION n PUBLIC \"pub\">"))
        .to eq([])
    end

    it "rejects an unmapped entity declaration keyword" do
      expect(dtd_errors("<!ELEMENT r EMPTY><!FOO x>")).not_to be_empty
    end
  end

  describe "duplicate declarations" do
    it "rejects duplicate element and notation declarations" do
      expect(dtd_errors("<!ELEMENT r EMPTY><!ELEMENT r EMPTY>").map(&:message))
        .to include("Redefinition of element 'r'")
      notation = '<!ELEMENT r EMPTY><!NOTATION n SYSTEM "a">' \
                 '<!NOTATION n SYSTEM "b">'
      expect(dtd_errors(notation).map(&:message))
        .to include("Notation 'n' is already declared")
    end

    it "keeps the first binding for attributes and entities" do
      model, findings = Moxml::DTD.parse(
        '<!ELEMENT r EMPTY><!ATTLIST r a CDATA "one">' \
        "<!ATTLIST r a NMTOKENS #REQUIRED>",
      )
      expect(findings).to be_empty
      expect(model.attributes["r"]["a"].type).to eq(:cdata)

      model, findings = Moxml::DTD.parse(
        '<!ELEMENT r (#PCDATA)><!ENTITY e "one"><!ENTITY e "two">',
      )
      expect(findings).to be_empty
      expect(model.entities["e"].value).to eq("one")
    end
  end

  describe "circular entity references" do
    it "rejects direct and indirect recursive declarations" do
      direct = "<!DOCTYPE r [<!ELEMENT r EMPTY><!ENTITY a \"&a;\">]><r/>"
      indirect = "<!DOCTYPE r [<!ELEMENT r EMPTY><!ENTITY a \"&b;\">" \
                 "<!ENTITY b \"&a;\">]><r/>"
      expect(validation_errors(direct).map(&:code))
        .to include("MOXML_DTD_SYNTAX_ERROR")
      expect(validation_errors(indirect).map(&:message).join)
        .to include("Recursive entity reference")
    end

    it "allows non-recursive nested entities" do
      xml = "<!DOCTYPE r [<!ELEMENT r (#PCDATA)>" \
            '<!ENTITY a "&b;"><!ENTITY b "x">]><r>&a;</r>'
      expect(validation_errors(xml)).to eq([])
    end
  end

  describe "parameter entities" do
    it "expands top-level parameter entity declarations" do
      dtd = "<!ENTITY % decl \"<!ELEMENT r (a,b)>\">%decl;" \
            "<!ELEMENT a EMPTY><!ELEMENT b EMPTY>"
      model, findings = Moxml::DTD.parse(dtd)
      expect(findings).to be_empty
      expect(model.element("r").model.to_s).to eq("(a, b)")
    end

    it "expands parameter entities inside external-subset declarations" do
      files = {
        "d.dtd" => "<!ENTITY % model \"(a,b)\">" \
                   "<!ELEMENT doc %model;>" \
                   "<!ELEMENT a EMPTY><!ELEMENT b EMPTY>",
      }
      xml = '<!DOCTYPE doc SYSTEM "d.dtd"><doc><a/><b/></doc>'
      expect(validation_errors(xml, files)).to eq([])
    end

    it "forbids PE references inside declarations in the internal subset" do
      findings = dtd_errors(
        "<!ELEMENT r (%e;)><!ENTITY % e \"EMPTY\">",
      )
      expect(findings.map(&:code)).to include("MOXML_DTD_SYNTAX_ERROR")
      expect(findings.map(&:message).join).to include("internal DTD subset")
    end

    it "forbids PE references inside entity values in the internal subset" do
      findings = dtd_errors(
        "<!ENTITY % e \"x\"><!ENTITY g \"%e;\">",
      )
      expect(findings.map(&:message).join)
        .to include("internal DTD subset")
    end

    it "expands a PE inside an entity value in the external subset" do
      files = {
        "d.dtd" => "<!ELEMENT r (#PCDATA)>\n<!ENTITY % pe \"hello\">\n" \
                   "<!ENTITY ent \"%pe; &#33; &forward;\">\n" \
                   "<!ENTITY forward \"goodbye\">",
      }
      xml = '<!DOCTYPE r SYSTEM "d.dtd"><r>&ent;</r>'
      expect(validation_errors(xml, files)).to eq([])
    end

    it "rejects an undefined PE reference" do
      expect(dtd_errors("<!ELEMENT r EMPTY>%undefined;").map(&:message))
        .to include("Parameter entity '%undefined;' is not defined")
    end

    it "enforces proper declaration and group nesting across PEs" do
      split_group = {
        "d.dtd" => "<!ENTITY % c1 \"(a,b\">\n<!ENTITY % c2 \"|c)\">\n" \
                   "<!ELEMENT r %c1;%c2;>\n<!ELEMENT a EMPTY>" \
                   "<!ELEMENT b EMPTY><!ELEMENT c EMPTY>",
      }
      split_group_xml = '<!DOCTYPE r SYSTEM "d.dtd"><r/>'
      expect(validation_errors(split_group_xml, split_group)
        .map(&:message).join)
        .to include("does not start and end in the same entity")

      split_decl = {
        "d.dtd" => "<!ENTITY % e \">\">\n<!ELEMENT r EMPTY %e;",
      }
      expect(validation_errors(split_group_xml, split_decl)
        .map(&:message).join)
        .to include("Markup declaration does not start and end in the " \
                    "same entity")
    end

    it "resolves relative system identifiers against the PE's base URI" do
      files = {
        "d.dtd" => "<!ENTITY % pe SYSTEM \"sub/p.ent\">\n%pe;\n" \
                   "<!ELEMENT doc (a)>",
        "sub/p.ent" => "<!ENTITY % q SYSTEM \"../q.ent\">%q;",
        "q.ent" => "<!ELEMENT a EMPTY>",
      }
      xml = '<!DOCTYPE doc SYSTEM "d.dtd"><doc><a/></doc>'
      expect(validation_errors(xml, files)).to eq([])
    end
  end

  describe "conditional sections" do
    it "rejects conditional sections in the internal subset" do
      findings = dtd_errors(
        '<!ELEMENT r EMPTY><![INCLUDE[<!ATTLIST r a CDATA "x">]]>',
      )
      expect(findings.map(&:message).join)
        .to include("only allowed in the external DTD subset")
    end

    it "includes INCLUDE and skips IGNORE content in the external subset" do
      files = {
        "d.dtd" => "<!ELEMENT doc EMPTY>" \
                   "<![INCLUDE[<!ATTLIST doc a CDATA \"v\">]]>" \
                   "<![IGNORE[<![INCLUDE[garbage < !!!]]> more]]>",
      }
      xml = '<!DOCTYPE doc SYSTEM "d.dtd"><doc a="v"/>'
      expect(validation_errors(xml, files)).to eq([])
    end

    it "skips ignored markup even when it is not well-formed DTD" do
      files = {
        "d.dtd" => "<!ELEMENT doc EMPTY>" \
                   "<![IGNORE[garbage !!! <> %nope; ]]>" \
                   "<![IGNORE[<![INCLUDE[x]]> still ignored ]]>",
      }
      xml = '<!DOCTYPE doc SYSTEM "d.dtd"><doc/>'
      expect(validation_errors(xml, files)).to eq([])
    end

    it "allows a PE to supply the conditional-section keyword" do
      files = {
        "d.dtd" => "<!ELEMENT doc EMPTY><![ %kw; [ junk ]]>",
      }
      xml = '<!DOCTYPE doc SYSTEM "d.dtd" [<!ENTITY % kw "IGNORE">]>' \
            "<doc/>"
      expect(validation_errors(xml, files)).to eq([])
    end

    it "rejects PE replacement that splits the section opening bracket" do
      files = {
        "d.dtd" => "<!ENTITY % e \"INCLUDE[\">\n<!ELEMENT doc EMPTY>\n" \
                   "<![ %e; <!ATTLIST doc a CDATA \"v\"> ]]>",
      }
      xml = '<!DOCTYPE doc SYSTEM "d.dtd"><doc/>'
      expect(validation_errors(xml, files).map(&:message).join)
        .to include("conditional section is not in the same entity")
    end
  end

  describe "external subsets and entities" do
    it "validates against a SYSTEM external subset" do
      files = { "d.dtd" => "<!ELEMENT doc (a)><!ELEMENT a EMPTY>" }
      valid = validation_errors(
        '<!DOCTYPE doc SYSTEM "d.dtd"><doc><a/></doc>', files
      )
      invalid = validation_errors(
        '<!DOCTYPE doc SYSTEM "d.dtd"><doc><b/></doc>', files
      )
      expect(valid).to eq([])
      expect(invalid.map(&:message))
        .to include("No declaration for element 'b'")
    end

    it "resolves a PUBLIC external subset by its system identifier" do
      files = { "d.dtd" => "<!ELEMENT doc EMPTY>" }
      xml = '<!DOCTYPE doc PUBLIC "-//Example//DTD//EN" "d.dtd"><doc/>'
      expect(validation_errors(xml, files)).to eq([])
    end

    it "reports a missing external subset" do
      xml = '<!DOCTYPE doc SYSTEM "missing.dtd"><doc/>'
      expect(validation_errors(xml).map(&:message).join)
        .to include("Cannot load external DTD subset 'missing.dtd'")
    end

    it "expands external parsed entities' markup content" do
      files = {
        "e.ent" => "<p>hi</p>",
        "bad.ent" => "<q/>",
      }
      dtd = "<!DOCTYPE doc [<!ELEMENT doc (p)><!ELEMENT p (#PCDATA)>" \
            '<!ENTITY e SYSTEM "e.ent">]>'
      expect(validation_errors("#{dtd}<doc>&e;</doc>", files)).to eq([])
      bad_dtd = dtd.sub("e.ent", "bad.ent")
      expect(validation_errors("#{bad_dtd}<doc>&e;</doc>", files)
        .map(&:message)).to include("No declaration for element 'q'")
    end

    it "rejects duplicate element declarations across subsets" do
      files = { "d.dtd" => "<!ELEMENT doc EMPTY>" }
      xml = '<!DOCTYPE doc SYSTEM "d.dtd" [<!ELEMENT doc EMPTY>]><doc/>'
      expect(validation_errors(xml, files).map(&:message))
        .to include("Redefinition of element 'doc'")
    end

    it "accepts a custom resolver callable" do
      resolver = lambda do |system_id, _public_id, _base_uri|
        case system_id
        when "d.dtd"
          ["<!ELEMENT doc (a)><!ELEMENT a EMPTY>", nil]
        end
      end
      doc = Moxml.parse(
        '<!DOCTYPE doc SYSTEM "d.dtd"><doc><a/></doc>',
      )
      expect(doc.dtd_errors(resolver: resolver)).to eq([])
    end

    it "resolves relative system identifiers against a file: base URI" do
      Dir.mktmpdir do |dir|
        File.write(File.join(dir, "d.dtd"), "<!ELEMENT doc EMPTY>")
        main = File.join(dir, "main.xml")
        File.write(main, '<!DOCTYPE doc SYSTEM "d.dtd"><doc/>')
        expanded = File.expand_path(main).tr("\\", "/")
        base_uri = if expanded.start_with?("/")
                     "file://#{expanded}"
                   else
                     "file:///#{expanded}"
                   end
        doc = Moxml.parse(File.binread(main), base_uri: base_uri)
        expect(doc.dtd_errors).to eq([])
      end
    end
  end

  describe "resolver path handling" do
    let(:resolver) { Moxml::DTD::Resolver }

    it "resolves relative identifiers from Windows drive-letter bases" do
      expect(resolver.resolve_path("d.dtd", "D:/a/_temp/main.xml"))
        .to eq("D:/a/_temp/d.dtd")
      expect(resolver.resolve_path("sub\\p.ent", "D:\\a\\_temp\\main.xml"))
        .to eq("D:/a/_temp/sub/p.ent")
      expect(resolver.resolve_path("../q.ent", "C:/work/sub/main.xml"))
        .to eq("C:/work/q.ent")
      expect(resolver.resolve_path("d.dtd", "C:/main.xml"))
        .to eq("C:/d.dtd")
    end

    it "handles file: URIs with Windows drive letters and percent escapes" do
      expect(resolver.resolve_path("file:///C:/dtd/d.dtd", nil))
        .to eq("C:/dtd/d.dtd")
      expect(resolver.resolve_path("d.dtd", "file:///C:/work%20dir/main.xml"))
        .to eq("C:/work dir/d.dtd")
      expect(resolver.resolve_path("D:/dtd/d.dtd", nil))
        .to eq("D:/dtd/d.dtd")
    end

    it "resolves relative identifiers from UNC bases" do
      expect(resolver.resolve_path("d.dtd", "\\\\server\\share\\dir\\main.xml"))
        .to eq("//server/share/dir/d.dtd")
    end

    it "still rejects network schemes" do
      expect(resolver.resolve_path("https://example.com/d.dtd", "C:/work/main.xml"))
        .to be_nil
      expect(resolver.resolve_path("urn:example:dtd", "C:/work/main.xml"))
        .to be_nil
    end
  end

  describe "validity constraints in declarations" do
    it "rejects an unparsed entity with an undeclared notation" do
      dtd = '<!ELEMENT r EMPTY><!ENTITY u SYSTEM "u" NDATA n>'
      expect(validation_errors("<!DOCTYPE r [#{dtd}]><r/>").map(&:message))
        .to include("Notation 'n' is not declared")
    end

    it "rejects NOTATION enumerations with undeclared notations" do
      dtd = "<!ELEMENT r EMPTY><!ATTLIST r a NOTATION (n) #IMPLIED>"
      expect(validation_errors("<!DOCTYPE r [#{dtd}]><r/>")
        .map(&:message).join)
        .to include("references an unknown notation 'n'")
    end
  end

  describe "declaration grammar whitespace" do
    it "requires whitespace between element name and contentspec" do
      expect(dtd_errors("<!ELEMENT r(a)><!ELEMENT a EMPTY>").map(&:message))
        .to include("Expected whitespace after element name 'r'")
    end

    it "requires whitespace around attribute types and defaults" do
      xml = '<!ELEMENT r EMPTY><!ATTLIST r a(x|y) "x" b CDATA#IMPLIED>'
      messages = dtd_errors(xml).map(&:message)
      expect(messages)
        .to include("Expected whitespace after attribute name 'a'")
      expect(messages)
        .to include("Expected whitespace after attribute type of 'b'")
    end

    it "requires whitespace in ENTITY declarations" do
      expect(dtd_errors('<!ENTITY% e "x">').map(&:message))
        .to include("Expected whitespace after ENTITY declaration keyword")
      expect(dtd_errors('<!ELEMENT r EMPTY><!ENTITY %e "x">').map(&:message))
        .to include("Expected whitespace after '%' in parameter entity " \
                    "declaration")
      expect(dtd_errors('<!ELEMENT r EMPTY><!ENTITY e"x">').map(&:message))
        .to include("Expected whitespace after entity name 'e'")
    end

    it "requires whitespace around external identifiers and NDATA" do
      messages = dtd_errors(
        '<!ELEMENT r EMPTY><!ENTITY e SYSTEM"e.ent">',
      ).map(&:message)
      expect(messages).to include("Expected whitespace after SYSTEM")
      messages = dtd_errors(
        '<!ELEMENT r EMPTY><!ENTITY u SYSTEM "u"NDATA n>',
      ).map(&:message)
      expect(messages).to include("Expected whitespace before NDATA")
    end

    it "requires whitespace in NOTATION declarations and #FIXED" do
      expect(dtd_errors('<!ELEMENT r EMPTY><!NOTATION n SYSTEM"n">')
        .map(&:message))
        .to include("Expected whitespace after SYSTEM in NOTATION declaration")
      expect(dtd_errors('<!ELEMENT r EMPTY><!ATTLIST r a CDATA #FIXED"x">')
        .map(&:message))
        .to include("Expected whitespace after #FIXED")
    end
  end
end
