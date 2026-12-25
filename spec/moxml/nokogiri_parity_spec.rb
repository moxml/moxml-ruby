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

    it "answers the owner document on an XPath attribute result" do
      expect(context.parse('<a b="1"/>').at("//a/@b").document).to be_a(Moxml::Document)
    end

    it "answers xml? only on document nodes" do
      doc = context.parse("<a/>")
      expect(doc.xml?).to be(true)
      expect(doc.root.xml?).to be(false)
    end

    it "allows ignored bracket attribute access on documents" do
      doc = context.parse("<a/>")
      expect(doc["missing"]).to be_nil
      expect { doc["type"] = "presentation" }.not_to raise_error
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
        e.replace(e.text.upcase) if e.text?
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

  describe "Node#after / #before (#731)" do
    it "inserts the markup and returns self" do
      doc = context.parse("<r><a/></r>")
      a = doc.at("//a")

      expect(a.after("<b/>")).to equal(a)
      expect(a.before("<c/>")).to equal(a)
      expect(doc.root.element_children.map(&:name)).to eq(%w[c a b])
    end

    it "keeps add_next_sibling / add_previous_sibling returning a NodeSet" do
      doc = context.parse("<r><a/></r>")
      a = doc.at("//a")

      expect(a.add_next_sibling("<b/>")).to be_a(Moxml::NodeSet)
      expect(a.add_previous_sibling("<c/>")).to be_a(Moxml::NodeSet)
    end
  end

  describe "Node#swap and #attribute_with_ns (#732)" do
    it "swap replaces the node and returns self" do
      doc = context.parse("<r><a/><b/></r>")
      a = doc.at("//a")

      expect(a.swap("<x/>")).to equal(a)
      expect(doc.root.element_children.map(&:name)).to eq(%w[x b])
      expect(a.parent).to be_nil
    end

    it "swap accepts a Node operand" do
      doc = context.parse("<r><a/><b/></r>")
      a = doc.at("//a")
      replacement = doc.create_element("x")

      expect(a.swap(replacement)).to equal(a)
      expect(doc.root.element_children.map(&:name)).to eq(%w[x b])
    end

    it "finds attributes by local name and namespace URI" do
      doc = context.parse(
        '<r xml:lang="en" xmlns:x="urn:x" x:foo="bar" id="7"><a>t</a></r>',
      )
      root = doc.root

      expect(root.attribute_with_ns("lang", "http://www.w3.org/XML/1998/namespace").value)
        .to eq("en")
      expect(root.attribute_with_ns("foo", "urn:x").value).to eq("bar")
      expect(root.attribute_with_ns("id", nil).value).to eq("7")
      expect(root.attribute_with_ns("lang", nil)).to be_nil
      expect(root.attribute_with_ns("missing", "urn:x")).to be_nil
      expect(doc.at("//a").children.first.attribute_with_ns("id", nil))
        .to be_nil
    end
  end

  describe "Node#to_xml encoding (#733)" do
    it "emits decimal numeric references for US-ASCII" do
      doc = context.parse("<r/>")

      out = doc.create_text("é").to_xml(encoding: "US-ASCII")
      expect(out).to eq("&#233;")
      expect(out.encoding).to eq(Encoding::US_ASCII)
    end

    it "does not mutate text content on repeated encoded serialization" do
      ctx = Moxml.new(:leptris)
      text = ctx.parse("<r/>").create_text("é")

      expect(text.to_xml(encoding: "US-ASCII")).to eq("&#233;")
      expect(text.to_xml(encoding: "US-ASCII")).to eq("&#233;")
    end

    it "applies the requested encoding across adapters" do
      Moxml::Adapter::AVAILABLE_ADAPTERS.each do |adapter_name|
        doc = Moxml.new(adapter_name).parse('<r a="é">café 日本</r>')

        ascii = doc.root.to_xml(encoding: "US-ASCII")
        expect(ascii.encoding).to eq(Encoding::US_ASCII)
        expect(ascii).to eq(
          '<r a="&#233;">caf&#233; &#26085;&#26412;</r>',
        ), adapter_name.to_s

        latin1 = doc.root.to_xml(encoding: "ISO-8859-1")
        expect(latin1.encoding).to eq(Encoding::ISO_8859_1)
        expect(latin1.valid_encoding?).to be(true)
        expect(latin1.bytes).to include(0xE9)
        expect(latin1).to include("&#26085;&#26412;")

        utf8 = doc.root.to_xml(encoding: "UTF-8")
        expect(utf8).to include("café 日本")
      end
    end
  end

  describe "Nokogiri surface aliases (#780)" do
    it "prepends a node ahead of the first child and returns it" do
      doc = context.parse("<r><b/></r>")
      node = doc.create_element("a")

      expect(doc.root.prepend_child(node)).to equal(node)
      expect(doc.root.element_children.map(&:name)).to eq(%w[a b])
    end

    it "prepends markup and returns the inserted nodes" do
      doc = context.parse("<r><b/></r>")
      inserted = doc.root.prepend_child("<a/><c/>")

      expect(inserted).to be_a(Moxml::NodeSet)
      expect(doc.root.element_children.map(&:name)).to eq(%w[a c b])
    end

    it "aliases create_text_node to create_text" do
      doc = context.parse("<r/>")
      text = doc.create_text_node("hello")

      expect(text).to be_a(Moxml::Text)
      expect(text.text).to eq("hello")
    end

    it "aliases unlink to remove and returns self" do
      doc = context.parse("<r><a/><b/></r>")
      node = doc.root.element_children.first

      expect(node.unlink).to equal(node)
      expect(doc.root.element_children.map(&:name)).to eq(%w[b])
    end

    it "aliases inner_html and inner_html= to inner_xml" do
      doc = context.parse("<r><a>x</a></r>")

      expect(doc.root.inner_html).to eq("<a>x</a>")
      doc.root.inner_html = "<b/>"
      expect(doc.root.inner_html).to eq("<b/>")
    end

    it "serializes fragment empty elements self-closing by default" do
      builder = Moxml.fragment(:leptris)
      builder.build(&:br)

      expect(builder.to_xml).to eq("<br/>")
      expect(builder.to_xml(expand_empty: true)).to eq("<br></br>")
    end
  end
end
