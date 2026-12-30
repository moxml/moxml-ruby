# frozen_string_literal: true

require "spec_helper"
require "moxml/native"
require "digest"
require "open3"
require "rbconfig"

# rubocop:disable-next RSpec/MultipleExpectations
RSpec.describe "Moxml::Native" do
  before do
    skip "Moxml::Native extension not available (run: bundle exec rake native:build)" unless Moxml::Native.available?
  end

  def parse(xml)
    Moxml::Native.parse(xml)
  end

  describe "module surface" do
    it "is autoloaded through Moxml and reports itself available" do
      expect(Moxml::Native).to be_a(Module)
      expect(Moxml::Native.available?).to be(true)
      expect(Moxml::Native).to respond_to(:parse)
      expect(Moxml::Native).to respond_to(:parse_html)
    end

    it "defines a named error hierarchy" do
      expect(Moxml::Native::Error.ancestors).to include(StandardError)
      expect(Moxml::Native::ParseError.ancestors).to include(Moxml::Native::Error)
      expect(Moxml::Native::NotBuiltError.ancestors).to include(StandardError)
    end

    it "loads without the extension and raises NotBuiltError with build instructions" do
      lib = File.expand_path("../../lib", __dir__)
      script = <<~RUBY
        require "moxml"
        abort "expected unavailable" unless Moxml::Native.available? == false
        begin
          Moxml::Native.parse("<root/>")
          abort "expected NotBuiltError"
        rescue Moxml::Native::NotBuiltError => e
          abort "missing build hint" unless e.message.include?("rake native:build")
          puts "not-built-ok"
        end
      RUBY
      env = { "MOXML_NATIVE_LIB" => File.join(Dir.tmpdir, "missing-moxml-native.bundle") }
      out, status = Open3.capture2e(env, RbConfig.ruby, "-I", lib, "-e", script)
      expect(status.success?).to be(true), out
      expect(out).to include("not-built-ok")
    end
  end

  describe "parsing and serialization" do
    it "parses an XML declaration, prolog/epilog, attributes, entities, CDATA, comments and PIs" do
      xml = <<~XML
        <?xml version="1.0" encoding="UTF-8"?>
        <!--prolog-->
        <?before data?>
        <root id="r1" kind="sample"><child a="1">a &amp; b &lt; c</child><![CDATA[raw <x>]]><!--note--><?pi k?></root>
        <!--epilog-->
      XML
      doc = parse(xml)
      root = doc.root
      expect(root.name).to eq("root")
      expect(root.qualified_name).to eq("root")
      expect(root.attributes).to eq({ "id" => "r1", "kind" => "sample" })
      expect(root.attribute("id")).to eq("r1")
      expect(root.attribute("missing")).to be_nil

      child = root.children.find(&:element?)
      expect(child.name).to eq("child")
      expect(child.text).to eq("a & b < c")
      expect(child.attributes).to eq({ "a" => "1" })

      types = root.children.map(&:node_type)
      expect(types).to eq(%i[element cdata comment processing_instruction])
      expect(root.children[1].text).to eq("raw <x>")
      expect(root.children[1].to_xml).to eq("<![CDATA[raw <x>]]>")
      expect(root.children[2].text).to eq("note")
      expect(root.children[3].name).to eq("pi")
      expect(root.children[3].text).to eq("k")

      serialized = doc.to_xml
      expect(serialized).to include("<!--prolog-->")
      expect(serialized).to include("<?before data?>")
      expect(serialized).to include("<!--epilog-->")
      expect(serialized).to include("<?xml version=\"1.0\" encoding=\"UTF-8\"?>")
      expect(serialized).to include("a &amp; b &lt; c")
    end

    it "concatenates descendant text on elements and keeps own content on leaves" do
      doc = parse("<root>lead<em>mid</em>tail</root>")
      expect(doc.root.text).to eq("leadmidtail")
      expect(doc.root.children.find(&:element?).text).to eq("mid")
    end

    it "resolves namespaces on elements and attributes" do
      doc = parse(
        %(<root xmlns="urn:default" xmlns:p="urn:p" id="1" p:key="v">) +
        %(<p:child a="1">hi</p:child></root>),
      )
      root = doc.root
      expect(root.name).to eq("root")
      expect(root.namespace_uri).to eq("urn:default")
      expect(root.prefix).to be_nil
      expect(root.namespace_declarations).to eq([[nil, "urn:default"], ["p", "urn:p"]])
      expect(root.attribute_pairs).to eq([["id", "1"], ["p:key", "v"]])

      child = root.children.find(&:element?)
      expect(child.name).to eq("child")
      expect(child.qualified_name).to eq("p:child")
      expect(child.prefix).to eq("p")
      expect(child.namespace_uri).to eq("urn:p")
      expect(doc.to_xml).to include(%(xmlns="urn:default"))
      expect(doc.to_xml).to include(%(xmlns:p="urn:p"))
    end

    it "parses HTML through parse_html" do
      doc = Moxml::Native.parse_html("<html><body><p>hi</p></body></html>")
      expect(doc.root.name).to eq("html")
      expect(doc.to_html).to include("<p>hi</p>")
    end

    it "raises ParseError on malformed XML, missing root and forbidden DOCTYPE" do
      expect { parse("<root><a></root>") }.to raise_error(Moxml::Native::ParseError)
      expect { parse("") }.to raise_error(Moxml::Native::ParseError)
      expect { parse("<!DOCTYPE root><root/>") }.to raise_error(Moxml::Native::ParseError)
    end

    it "enforces the 256-level parser depth cap" do
      ok = (1..256).map { |i| "<e#{i}>" }.join +
        (1..256).to_a.reverse.map { |i| "</e#{i}>" }.join
      expect(parse(ok).root.name).to eq("e1")

      too_deep = (1..257).map { |i| "<e#{i}>" }.join +
        (1..257).to_a.reverse.map { |i| "</e#{i}>" }.join
      expect { parse(too_deep) }.to raise_error(Moxml::Native::ParseError)
    end
  end

  describe "canonicalization" do
    let(:doc) do
      parse(%(<root b="2" a="1"><!--c--><child>text &amp; more</child></root>))
    end

    it "canonicalizes with sorted attributes and without comments by default" do
      expect(doc.canonicalize).to eq(
        %(<root a="1" b="2"><child>text &amp; more</child></root>),
      )
    end

    it "optionally includes comments" do
      expect(doc.canonicalize(with_comments: true)).to eq(
        %(<root a="1" b="2"><!--c--><child>text &amp; more</child></root>),
      )
    end

    it "returns lowercase SHA-256 hex digests of the canonical form" do
      expect(doc.canonical_digest).to eq(
        Digest::SHA256.hexdigest(doc.canonicalize),
      )
      expect(doc.canonical_digest(with_comments: true)).to eq(
        Digest::SHA256.hexdigest(doc.canonicalize(with_comments: true)),
      )
    end
  end

  describe "XPath" do
    let(:doc) do
      parse(
        %(<root><item id="1"><name>A</name></item>) +
        %(<item id="2"><name>B</name></item></root>),
      )
    end

    it "returns node sets for node expressions and supports iteration" do
      nodes = doc.xpath("//item")
      expect(nodes.size).to eq(2)
      expect(nodes.length).to eq(2)
      expect(nodes.empty?).to be(false)
      expect(nodes.map(&:name)).to eq(%w[item item])
      expect(nodes.map { |node| node.attribute("id") }).to eq(%w[1 2])
      expect(nodes.to_a.map(&:name)).to eq(%w[item item])
      expect(nodes.first.name).to eq("item")
      expect(nodes.last.attribute("id")).to eq("2")
      expect(nodes[0].attribute("id")).to eq("1")
      expect(nodes[-1].attribute("id")).to eq("2")
      expect(nodes[2]).to be_nil
    end

    it "supports at_xpath and scalar results" do
      item = doc.at_xpath("//item[@id='2']")
      expect(item.attribute("id")).to eq("2")
      expect(doc.at_xpath("//missing")).to be_nil
      expect(doc.xpath("count(//item)")).to eq(2.0)
      expect(doc.xpath("string(//name)")).to eq("A")
      expect(doc.xpath("boolean(//item)")).to be(true)
      expect(doc.xpath("boolean(//missing)")).to be(false)
      expect(doc.xpath("1 + 2")).to eq(3.0)
    end

    it "resolves namespaces supplied to xpath and at_xpath" do
      nsdoc = parse(%(<r xmlns:a="urn:a"><a:x>1</a:x><a:y>2</a:y></r>))
      nodes = nsdoc.xpath("//p:x", { "p" => "urn:a" })
      expect(nodes.size).to eq(1)
      expect(nodes.first.qualified_name).to eq("a:x")
      expect(nsdoc.at_xpath("//p:y", { "p" => "urn:a" }).text).to eq("2")
    end

    it "supports attribute nodes from XPath" do
      attrs = doc.xpath("//@id")
      expect(attrs.size).to eq(2)
      attr = attrs.first
      expect(attr.node_type).to eq(:attribute)
      expect(attr.name).to eq("id")
      expect(attr.qualified_name).to eq("id")
      expect(attr.text).to eq("1")
      expect(attr.parent.name).to eq("item")
    end

    it "raises Error on an invalid XPath expression" do
      expect { doc.xpath("//[") }.to raise_error(Moxml::Native::Error)
    end

    it "invalidates the XPath cache after mutations" do
      cache_doc = parse("<root><a/></root>")
      expect(cache_doc.xpath("//a").size).to eq(1)
      cache_doc.root.add_element("a")
      expect(cache_doc.xpath("//a").size).to eq(2)
      cache_doc.root.add_element("b", { "id" => "x" })
      expect(cache_doc.xpath("//b").size).to eq(1)
      expect(cache_doc.xpath("//@id").size).to eq(1)
      cache_doc.root.children.find { |c| c.name == "b" }.remove
      expect(cache_doc.xpath("//b").size).to eq(0)
    end
  end

  describe "traversal and NodeSet" do
    let(:doc) { parse("<root><a id='1'/><b/><c><d/></c></root>") }
    let(:kids) { doc.root.children.to_a }

    it "navigates parent, siblings, elements and children" do
      expect(kids.map(&:name)).to eq(%w[a b c])
      expect(doc.root.first_child.name).to eq("a")
      expect(doc.root.last_child.name).to eq("c")
      expect(kids[0].next_sibling.name).to eq("b")
      expect(kids[1].previous_sibling.name).to eq("a")
      expect(kids[0].next_element.name).to eq("b")
      expect(kids[2].previous_element.name).to eq("b")
      expect(kids[2].parent.name).to eq("root")
      expect(doc.root.parent).to be_nil
      expect(kids[2].document).to be_a(Moxml::Native::Document)
      expect(doc.root.element_children.map(&:name)).to eq(%w[a b c])
      expect(doc.root.inner_xml).to eq(%(<a id="1"></a><b></b><c><d></d></c>))
      expect(kids[0].to_xml).to eq(%(<a id="1"></a>))
      expect(kids[0].node_path).to eq("/root[1]/a[1]")
    end

    it "returns an Enumerator from each without a block and self with a block" do
      nodes = doc.xpath("//*")
      expect(nodes.each).to be_a(Enumerator)
      seen = []
      result = nodes.each { |node| seen << node.name }
      expect(result).to equal(nodes)
      expect(seen).to eq(%w[root a b c d])
      expect(nodes.empty?).to be(false)
    end

    it "handles empty node sets" do
      empty = doc.xpath("//missing")
      expect(empty.empty?).to be(true)
      expect(empty.size).to eq(0)
      expect(empty.first).to be_nil
      expect(empty.last).to be_nil
      expect(empty.to_a).to eq([])
      seen = []
      expect(empty.each { |node| seen << node }).to equal(empty)
      expect(seen).to eq([])
    end
  end

  describe "mutation and construction" do
    it "builds a document with elements, attributes, text and namespaces" do
      doc = Moxml::Native::Document.new("catalog")
      root = doc.root
      expect(root.name).to eq("catalog")
      expect(root.set_attribute("version", "1")).to eq("1")
      expect(root.set_attribute("xmlns:x", "urn:x")).to eq("urn:x")

      item = root.add_element("x:item", { "id" => "1" }, "hello")
      expect(item.name).to eq("item")
      expect(item.qualified_name).to eq("x:item")
      expect(item.namespace_uri).to eq("urn:x")
      expect(item.attribute("id")).to eq("1")
      expect(item.text).to eq("hello")

      item.set_attribute("id", "2")
      expect(item.attribute("id")).to eq("2")
      expect(item.remove_attribute("id")).to eq("2")
      expect(item.attribute("id")).to be_nil

      item.add_text(" world")
      expect(item.text).to eq("hello world")

      root.add_element("empty", [["k", "v"]])
      expect(doc.xpath("//empty").first.attribute("k")).to eq("v")

      extra = doc.create_element("extra")
      root.add_child(extra)
      expect(root.element_children.map(&:name)).to include("extra")

      item.remove
      expect(root.children.map(&:name)).not_to include("item")
      expect(doc.xpath("//x:item", { "x" => "urn:x" }).size).to eq(0)
    end

    it "rejects adding a node from a different document" do
      doc = Moxml::Native::Document.new("root")
      other = Moxml::Native::Document.new("other")
      foreign = other.create_element("foreign")
      expect { doc.root.add_child(foreign) }.to raise_error(Moxml::Native::Error)
    end
  end

  describe "Ractor safety" do
    it "parses independently inside Ractors without shared mutable state" do
      skip "Ractor is not available" unless defined?(Ractor)

      workers = Array.new(2) do |index|
        Ractor.new(index) do |i|
          doc = Moxml::Native.parse("<root><item id='#{i}'>v#{i}</item></root>")
          [doc.root.name, doc.xpath("//item").first.attribute("id")]
        end
      end
      values = workers.map do |worker|
        Ractor.method_defined?(:value) ? worker.value : worker.take
      end
      expect(values).to contain_exactly(
        ["root", "0"], ["root", "1"]
      )
    end
  end
end
