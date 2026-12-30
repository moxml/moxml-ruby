# frozen_string_literal: true

require "spec_helper"

# Per-context compiled XPath cache (moxml-ruby#921): the second query
# in a context reuses the cached compiled handle and gate verdicts
# instead of recompiling/re-gating, with no semantic change.
RSpec.describe "Leptris per-context XPath cache" do
  let(:ctx) { Moxml.new(:leptris) }
  let(:xml) do
    '<r xmlns="urn:p" xmlns:m="urn:m">' \
      '<i id="1">a</i><m:i id="2">b</m:i>' \
      "</r>"
  end

  before do
    skip "leptris not installed" unless Moxml::Adapter.available?(:leptris)
    skip "requires the leptris native layer" unless
      Moxml::Adapter::Leptris::NATIVE_READ_LAYER
  end

  it "caches one compiled entry per expression and context" do
    doc = ctx.parse(xml)
    expect(doc.xpath("//m:i", "m" => "urn:m").map(&:text)).to eq(["b"])

    cache = ctx.xpath_cache
    entry = cache.entries["//m:i"]
    expect(entry).not_to be_nil
    expect(entry[0]).to be_a(Leptris::XML::XPath)

    doc.xpath("//m:i", "m" => "urn:m")
    expect(cache.entries["//m:i"]).to equal(entry)

    other = Moxml.new(:leptris)
    other.parse(xml).xpath("//m:i", "m" => "urn:m")
    expect(other.xpath_cache).not_to equal(cache)
    expect(other.xpath_cache.entries["//m:i"][0])
      .not_to equal(entry[0])
  end

  it "routes at_xpath through the same context cache" do
    doc = ctx.parse(xml)
    expect(doc.at_xpath("//m:i", "m" => "urn:m").text).to eq("b")
    expect(ctx.xpath_cache.entries).to have_key("//m:i")
  end

  it "keeps namespace-bound results and attribute rows intact on repeat" do
    doc = ctx.parse(xml)
    first = doc.xpath("//m:i/@id", "m" => "urn:m")
    second = doc.xpath("//m:i/@id", "m" => "urn:m")

    expect(first.map(&:value)).to eq(["2"])
    expect(second.map(&:value)).to eq(["2"])
    expect(first.first).to be_a(Moxml::Attribute)
    expect(ctx.xpath_cache.entries).to have_key("//m:i/@id")
  end

  it "caches a compile failure as a Ruby-engine verdict" do
    doc = ctx.parse(xml)
    expect { doc.xpath("//[invalid") }.to raise_error(Moxml::XPath::SyntaxError)
    entry = ctx.xpath_cache.entries["//[invalid"]
    expect(entry).not_to be_nil
    expect(entry[0]).to be_nil
    expect { doc.xpath("//[invalid") }.to raise_error(Moxml::XPath::SyntaxError)
  end

  it "answers reverse-axis expressions in document order on repeats" do
    doc = ctx.parse("<r><a><b/><c/></a></r>")
    first = doc.xpath("//c/preceding-sibling::*").map(&:name)
    second = doc.xpath("//c/preceding-sibling::*").map(&:name)

    expect(first).to eq(["b"])
    expect(second).to eq(["b"])
    expect(ctx.xpath_cache.entries["//c/preceding-sibling::*"][2]).to be(true)
  end

  it "honors the rename stale-index guard across cached queries" do
    doc = ctx.parse("<r><a/></r>")
    expect(doc.xpath("//a").size).to eq(1)

    doc.root.children[0].name = "b"
    expect(doc.xpath("//a").size).to eq(0)
    expect(doc.xpath("//b").size).to eq(1)
  end

  it "resolves the reserved xmlns prefix through the cached entry" do
    doc = ctx.parse('<r xmlns="urn:p"><i>a</i></r>')
    expect(doc.xpath("//xmlns:i").map(&:text)).to eq(["a"])
    expect(doc.xpath("//xmlns:i").map(&:text)).to eq(["a"])
    expect(ctx.xpath_cache.entries).to have_key("//xmlns:i")
  end
end
