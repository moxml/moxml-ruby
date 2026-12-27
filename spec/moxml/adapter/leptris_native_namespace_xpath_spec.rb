# frozen_string_literal: true

require "spec_helper"

# Namespace-bound queries ride the native engine: the engine resolves
# prefixed name tests through the binding hash passed to the eval seam
# (XPath 1.0 §2.3), matching the Ruby engine for name, wildcard,
# predicate and union tests. 348b3f54 (October 2026) had routed every
# namespace-bound query to the Ruby engine because the engine then
# answered "m:*" for every namespace; that gate cost metanorma's
# per-formula ".//m:mn" and "//m:math" queries (the MathML binding is
# passed to every one) the native engine.
#
# The Ruby engine's compile cache is keyed by AST identity: engine_xpath
# parsed a fresh AST per call, so a repeated expression compiled every
# time. It now parses through Parser.parse_with_cache.
RSpec.describe "leptris native namespace-bound xpath" do
  let(:ctx) { Moxml.new(:leptris) }
  let(:doc) do
    ctx.parse(<<~XML)
      <r xmlns="urn:root" xmlns:m="urn:mathml" xmlns:o="urn:other">
        <a><m:math><m:mrow><m:mn>1</m:mn></m:mrow></m:math></a>
        <b><o:mn>2</o:mn></b>
      </r>
    XML
  end
  let(:a) { doc.root.elements.first }
  let(:ns) { { "m" => "urn:mathml" } }

  it "routes a namespace-bound query to the native lane" do
    expect(a.adapter.native_xpath(a.native, ".//m:mn", ns)).not_to be_nil
  end

  it "matches prefixed name tests by the binding URI" do
    expect(a.xpath(".//m:mn", ns).map(&:text)).to eq(["1"])
    expect(a.xpath(".//m:mn", "m" => "urn:other")).to be_empty
  end

  it "matches prefixed wildcard tests only in the bound namespace" do
    expect(a.xpath(".//m:*", ns).map(&:name)).to eq(%w[math mrow mn])
    expect(a.xpath(".//m:*", "m" => "urn:other")).to be_empty
  end

  it "keeps document-context prefixed queries native" do
    expect(doc.xpath("//m:mn", ns).map(&:text)).to eq(["1"])
  end

  it "hits the compile cache across Ruby-engine calls" do
    expr = "(//a)[1]"
    doc.xpath(expr)
    size = Moxml::XPath::Compiler::CACHE.size
    3.times { doc.xpath(expr) }
    expect(Moxml::XPath::Compiler::CACHE.size).to eq(size)
  end

  describe "the reserved xmlns prefix" do
    it "binds xmlns to the root default namespace and rides native" do
      expect(doc.adapter.native_xpath(doc.native, "//xmlns:a", {})).not_to be_nil
      expect(doc.xpath("//xmlns:a").map(&:name)).to eq(["a"])
      expect(doc.xpath("//xmlns:*").map(&:name)).to eq(%w[r a b])
    end

    it "keeps a document without a default namespace on the Ruby engine" do
      plain = ctx.parse("<r><a/></r>")
      expect(plain.adapter.native_xpath(plain.native, "//xmlns:a", {})).to be_nil
      expect(plain.xpath("//xmlns:a")).to be_empty
    end
  end
end
