# frozen_string_literal: true

require "spec_helper"
require "moxml/native"

RSpec.describe "Moxml::Native differential against Moxml.parse" do
  before do
    skip "Moxml::Native extension not available (run: bundle exec rake native:build)" unless Moxml::Native.available?
  end

  let(:corpus) do
    {
      "namespaces" => <<~XML,
        <root xmlns="urn:default" xmlns:p="urn:p" id="1" p:key="v">
          <p:item p:flag="yes">text</p:item>
          <child>plain</child>
        </root>
      XML
      "attributes" => %(<root a="1" b="two"><x c="3" d="&amp;"/></root>),
      "text" => %(<root>lead<em>mid</em>tail<![CDATA[cdata <x>]]></root>),
      "entities" => %(<root title="a &amp; b">a &amp; b &lt; c &gt; d &quot; e &apos; f</root>),
      "nested" => <<~XML,
        <catalog>
          <record id="r1" kind="k1">
            <field name="f1" unit="u1">v1</field>
            <field name="f2" unit="u2">v2</field>
          </record>
          <record id="r2" kind="k2">
            <field name="f1" unit="u1">v3</field>
          </record>
        </catalog>
      XML
      "comment" => %(<root><!--note--><a>1</a></root>),
      "empty" => %(<root/>),
    }
  end

  let(:malformed) do
    [
      "<root><a></root>",
      "<root>",
      "<root><a></root>",
    ]
  end

  def native_shape(node)
    if node.element?
      {
        kind: :element,
        name: node.name,
        expanded: node.qualified_name,
        namespace_uri: node.namespace_uri,
        text: node.text,
        attributes: node.attribute_pairs.map { |name, value| [name.split(":").last, value] },
        children: node.children.map { |child| native_shape(child) },
      }
    else
      { kind: node.node_type, text: node.text }
    end
  end

  def facade_shape(node)
    if node.node_type == :element
      {
        kind: :element,
        name: node.name,
        expanded: node.expanded_name,
        namespace_uri: node.namespace_uri,
        text: node.text,
        attributes: node.attribute_pairs.map { |name, value| [name.split(":").last, value] },
        children: node.children.map { |child| facade_shape(child) },
      }
    else
      { kind: node.node_type, text: node.text }
    end
  end

  it "agrees on structure, namespaces, attributes, text, CDATA and comments over the corpus" do
    corpus.each do |label, xml|
      native = Moxml::Native.parse(xml)
      facade = Moxml.parse(xml)
      expect(native_shape(native.root)).to eq(facade_shape(facade.root)), label
    end
  end

  it "agrees on decoded entity text and serialized escaping" do
    xml = corpus.fetch("entities")
    native = Moxml::Native.parse(xml)
    facade = Moxml.parse(xml)
    expect(native.root.text).to eq(facade.root.text)
    expect(native.root.text).to eq("a & b < c > d \" e ' f")
    expect(native.root.attribute("title")).to eq("a & b")
    expect(native.to_xml).to include("a &amp; b &lt; c &gt; d")
  end

  it "agrees on XPath node sets, text, attributes and namespaces" do
    xml = corpus.fetch("nested")
    native = Moxml::Native.parse(xml)
    facade = Moxml.parse(xml)

    expect(native.xpath("//record").size).to eq(facade.xpath("//record").size)
    expect(native.xpath("//record").map { |node| node.attribute("id") })
      .to eq(facade.xpath("//record").map { |n| n["id"] })
    expect(native.xpath("//field").map(&:text))
      .to eq(facade.xpath("//field").map(&:text))
    expect(native.xpath("//record[@kind='k2']/field/@name").map(&:text))
      .to eq(facade.xpath("//record[@kind='k2']/field/@name").map(&:text))
    expect(native.xpath("count(//field)")).to eq(facade.xpath("count(//field)"))

    ns_xml = corpus.fetch("namespaces")
    native_ns = Moxml::Native.parse(ns_xml)
    facade_ns = Moxml.parse(ns_xml)
    native_nodes = native_ns.xpath("//p:item", { "p" => "urn:p" })
    facade_nodes = facade_ns.xpath("//p:item", { "p" => "urn:p" })
    expect(native_nodes.map(&:text)).to eq(facade_nodes.map(&:text))
    expect(native_nodes.first.attribute("p:flag")).to eq("yes")
  end

  it "raises on malformed XML in both lanes" do
    malformed.each do |xml|
      expect { Moxml::Native.parse(xml) }.to raise_error(Moxml::Native::ParseError)
      expect { Moxml.parse(xml) }.to raise_error(StandardError)
    end
  end
end
