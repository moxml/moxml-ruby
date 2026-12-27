# frozen_string_literal: true

require "spec_helper"

# A fragment parsed for an element is born in the element's own document:
# attaching it is a same-document move, and no per-fragment document is
# adopted and retained (one retained Leptris document per children= was
# the large-document memory growth).
RSpec.describe "fragment parsing in the host document" do
  let(:ctx) { Moxml.new(:leptris) }
  let(:doc) { ctx.parse('<root xmlns="urn:x"/>') }

  # GC.start is asynchronous about finalizers: one cycle can leave a
  # collected wrapper's document until the next sweep. Run a couple of
  # cycles so the count reflects what is actually still reachable.
  def live_leptris_documents
    2.times { GC.start }
    ObjectSpace.each_object(Leptris::XML::Document).count
  end

  it "parses children= markup into the element's document" do
    el = doc.create_element("p")
    doc.root.add_child(el)
    el.children = "<b>x</b><i>y</i>"
    expect(doc.root.xpath("//xmlns:b", "xmlns" => "urn:x").map(&:text)).to eq(["x"])
    expect(el.children.map(&:name)).to eq(%w[b i])
  end

  it "does not accumulate documents across repeated fragment inserts" do
    insert = lambda do |i|
      el = doc.create_element("p")
      doc.root.add_child(el)
      el.children = "<b>#{i}</b>"
    end
    10.times { |i| insert.call(i) }
    after_ten = live_leptris_documents
    200.times { |i| insert.call(i) }
    # No growth: a fragment parse that created its own document would
    # add 200 here. The count may drop as earlier collected wrappers
    # settle, so the check is one-sided.
    expect(live_leptris_documents).to be <= after_ten
  end

  it "attaches append_xml nodes in the same document" do
    el = doc.create_element("p")
    doc.root.add_child(el)
    el.append_xml("<b>1</b><b>2</b>")
    expect(el.children.map(&:text)).to eq(%w[1 2])
  end

  it "resolves prefixed markup against the declarations it carries" do
    el = doc.create_element("p")
    doc.root.add_child(el)
    el.children = '<x:span xmlns:x="urn:y">t</x:span>'
    expect(el.children.first.namespace.href).to eq("urn:y")
    expect(el.children.first.text).to eq("t")
  end

  it "recovers an unbalanced fragment like Nokogiri's children=" do
    el = doc.create_element("p")
    doc.root.add_child(el)
    el.children = "<b>unclosed"
    expect(el.children.map(&:name)).to eq(%w[b])
  end

  it "still replaces the whole child list" do
    el = doc.create_element("p")
    doc.root.add_child(el)
    el.children = "<b>1</b><b>2</b>"
    el.children = "<i>3</i>"
    expect(el.children.map(&:name)).to eq(%w[i])
    expect(doc.root.xpath("//xmlns:b", "xmlns" => "urn:x")).to be_empty
  end

  it "reuses the document's entity marker key across fragment parses" do
    # The parse attaches its per-document key even without entity
    # markers; host_fragment_children reuses it. Minting a fresh key
    # (an OS urandom read) per fragment parse cost seconds on a
    # formula-heavy standard.
    parsed = ctx.parse("<r><a>x</a></r>")
    key = parsed.entity_marker_key
    expect(key).not_to be_nil
    3.times { |i| parsed.root.elements.first.children = "<b>#{i}</b>" }
    expect(parsed.entity_marker_key).to eq(key)
  end
end
