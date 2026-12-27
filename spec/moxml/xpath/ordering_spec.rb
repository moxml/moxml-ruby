# frozen_string_literal: true

require "spec_helper"

# A result of INDEX_THRESHOLD nodes or more is put in document order
# through a position index of the whole document. The index is the
# document's, memoized on the context's children generation: a consumer
# that queries each of thousands of subtrees (metanorma's math cleanup over
# a formula-heavy standard) paid one whole-document traverse per query.
RSpec.describe "XPath result ordering" do
  let(:ctx) { Moxml.new(:leptris) }
  let(:xml) { "<r>#{(1..40).map { |i| "<s id=\"s#{i}\"><mi id=\"m#{i}\">x</mi></s>" }.join}</r>" }
  let(:doc) { ctx.parse(xml) }

  it "orders a wide result in document order" do
    expect(doc.xpath("//mi").map { |n| n["id"] }).to eq((1..40).map { |i| "m#{i}" })
  end

  it "treats an xpath result as already document-ordered" do
    # The adapter's xpath results are document-ordered; a consumer that
    # normalises defensively (relaton prepends document_order to every
    # Node#xpath result) must not pay a whole-document index rebuild
    # after every tree mutation.
    result = doc.xpath("//mi")
    expect(result.document_order).to equal(result)
    doc.at("//s[@id = 's1']").prepend_child(doc.create_element("mi"))
    fresh = doc.xpath("//mi")
    expect(fresh.document_order).to equal(fresh)
  end

  it "reuses the document position index between mutations" do
    doc.xpath("//mi")
    index = doc.context.document_position_index(doc)
    expect(index).to be_a(Hash)
    3.times { doc.xpath("//mi") }
    doc.xpath("//s")
    expect(doc.context.document_position_index(doc)).to equal(index)
    doc.at("//s[@id = 's1']").prepend_child(doc.create_element("mi"))
    expect(doc.context.document_position_index(doc)).not_to equal(index)
  end

  it "re-indexes after a mutation and places the new node in document order" do
    expect(doc.xpath("//mi").map { |n| n["id"] }).to eq((1..40).map { |i| "m#{i}" })
    first = doc.at("//s[@id = 's1']")
    added = doc.create_element("mi")
    added["id"] = "m0"
    first.prepend_child(added)
    expect(doc.xpath("//mi").map { |n| n["id"] })
      .to eq(["m0"] + (1..40).map { |i| "m#{i}" })
  end

  it "re-indexes when a node is removed" do
    doc.at("//s[@id = 's2']/mi").remove
    expect(doc.xpath("//mi").map { |n| n["id"] })
      .to eq((1..40).map { |i| "m#{i}" }.reject { |id| id == "m2" })
  end

  it "orders small results by the sibling chain (text and elements interleaved)" do
    d = ctx.parse("<r>a<b id=\"b1\"/>c<i id=\"i1\"/>d</r>")
    mixed = d.root.xpath("./b | ./i | ./text()")
    expect(mixed.map { |n| n.element? ? n["id"] : n.text }).to eq(["a", "b1", "c", "i1", "d"])
  end

  it "orders a small result inside a wide sibling list" do
    wide = ctx.parse("<r>#{(1..300).map { |i| "<s id=\"s#{i}\"/>" }.join}</r>")
    picked = wide.root.xpath("./s[@id = 's299'] | ./s[@id = 's5'] | ./s[@id = 's150']")
    expect(picked.map { |n| n["id"] }).to eq(%w[s5 s150 s299])
  end

  it "still orders a detached subtree without a document index" do
    root = doc.root
    root.remove
    expect(root.xpath("./s/mi").map { |n| n["id"] })
      .to eq((1..40).map { |i| "m#{i}" })
  end
end
