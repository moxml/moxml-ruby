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
      expect(caps[:engine_version]).to eq("0.1.29")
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
