# frozen_string_literal: true

require "spec_helper"

# moxml-ruby#860: Element#attributes takes the adapter's wrapped fast
# lane (fresh SnapshotAttribute rows wrapped directly), so the wrapper
# set must keep the attribute contract: typed wrappers, parent links,
# bracket lookup, and mutation invalidation.
RSpec.describe "Element#attributes wrapped fast lane" do
  let(:ctx) { Moxml.new(:leptris) }
  let(:doc) { ctx.parse(%(<r a="1" b="2"/>)) }

  it "wraps the packet rows as Attribute wrappers parented to the element" do
    attrs = doc.root.attributes
    expect(attrs.map(&:class).uniq).to eq([Moxml::Wrappers::Attribute])
    expect(attrs.map(&:name)).to eq(%w[a b])
    expect(attrs.map { |a| a.parent_node.name }).to eq(%w[r r])
    expect(attrs["a"].value).to eq("1")
  end

  it "keeps mutation invalidation" do
    expect(doc.root.attributes.map(&:name)).to eq(%w[a b])
    doc.root["c"] = "3"
    expect(doc.root.attributes.map(&:name)).to eq(%w[a b c])
    expect(doc.root.attributes.to_a.map(&:value)).to eq(%w[1 2 3])
  end
end
