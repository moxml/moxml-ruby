# frozen_string_literal: true

require "spec_helper"

RSpec.describe "XPath 3.1 maps" do
  let(:doc) { Moxml.new.parse("<r><a id='1'/></r>") }

  def ev(expression)
    Moxml::XPath2.evaluate(doc, expression)
  end

  it "constructs maps with map { }" do
    map = ev('map { "a": 1, "b": (2, 3) }')
    expect(map).to be_a(Moxml::XPath2::Map)
    expect(map.size).to eq(2)
    expect(map.keys).to eq(%w[a b])
    expect(map["a"]).to eq(1)
    expect(map["b"]).to eq([2, 3])
    expect(map.to_h).to eq("a" => 1, "b" => [2, 3])
  end

  it "constructs empty maps" do
    map = ev("map {}")
    expect(map).to be_a(Moxml::XPath2::Map)
    expect(map.size).to eq(0)
    expect(ev("map:size(map {})")).to eq(0)
  end

  it "rejects duplicate keys" do
    expect { ev('map { "a": 1, "a": 2 }') }
      .to raise_error(Moxml::XPath::EvaluationError, /XQDY0137/)
    expect { ev("map { 1: 'x', 1.0: 'y' }") }
      .to raise_error(Moxml::XPath::EvaluationError, /XQDY0137/)
  end

  it "compares keys with XPath same-key semantics" do
    expect(ev('map:get(map { 1: "a" }, 1.0)')).to eq("a")
    expect(ev('map:get(map { xs:integer(1): "a" }, xs:decimal(1))')).to eq("a")
    expect(ev('map:contains(map { "a": 1 }, "a")')).to be(true)
    expect(ev('map:contains(map { "a": 1 }, "b")')).to be(false)
  end

  it "looks up entries with ?" do
    expect(ev('map { "a": 1 }?a')).to eq(1)
    expect(ev('map { "a": 1 }?b')).to be_nil
    expect(ev('map { 1: "one" }?1')).to eq("one")
    expect(ev('map { "a": 1, "b": 2 }?*')).to eq([1, 2])
    expect(ev('map { "a": 1, "b": 2 }?("a", "b")')).to eq([1, 2])
    expect(ev('let $m := map { "a": 1 } return $m?a')).to eq(1)
  end

  it "applies lookup over sequences of maps" do
    result = ev('(map { "a": 1 }, map { "a": 2 })?a')
    expect(result).to eq([1, 2])
  end

  it "supports the map: functions" do
    expect(ev('map:get(map { "a": 1 }, "a")')).to eq(1)
    expect(ev('map:get(map { "a": 1 }, "b")')).to be_nil
    expect(ev('map:keys(map { "a": 1, "b": 2 })')).to eq(%w[a b])
    expect(ev('map:size(map { "a": 1, "b": 2 })')).to eq(2)
    expect(ev('map:put(map { "a": 1 }, "b", 2)?b')).to eq(2)
    expect(ev('map:entry("k", 9)?k')).to eq(9)
    expect(ev('map:remove(map { "a": 1, "b": 2 }, "a")?b')).to eq(2)
  end

  it "keeps maps immutable" do
    expect(
      ev('let $m := map { "a": 1 }, $n := map:put($m, "b", 2) ' \
         "return (count($m?*), count($n?*))"),
    ).to eq([1, 2])
  end

  it "merges maps with duplicate policies" do
    expect(ev('map:size(map:merge((map { "a": 1 }, map { "b": 2 })))')).to eq(2)
    expect(
      ev('map:merge((map { "a": 1 }, map { "a": 2 }), map { "duplicates": "use-first" })?a'),
    ).to eq(1)
    expect(
      ev('map:merge((map { "a": 1 }, map { "a": 2 }), map { "duplicates": "use-last" })?a'),
    ).to eq(2)
    expect(
      ev('map:merge((map { "a": 1 }, map { "a": 2 }), map { "duplicates": "combine" })?a'),
    ).to eq([1, 2])
    expect do
      ev('map:merge((map { "a": 1 }, map { "a": 2 }), map { "duplicates": "reject" })')
    end.to raise_error(Moxml::XPath::EvaluationError, /FOJS0003/)
    expect do
      ev('map:merge((map { "a": 1 }), map { "duplicates": "nope" })')
    end.to raise_error(Moxml::XPath::EvaluationError, /FOJS0005/)
  end

  it "iterates entries with map:for-each" do
    result = ev(
      'map:for-each(map { "a": 1, "b": 2 }, ' \
      "function($k, $v) { $k || xs:string($v) })",
    )
    expect(result).to eq(%w[a1 b2])
  end

  it "supports dynamic calls on maps" do
    expect(ev('map { "a": 1 }("a")')).to eq(1)
    expect(ev('let $m := map { "a": 1 } return $m("a")')).to eq(1)
  end

  it "requires a map for map: functions" do
    expect { ev("map:get(1, 'a')") }
      .to raise_error(Moxml::XPath::EvaluationError, /XPTY0004/)
  end
end
