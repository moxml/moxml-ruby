# frozen_string_literal: true

require "spec_helper"

RSpec.describe Moxml::NodeSet do
  let(:context) { Moxml.new }
  let(:doc) { context.parse("<root><child/><child/><child/></root>") }

  describe "#length" do
    it "returns number of nodes" do
      nodes = doc.root.children
      expect(nodes.length).to eq(3)
    end
  end

  describe "#[]" do
    it "accesses nodes by index" do
      nodes = doc.root.children
      expect(nodes[0]).to be_a(Moxml::Element)
      expect(nodes[0].name).to eq("child")
    end
  end

  describe "#each" do
    it "iterates over nodes" do
      nodes = doc.root.children
      count = 0
      nodes.each { |_node| count += 1 }
      expect(count).to eq(3)
    end
  end

  describe "#empty?" do
    it "returns true when empty" do
      nodes = doc.create_element("empty").children
      expect(nodes).to be_empty
    end
  end

  describe "#document_order" do
    let(:context) { Moxml.new(:leptris) }

    it "preserves native identity across set operations with another XPath result" do
      doc = context.parse('<r xmlns="urn:x"><s><ol id="a"><li><ol id="b"/></li></ol></s></r>')
      section = doc.root.elements.first
      # Walking the tree first lets Leptris reuse in-place wrappers for XPath hits.
      section.traverse.to_a
      all = section.xpath(".//xmlns:ol")
      nested = section.xpath(".//xmlns:ol//xmlns:ol")
      # Plain XPath results are already ordered. Combine slices to force a sort.
      set = all[1..] + all[0..0]
      ordered = set.document_order

      expect(ordered.map { |node| node["id"] }).to eq(%w[a b])
      expect((ordered - nested).map { |node| node["id"] }).to eq(["a"])
      expect(ordered - nested).to eq(set - nested)
      expect(ordered & nested).to eq(nested)
      expect(ordered | nested).to eq(all)
    end

    it "keeps attribute wrappers with their owners when reordering" do
      doc = context.parse('<r><a id="1"/><b id="2"/></r>')
      first, second = doc.root.elements.map { |node| node.attributes.first }
      set = described_class.new([], context)
      set << second << first

      ordered = set.document_order
      expect(ordered.first).to equal(first)
      expect(ordered.last).to equal(second)
      expect(ordered.map { |attr| attr.parent.name }).to eq(%w[a b])
    end
  end

  describe "public surface (issue #26)" do
    it "exposes raw natives only through native_nodes" do
      children = doc.root.children
      expect(children.native_nodes).not_to include(a_kind_of(Moxml::Node))
      expect(children).not_to respond_to(:nodes)
    end

    it "wraps through the Enumerable surface" do
      expect(doc.root.children.map { |c| c.is_a?(Moxml::Element) }.uniq).to eq([true])
    end
  end

  describe "prewrapped adoption fast path (leptris)" do
    let(:leptris_ctx) { Moxml.new(:leptris) }

    it "handles repeated each, early break, indexed reads, to_a isolation, and push" do
      doc = leptris_ctx.parse("<r><a/><b/><c/></r>")
      set = doc.root.elements

      # Early break must not mark unvisited rows adopted
      seen = []
      set.each do |node|
        seen << node.name
        break if node.name == "a"
      end
      expect(seen).to eq(["a"])
      expect(set[2].name).to eq("c")
      expect(set[-1].name).to eq("c")

      # Full pass activates the adoption fast path; repeated passes match
      expect(set.map(&:name)).to eq(%w[a b c])
      expect(set.map(&:name)).to eq(%w[a b c])
      expect(set.first.name).to eq("a")
      expect(set.last.name).to eq("c")

      # to_a returns an isolated copy (caller mutation must not corrupt the set)
      arr = set.to_a
      arr.clear
      expect(set.to_a.map(&:name)).to eq(%w[a b c])

      # Push retires the prewrapped fast path cleanly
      extra = doc.create_element("d")
      set << extra
      expect(set.map(&:name)).to eq(%w[a b c d])
    end

    it "adopts a C-mint child under a plain wrapper parent" do
      # elements/children pass the calling wrapper as the set's parent;
      # when that wrapper is a plain Wrappers::Element (an xpath row),
      # the C-mint child still inherits the document state from it.
      doc = leptris_ctx.parse("<r><a><b>x</b></a></r>")
      child = doc.root.elements[0].elements[0]
      plain = Moxml::Wrappers::Element.new(child.native, leptris_ctx)
      set = described_class.new([child], leptris_ctx, plain, prewrapped: true)
      expect(set[0].name).to eq("b")
      expect(set[0].parent_node).to equal(plain)
    end

    it "inherits keep-entity-refs state down a prewrapped walk" do
      # The document-level keep-entity-refs verdict rides the stamp
      # handed parent -> child during adoption (leptris-ruby#808):
      # a nested child must still take the split path and expose its
      # EntityReference rows.
      keep = Moxml.new(:leptris) { |c| c.entity_mode = :keep }
      doc = keep.parse(
        '<!DOCTYPE root [<!ENTITY nbsp "&#160;">]><root><a><b>x&nbsp;y</b></a></root>',
      )
      b = doc.root.children.to_a.first.children.to_a.first
      kids = b.children.to_a
      expect(kids.map(&:node_type)).to eq(%i[text entity_reference text])
      expect(kids[1].name).to eq("nbsp")
      expect(kids.map(&:text)).to eq(["x", "", "y"])
    end

    it "resolves keep-entity-refs state itself under a plain wrapper parent" do
      keep = Moxml.new(:leptris) { |c| c.entity_mode = :keep }
      doc = keep.parse(
        '<!DOCTYPE root [<!ENTITY nbsp "&#160;">]><root><a><b>x&nbsp;y</b></a></root>',
      )
      b = doc.root.children.to_a.first.children.to_a.first
      plain = Moxml::Wrappers::Element.new(b.native, keep)
      set = described_class.new([b], keep, plain, prewrapped: true)
      kids = set[0].children.to_a
      expect(kids.map(&:node_type)).to eq(%i[text entity_reference text])
    end
  end

  describe "Nokogiri query helpers (#713)" do
    let(:doc) do
      context.parse(
        '<a><b id="1"><c/></b><b id="2"><c/><c/></b></a>',
      )
    end
    let(:set) { doc.xpath("//b") }

    it "merges xpath results over every node in set order" do
      found = set.xpath(".//c")
      expect(found).to be_a(described_class)
      expect(found.size).to eq(3)
      expect(found.map { |n| n.parent["id"] }).to eq(%w[1 2 2])
    end

    it "answers at with the first match and numeric indexing" do
      expect(set.at(".//c").parent["id"]).to eq("1")
      expect(set.at(1)["id"]).to eq("2")
      expect(set.at(".//missing")).to be_nil
    end

    it "answers search like xpath" do
      expect(set.search(".//c").size).to eq(3)
    end

    it "answers css and at_css" do
      expect(set.css("c").size).to eq(3)
      expect(set.at_css("c").parent["id"]).to eq("1")
    end

    it "concatenates children in set order" do
      expect(set.children.map(&:name)).to eq(%w[c c c])
    end

    it "answers document from the first node" do
      expect(set.document).to be_a(Moxml::Document)
      expect(set.document).to eq(doc)
    end

    it "answers reverse as a NodeSet in reverse order" do
      reversed = set.reverse
      expect(reversed).to be_a(described_class)
      expect(reversed.map { |n| n["id"] }).to eq(%w[2 1])
      expect(set.map { |n| n["id"] }).to eq(%w[1 2])
    end

    it "raises for a scalar expression" do
      expect { set.xpath("count(.//c)") }.to raise_error(ArgumentError)
    end
  end
end
