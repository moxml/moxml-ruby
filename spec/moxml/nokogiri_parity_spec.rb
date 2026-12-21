# frozen_string_literal: true

require "spec_helper"

# Nokogiri-parity batch (#714 #715 #716 #717 #719 #720): the
# attribute helpers, DocumentFragment, replace(String), wrap and
# remove_namespaces! surface.
RSpec.describe "Nokogiri node parity batch" do
  let(:context) { Moxml.new }

  describe "attribute helpers (#714)" do
    let(:node) { context.parse('<a b="1" c="2"/>').root }

    it "answers attr as the bracket-read shorthand" do
      expect(node.attr("b")).to eq("1")
      expect(node.attr("missing")).to be_nil
    end

    it "lists keys and values in attribute order" do
      expect(node.keys).to eq(%w[b c])
      expect(node.values).to eq(%w[1 2])
    end

    it "exposes the attribute node wrappers" do
      nodes = node.attribute_nodes
      expect(nodes.map { |a| [a.name, a.value] }).to eq([["b", "1"], ["c", "2"]])
    end

    it "answers nil / empty lists on non-element nodes" do
      text = context.parse("<a>t</a>").root.children.first
      expect(text.attr("b")).to be_nil
      expect(text.keys).to eq([])
      expect(text.values).to eq([])
      expect(text.attribute_nodes).to eq([])
    end
  end

  describe "Node#replace(String) (#716, #719)" do
    it "parses the String as markup and returns the inserted nodes" do
      doc = context.parse("<p>a <b>x</b> c</p>")
      ret = doc.at("//b").replace("<em>y</em>")
      expect(ret).to be_a(Moxml::NodeSet)
      expect(ret.map(&:name)).to eq(["em"])
      expect(ret.first.parent.name).to eq("p")
      expect(doc.root.children.map(&:name)).to eq(%w[text em text])
    end

    it "replaces a text node in place without misordering siblings" do
      doc = context.parse(
        '<root>Title <span class="abc">abc</span> title</root>',
      )
      doc.traverse do |e|
        next unless e.text?

        e.replace(e.text.upcase)
      end
      expect(doc.to_xml.strip).to eq(
        '<root>TITLE <span class="abc">ABC</span> TITLE</root>',
      )
    end

    it "replaces with several parsed nodes in order" do
      doc = context.parse("<p><b>x</b></p>")
      ret = doc.at("//b").replace("<i>1</i><u>2</u>")
      expect(ret.map(&:name)).to eq(%w[i u])
      expect(doc.root.element_children.map(&:name)).to eq(%w[i u])
    end

    it "returns the replacement node from a Node operand" do
      doc = context.parse("<p><b>x</b></p>")
      rep = doc.create_element("em")
      ret = doc.at("//b").replace(rep)
      expect(ret).to equal(rep)
    end

    it "returns the spliced nodes as a NodeSet from a NodeSet operand" do
      doc = context.parse("<p><b>x</b><i>y</i></p>")
      ret = doc.at("//b").replace(doc.xpath("//i"))
      expect(ret).to be_a(Moxml::NodeSet)
      expect(ret.map(&:name)).to eq(["i"])
    end
  end

  describe "Node#wrap (#720)" do
    it "wraps the receiver in the parsed markup and returns the receiver" do
      doc = context.parse("<p>a <b>x</b> c</p>")
      b = doc.at("//b")
      ret = b.wrap('<span class="w"/>')
      expect(ret).to equal(b)
      expect(b.parent.name).to eq("span")
      expect(b.parent["class"]).to eq("w")
      expect(doc.root.element_children.map(&:name)).to eq(["span"])
    end

    it "appends the receiver as the wrapper's last child" do
      doc = context.parse("<p><b>x</b></p>")
      b = doc.at("//b")
      b.wrap("<span>t</span>")
      children = b.parent.children.to_a
      expect(children.map(&:text)).to eq(["t", "x"])
    end
  end

  describe "remove_namespaces! (#717)" do
    let(:xml) do
      '<root xmlns="urn:d" xmlns:p="urn:p">' \
        '<p:a x="1" p:y="2"><b>t</b></p:a></root>'
    end

    it "strips declarations and prefixes so bare-name queries work" do
      doc = context.parse(xml)
      expect(doc.remove_namespaces!).to equal(doc)
      expect(doc.xpath("//a").size).to eq(1)
      expect(doc.xpath("//b").size).to eq(1)
      a = doc.xpath("//a").first
      expect(a.namespace).to be_nil
      expect(a.attr("y")).to eq("2")
      expect(doc.root.namespace).to be_nil
      expect(doc.root.declared_namespaces).to be_empty
      expect(doc.to_xml).not_to include("xmlns")
    end
  end

  describe "Moxml::DocumentFragment (#715)" do
    let(:frag) do
      Moxml::DocumentFragment.parse(
        "<p>a</p><p>b <em>c</em></p>",
      )
    end

    it "exposes children and enumerates them" do
      expect(frag.children.map(&:name)).to eq(%w[p p])
      expect(frag.map(&:name)).to eq(%w[p p])
      expect(frag.size).to eq(2)
    end

    it "evaluates xpath over the fragment context" do
      expect(frag.xpath(".//em").map(&:text)).to eq(["c"])
      expect(frag.xpath(".//text()").map(&:text)).to eq(["a", "b ", "c"])
    end

    it "evaluates css and at_css" do
      expect(frag.css("em").map(&:text)).to eq(["c"])
      expect(frag.at_css("em").text).to eq("c")
    end

    it "serializes with to_xml and yields text with to_str" do
      expect(frag.to_xml).to eq("<p>a</p><p>b <em>c</em></p>")
      expect(frag.to_str).to eq("ab c")
      expect(frag.text).to eq("ab c")
    end

    it "traverses the fragment and its nodes" do
      seen = []
      frag.traverse do |n|
        seen << (n.equal?(frag) ? "fragment" : n.name)
      end
      expect(seen.first).to eq("fragment")
      expect(seen).to include("p", "em")
    end

    it "answers the document-fragment name" do
      expect(frag.name).to eq("#document-fragment")
    end

    it "accepts writes through add_child" do
      empty = Moxml::DocumentFragment.parse("")
      empty.add_child("<x/>")
      expect(empty.to_xml).to eq("<x></x>")
    end

    it "parses through the context" do
      frag2 = context.parse_document_fragment("<a/>")
      expect(frag2).to be_a(Moxml::DocumentFragment)
      expect(frag2.children.map(&:name)).to eq(["a"])
    end
  end
end
