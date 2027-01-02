# frozen_string_literal: true

require "spec_helper"
require "moxml/native"
require "open3"
require "rbconfig"
require "tmpdir"

# Adapter-level parity: the opt-in `:native` adapter (Moxml::Adapter::Native,
# magnus 0.9.5 over moxml-rs) against the default `:leptris` adapter over
# the implemented processing-model surface, plus registry, capability and
# absent-extension behaviour.
RSpec.describe "Moxml::Adapter::Native parity with :leptris" do
  before do
    skip "Moxml::Native extension not available (run: bundle exec rake native:build)" unless Moxml::Native.available?
  end

  let(:leptris) { Moxml.new(:leptris) }
  let(:native) { Moxml.new(:native) }

  let(:corpus) do
    {
      "namespaces" => '<root xmlns="urn:d" xmlns:p="urn:p" id="1" p:key="v">' \
                      '<p:item flag="yes">text</p:item><child>plain</child></root>',
      "attributes" => '<root a="1" b="two"><x c="3" d="&amp;"/></root>',
      "mixed" => "<root>lead<em>mid</em>tail<![CDATA[raw <x>]]><!--note--><?pi k?></root>",
      "entities" => '<root title="a &amp; b">a &amp; b &lt; c &gt; d &quot; e &apos; f</root>',
      "nested" => "<catalog><record id=\"r1\" kind=\"k1\">" \
                  "<field name=\"f1\" unit=\"u1\">v1</field>" \
                  "<field name=\"f2\" unit=\"u2\">v2</field></record>" \
                  "<record id=\"r2\" kind=\"k2\">" \
                  "<field name=\"f1\" unit=\"u1\">v3</field></record></catalog>",
      "empty" => "<root/>",
      "prolog" => "<root><!--c--><a>1</a></root>",
      "nested_elements" => "<a><b><c>deep</c></b><b2/></a>",
    }
  end

  def node_shape(node)
    type = node.node_type
    if type == :element
      {
        type: type,
        name: node.name,
        expanded_name: node.expanded_name,
        prefix: node.namespace_prefix,
        namespace_uri: node.namespace_uri,
        attributes: node.attributes.map do |attr|
          [attr.qualified_name, attr.value, attr.namespace&.uri]
        end,
        children: node.children.map { |child| node_shape(child) },
      }
    elsif type == :attribute
      { type: type, name: node.name, qualified_name: node.qualified_name,
        value: node.value, parent: node.parent&.name }
    else
      { type: type, text: node.text }
    end
  end

  def result_shape(result)
    case result
    when Moxml::NodeSet
      result.map { |node| node_shape(node) }
    when Moxml::Node
      node_shape(result)
    else
      result
    end
  end

  def strip_declaration(xml)
    xml.sub(/\A<\?xml[^>]*\?>\s*/, "")
  end

  describe "registry and selection" do
    it "registers :native and selects it through the public faces" do
      expect(Moxml::Adapter.available?(:native)).to be(true)
      expect(Moxml::Adapter.load(:native)).to eq(Moxml::Adapter::Native)
      expect(Moxml::Config::VALID_ADAPTERS).to include(:native)
      expect(Moxml.new(:native).config.adapter_name).to eq(:native)
      expect(Moxml.parse("<r/>", adapter: :native)).to be_a(Moxml::Document)
    end

    it "reports its engine capability hash and the runtime capability report" do
      caps = Moxml::Adapter::Native.capabilities
      expect(caps).to be_frozen
      expect(caps[:engine_version]).to eq("0.1.31")
      expect(caps[:xsd]).to be(true)
      expect(caps[:xslt]).to be(true)
      expect(caps[:relaxng]).to be(true)
      report = Moxml.capabilities(adapter: :native)
      expect(report.keys).to eq(Moxml::Capabilities::KEYS)
      expect(report[:source_spans]).to be(true)
      expect(report[:xsd]).to be(true)
      expect(report[:xslt]).to be(true)
    end
  end

  describe "parsing, tree model and serialization" do
    it "agrees on the normalized tree shape across the corpus" do
      corpus.each do |label, xml|
        leptris_doc = leptris.parse(xml)
        native_doc = native.parse(xml)
        expect(node_shape(native_doc.root)).to eq(node_shape(leptris_doc.root)), label
        expect(native_doc.root.to_xml(indent: 0)).to eq(leptris_doc.root.to_xml(indent: 0)), label
      end
    end

    it "agrees on document serialization with explicit declaration state" do
      xml = '<?xml version="1.0" encoding="UTF-8"?><root id="1"><a>x</a></root>'
      leptris_doc = leptris.parse(xml)
      native_doc = native.parse(xml)
      expect(native_doc.to_xml(indent: 0)).to eq(leptris_doc.to_xml(indent: 0))
      expect(native_doc.to_xml).to include("<?xml")
    end

    it "agrees on element and attribute text/namespace reads" do # rubocop:disable RSpec/MultipleExpectations
      xml = corpus["namespaces"]
      ld = leptris.parse(xml)
      nd = native.parse(xml)
      expect(nd.root.namespace_uri).to eq(ld.root.namespace_uri)
      expect(nd.root["id"]).to eq(ld.root["id"])
      expect(nd.root["p:key"]).to eq(ld.root["p:key"])
      expect(nd.root["missing"]).to be_nil
      expect(ld.root["missing"]).to be_nil
      expect(nd.root.attribute_pairs).to eq(ld.root.attribute_pairs)
      expect(nd.root.declared_namespaces).to eq(ld.root.declared_namespaces)
      item = nd.root.elements.first
      expect(item.expanded_name).to eq(ld.root.elements.first.expanded_name)
      expect(item.namespace_uri).to eq(ld.root.elements.first.namespace_uri)
      expect(item.text).to eq(ld.root.elements.first.text)
      expect(item.parent.name).to eq("root")
      expect(item.parent).to eq(nd.root)
    end

    it "agrees on decoded entity text and escaping" do
      xml = corpus["entities"]
      ld = leptris.parse(xml)
      nd = native.parse(xml)
      expect(nd.root.text).to eq(ld.root.text)
      expect(nd.root["title"]).to eq(ld.root["title"])
      expect(nd.root.to_xml(indent: 0)).to eq(ld.root.to_xml(indent: 0))
    end

    it "agrees on CDATA/comment/PI children" do
      ld = leptris.parse(corpus["mixed"])
      nd = native.parse(corpus["mixed"])
      expect(nd.root.children.map(&:node_type)).to eq(ld.root.children.map(&:node_type))
      expect(nd.root.children[3].to_xml).to eq(ld.root.children[3].to_xml)
      expect(nd.root.children[4].text).to eq(ld.root.children[4].text)
      expect(nd.root.children[5].name).to eq(ld.root.children[5].name)
      expect(nd.root.children[5].text).to eq(ld.root.children[5].text)
      expect(nd.root.inner_xml).to eq(ld.root.inner_xml)
      expect(nd.root.text).to eq(ld.root.text)
      expect(nd.root.inner_text).to eq(ld.root.inner_text)
    end

    it "parses fragments and HTML consistently" do
      ld = leptris.parse_fragment("<a/><b>x</b>")
      nd = native.parse_fragment("<a/><b>x</b>")
      expect(nd.map(&:name)).to eq(ld.map(&:name))
      expect(nd.map(&:text)).to eq(ld.map(&:text))

      lhtml = leptris.parse_html("<html><body><p>hi</p></body></html>")
      nhtml = native.parse_html("<html><body><p>hi</p></body></html>")
      expect(nhtml.root.name).to eq(lhtml.root.name)
      expect(nhtml.root.elements.map(&:name)).to eq(lhtml.root.elements.map(&:name))
      expect(nhtml.to_html).to include("<p>hi</p>")
    end

    it "parses DOCTYPE documents" do
      xml = "<!DOCTYPE root><root><a/></root>"
      ld = leptris.parse(xml)
      nd = native.parse(xml)
      ldoctype = ld.children.find { |c| c.is_a?(Moxml::Doctype) }
      ndoctype = nd.children.find { |c| c.is_a?(Moxml::Doctype) }
      expect(ndoctype).not_to be_nil
      expect(ndoctype.name).to eq("root")
      expect(ldoctype&.name).to eq("root")
      expect(nd.root.name).to eq(ld.root.name)
      expect(nd.to_xml(indent: 0)).to eq(ld.to_xml(indent: 0))
    end

    it "raises the same error families on malformed input and bad XPath" do
      xml = "<root><a></root>"
      expect { leptris.parse(xml) }.to raise_error(Moxml::ParseError)
      expect { native.parse(xml) }.to raise_error(Moxml::ParseError)
      ld = leptris.parse("<r><a/></r>")
      nd = native.parse("<r><a/></r>")
      expect { ld.xpath("//[") }.to raise_error(Moxml::XPathError)
      expect { nd.xpath("//[") }.to raise_error(Moxml::XPathError)
    end
  end

  describe "XPath parity" do
    let(:xml) { corpus["nested"] }

    it "agrees on node sets, attributes, namespaces and scalars" do
      ld = leptris.parse(xml)
      nd = native.parse(xml)
      [
        "//record",
        "//field",
        "//record[@kind='k2']/field/@name",
        "//field/@name",
        "//record[@kind='k1']/field[2]",
        "//*[local-name()='field']",
        "count(//field)",
        "string(//field[1])",
        "boolean(//record)",
        "boolean(//missing)",
        "//record[1] | //record[2]",
      ].each do |expression|
        expect(result_shape(nd.xpath(expression)))
          .to eq(result_shape(ld.xpath(expression))), expression
      end
      expect(nd.at_xpath("//record[@id='r2']")["kind"])
        .to eq(ld.at_xpath("//record[@id='r2']")["kind"])
      expect(nd.at_xpath("//missing")).to be_nil
      expect(nd.at_xpath("count(//field)")).to eq(ld.at_xpath("count(//field)"))
    end

    it "agrees on namespace-bound queries and namespace declarations" do
      ns_xml = corpus["namespaces"]
      ld = leptris.parse(ns_xml)
      nd = native.parse(ns_xml)
      lset = ld.xpath("//p:item", { "p" => "urn:p" })
      nset = nd.xpath("//p:item", { "p" => "urn:p" })
      expect(nset.map(&:text)).to eq(lset.map(&:text))
      expect(nset.first.attribute("p:flag")).to eq(lset.first["p:flag"])
      expect(nd.xpath("//d:child", { "d" => "urn:d" }).map(&:text))
        .to eq(ld.xpath("//d:child", { "d" => "urn:d" }).map(&:text))
    end

    it "agrees on node-scoped XPath, at_xpath and CSS selectors" do
      ld = leptris.parse(xml)
      nd = native.parse(xml)
      expect(nd.root.xpath(".//field").map(&:text))
        .to eq(ld.root.xpath(".//field").map(&:text))
      expect(nd.root.at_xpath(".//record[@id='r1']")["kind"])
        .to eq(ld.root.at_xpath(".//record[@id='r1']")["kind"])
      expect(nd.css("record field").map(&:text))
        .to eq(ld.css("record field").map(&:text))
      expect(nd.at_css("record field").text).to eq(ld.at_css("record field").text)
    end
  end

  describe "canonicalization parity" do
    it "agrees on inclusive C14N, with_comments, exclusive C14N and digests" do
      corpus.each do |label, xml|
        ld = leptris.parse(xml)
        nd = native.parse(xml)
        expect(nd.to_xml(indent: 0)).to eq(ld.to_xml(indent: 0)), label
        expect(Moxml::C14n.canonicalize(nd))
          .to eq(Moxml::C14n.canonicalize(ld)), "#{label} c14n"
        expect(Moxml::C14n.canonicalize(nd, with_comments: true))
          .to eq(Moxml::C14n.canonicalize(ld, with_comments: true)), "#{label} c14n comments"
        expect(Moxml::C14n.canonicalize(nd, algorithm: :exclusive10))
          .to eq(Moxml::C14n.canonicalize(ld, algorithm: :exclusive10)), "#{label} exc c14n"
      end
      xml = "<root><a id=\"1\">x</a></root>"
      ld = leptris.parse(xml)
      nd = native.parse(xml)
      expect(Moxml::C14n.same_canonical_form?(nd, native.parse(xml))).to be(true)
      expect(nd.to_xml(indent: 0)).to eq(ld.to_xml(indent: 0))
    end
  end

  describe "mutation and construction parity" do
    it "builds the same document through the Builder DSL" do
      build = lambda do |ctx|
        ctx.build do
          root("xmlns:p" => "urn:p", id: "r") do
            item("p:key" => "v") { text "hello" }
            empty
            comment "note"
          end
        end
      end
      ldoc = build.call(leptris)
      ndoc = build.call(native)
      expect(ndoc.to_xml(indent: 0)).to eq(ldoc.to_xml(indent: 0))
      expect(ndoc.xpath("//p:item", { "p" => "urn:p" }).map(&:text))
        .to eq(ldoc.xpath("//p:item", { "p" => "urn:p" }).map(&:text))
    end

    it "agrees on element, attribute, text and sibling mutations" do
      mutate = lambda do |ctx|
        doc = ctx.parse("<root><a id=\"1\">x</a><b/></root>")
        root = doc.root
        root["added"] = "yes"
        extra = doc.create_element("c")
        extra["k"] = "v"
        root.add_child(extra)
        extra.add_child(doc.create_text("text"))
        first = root.elements.first
        first["id"] = "2"
        first.add_next_sibling(doc.create_comment("between"))
        root.elements.last.remove
        doc
      end
      ldoc = mutate.call(leptris)
      ndoc = mutate.call(native)
      expect(ndoc.to_xml(indent: 0)).to eq(ldoc.to_xml(indent: 0))
      expect(ndoc.xpath("//a").first.text).to eq(ldoc.xpath("//a").first.text)
      expect(ndoc.xpath("//@id").map(&:value)).to eq(ldoc.xpath("//@id").map(&:value))
    end

    it "agrees on declared namespaces and their removal" do
      apply = lambda do |ctx|
        doc = ctx.parse("<root><a/></root>")
        doc.root.add_namespace("q", "urn:q")
        doc.root.elements.first["q:k"] = "v"
        doc
      end
      ldoc = apply.call(leptris)
      ndoc = apply.call(native)
      expect(ndoc.to_xml(indent: 0)).to eq(ldoc.to_xml(indent: 0))
      expect(ndoc.root.declared_namespaces).to eq(ldoc.root.declared_namespaces)
      expect(ndoc.xpath("//a").first["q:k"]).to eq("v")
    end
  end

  describe "schema and XSLT facade parity" do
    let(:xsd) do
      <<~XSD
        <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema">
          <xs:element name="root">
            <xs:complexType>
              <xs:sequence>
                <xs:element name="a" type="xs:string" maxOccurs="unbounded"/>
              </xs:sequence>
            </xs:complexType>
          </xs:element>
        </xs:schema>
      XSD
    end

    it "agrees on XSD validation outcomes" do
      lschema = leptris.xsd(xsd)
      nschema = native.xsd(xsd)
      expect(nschema.valid?(native.parse("<root><a>1</a></root>"))).to be(true)
      expect(nschema.valid?(native.parse("<root><b/></root>"))).to be(false)
      expect(lschema.valid?(leptris.parse("<root><a>1</a></root>"))).to be(true)
      expect(lschema.valid?(leptris.parse("<root><b/></root>"))).to be(false)
    end

    it "agrees on RELAX NG validation outcomes" do
      rng = '<element name="root" xmlns="http://relaxng.org/ns/structure/1.0">' \
            '<oneOrMore><element name="a"><text/></element></oneOrMore></element>'
      lschema = leptris.relaxng(rng)
      nschema = native.relaxng(rng)
      expect(nschema.valid?(native.parse("<root><a>1</a></root>"))).to be(true)
      expect(nschema.valid?(native.parse("<root><b/></root>"))).to be(false)
      expect(lschema.valid?(leptris.parse("<root><a>1</a></root>"))).to be(true)
      expect(lschema.valid?(leptris.parse("<root><b/></root>"))).to be(false)
    end

    it "runs XSLT through the standard facade on both adapters" do
      xsl = <<~XSL
        <xsl:stylesheet version="1.0" xmlns:xsl="http://www.w3.org/1999/XSL/Transform">
          <xsl:template match="/">
            <out><xsl:value-of select="count(//a)"/></out>
          </xsl:template>
        </xsl:stylesheet>
      XSL
      lsheet = leptris.xslt(xsl)
      nsheet = native.xslt(xsl)
      lout = lsheet.apply_to_string(leptris.parse("<root><a/><a/></root>"))
      nout = nsheet.apply_to_string(native.parse("<root><a/><a/></root>"))
      expect(strip_declaration(nout).strip).to eq("<out>2</out>")
      expect(strip_declaration(lout).strip).to eq("<out>2</out>")
      expect(Moxml::C14n.canonicalize(nsheet.apply_to(native.parse("<root><a><b/></a></root>"))))
        .to eq(Moxml::C14n.canonicalize(lsheet.apply_to(leptris.parse("<root><a><b/></a></root>"))))
    end

    it "threads XSLT top-level parameters on the native adapter" do
      xsl = <<~XSL
        <xsl:stylesheet version="1.0" xmlns:xsl="http://www.w3.org/1999/XSL/Transform">
          <xsl:param name="label"/>
          <xsl:template match="/">
            <out label="{$label}"><xsl:value-of select="count(//a)"/></out>
          </xsl:template>
        </xsl:stylesheet>
      XSL
      nsheet = native.xslt(xsl)
      nout = nsheet.apply_to_string(native.parse("<root><a/><a/></root>"),
                                    params: { "label" => "L" })
      expect(strip_declaration(nout)).to include('label="L"')
    end
  end

  describe "streaming Reader and iterparse" do
    let(:streaming_corpus) do
      {
        "top_level" => %(<catalog><record id="r0"><field name="f">v0 &amp; x</field></record><record id="r1"><field name="f">v1</field></record></catalog>),
        "namespaces" => %(<root xmlns="urn:d" xmlns:p="urn:p" id="1" p:key="v"><p:item flag="yes">text</p:item><child>plain</child></root>),
        "nested" => "<r><a><b><c>1</c></b><d/></a><e>2</e></r>",
        "empty_root" => "<r/>",
      }
    end

    it "agrees with leptris on the Moxml::Reader pull walk" do
      walk = lambda do |adapter, xml|
        reader = Moxml::Reader.new(xml, adapter)
        visits = []
        while reader.read
          visits << [reader.node_type, reader.name, reader.value,
                     reader.node_depth, reader.empty_element?,
                     reader.attributes]
        end
        visits
      end
      streaming_corpus.except("empty_root").each do |label, xml|
        expect(walk.call(:native, xml)).to eq(walk.call(:leptris, xml)), label
      end
    end

    it "agrees with leptris on top-level iterparse elements" do
      streaming_corpus.each do |label, xml|
        shape = lambda do |adapter|
          rows = []
          Moxml.new(adapter).iterparse(xml) do |element|
            rows << [element.name, element.expanded_name,
                     element.namespace_uri, element.attribute_pairs]
          end
          rows
        end
        expect(shape.call(:native)).to eq(shape.call(:leptris)), label
      end
    end

    it "agrees with leptris on full_document completion order" do
      streaming_corpus.each do |label, xml|
        names = lambda do |adapter|
          rows = []
          Moxml.new(adapter).iterparse(xml, mode: :full_document) do |element|
            rows << element.name
          end
          rows
        end
        expect(names.call(:native)).to eq(names.call(:leptris)), label
      end
    end

    it "yields readable top-level subtrees with xpath inside the block" do
      xml = streaming_corpus.fetch("top_level")
      seen = []
      native.iterparse(xml) do |element|
        seen << [element.parent, element["id"],
                 element.children.first["name"],
                 element.children.first.text,
                 element.at_xpath(".//field")["name"],
                 element.to_xml(indent: 0)]
      end
      expected = [
        [nil, "r0", "f", "v0 & x", "f",
         '<record id="r0"><field name="f">v0 &amp; x</field></record>'],
        [nil, "r1", "f", "v1", "f",
         '<record id="r1"><field name="f">v1</field></record>'],
      ]
      expect(seen).to eq(expected)
    end

    it "full_document yields every element in completion order" do
      names = []
      native.iterparse("<r><a><b>1</b></a><c/></r>",
                       mode: :full_document) { |e| names << e.name }
      expect(names).to eq(%w[b a c r])
    end

    it "yields nothing top-level for an empty root but yields it in full mode" do
      top = []
      native.iterparse("<r/>") { |e| top << e.name }
      full = []
      native.iterparse("<r/>", mode: :full_document) { |e| full << e.name }
      expect(top).to eq([])
      expect(full).to eq(["r"])
    end

    it "preserves CDATA, comments and processing instructions in subtrees" do
      xml = "<r><!--c--><a><![CDATA[x<y]]></a><?pi d?></r>"
      root = nil
      native.iterparse(xml, mode: :full_document) do |e|
        root = e if e.name == "r"
      end
      expect(root.children.map(&:node_type))
        .to eq(%i[comment element processing_instruction])
      expect(root.children[1].to_xml(indent: 0))
        .to eq("<a><![CDATA[x<y]]></a>")
    end

    it "streams from a file" do
      Dir.mktmpdir do |dir|
        path = File.join(dir, "doc.xml")
        File.write(path, streaming_corpus.fetch("top_level"))
        seen = []
        native.iterparse_file(path) { |e| seen << [e.name, e["id"]] }
        expect(seen).to eq([["record", "r0"], ["record", "r1"]])
      end
    end

    it "decodes non-UTF-8 sources through the engine fallback" do
      utf16_source = %(<?xml version="1.0" encoding="UTF-16"?><r><a>café</a></r>)
      utf16 = "\xFF\xFE".b + utf16_source.encode("UTF-16LE").b
      seen = []
      native.iterparse(utf16) { |e| seen << [e.name, e.text] }
      expect(seen).to eq([["a", "café"]])

      latin1 = %(<?xml version="1.0" encoding="ISO-8859-1"?><r><a>caf\xE9</a></r>).b
      latin_seen = []
      native.iterparse(latin1, mode: :full_document) do |e|
        latin_seen << [e.name, e.text] if e.name == "a"
      end
      expect(latin_seen).to eq([["a", "café"]])
    end

    it "requires a block, stops on break and propagates block errors" do
      expect { native.iterparse("<r/>") }
        .to raise_error(ArgumentError, /block/)
      expect { native.iterparse_file("doc.xml") }
        .to raise_error(ArgumentError, /block/)

      seen = []
      result = native.iterparse(streaming_corpus.fetch("top_level")) do |e|
        seen << e.name
        break :stopped
      end
      expect(seen).to eq(["record"])
      expect(result).to eq(:stopped)

      expect do
        native.iterparse(streaming_corpus.fetch("top_level")) { raise "boom" }
      end.to raise_error(RuntimeError, "boom")
    end

    it "raises Moxml::ParseError on malformed XML" do
      expect { native.iterparse("<r><a></r>") { |_element| nil } }
        .to raise_error(Moxml::ParseError)
    end

    it "exposes the record table to Moxml::Reader" do
      reader = Moxml::Reader.new("<r><a>1</a></r>", :native)
      expect(reader.read).to eq(reader)
      expect([reader.name, reader.node_depth]).to eq(["r", 0])
    end
  end

  describe "moxml-rs 0.1.31 engine faces" do
    let(:xsd) do
      <<~XSD
        <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema">
          <xs:element name="root">
            <xs:complexType>
              <xs:sequence>
                <xs:element name="a" type="xs:string" maxOccurs="unbounded"/>
              </xs:sequence>
            </xs:complexType>
          </xs:element>
        </xs:schema>
      XSD
    end

    it "answers subtree digests with drop_ws_text and nil for handle-less nodes" do # rubocop:disable RSpec/MultipleExpectations
      xml = %(<r xmlns:p="urn:p"><a x="1" p:y="2">t</a><b><c/></b></r>)
      d1 = native.parse(xml)
      d2 = native.parse(xml)
      expect(d1.root.digest).to be_a(Integer)
      expect(d1.root.digest).to eq(d2.root.digest)
      expect(native.parse(%(<r><a x="1"/></r>)).root.digest)
        .not_to eq(native.parse(%(<r><a x="2"/></r>)).root.digest)

      spaced = native.parse(%(<r>\n  <a/>\n</r>))
      tight = native.parse(%(<r><a/></r>))
      expect(spaced.root.digest).not_to eq(tight.root.digest)
      expect(spaced.root.digest(drop_ws_text: true))
        .to eq(tight.root.digest(drop_ws_text: true))

      renamed = native.parse(%(<r xmlns:q="urn:p"><q:a/></r>))
      expect(renamed.root.digest).not_to eq(d1.root.digest)

      doc = native.parse(%(<r a="1"><a/><!--c--><?p d?></r>))
      expect(doc.digest).to be_nil
      expect(doc.root.attributes.first.digest).to be_nil
      kinds = doc.root.children.map do |child|
        [child.node_type, child.digest]
      end
      comment = kinds.find { |type, _| type == :comment }
      pi = kinds.find { |type, _| type == :processing_instruction }
      expect(comment.last).to be_a(Integer)
      expect(pi.last).to be_a(Integer)
    end

    it "checks XSD content models through Schema#content_valid?" do # rubocop:disable RSpec/MultipleExpectations
      schema = native.xsd(xsd)
      root = native.parse("<root><a>1</a></root>").root
      expect(schema.content_valid?("root", root.children.to_a)).to be(true)
      expect(schema.content_valid?("root", [])).to be(false)
      expect(schema.content_valid?("root", [native.parse("<x/>").root])).to be(false)
      expect { schema.content_valid?("missing", []) }
        .to raise_error(ArgumentError, /not a top-level element declaration/)
    end

    it "checks content models for file-compiled schemas and namespaces" do
      Dir.mktmpdir do |dir|
        path = File.join(dir, "s.xsd")
        File.write(path, <<~XSD)
          <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema"
                     targetNamespace="urn:t" xmlns:t="urn:t"
                     elementFormDefault="qualified">
            <xs:element name="root">
              <xs:complexType>
                <xs:sequence><xs:element name="a" type="xs:string"/></xs:sequence>
              </xs:complexType>
            </xs:element>
          </xs:schema>
        XSD
        schema = native.xsd_file(path)
        good = native.parse('<t:root xmlns:t="urn:t"><t:a>1</t:a></t:root>')
        bad = native.parse('<t:root xmlns:t="urn:t"><t:a>1</t:a><t:b/></t:root>')
        expect(schema.content_valid?("root", good.root.elements.to_a)).to be(true)
        expect(schema.content_valid?("root", bad.root.elements.to_a)).to be(false)
      end
    end
  end

  describe "absent-extension behaviour" do
    it "keeps the gem loadable, reports :native unavailable and raises a clear error" do
      lib = File.expand_path("../../../lib", __dir__)
      script = <<~RUBY
        require "moxml"
        abort "native should be unavailable" unless Moxml::Native.available? == false
        abort "adapter must not be platform-available" if Moxml::Adapter.available?(:native)
        abort "platform registry leaked :native" if Moxml::Adapter.platform_adapters.include?(:native)
        begin
          Moxml::Adapter.load(:native)
          abort "expected AdapterError"
        rescue Moxml::AdapterError => e
          abort "missing platform message: \#{e.message}" unless e.message.include?("not available on this platform")
        end
        begin
          Moxml::Native.parse("<r/>")
          abort "expected NotBuiltError"
        rescue Moxml::Native::NotBuiltError => e
          abort "missing build hint" unless e.message.include?("rake native:build")
        end
        abort "gem still loads XML via leptris" unless Moxml.parse("<r/>").root.name == "r"
        puts "native-absent-ok"
      RUBY
      env = { "MOXML_NATIVE_LIB" => File.join(Dir.tmpdir, "missing-moxml-native.bundle") }
      out, status = Open3.capture2e(env, RbConfig.ruby, "-I", lib, "-e", script)
      expect(status.success?).to be(true), out
      expect(out).to include("native-absent-ok")
    end
  end
end
