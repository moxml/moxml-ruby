# frozen_string_literal: true

require "spec_helper"

# moxml#863: on a parse_html document the xpath result carries the
# binding wrapper while the parent's children are native-layer wrappers
# — the sibling index must compare node identity (adapter.same_node?),
# not the Ruby wrapper object (native.equal? missed, so the first
# predicate match lost its preceding siblings).
RSpec.describe "Node#preceding_siblings / #following_siblings" do
  let(:html) do
    '<html><body><p>1</p><p class="c">2</p><p class="c">3</p></body></html>'
  end
  let(:doc) { Moxml.new.parse_html(html) }

  it "keeps the first predicate match before a preceding-sibling test" do
    query = "//p[@class='c'][preceding-sibling::p]"
    expect(doc.xpath(query).map(&:text)).to eq(%w[2 3])
    expect(doc.xpath("//p[preceding-sibling::p]").map(&:text)).to eq(%w[2 3])
  end

  it "answers following_siblings across the wrapper layers" do
    query = "//p[@class='c'][following-sibling::p]"
    expect(doc.xpath(query).map(&:text)).to eq(%w[2])
  end

  it "answers preceding_siblings directly on an xpath result node" do
    node = doc.xpath("//p[@class='c']").last
    expect(node.preceding_siblings.map(&:text)).to eq(%w[1 2])
  end
end
