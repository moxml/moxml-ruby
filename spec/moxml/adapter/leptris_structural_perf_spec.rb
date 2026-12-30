# frozen_string_literal: true

require "spec_helper"

# Structural parity (moxml-ruby#921): lazy identity rows handed out by
# the engine walk with no per-node ivar table, NodeSet's identity-row
# fast lane, the build fast path, and the hot-text deopt when a clean
# document becomes entity-bearing.
RSpec.describe "Leptris structural traversal fast paths" do
  let(:ctx) { Moxml.new(:leptris) }

  # Bindings with the C hot children face (leptris 1.10.31+) memoize a
  # prewrapped NodeSet on the native slot instead of the lazy
  # IdentityRowSet; both lanes must answer the same structural contract.
  let(:c_hot_children) do
    defined?(Leptris::XML::Native) &&
      Leptris::XML::Native.respond_to?(:define_hot_children)
  end

  before do
    skip "leptris not installed" unless Moxml::Adapter.available?(:leptris)
    skip "requires the leptris native layer" unless
      Moxml::Adapter::Leptris::NATIVE_READ_LAYER
  end

  describe "lazy identity rows from children/elements" do
    it "serves unprimed rows whose contract answers without an ivar table" do
      doc = ctx.parse("<r><a id='1'>one</a><b>two</b></r>")
      rows = doc.root.children
      expect(rows).to be_a(Moxml::NodeSet)
      unless c_hot_children
        expect(rows).to be_a(Moxml::NodeSet::IdentityRowSet)
      end

      row = rows[0]
      expect(row.instance_variables).to be_empty
      expect(row.name).to eq("a")
      expect(row.text).to eq("one")
      expect(row.context).to equal(doc.context)
      expect(row.native_document).to equal(doc.native)
      expect(row.instance_variables).to be_empty
      expect(row["id"]).to eq("1")
    end

    it "hands out the same canonical row from each and indexed access" do
      doc = ctx.parse("<r><a/><b/></r>")
      rows = doc.root.children
      row = rows[0]

      seen = rows.map { |node| node }
      expect(seen[0]).to equal(row)
      expect(rows.first).to equal(row)
      expect(rows.last.name).to eq("b")
    end

    it "filters elements lazily and shares row identity with children" do
      doc = ctx.parse("<r><a/>text<b/></r>")
      elements = doc.root.elements
      expect(elements).to be_a(Moxml::NodeSet::IdentityRowSet)
      expect(elements.map(&:name)).to eq(%w[a b])

      children_rows = doc.root.children.to_a
      expect(elements[0]).to equal(children_rows[0])
      expect(elements[1]).to equal(children_rows[2])
    end

    it "hands out an ordered set that document_order leaves untouched" do
      doc = ctx.parse("<r><a/><b/></r>")
      set = doc.root.children
      expect(set.document_order).to equal(set)
    end

    it "keeps to_a isolated and copies on write so engine memos survive" do
      doc = ctx.parse("<r><a/><b/></r>")
      set = doc.root.children

      copy = set.to_a
      copy.clear
      expect(set.map(&:name)).to eq(%w[a b])

      extra = doc.create_element("extra")
      set << extra
      expect(set.map(&:name)).to eq(%w[a b extra])
      # The engine's cached child list was not mutated by the push.
      expect(doc.root.children.map(&:name)).to eq(%w[a b])
      expect(doc.root.children_read.map(&:name)).to eq(%w[a b])

      set.delete(set.first)
      expect(set.map(&:name)).to eq(%w[b extra])
      expect(doc.root.children.map(&:name)).to eq(%w[a b])
    end

    it "supports indexing ranges, slicing and set algebra" do
      doc = ctx.parse("<r><a/><b/><c/></r>")
      set = doc.root.children

      expect(set[1].name).to eq("b")
      expect(set[-1].name).to eq("c")
      expect(set[3]).to be_nil
      expect(set[0..1].map(&:name)).to eq(%w[a b])
      expect(set.uniq_by_native.map(&:name)).to eq(%w[a b c])
      expect((set & set).map(&:name)).to eq(%w[a b c])
      expect((set - set).to_a).to be_empty
      expect((set + set).map(&:name)).to eq(%w[a b c a b c])
      expect(set.reverse.map(&:name)).to eq(%w[c b a])
    end
  end

  describe "childless text writes" do
    it "keeps the wrapper identity of live nodes when no children are replaced" do
      doc = ctx.parse("<r><a/></r>")
      a = doc.root.children[0]
      expect(a.children).to be_empty

      a.content = "value"
      expect(a.text).to eq("value")
      expect(doc.root.children[0]).to equal(a)
    end

    it "still replaces children and invalidates stale wrappers when needed" do
      doc = ctx.parse("<r><p><a>old</a></p></r>")
      pnode = doc.root.children[0]
      old_child = pnode.children[0]

      pnode.content = "new"
      expect(pnode.text).to eq("new")
      expect(pnode.children.map(&:name)).to eq(["text"])
      expect(old_child.parent).to be_nil
    end
  end

  describe "build fast path" do
    it "returns a lazy identity row whose parent resolves through the adapter" do
      doc = ctx.create_document
      root = doc.add_element("catalog")
      record = root.add_element("record", "id" => "r1", "kind" => "k1")
      expect(record).to be_a(Moxml::Element)
      expect(record.instance_variables).to be_empty
      expect(record.name).to eq("record")
      expect(record["id"]).to eq("r1")
      expect(record.parent).to equal(root)
      expect(record.document.root).to equal(root)

      field = record.add_element("field", "name" => "f1")
      field.content = "value"
      expect(field.content).to eq("value")
      expect(record.children.map(&:name)).to eq(["field"])
    end
  end

  describe "entity-marker inheritance on a clean parsed document" do
    it "restores moved markers through text after the hot reader deopts" do
      hot_el = Moxml::Adapter::Leptris.hot_kind_classes&.first
      destination = ctx.parse("<root><slot/></root>")
      slot = destination.root.children[0]
      expect(slot.text).to eq("")

      source = ctx.parse("<r><a>x&nbsp;y</a></r>")
      slot.add_child(source.at_xpath("//a"))

      expect(slot.text).to include("&nbsp;")
      expect(slot.text).not_to include(Moxml::Entity::MARKER)
      if hot_el &&
          !(defined?(Leptris::XML::Native) &&
            Leptris::XML::Native.respond_to?(:define_hot_text))
        expect(hot_el.instance_methods(false)).not_to include(:text)
      end

      clean = ctx.parse("<root><a>plain</a></root>")
      expect(clean.root.children[0].text).to eq("plain")
    end
  end
end
