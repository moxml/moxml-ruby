# frozen_string_literal: true

require "spec_helper"

# Strict-lane well-formedness pre-validator (#914). The leptris engine's
# strict parser accepts documents that the XML 1.0 / Namespaces 1.0
# grammar rejects; Moxml::StrictWF answers that question in Ruby before
# the engine runs. These examples pin each rule class, the error
# metadata, engine-text preparation and the untouched recover lane.
RSpec.describe Moxml::StrictWF do
  let(:leptris) { Moxml.new(:leptris) }

  def expect_valid(xml, **options)
    expect { described_class.validate!(xml, **options) }.not_to raise_error
  end

  def expect_rule(xml, rule, **options)
    expect { described_class.validate!(xml, **options) }
      .to raise_error(Moxml::ParseError) do |error|
        expect(error.message).to include("(rule: #{rule})")
      end
  end

  describe "public API" do
    it "validates well-formed XML and returns nil" do
      expect(described_class.validate!("<r/>")).to be_nil
    end

    it "check! returns the original object when no preparation is needed" do
      xml = +"<r>ok</r>"

      expect(described_class.check!(xml)).to equal(xml)
    end

    it "reports the first violation with byte offset, line, column and rule" do
      xml = "<r>\n<a & b/>\n</r>"

      expect { described_class.validate!(xml) }
        .to raise_error(Moxml::ParseError) do |error|
          expect(error.message).to include("(rule: name)")
          expect(error.message)
            .to start_with("XML parse error at byte 7:")
          expect(error.offset).to eq(7)
          expect(error.line).to eq(2)
          expect(error.column).to eq(4)
        end
    end

    it "permits repeated attributes only with skip_dup_detection" do
      expect_valid('<r a="1" a="2"/>', skip_dup_detection: true)
      expect_valid(
        '<r xmlns:p="urn:x" xmlns:q="urn:x" p:a="1" q:a="2"/>',
        skip_dup_detection: true,
      )
      expect_rule('<r a="1" a="2"/>', :duplicate_attribute)
      expect_rule(
        '<r xmlns:p="urn:x" xmlns:q="urn:x" p:a="1" q:a="2"/>',
        :namespace_duplicate,
      )
    end
  end

  describe "strict lane integration" do
    it "rejects a malformed document before the engine parses it" do
      expect { leptris.parse("<r>a & b</r>", strict: true) }
        .to raise_error(Moxml::ParseError, /\(rule: reference\)/)
    end

    it "leaves recover mode untouched" do
      doc = leptris.parse("<r>a & b</r>", strict: false)

      expect(doc.root.text).to eq("a & b")
      expect(doc.parse_errors).to be_empty
    end

    it "keeps undeclared named entities in DTD-less snippets" do
      doc = leptris.parse("<r>&nbsp;&copy;</r>", strict: true)

      expect(doc.root.text).to eq("&nbsp;&copy;")
      expect(doc.to_xml).to include("&nbsp;&copy;")
    end

    it "enforces the entity-declared WFC for DTD-less XML on opt-in" do
      expect do
        leptris.parse(
          "<r>&nbsp;</r>",
          strict: true,
          require_declared_entities: true,
        )
      end.to raise_error(Moxml::ParseError, /\(rule: entity_declared\)/)

      expect do
        leptris.parse(
          "<r>&amp;</r>",
          strict: true,
          require_declared_entities: true,
        )
      end.not_to raise_error
    end

    it "still accepts references declared in an external subset on opt-in" do
      expect do
        leptris.parse(
          %(<r>&e;</r>),
          strict: true,
          require_declared_entities: true,
        )
      end.to raise_error(Moxml::ParseError, /\(rule: entity_declared\)/)
      expect do
        leptris.parse(
          %(<!DOCTYPE r SYSTEM "r.dtd"><r>&e;</r>),
          strict: true,
          require_declared_entities: true,
        )
      end.not_to raise_error
    end
  end

  describe "document structure" do
    it "accepts XML declaration, prolog and epilog misc, and one root" do
      expect_valid(
        "<?xml version='1.0' encoding='UTF-8' standalone='yes'?>\n" \
        "<?pi?><!-- c --><r/><!-- e --><?pi data?>",
      )
      expect_valid("<!DOCTYPE r><r/>")
    end

    [
      ["", :document],
      ["  \n", :document],
      ["text<r/>", :document],
      ["<r/>text", :document],
      ["<r/><r/>", :document],
      ["<r><a></r>", :element],
      ["<r>", :element],
    ].each do |xml, rule|
      it "rejects #{xml.inspect} with rule #{rule}" do
        expect_rule(xml, rule)
      end
    end
  end

  describe "XML declaration" do
    it "accepts version, encoding and standalone in order" do
      expect_valid(
        %(<?xml version="1.1" encoding="UTF-8" standalone="no"?><r/>),
      )
      expect_valid(%(<?xml version='1.0'?><r/>))
    end

    [
      [%(<?xml version="1.0" standalone="maybe"?><r/>), :declaration],
      [%(<?xml encoding="UTF-8" version="1.0"?><r/>), :declaration],
      [%(<?xml encoding="UTF-8"?><r/>), :declaration],
      [%(<?xml version="1."?><r/>), :declaration],
      [%(<?xml version="1.0" encoding="1bad"?><r/>), :declaration],
      [%(<?xml version="1.0" standalone="yes" standalone="no"?><r/>),
       :declaration],
      [%(<?xml version="1.0" foo="bar"?><r/>), :declaration],
    ].each do |xml, rule|
      it "rejects #{xml.inspect} with rule #{rule}" do
        expect_rule(xml, rule)
      end
    end
  end

  describe "comments, processing instructions and CDATA" do
    it "accepts well-formed constructs" do
      expect_valid("<r><!-- c --><?pi data?><![CDATA[x < y & z]]></r>")
      expect_valid("<?pi?><r/>")
      expect_valid("<!DOCTYPE r [<?pi data?><!-- c -->]><r/>")
    end

    [
      ["<r><!-- a -- b --></r>", :comment],
      ["<r><!-- a ---></r>", :comment],
      ["<r><!-- a </r>", :comment],
      [%(<r/><?xml version="1.0"?>), :pi],
      ["<?XML foo?><r/>", :pi],
      ["<?pi!?><r/>", :pi],
      ["<r><![CDATA[x</r>", :cdata],
      ["<r>a]]>b</r>", :chardata],
    ].each do |xml, rule|
      it "rejects #{xml.inspect} with rule #{rule}" do
        expect_rule(xml, rule)
      end
    end
  end

  describe "XML and namespace names" do
    it "accepts XML 1.0 5th edition name characters" do
      expect_valid("<é:ü xmlns:é='urn:e'/>")
      expect_valid("<a-1.b_c/>")
    end

    [
      ["<1r/>", :name],
      ["< />", :name],
      ["<a:b:c/>", :namespace_name],
      ["<:a/>", :namespace_name],
      ["<a:/>", :namespace_name],
      [%(<r a:b:c="1"/>), :namespace_name],
      ["<r>&a:b;</r>", :namespace_name],
      ["<?1pi x?><r/>", :name],
    ].each do |xml, rule|
      it "rejects #{xml.inspect} with rule #{rule}" do
        expect_rule(xml, rule)
      end
    end
  end

  describe "character and entity references" do
    it "accepts predefined and numeric character references" do
      expect_valid(
        %(<r a="&lt;">&amp;&lt;&gt;&quot;&apos;&#65;&#x41;&#x1F600;</r>),
      )
    end

    [
      ["<r>a & b</r>", :reference],
      ["<r>&amp</r>", :reference],
      ["<r>&;</r>", :reference],
      ["<r>&#;</r>", :char_ref],
      ["<r>&#x;</r>", :char_ref],
      ["<r>&#X41;</r>", :char_ref],
      ["<r>&#0;</r>", :char_ref],
      ["<r>&#xD800;</r>", :char_ref],
      ["<r>&#x110000;</r>", :char_ref],
      ["<r>&#x1;</r>", :char_ref],
      ["<r>\u0001</r>", :char],
      ["<r>\uFFFE</r>", :char],
    ].each do |xml, rule|
      it "rejects #{xml.inspect} with rule #{rule}" do
        expect_rule(xml, rule)
      end
    end
  end

  describe "attributes and attribute-value normalization" do
    it "accepts quoted values, character references and normalized URIs" do
      expect_valid(%(<r a="x&#60;y&#10;z" b='1'/>))
      expect_valid(%(<r xmlns:p="urn:&#112;" p:a="1"/>))
      expect_valid(
        %(<!DOCTYPE r [<!ENTITY p "urn:p">]><r xmlns:p="urn:&p;" p:a="1"/>),
      )
      expect_valid(
        %(<!DOCTYPE r [<!ATTLIST r xmlns:p CDATA "urn:p">]><r p:a="1"/>),
      )
      expect_valid(
        %(<!DOCTYPE r [<!ATTLIST r a NMTOKENS "  a   b  ">]><r/>),
      )
    end

    [
      [%(<r a="x<y"/>), :no_lt_in_attr],
      [%(<r a="x), :attribute],
      ["<r a=1/>", :attribute],
      [%(<r a="1"b="2"/>), :attribute],
      [%(<r a="1" a="2"/>), :duplicate_attribute],
      [%(<!DOCTYPE r [<!ENTITY e "<">]><r a="&e;"/>), :no_lt_in_attr],
      [%(<!DOCTYPE r [<!ENTITY ext SYSTEM "x">]><r a="&ext;"/>),
       :no_external_entity_ref],
      [%(<!DOCTYPE r [<!ENTITY a "&b;"><!ENTITY b "&a;">]><r a="&a;"/>),
       :entity_recursion],
    ].each do |xml, rule|
      it "rejects #{xml.inspect} with rule #{rule}" do
        expect_rule(xml, rule)
      end
    end
  end

  describe "Namespaces in XML constraints" do
    it "resolves a Japanese namespace prefix on an attribute" do
      expect_valid('<r xmlns:接="urn:x" 接:a="1"/>')
    end

    it "accepts declarations, default undeclaration and the implicit xml prefix" do
      expect_valid("<r xmlns='urn:d' xml:lang='en'><c/></r>")
      expect_valid('<r xmlns=""><c/></r>')
      expect_valid("<p:r xmlns:p='urn:p' p:a='1'/>")
      expect_valid(
        "<?xml version='1.1'?><r xmlns:p='urn:p'><c xmlns:p=''/></r>",
      )
    end

    [
      ["<p:r/>", :namespace_prefix],
      [%(<r p:a="1"/>), :namespace_prefix],
      [%(<r xmlns:p="urn:x" xmlns:q="urn:x" p:a="1" q:a="2"/>),
       :namespace_duplicate],
      ["<xmlns:r/>", :namespace_reserved],
      [%(<r xmlns:xmlns="urn:x"/>), :namespace_reserved],
      [%(<r xmlns:xml="urn:x"/>), :namespace_reserved],
      [%(<r xmlns:xml=""/>), :namespace_reserved],
      [%(<r xmlns:p="http://www.w3.org/XML/1998/namespace"/>),
       :namespace_reserved],
      [%(<r xmlns="http://www.w3.org/XML/1998/namespace"/>),
       :namespace_reserved],
      [%(<r xmlns="http://www.w3.org/2000/xmlns/"/>), :namespace_reserved],
      [%(<r xmlns:p="http://www.w3.org/2000/xmlns/"/>),
       :namespace_reserved],
      [%(<r xmlns:p="urn:p"><c xmlns:p=""/></r>), :namespace_prefix],
    ].each do |xml, rule|
      it "rejects #{xml.inspect} with rule #{rule}" do
        expect_rule(xml, rule)
      end
    end
  end

  describe "DOCTYPE, internal subset and parameter entities" do
    it "accepts external identifiers, declarations and PE references in DeclSep" do
      expect_valid(%(<!DOCTYPE r SYSTEM "r.dtd"><r/>))
      expect_valid(%(<!DOCTYPE r PUBLIC "-//X//EN" "r.dtd"><r/>))
      expect_valid(
        %(<!DOCTYPE r [<!ENTITY % p "<!ELEMENT r EMPTY>"> %p;]><r/>),
      )
      expect_valid("<!DOCTYPE r [ %missing; ]><r/>")
      expect_valid(
        <<~XML,
          <!DOCTYPE r [
            <!ELEMENT r (a,b?)*>
            <!ELEMENT a EMPTY>
            <!ELEMENT b ANY>
            <!ELEMENT c (#PCDATA)>
            <!ELEMENT d (#PCDATA|x)*>
            <!ATTLIST r a CDATA #IMPLIED b ID #REQUIRED c (x|y) "x"
              d NMTOKENS #FIXED "a b" e NOTATION (gif|jpg) #IMPLIED>
            <!ENTITY e "value">
            <!NOTATION gif SYSTEM "viewer">
          ]>
          <r/>
        XML
      )
    end

    [
      ["<!DOCTYPE><r/>", :doctype],
      [%(<!DOCTYPE r SYSTEM ><r/>), :doctype],
      [%(<!DOCTYPE r PUBLIC "bad[id" "r.dtd"><r/>), :doctype],
      ["<!DOCTYPE r [ <!ELEMENT r EMPTY>", :doctype],
      ["<!DOCTYPE r [ junk ]><r/>", :dtd],
      ["<r/><!DOCTYPE r>", :document],
      [%(<!DOCTYPE r [<!ENTITY % p "x"><!ENTITY e "%p;">]><r/>),
       :dtd_pe_ref],
      [%(<!DOCTYPE r [<!ENTITY % p "EMPTY"><!ELEMENT r %p;>]><r/>),
       :element_decl],
    ].each do |xml, rule|
      it "rejects #{xml.inspect} with rule #{rule}" do
        expect_rule(xml, rule)
      end
    end
  end

  describe "ELEMENT, ATTLIST and NOTATION declarations" do
    it "accepts content models, attribute types and notation identifiers" do
      expect_valid(%(<!DOCTYPE r [<!ELEMENT r ((a,b)|c)?>]><r/>))
      expect_valid(%(<!DOCTYPE r [<!ELEMENT r (#PCDATA|a)*>]><r/>))
      expect_valid(%(<!DOCTYPE r [<!ELEMENT r (#PCDATA)*>]><r/>))
      expect_valid(%(<!DOCTYPE r [<!ELEMENT r EMPTY><!ELEMENT r ANY>]><r/>))
      expect_valid(
        %(<!DOCTYPE r [<!NOTATION n PUBLIC "-//X//EN">]><r/>),
      )
    end

    [
      [%(<!DOCTYPE r [<!ELEMENT r (a,b|c)>]><r/>), :element_decl],
      [%(<!DOCTYPE r [<!ELEMENT r (#PCDATA|a)>]><r/>), :element_decl],
      [%(<!DOCTYPE r [<!ELEMENT r>]><r/>), :element_decl],
      [%(<!DOCTYPE r [<!ATTLIST r a ID "x">]><r/>), :attlist_decl],
      [%(<!DOCTYPE r [<!ATTLIST r a BOGUS #IMPLIED>]><r/>), :attlist_decl],
      [%(<!DOCTYPE r [<!ATTLIST r a (x y|z) #IMPLIED>]><r/>),
       :attlist_decl],
      [%(<!DOCTYPE r [<!ATTLIST r a NOTATION #IMPLIED>]><r/>),
       :attlist_decl],
      [%(<!DOCTYPE r [<!ATTLIST r a CDATA #FIXED>]><r/>), :attlist_decl],
      [%(<!DOCTYPE r [<!NOTATION gif "x">]><r/>), :notation_decl],
      [%(<!DOCTYPE r [<!NOTATION gif PUBLIC "bad[id" "x">]><r/>),
       :doctype],
    ].each do |xml, rule|
      it "rejects #{xml.inspect} with rule #{rule}" do
        expect_rule(xml, rule)
      end
    end
  end

  describe "entity declarations and references" do
    it "accepts declared, forward, external and unused entities" do
      expect_valid(%(<!DOCTYPE r [<!ENTITY e "x">]><r>&e;</r>))
      expect_valid(
        %(<!DOCTYPE r [<!ENTITY a "&b;"><!ENTITY b "x">]><r>&a;</r>),
      )
      expect_valid(
        %(<!DOCTYPE r [<!ENTITY a "&b;"><!ENTITY b "&a;">]><r/>),
      )
      expect_valid(%(<!DOCTYPE r [<!ENTITY bad "<a>">]><r/>))
      expect_valid(%(<!DOCTYPE r [<!ENTITY ext SYSTEM "x">]><r>&ext;</r>))
      expect_valid(%(<!DOCTYPE r SYSTEM "r.dtd"><r>&missing;</r>))
      expect_valid(
        %(<!DOCTYPE r [<!ENTITY e "x"><!ENTITY e "y">]><r>&e;</r>),
      )
    end

    [
      [%(<!DOCTYPE r [<!ENTITY e "x">]><r>&missing;</r>), :entity_declared],
      [%(<?xml version="1.0" standalone="yes"?><!DOCTYPE r SYSTEM "r.dtd"><r>&missing;</r>),
       :entity_declared],
      [%(<!DOCTYPE r [<!ENTITY a "&b;"><!ENTITY b "&a;">]><r>&a;</r>),
       :entity_recursion],
      [%(<!DOCTYPE r [<!ENTITY bad "<a>">]><r>&bad;</r>), :element],
      [%(<!DOCTYPE r [<!NOTATION gif SYSTEM "g"><!ENTITY img SYSTEM "x.gif" NDATA gif>]><r>&img;</r>),
       :parsed_entity],
      [%(<!DOCTYPE r [<!ENTITY e "x>]><r/>), :entity_decl],
      [%(<!DOCTYPE r [<!ENTITY e SYSTEM "x" NDATA>]><r/>), :entity_decl],
    ].each do |xml, rule|
      it "rejects #{xml.inspect} with rule #{rule}" do
        expect_rule(xml, rule)
      end
    end
  end

  describe "XML 1.0 and XML 1.1 character rules" do
    it "accepts XML 1.1 restricted references and normalizes NEL/LS" do
      expect_valid(%(<?xml version="1.1"?><r>&#x1;&#x2;&#x7F;</r>))
      expect_valid("<r>a\u0085b\u2028c</r>")

      prepared = described_class.check!(
        "<?xml version=\"1.1\"?><r>a\u0085b\u2028c</r>",
      )

      expect(prepared).to eq("<?xml version=\"1.1\"?><r>a\nb\nc</r>")
    end

    it "rejects literal restricted controls and illegal references in both versions" do
      expect_rule(%(<?xml version="1.1"?><r>\u0001</r>), :char)
      expect_rule(%(<?xml version="1.1"?><r>&#0;</r>), :char_ref)
      expect_rule("<r>\uFFFF</r>", :char)
    end

    it "rewrites an implausible version for the engine and keeps 1.x versions" do
      high = %(<?xml version="42.88"?><r/>)
      modern = %(<?xml version="1.2"?><r/>)

      expect(described_class.check!(high))
        .to eq(%(<?xml version="1.0"?><r/>))
      expect(described_class.check!(modern)).to equal(modern)
    end
  end

  describe "decoding and engine preparation" do
    it "strips a UTF-8 BOM for the engine" do
      xml = "\xEF\xBB\xBF<r>ok</r>".b

      prepared = described_class.check!(xml)

      expect(prepared).to eq("<r>ok</r>")
      expect(prepared.encoding).to eq(Encoding::UTF_8)
    end

    it "decodes UTF-16LE and UTF-16BE documents with a BOM to UTF-8" do
      le = "\xFF\xFE".b + "<r>caf\u00e9</r>".encode("UTF-16LE").b
      be = "\xFE\xFF".b + "<r>caf\u00e9</r>".encode("UTF-16BE").b

      expect(described_class.check!(le)).to eq("<r>caf\u00e9</r>")
      expect(described_class.check!(be)).to eq("<r>caf\u00e9</r>")
    end

    it "transcodes a declared Latin-1 binary document and rewrites the encoding" do
      xml = %(<?xml version="1.0" encoding="ISO-8859-1"?><r>caf\xE9</r>).b

      prepared = described_class.check!(xml)

      expect(prepared)
        .to eq(%(<?xml version="1.0" encoding="UTF-8"?><r>caf\u00e9</r>))
    end

    it "transcodes a declared EUC-JP binary document" do
      xml = %(<?xml version="1.0" encoding="EUC-JP"?><r>\xA4\xA2</r>).b

      prepared = described_class.check!(xml)

      expect(prepared)
        .to eq(%(<?xml version="1.0" encoding="UTF-8"?><r>\u3042</r>))
    end

    it "honors a non-binary String's own encoding over its declaration (#604)" do
      xml = +%(<?xml version="1.0" encoding="ISO-8859-1"?><r>café</r>)
      xml.force_encoding(Encoding::UTF_8)

      expect(described_class.validate!(xml)).to be_nil
      expect(described_class.check!(xml))
        .to eq(%(<?xml version="1.0" encoding="UTF-8"?><r>café</r>))
    end

    it "normalizes CRLF and CR line ends for the engine" do
      xml = "<r>a\r\nb\rc</r>"

      expect(described_class.check!(xml)).to eq("<r>a\nb\nc</r>")
    end

    it "materializes XML 1.1 restricted character references for the engine" do
      xml = %(<?xml version="1.1"?><r a="&#x1;">&#x2;</r>)

      prepared = described_class.check!(xml)

      expect(prepared)
        .to eq(%(<?xml version="1.1"?><r a="\u0001">\u0002</r>))
    end

    it "rejects invalid bytes, unknown encodings and BOM-less UTF-16" do
      expect_rule("<r>\xFF</r>".b, :encoding)
      expect_rule(
        %(<?xml version="1.0" encoding="X-BOGUS"?><r/>).b,
        :encoding,
      )
      expect_rule(
        %(<?xml version="1.0" encoding="UTF-16"?><r/>).b,
        :encoding,
      )
    end

    it "rejects a non-binary String whose declared encoding is invalid" do
      xml = +"<r>\xFF</r>"
      xml.force_encoding(Encoding::UTF_8)

      expect_rule(xml, :encoding)
    end
  end

  describe "leptris engine receives prepared text" do
    it "builds a tree from a UTF-16 binary document" do
      xml = "\xFF\xFE".b + "<r>caf\u00e9</r>".encode("UTF-16LE").b

      doc = leptris.parse(xml, strict: true)

      expect(doc.root.text).to eq("caf\u00e9")
    end

    it "builds a tree from a Latin-1 binary document" do
      xml = %(<?xml version="1.0" encoding="ISO-8859-1"?><r>caf\xE9</r>).b

      doc = leptris.parse(xml, strict: true)

      expect(doc.root.text).to eq("caf\u00e9")
    end

    it "carries XML 1.1 restricted characters through to the tree" do
      doc = leptris.parse(
        %(<?xml version="1.1"?><r a="&#x1;">&#x2;</r>), strict: true
      )

      expect(doc.root.attribute("a").value).to eq("\u0001")
      expect(doc.root.text).to eq("\u0002")
    end

    it "rejects literal restricted controls in an XML 1.1 document" do
      expect do
        leptris.parse(
          %(<?xml version="1.1"?><r>\u0001</r>), strict: true
        )
      end.to raise_error(Moxml::ParseError, /\(rule: char\)/)
    end
  end

  describe "engine fast admit for common namespaced documents" do
    it "scans successive elements after Japanese text" do
      xml = '<r xmlns:p="urn:x">日本<p:a/>東京<p:b/></r>'
      expect(described_class).not_to receive(:check!)
      expect(described_class.engine_text!(xml)).to equal(xml)
    end

    it "rejects an undeclared prefix after Japanese text" do
      xml = "<r>日本<p:a/></r>"
      expect { described_class.engine_text!(xml) }
        .to raise_error(Moxml::ParseError, /\(rule: namespace_prefix\)/)
    end

    it "passes default and prefixed namespaces, builtin refs and declarations" do
      docs = [
        %(<r xmlns="urn:x"><a>text</a></r>),
        %(<r xmlns="urn:x" xmlns:p="urn:p"><p:a p:k="1">x</p:a></r>),
        %(<r xmlns="urn:x">a &amp; b &lt; c</r>),
        %(<?xml version="1.0" encoding="UTF-8"?><r xmlns="urn:x"/>),
        %(<r xmlns="urn:x"><a xmlns=""><b/></a></r>),
      ]
      docs.each do |xml|
        expect(described_class.engine_text!(xml)).to equal(xml)
      end
    end

    it "falls back to the full validator for namespace violations" do
      invalid = [
        %(<p:r/>),
        %(<r p:a="1"/>),
        %(<r xmlns:p="urn:x" xmlns:q="urn:x" p:a="1" q:a="2"/>),
        %(<r xmlns:xml="urn:x"/>),
        %(<r xmlns:xmlns="urn:x"/>),
        %(<r xmlns="http://www.w3.org/XML/1998/namespace"/>),
        %(<r xmlns="http://www.w3.org/2000/xmlns/"/>),
        %(<r xmlns:p="http://www.w3.org/XML/1998/namespace"/>),
        %(<r xmlns:p=""/>),
        %(<r :a="1"/>),
        %(<r a:b:c="1"/>),
      ]
      invalid.each do |xml|
        expect { described_class.engine_text!(xml) }
          .to raise_error(Moxml::ParseError)
      end
    end

    it "falls back for constructs outside the fast subset" do
      docs = [
        %(<r><!-- comment --></r>),
        %(<r><![CDATA[x]]></r>),
        %(<r><?pi data?></r>),
        %(<!DOCTYPE r><r/>),
        %(<r>\r</r>),
        %(<r>\u00e9</r>),
        %(<r>&unknown;</r>),
      ]
      docs.each do |xml|
        expect { described_class.engine_text!(xml) }.not_to raise_error
      end
    end

    it "fast-admits valid namespace scoping and redeclarations" do
      docs = [
        %(<r xmlns:p="u"><a xmlns:p="v"><p:x p:a="1"/></a><p:y/></r>),
        %(<r xmlns:p="u"><a xmlns:q="v"><q:x/></a></r>),
        %(<r xmlns="u"><a xmlns=""><b/></a></r>),
        %(<r xmlns:p="u" xmlns:q="u" p:a="1" q:b="2"/>),
        %(<r xmlns:xml="http://www.w3.org/XML/1998/namespace" xml:lang="en"/>),
        %(<r><a /><b b="1" /></r>),
        %(<é:ü xmlns:é="urn:e"><ü/></é:ü>),
      ]
      docs.each do |xml|
        expect(described_class).not_to receive(:check!)
        expect(described_class.engine_text!(xml)).to equal(xml)
      end
    end

    it "does not fast-admit malformed inputs" do
      malformed = [
        [%(<r xmlns="u"><1r/></r>), "name"],
        ["<a:/>", "namespace_name"],
        ["<a:b:c/>", "namespace_name"],
        ["<:a/>", "namespace_name"],
        ["<r></a:>", "namespace_name"],
        [%(<r xmlns="u"></r x>), "element"],
        [%(<r a:b:c="1"/>), "namespace_name"],
        [%(<r p:a="1"/>), "namespace_prefix"],
        [%(<r xmlns:p="u"><q:y/></r>), "namespace_prefix"],
        [%(<r xmlns:p="u"><a xmlns:q="v"><q:x/></a><q:y/></r>),
         "namespace_prefix"],
        [%(<r xmlns:p="u"><a xmlns:p="v"><p:x/></a><q:y/></r>),
         "namespace_prefix"],
        [%(<é:ü xmlns:é="u" 接:a="1"/>), "namespace_prefix"],
        [%(<r xmlns:p="u" xmlns:q="u" p:a="1" q:a="2"/>),
         "namespace_duplicate"],
        [%(<r xmlns:p="u" p:a="1" p:a="2"/>), "duplicate_attribute"],
        [%(<r xmlns:p="u" xml:a="1" xml:a="2"/>),
         "duplicate_attribute"],
        [%(<r xmlns:xml="urn:x"/>), "namespace_reserved"],
        [%(<r xmlns:xml=""/>), "namespace_reserved"],
        [%(<r xmlns:xmlns="u"/>), "namespace_reserved"],
        [%(<r xmlns="http://www.w3.org/XML/1998/namespace"/>),
         "namespace_reserved"],
        [%(<r xmlns="http://www.w3.org/2000/xmlns/"/>),
         "namespace_reserved"],
        [%(<r xmlns:p="http://www.w3.org/XML/1998/namespace"/>),
         "namespace_reserved"],
        [%(<r xmlns:p="http://www.w3.org/2000/xmlns/"/>),
         "namespace_reserved"],
        [%(<r xmlns:p=""/>), "namespace_prefix"],
        [%(<r xmlns="u" a="1"b="2"/>), "attribute"],
        [%(<r xmlns="u"/ >), "attribute"],
        [%(<r xmlns="u" a=1/>), "attribute"],
        [%(<r xmlns="u" a="unterminated/>), "attribute"],
        [%(<r xmlns="u"/>x), "document"],
        [%(<r xmlns="u"/><r xmlns="u"/>), "document"],
        [%(x<r xmlns="u"/>), "document"],
        [%(<r xmlns="u">\u0001</r>), "char"],
      ]
      malformed.each do |xml, rule|
        expect { described_class.engine_text!(xml) }
          .to raise_error(Moxml::ParseError, /\(rule: #{rule}\)/),
              "expected full-validator rejection (#{rule}) for #{xml.inspect}"
      end
    end
  end
end
