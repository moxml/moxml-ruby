# frozen_string_literal: true

require "spec_helper"

# Formula-heavy regression for the PDF Reference profile (moxml-ruby#970):
# a 1,642-formula document is mutated 10 times, each mutation followed by a
# reference-engine (attribute-context) XPath and #document_order. Selective
# results take the ordered/ancestry path, so no whole-document position index
# is rebuilt after the mutations.
RSpec.describe "formula-heavy XPath cache and position index" do
  let(:ctx) { Moxml.new(:leptris) }
  let(:count) { 1642 }
  let(:mutations) { 10 }
  let(:xml) do
    body = (1..count).map do |i|
      %(<m:math id="f#{i}"><m:mn>#{i}</m:mn></m:math>)
    end.join
    %(<r xmlns:m="urn:mathml">#{body}</r>)
  end

  it "avoids whole-document position index rebuilds across formula mutations" do
    doc = ctx.parse(xml)
    first = doc.root.elements.first
    attribute = first.attributes.first
    expect(attribute).not_to be_nil

    doc.root.elements.to_a.first(mutations).each do |formula|
      formula.prepend_child(doc.create_element("step"))
      result = attribute.xpath("//m:math[position() <= 17]", "m" => "urn:mathml")
      expect(result.document_order).to equal(result)
    end

    expect(doc.context.position_index_rebuilds).to eq(0)
    expect(doc.xpath("count(//m:math)", "m" => "urn:mathml")).to eq(count)
  end
end
