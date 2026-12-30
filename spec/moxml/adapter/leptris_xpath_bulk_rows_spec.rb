# frozen_string_literal: true

begin
  require "leptris"
rescue LoadError
  # Leptris gem not available - skip all specs in this file
  return
end

require "moxml/adapter/leptris"

# leptris-ruby#529: the multi-result native XPath lane routes through
# Document#xpath_result_rows_bulk when the binding answers it — the
# whole node-set in ONE C crossing instead of one crossing per row.
# The rows keep the eager lane's contract (registered wrapper
# klasses, ResultAttr/ResultText synthetic rows, scalar pass-through
# on non-node-set results), so every consumer-visible shape is
# unchanged; what pins here is the routing gate and those shapes.
RSpec.describe "leptris xpath bulk rows routing" do
  let(:ctx) { Moxml.new(:leptris) }
  let(:doc) do
    ctx.parse(<<~XML)
      <root>
        <item id="1">alpha</item>
        <item id="2">beta</item>
        <!-- note -->
      </root>
    XML
  end

  it "arms the gate on the current binding" do
    skip "requires the leptris native layer (the bulk XPath lane)" unless
      Moxml::Adapter::Leptris::NATIVE_READ_LAYER

    expect(Leptris::XML::Native.respond_to?(:xpath_result_rows_bulk)).to be(true)
    expect(Leptris::XML::Document.method_defined?(:xpath_result_rows_bulk)).to be(true)
    expect(Moxml::Adapter::Leptris::BULK_XPATH_ROWS).to be(true)
  end

  it "answers multi-result queries with wrapped natives in order" do
    set = doc.xpath("//item")
    expect(set).to be_a(Moxml::NodeSet)
    expect(set.size).to eq(2)
    expect(set.map(&:name)).to eq(%w[item item])
    expect(set.map(&:text)).to eq(%w[alpha beta])
    expect(set.first).to be_a(Moxml::Element)
  end

  it "keeps attribute rows as Attribute wrappers" do
    attrs = doc.xpath("//item/@id")
    expect(attrs.map(&:name)).to eq(%w[id id])
    expect(attrs.map(&:value)).to eq(%w[1 2])
    expect(attrs.first).to be_a(Moxml::Attribute)
  end

  it "keeps mixed element and comment rows in document order" do
    set = doc.xpath("/root/node()").grep_v(Moxml::Text)
    expect(set.map { |n| n.is_a?(Moxml::Comment) ? :comment : n.name.to_sym })
      .to eq(%i[item item comment])
  end

  it "passes scalars through unwrapped" do
    expect(doc.xpath("count(//item)")).to eq(2.0)
    expect(doc.xpath("string(//item)")).to eq("alpha")
    expect(doc.xpath("//item[@id='9']")).to be_a(Moxml::NodeSet)
    expect(doc.xpath("//item[@id='9']").empty?).to be(true)
  end

  it "resolves one address to one Ruby object across queries" do
    first = doc.xpath("//item").first
    again = doc.xpath("//item").first
    expect(again).to be(first)
  end

  # leptris-ruby#527: the count row is one evaluation plus a size
  # read — it must not pay the per-row mint.
  describe "row materialization is deferred" do
    def bulk_calls(&block)
      calls = 0
      tp = TracePoint.new(:c_call) do |t|
        calls += 1 if t.method_id == :xpath_result_rows_bulk
      end
      tp.enable(&block)
      calls
    end

    it "answers size without minting rows, minting on first iteration" do
      skip "requires the leptris native layer (the bulk XPath lane)" unless
        Moxml::Adapter::Leptris::NATIVE_READ_LAYER

      set = nil
      expect(bulk_calls { set = doc.xpath("//item") }).to eq(0)
      expect(bulk_calls { set.size }).to eq(0)
      expect(bulk_calls { set.empty? }).to eq(0)
      expect(bulk_calls { set.to_a }).to eq(1)
      expect(set.map(&:name)).to eq(%w[item item])
    end

    it "keeps row identity and order through the deferred mint" do
      set = doc.xpath("//item")
      expect(set.map(&:text)).to eq(%w[alpha beta])
      expect(set.first).to be(doc.xpath("//item").first)
    end
  end

  # leptris-ruby#808: the all-identity bulk result carries the binding's
  # BulkIdentityRows certificate. NodeSet keys its prewrapped row path on
  # it (and skips adoption outright when no parent wrapper is attached),
  # so the iterate-every-result lane pays no per-row re-wrap.
  describe "born-primed identity rows" do
    def bulk_result(expr)
      doc.adapter.xpath(doc.native, expr, {}, context: doc.context)
    end

    it "marks an all-identity bulk result and serves its canonical rows" do
      skip "requires the leptris native layer (the bulk XPath lane)" unless
        Moxml::Adapter::Leptris::NATIVE_READ_LAYER

      lazy = bulk_result("//item")
      expect(lazy).to be_a(Moxml::LazyBulkRows)
      expect(lazy.bulk_identity_rows?).to be(true)

      set = doc.xpath("//item")
      rows = set.to_a
      expect(rows).to all(be_a(Moxml::Element))
      expect(rows.map(&:text)).to eq(%w[alpha beta])
      # Every access hands back the engine-minted canonical wrapper — no
      # shell re-wrap and no identity change across visits or queries.
      expect(set.first).to equal(rows[0])
      expect(set[1]).to equal(rows[1])
      expect(set.map(&:object_id)).to eq(rows.map(&:object_id))
      expect(doc.xpath("//item").to_a[0]).to equal(rows[0])
    end

    it "keeps to_a isolated from the set's rows" do
      skip "requires the leptris native layer (the bulk XPath lane)" unless
        Moxml::Adapter::Leptris::NATIVE_READ_LAYER

      set = doc.xpath("//item")
      arr = set.to_a
      arr.clear
      expect(set.to_a.size).to eq(2)
      expect(set.first.text).to eq("alpha")
    end

    it "retires the identity path when a wrapper is pushed" do
      skip "requires the leptris native layer (the bulk XPath lane)" unless
        Moxml::Adapter::Leptris::NATIVE_READ_LAYER

      set = doc.xpath("//item")
      attr = doc.root.elements.first.attributes.first
      expect(attr).to be_a(Moxml::Attribute)
      set << attr
      expect(set.to_a.last).to equal(attr)
      expect(set.to_a.size).to eq(3)
    end

    it "does not mark synthetic or mixed-row results" do
      skip "requires the leptris native layer (the bulk XPath lane)" unless
        Moxml::Adapter::Leptris::NATIVE_READ_LAYER

      attrs = bulk_result("//item/@id")
      expect(attrs.bulk_identity_rows?).to be(false)
      expect(attrs.to_a).to all(be_a(Leptris::XML::ResultAttr))
      expect(bulk_result("//item|//item/@id").bulk_identity_rows?).to be(false)

      wrapped = doc.xpath("//item/@id")
      expect(wrapped.map(&:value)).to eq(%w[1 2])
      expect(wrapped.map { |a| a.parent.name }).to eq(%w[item item])
      mixed = doc.xpath("//item|//item/@id")
      expect(mixed.map { |n| n.is_a?(Moxml::Attribute) ? n.value : n.text })
        .to eq(%w[alpha 1 beta 2])
    end
  end
end
