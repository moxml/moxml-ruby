# frozen_string_literal: true

require "spec_helper"
require "moxml/native"
require "tmpdir"

# Extension-level coverage for the moxml-rs 0.1.30 surface exposed by
# ext/moxml_native: parse policies/diagnostics, spans, CSS, XPath
# variables and extension functions, C14N options, schemas (XSD/RNG/
# Schematron/DTD/JSON Schema/introspection), XSLT (params, extension
# functions, record-window streaming, capabilities), signature, formats,
# formatter, SAX/Reader, Builder and the capability/engine reports.
RSpec.describe "Moxml::Native feature surface (moxml-rs 0.1.30)" do
  before do
    skip "Moxml::Native extension not available (run: bundle exec rake native:build)" unless Moxml::Native.available?
  end

  let(:native) { Moxml::Native }

  describe "metadata and capability reports" do
    it "reports versions, capabilities and the engine report" do
      expect(native.version).to be_a(String)
      expect(native.moxml_rs_version).to eq("0.1.30")
      caps = native.capabilities
      expect(caps.keys.size).to eq(24)
      expect(caps[:parse]).to be(true)
      expect(caps[:c14n]).to be(true)
      report = native.engine_report
      expect(report[:schema]).to eq("moxml.engine-report/1")
      expect(report[:formats]).to be_an(Array)
      expect(native.engine_report_json).to include("moxml.engine-report/1")
    end
  end

  describe "parse policies, diagnostics and source spans" do
    let(:xml) { "<root>\n  <a id=\"1\">x</a>\n</root>" }
    let(:doc) { native.parse(xml) }

    it "rejects DOCTYPE by default and accepts it with allow_doctype" do
      expect { native.parse("<!DOCTYPE root><root/>") }
        .to raise_error(Moxml::Native::ParseError)
      ok = native.parse("<!DOCTYPE root [<!ENTITY x \"v\">]><root>&x;</root>",
                        allow_doctype: true)
      expect(ok.root.text).to eq("v")
      expect(ok.root.name).to eq("root")
    end

    it "records recover-mode diagnostics without raising" do
      recovered = native.parse("<root><a></root>", strict: false)
      diagnostics = recovered.parse_diagnostics
      expect(diagnostics).not_to be_empty
      expect(diagnostics.first[:kind]).to eq("error")
      expect(diagnostics.first[:message]).to include("malformed XML")
      expect(recovered.parse_errors).not_to be_empty
    end

    it "exposes source spans, positions and line numbers" do # rubocop:disable RSpec/MultipleExpectations
      a = doc.xpath("//a").first
      span = a.source_span
      expect(span[:start]).to eq(9)
      expect(span[:end]).to eq(24)
      expect(span[:start_line]).to eq(2)
      expect(span[:start_column]).to eq(3)
      expect(span[:self_closing]).to be(false)
      expect(a.source_position).to eq({ line: 2, column: 3 })
      expect(a.byte_offset).to eq(9)
      expect(a.line_number).to eq(2)
      expect(a.node_span).to eq({ start: 9, end: 24 })
      expect(a.attribute_spans.first).to eq({ start: 16, end: 17 })
      expect(a.attribute_value_span("id")).to eq({ start: 16, end: 17 })
      expect(doc.source_position(9)).to eq({ line: 2, column: 3 })
    end

    it "preserves an XML declaration and DOCTYPE through the document model" do
      parsed = native.parse(
        "<?xml version=\"1.0\" encoding=\"UTF-8\"?><!DOCTYPE root><root/>",
        allow_doctype: true,
      )
      expect(parsed.has_declaration?).to be(true)
      expect(parsed.declaration.declaration_attribute("encoding")).to eq("UTF-8")
      doctype = parsed.doctype
      expect(doctype.doctype_name).to eq("root")
      expect(parsed.to_xml(indent: 0)).to eq(
        "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<!DOCTYPE root>\n<root></root>",
      )
    end

    it "reports node counts and element rows" do
      expect(doc.node_count).to eq(5)
      rows = doc.element_rows
      expect(rows.map { |r| r[:name] }).to eq(%w[root a])
      expect(rows.last[:attributes]).to eq([["id", "1"]])
      expect(rows.last[:depth]).to eq(1)
    end
  end

  describe "HTML and fragments" do
    it "parses HTML through the WHATWG lane and serializes to HTML/XHTML" do
      doc = native.parse_html("<html><body><p>hi</p></body></html>")
      expect(doc.root.name).to eq("html")
      expect(doc.to_html).to include("<p>hi</p>")
      expect(doc.to_xhtml).to be_a(String)
      html4 = native.parse_html("<p>hi", mode: "html4")
      expect(html4.root.name).to eq("html")
    end

    it "parses XML and HTML fragments" do
      frag = native.parse_fragment("<a/><b/>")
      expect(frag.size).to eq(2)
      expect(frag.nodes.map(&:name)).to eq(%w[a b])
      expect(frag.to_xml).to eq("<a></a><b></b>")

      html_frag = native.parse_html_fragment("<p>a</p><b>b</b>")
      expect(html_frag.size).to eq(2)
      expect(html_frag.children.map(&:name)).to eq(%w[p b])
      expect(html_frag.to_html).to include("<p>a</p>")
      td = native.parse_html_fragment("<td>x</td>", context_tag: "tr")
      expect(td.children.map(&:name)).to eq(["td"])
    end
  end

  describe "XPath, CSS, variables and extension functions" do
    let(:doc) { native.parse("<root><a id=\"1\">x</a><a id=\"2\">y</a></root>") }

    it "evaluates CSS selectors" do
      expect(doc.css("a").map { |n| n.attribute("id") }).to eq(%w[1 2])
      expect(doc.at_css("a").attribute("id")).to eq("1")
      expect(doc.root.css("a").size).to eq(2)
      expect(doc.at_css("missing")).to be_nil
    end

    it "binds XPath variables" do
      nodes = doc.xpath("//a[@id=$v]", nil, variables: { "v" => "2" })
      expect(nodes.map(&:text)).to eq(["y"])
    end

    it "registers Ruby extension functions for one evaluation" do
      result = doc.xpath(
        "double(21)",
        nil,
        functions: { "double" => ->(arg) { (arg.to_i * 2).to_s } },
      )
      expect(result).to eq("42")
      expect { doc.xpath("double(1)") }.to raise_error(Moxml::Native::XPathError)
    end

    it "supports xpath_from, xpath_elements and node at_xpath/xpath/css" do
      root = doc.root
      expect(root.xpath(".//a").size).to eq(2)
      expect(root.at_xpath("a[@id='2']").text).to eq("y")
      expect(root.css("a").size).to eq(2)
      expect(doc.xpath_elements("//a").size).to eq(2)
      second = doc.xpath("//a").last
      expect(doc.xpath_from(second, "string(@id)")).to eq("2")
    end
  end

  describe "canonicalization" do
    let(:doc) { native.parse("<root b=\"2\" a=\"1\"><!--c--><child>t</child></root>") }

    it "canonicalizes inclusively, exclusively, with comments and digests" do
      expect(doc.canonicalize).to eq(
        "<root a=\"1\" b=\"2\"><child>t</child></root>",
      )
      expect(doc.canonicalize(with_comments: true)).to include("<!--c-->")
      expect(doc.canonicalize_exclusive).to include("<root")
      expect(doc.canonicalize_with_algorithm(algorithm: "exclusive10"))
        .to include("a=\"1\" b=\"2\"")
      expect(doc.canonical_digest(with_comments: true)).to match(/\A[0-9a-f]{64}\z/)
      expect(doc.root.canonicalize).to include("<root")
    end

    it "compares equivalent documents and canonicalizes subsets" do
      other = native.parse("<root a='1' b='2'><child>t</child></root>")
      expect(doc.equivalent_to(other)).to be(true)
      expect(doc.equivalent_to(native.parse("<root/>"))).to be(false)
      subset = doc.canonicalize_subset("//child")
      expect(subset).to include("<child>t</child>")
      from = doc.canonicalize_subset(".//child", from: doc.root)
      expect(from).to include("<child>t</child>")
    end
  end

  describe "schemas: XSD, RELAX NG, Schematron, DTD, JSON Schema" do
    let(:xsd) do
      <<~XSD
        <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema">
          <xs:element name="root">
            <xs:complexType>
              <xs:sequence>
                <xs:element name="a" type="xs:string" maxOccurs="unbounded"/>
              </xs:sequence>
              <xs:attribute name="id" type="xs:string"/>
            </xs:complexType>
          </xs:element>
        </xs:schema>
      XSD
    end

    it "compiles and validates XSD, with introspection faces" do # rubocop:disable RSpec/MultipleExpectations
      schema = native::Xsd.compile(xsd)
      expect(schema.valid?(native.parse("<root><a>1</a></root>"))).to be(true)
      expect(schema.valid?(native.parse("<root><b/></root>"))).to be(false)
      errors = schema.validate(native.parse("<root><b/></root>"))
      expect(errors.first[:message]).to be_a(String)
      expect(schema.root_elements).to eq(["root"])
      expect(schema.version).to eq("1.0")
      expect(schema.declarations).to be_a(Integer)
      expect(schema.target_namespace).to be_nil
      expect(schema.simple_valid?("xs:string", "text")).to be(true)
      info = schema.element_info("root")
      expect(info[:children]).to eq(["a"])
      model = schema.element_model("root")
      expect(model[:element][:name]).to eq("root")
      expect(model[:content][:kind]).to eq("sequence")
      expect(schema.element_model_at_path(["root", "a"]))
        .to include(:element)
      expect(schema.released?).to be(false)
      expect(schema.release).to be(true)
      expect(schema.released?).to be(true)
      expect { schema.valid?(native.parse("<root/>")) }
        .to raise_error(Moxml::Native::XsdError)
      expect { native::Xsd.compile("<xs:schema/>") }
        .to raise_error(Moxml::Native::XsdError)
    end

    it "compiles XSD from files and schema sets" do
      Dir.mktmpdir do |dir|
        root = File.join(dir, "root.xsd")
        File.write(root, xsd)
        schema = native::Xsd.compile_file(root)
        expect(schema.valid?(native.parse("<root><a>1</a></root>"))).to be(true)
        expect(schema.schema_path).to eq(root)
        set = native::Xsd.compile_set([root])
        expect(set.valid?(native.parse("<root><a>1</a></root>"))).to be(true)
      end
    end

    it "compiles and validates RELAX NG from source and file" do
      rng = '<element name="root" xmlns="http://relaxng.org/ns/structure/1.0">' \
            '<oneOrMore><element name="a"><text/></element></oneOrMore></element>'
      schema = native::RelaxNg.compile(rng)
      expect(schema.valid?(native.parse("<root><a>1</a></root>"))).to be(true)
      expect(schema.valid?(native.parse("<root><b/></root>"))).to be(false)
      errors = schema.validate_errors(native.parse("<root><b/></root>"))
      expect(errors.first[:message]).to be_a(String)
      expect(schema.validate("<root><b/></root>")).not_to be_empty
      Dir.mktmpdir do |dir|
        path = File.join(dir, "s.rng")
        File.write(path, rng)
        from_file = native::RelaxNg.compile_file(path)
        expect(from_file.valid?(native.parse("<root><a>1</a></root>"))).to be(true)
      end
    end

    it "parses and validates Schematron with findings and summary" do
      sch = <<~SCH
        <schema xmlns="http://purl.oclc.org/dsdl/schematron">
          <title>Demo</title>
          <pattern id="p1">
            <rule context="r">
              <assert id="has-id" test="@id">need id</assert>
              <report test="@warn">warning</report>
            </rule>
          </pattern>
        </schema>
      SCH
      schema = native::Schematron.parse(sch)
      expect(schema.query_binding).to eq("xpath1")
      expect(schema.title).to eq("Demo")
      expect(schema.patterns.first[:id]).to eq("p1")
      findings = schema.validate(native.parse("<r/>"))
      expect(findings.size).to eq(1)
      expect(findings.first[:kind]).to eq("assert")
      expect(findings.first[:message]).to eq("need id")
      expect(findings.first[:path]).to eq("/r[1]")
      expect(schema.valid?(native.parse("<r id='1'/>"))).to be(true)
      warn = schema.validate(native.parse("<r id='1' warn='1'/>"))
      expect(warn.first[:kind]).to eq("report")
      expect(schema.check(native.parse("<r/>"))[:failed_assertions]).to eq(1)
    end

    it "validates against DTDs and introspects them" do
      dtd = native::Dtd.parse(
        "<!ELEMENT r (#PCDATA)> <!ATTLIST r id CDATA #IMPLIED>",
      )
      expect(dtd.valid?(native.parse("<r>x</r>"))).to be(true)
      expect(dtd.valid?(native.parse("<r><bad/></r>"))).to be(false)
      expect(dtd.validate(native.parse("<r>x</r>"))).to be(true)
      expect { dtd.validate(native.parse("<r><bad/></r>")) }
        .to raise_error(Moxml::Native::DtdError)
      expect(native::Dtd.validate_internal_subset("<r>x</r>")).to be(true)
      inventory = native::Dtd.introspect_inventory(
        '<!ENTITY x "y"><!NOTATION gif SYSTEM "image/gif">',
      )
      expect(inventory[:entities]).to include("x")
      expect(inventory[:notations]).to include("gif")
      description = native::Dtd.introspect("<!ELEMENT r (#PCDATA)>")
      expect(description).to be_a(Hash)
    end

    it "validates JSON Schema and maps TOML schemas" do
      schema_json = '{"type":"object","required":["a"],"properties":{"a":{"type":"integer"}}}'
      schema = native::JsonSchema.compile(schema_json)
      expect(schema.valid?('{"a":1}')).to be(true)
      violations = schema.validate('{"a":"x"}')
      expect(violations.first[:keyword]).to eq("type")
      expect(native::JsonSchema.valid?(schema_json, '{"a":1}')).to be(true)
      expect(native::JsonSchema.validate(schema_json, "{}")).not_to be_empty
      inferred = native::TomlMapping.infer_schema("a = 1\n[b]\nc = 'x'\n")
      expect(inferred).to include(:properties)
      expect(native::TomlMapping.to_json("a = 1")).to include("\"a\"")
    end

    it "introspects XSD, JSON Schema, TOML and Schematron sources" do
      xsd_intro = native::Introspection.introspect_xsd(xsd)
      expect(xsd_intro[:elements]).not_to be_empty
      json_intro = native::Introspection.introspect_json_schema(
        '{"type":"object","properties":{"a":{"type":"string"}}}',
      )
      expect(json_intro).to be_a(Hash)
      toml_intro = native::Introspection.introspect_toml("a = 1\n")
      expect(toml_intro).to be_a(Hash)
      expect(native::Introspection.schema_version).to eq("moxml.schema-introspection/1")
      expect(native::Introspection.schema_definition).to include("moxml.schema-introspection/1")
    end
  end

  describe "XSLT" do
    let(:stylesheet) do
      <<~XSL
        <xsl:stylesheet version="1.0" xmlns:xsl="http://www.w3.org/1999/XSL/Transform" xmlns:u="urn:u">
          <xsl:param name="label"/>
          <xsl:template match="/">
            <out label="{$label}"><xsl:value-of select="u:shout(count(//a))"/></out>
          </xsl:template>
        </xsl:stylesheet>
      XSL
    end

    it "compiles and applies stylesheets with params and extension functions" do
      sheet = native::Stylesheet.compile(stylesheet)
      out = sheet.apply_to_string(
        native.parse("<root><a/><a/></root>"),
        params: { "label" => "L" },
        functions: { "u:shout" => ->(arg) { "#{arg}!" } },
      )
      expect(out).to include("label=\"L\"")
      expect(out).to include(">2!</out>")
      doc = sheet.apply_to(
        native.parse("<root><a/></root>"),
        params: { "label" => "M" },
        functions: { "u:shout" => ->(arg) { arg } },
      )
      expect(doc).to be_a(Moxml::Native::Document)
      expect(doc.root.name).to eq("out")
    end

    it "reports XSLT capabilities and compiles schema-aware stylesheets" do
      caps = native.xslt_capabilities
      expect(caps[:transform]).to be(true)
      expect(caps[:extension_functions]).to be(true)
      expect(caps[:record_window_streaming]).to be(true)
      expect(caps[:schema_aware]).to be(true)
      expect(caps[:streaming_mode]).to be(true)
      expect(native.xslt_supported?).to be(true)
      expect(native.xslt_schema_aware_supported?).to be(true)
      schema = <<~XSD
        <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema">
          <xs:element name="root" type="xs:integer"/>
        </xs:schema>
      XSD
      sheet = native::SchemaAwareStylesheet.compile(
        schema,
        <<~XSL,
          <xsl:stylesheet version="3.0" xmlns:xsl="http://www.w3.org/1999/XSL/Transform">
            <xsl:template match="/"><out><xsl:value-of select="count(/root)"/></out></xsl:template>
          </xsl:stylesheet>
        XSL
      )
      expect(sheet.is_schema_aware?).to be(true)
      expect(sheet.apply_to_string(native.parse("<root>1</root>"))).to include(">1</out>")
    end

    it "streams record windows with prolog, separator and bounded memory" do
      sheet = native::Stylesheet.compile(<<~XSL)
        <xsl:stylesheet version="1.0" xmlns:xsl="http://www.w3.org/1999/XSL/Transform">
          <xsl:template match="record"><r><xsl:value-of select="."/></r></xsl:template>
        </xsl:stylesheet>
      XSL
      result = sheet.stream_records(
        "<feed><record>1</record><record>2</record><record>3</record></feed>",
        "//record",
        separator: "\n",
        prolog: "[",
        epilog: "]",
      )
      expect(result[:records]).to eq(3)
      expect(result[:output]).to eq("[<r>1</r>\n<r>2</r>\n<r>3</r>]")
      expect(result[:largest_record_bytes]).to be > 0
      expect(result[:bytes_in]).to be > 0
      expect do
        sheet.stream_records(
          "<feed><record>#{'x' * 100}</record></feed>",
          "//record",
          max_record_bytes: 10,
        )
      end.to raise_error(Moxml::Native::XsltError, /max_record_bytes|buffer/i)
      expect { sheet.stream_records("<feed/>", "not a selector") }
        .to raise_error(Moxml::Native::SelectorError)
    end
  end

  describe "XML Signature" do
    let(:doc) { native.parse("<root><a>1</a></root>") }
    let(:hmac_method) { "http://www.w3.org/2001/04/xmldsig-more#hmac-sha256" }
    let(:key) { native::Key.hmac("secret") }

    it "signs, attaches and verifies HMAC signatures" do
      signature = native::Signature.sign_and_attach(doc, key, signature_method: hmac_method)
      expect(signature[:xml]).to include("Signature")
      result = native::Signature.verify(doc, key)
      expect(result[:valid]).to be(true)
      expect(result[:signature_count]).to eq(1)
      expect(result[:results].first[:code]).to eq("valid")
      expect(result[:results].first[:covers_root]).to be(true)
    end

    it "rejects tampered signatures and wrong keys" do
      native::Signature.sign_and_attach(doc, key, signature_method: hmac_method)
      wrong = native::Signature.verify(doc, native::Key.hmac("wrong"))
      expect(wrong[:valid]).to be(false)
      expect(wrong[:results].first[:code]).to eq("invalid_signature")
      doc.at_xpath("//a").set_content("2")
      expect(native::Signature.verify(doc, key)[:valid]).to be(false)
    end

    it "signs without attaching and parses the signature element" do
      model = native::Signature.sign(doc, key, signature_method: hmac_method)
      expect(model[:xml]).to include("SignedInfo")
      attached = native.parse("<root><a/></root>")
      native::Signature.sign_and_attach(attached, key, signature_method: hmac_method)
      sig_node = attached.xpath(
        "//ds:Signature",
        { "ds" => "http://www.w3.org/2000/09/xmldsig#" },
      ).first
      parsed = native::Signature.parse_signature(attached, sig_node)
      expect(parsed[:xml]).to include("Signature")
    end
  end

  describe "format faces" do
    it "parses strict JSON, raw tokens, duplicate policy and JSON Lines" do
      expect(native::JSON.parse('{"a":[1,2],"b":true}'))
        .to eq({ "a" => [1, 2], "b" => true })
      expect(native::JSON.parse('{"a":1,"a":2}', allow_duplicate_key: true))
        .to eq({ "a" => 2 })
      expect { native::JSON.parse('{"a":1,"a":2}') }
        .to raise_error(Moxml::Native::FormatError, /duplicate/)
      tokens = native::JSON.tokenize('{"a": 12}')
      number = tokens.find { |t| t[:kind] == "number" }
      expect(number[:raw]).to eq("12")
      expect(number[:path]).to eq("/a")
      lines = native::JSON.parse_lines("{\"a\":1}\n{\"b\":2}\n")
      expect(lines.map { |l| l[:value] }).to eq([{ "a" => 1 }, { "b" => 2 }])
      expect(native::JSON.serialize({ "a" => 1, "b" => [true, nil] }).strip)
        .to eq('{"a":1,"b":[true,null]}')
      expect(native::JSON.format_number(1.5)).to eq("1.5")
      expect(native::JSON.escape_string("a\"b")).to eq('a\"b')
    end

    it "parses and serializes YAML with streams and the document model" do
      expect(native::YAML.parse("a: 1\nb:\n  - x\n  - y\n"))
        .to eq({ "a" => 1, "b" => %w[x y] })
      expect(native::YAML.parse_stream("---\na: 1\n---\nb: 2\n"))
        .to eq([{ "a" => 1 }, { "b" => 2 }])
      expect(native::YAML.serialize({ "a" => 1 })).to include("a: 1")
      docs = native::YAML.parse_documents("a: &x 1\nb: *x\n")
      root = docs.first[:root]
      expect(root[:kind]).to eq("mapping")
      anchored = root[:mapping].first.last
      expect(anchored[:anchor]).to eq("x")
      expect(anchored[:scalar]).to eq("1")
      alias_node = root[:mapping].last.last
      expect(alias_node[:kind]).to eq("alias")
      expect(alias_node[:alias]).to eq("x")
      expect(native::YAML.write_documents([{ "a" => 1 }, { "b" => 2 }]))
        .to include("---")
    end

    it "parses TOML with document spans and diagnostics" do
      expect(native::TOML.parse("a = 1\n[b]\nc = 'x'\n"))
        .to eq({ "a" => 1, "b" => { "c" => "x" } })
      expect(native::TOML.serialize({ "a" => 1 })).to include("a = 1")
      doc = native::TOML.parse_document("# comment\na = 1\n")
      expect(doc.to_value).to eq({ "a" => 1 })
      expect(doc.span("a")).to include(:start, :end)
      expect(doc.sourcemap.map { |s| s[:kind] }).to include("comment", "key_value")
      expect(doc.to_string).to include("a = 1")
      expect(doc.to_json).to include("\"a\"")
      expect(native::TOML.diagnostics("a = \n")).not_to be_empty
    end

    it "decodes and deterministically encodes CBOR with diagnostic notation" do
      value = { "a" => [1, 2], "b" => "x" }
      encoded = native::CBOR.encode(value)
      expect(encoded.encoding).to eq(Encoding::ASCII_8BIT)
      expect(native::CBOR.decode(encoded)).to eq(value)
      expect(native::CBOR.diagnostic(native::CBOR.encode({ "a" => 1 })))
        .to eq('{"a": 1}')
      expect(native::CBOR.decode(native::CBOR.from_diagnostic('{"a": 1}')))
        .to eq({ "a" => 1 })
      expect(native::CBOR.round_trip_yaml(value)).to eq(value)
      expect { native::CBOR.decode("\xff") }
        .to raise_error(Moxml::Native::FormatError)
    end
  end

  describe "formatter, SAX, Reader and Builder" do
    it "formats markup through the moxml-rs formatter" do
      formatted = native::Formatter.format("<r><a>1</a><b/></r>", indent: 2)
      expect(formatted).to include("\n")
      sorted = native::Formatter.format("<r b='2' a='1'/>", sort_attributes: true)
      expect(sorted.index("a=")).to be < sorted.index("b=")
      doc = native.parse("<r><a>1</a></r>")
      expect(native::Formatter.format_document(doc, indent: 2)).to include("  <a>")
    end

    it "records SAX events, pull-reader rows and iterparse elements" do
      events = native::SAX.events("<r a='1'>x<c/><!--z--></r>")
      expect(events.map { |e| e[:type] }).to include(
        "start_element", "characters", "end_element", "comment"
      )
      start = events.find { |e| e[:type] == "start_element" }
      expect(start[:name]).to eq("r")
      expect(start[:attributes]).to eq({ "a" => "1" })

      rows = native::Reader.events("<r a='1'>x<c/></r>")
      expect(rows.map { |row| row[:name] }).to include("r", "c")

      items = native::Reader.iterparse("<r><a>1</a><b>2</b></r>")
      expect(items.map { |i| i[:name] }).to eq(%w[a b])
      expect(items.first[:xml]).to include("<a>1</a>")
    end

    it "exposes the Reader record table and callback iterparse" do # rubocop:disable RSpec/MultipleExpectations
      records = native::Reader.records(%(<r a="1">x<c/></r>))
      expect(records.count).to eq(3)
      expect(records.element?(0)).to be(true)
      expect(records.view(0)).to eq("r")
      expect(records.parent(0)).to be_nil
      expect(records.element?(1)).to be(false)
      expect(records.view(1)).to eq("x")
      expect(records.parent(1)).to eq(0)
      expect(records.element?(2)).to be(true)
      expect(records.parent(2)).to eq(0)
      expect(records.attr_count_of(0)).to eq(1)
      expect(records.attr_name(records.attr_first(0))).to eq("a")
      expect(records.attr_value(records.attr_first(0))).to eq("1")

      yielded = []
      native::Reader.iterparse_each("<r><a>1</a><b>2</b></r>") do |node|
        yielded << [node.name, node.to_xml(indent: 0)]
      end
      expect(yielded).to eq([["a", "<a>1</a>"], ["b", "<b>2</b>"]])

      full = []
      native::Reader.iterparse_each("<r><a>1</a></r>",
                                    mode: :full_document) do |node|
        full << node.name
      end
      expect(full).to eq(%w[a r])
    end

    it "enforces the pipeline buffer cap in iterparse_each" do
      expect do
        native::Reader.iterparse_each("<r>#{'x' * 100}</r>",
                                      max_buffer_bytes: 10) { |_element| nil }
      end.to raise_error(Moxml::Native::Error, /buffer/)
    end

    it "streams markup through the push XmlWriter (moxml-rs#129)" do
      writer = native::XmlWriter.new(expand_empty: false)
      expect(writer.backend).to eq("reference")
      expect(writer.is_open?).to be(false)
      writer.start_document
      writer.start_element("r")
      writer.ns_decl("p", "urn:p")
      writer.attribute("id", "1")
      writer.attribute("p:k", "v")
      writer.start_element("a")
      writer.text("x & y")
      writer.end_element
      writer.empty_element("b")
      writer.comment("c")
      writer.pi("t", "d")
      expect(writer.depth).to eq(1)
      writer.end_element
      expect(writer.finish).to eq(
        '<r xmlns:p="urn:p" id="1" p:k="v"><a>x &amp; y</a>' \
        "<b/><!--c--><?t d?></r>",
      )
      expect { writer.finish }
        .to raise_error(RuntimeError, /already finished/)
    end

    it "matches Document#to_xml byte-for-byte through XmlWriter" do
      xml = %(<r xmlns:p="urn:p" id="1"><a>x &amp; y</a><b></b></r>)
      doc = native.parse(xml)
      [0, 2].each do |indent|
        writer = native::XmlWriter.new(indent: indent)
        writer.start_document
        writer.start_element("r")
        writer.ns_decl("p", "urn:p")
        writer.attribute("id", "1")
        writer.start_element("a")
        writer.text("x & y")
        writer.end_element
        writer.empty_element("b")
        writer.end_element
        expect(writer.finish).to eq(doc.to_xml(indent: indent))
      end
      decl = native::XmlWriter.new(xml_declaration: true, encoding: "UTF-8")
      decl.start_document
      decl.doctype_raw("<!DOCTYPE r>")
      decl.start_element("r")
      decl.end_element
      expect(decl.finish).to eq(
        "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<!DOCTYPE r>\n<r></r>",
      )
    end

    it "builds documents from ElementSpec hashes" do
      doc = native::Builder.build(
        name: "root",
        attrs: { "id" => "1" },
        namespaces: { "p" => "urn:p" },
        children: [
          "a",
          { name: "b", attrs: { "p:k" => "v" }, text: "hi" },
        ],
      )
      expect(doc.to_xml(indent: 0).strip).to eq(
        '<root xmlns:p="urn:p" id="1"><a></a><b p:k="v">hi</b></root>',
      )
    end
  end

  describe "Ractors" do
    it "runs the extended surface in independent Ractors" do
      skip "Ractor is not available" unless defined?(Ractor)

      workers = Array.new(2) do |index|
        Ractor.new(index) do |i|
          doc = Moxml::Native.parse("<root><a id='#{i}'>v#{i}</a></root>")
          [
            doc.root.name,
            doc.xpath("//a").first.attribute("id"),
            doc.css("a").first.text,
            doc.canonicalize,
            Moxml::Native::JSON.parse('{"x":1}'),
          ]
        end
      end
      values = workers.map do |worker|
        Ractor.method_defined?(:value) ? worker.value : worker.take
      end
      expect(values).to contain_exactly(
        ["root", "0", "v0", "<root><a id=\"0\">v0</a></root>", { "x" => 1 }],
        ["root", "1", "v1", "<root><a id=\"1\">v1</a></root>", { "x" => 1 }],
      )
    end
  end
end
