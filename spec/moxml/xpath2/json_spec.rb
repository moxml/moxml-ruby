# frozen_string_literal: true

require "spec_helper"

RSpec.describe "XPath 3.1 JSON functions" do
  let(:doc) { Moxml.new.parse("<r/>") }

  def ev(expression)
    Moxml::XPath2.evaluate(doc, expression)
  end

  it "parses JSON objects into maps" do
    map = ev(%q{parse-json('{"a": 1, "b": "x", "c": true}')})
    expect(map).to be_a(Moxml::XPath2::Map)
    expect(map["a"]).to eq(1.0)
    expect(map["b"]).to eq("x")
    expect(map["c"]).to be(true)
  end

  it "parses JSON arrays into arrays" do
    array = ev("parse-json('[1, 2, 3]')")
    expect(array).to be_a(Moxml::XPath2::ArrayValue)
    expect(array.to_a).to eq([1.0, 2.0, 3.0])
  end

  it "parses nested structures and looks entries up" do
    json = %q{parse-json('{"a": [1, {"b": "x"}], "n": null}')}
    expect(ev("#{json}?a?2?b")).to eq("x")
    expect(ev("#{json}?a?1")).to eq(1.0)
    expect(ev("#{json}?n")).to be_nil
    expect(ev("empty(#{json}?n)")).to be(true)
    expect(ev("#{json}?n instance of empty-sequence()")).to be(true)
  end

  it "maps JSON numbers to xs:double" do
    expect(ev("parse-json('42') instance of xs:double")).to be(true)
    expect(ev("parse-json('42')")).to eq(42.0)
    expect(ev("parse-json('1.5')")).to eq(1.5)
  end

  it "maps JSON null to the empty sequence" do
    expect(ev("parse-json('null')")).to be_nil
  end

  it "maps JSON booleans and strings" do
    expect(ev("parse-json('true')")).to be(true)
    expect(ev("parse-json('false')")).to be(false)
    expect(ev(%q{parse-json('"hello"')})).to eq("hello")
  end

  it "parses JSON arrays of nulls as arrays of empty members" do
    array = ev("parse-json('[null, 1]')")
    expect(array.size).to eq(2)
    expect(array[1]).to be_nil
    expect(array[2]).to eq(1.0)
  end

  it "raises FOJS0001 for invalid JSON" do
    expect { ev("parse-json('{')") }
      .to raise_error(Moxml::XPath::EvaluationError, /FOJS0001/)
    expect { ev("parse-json('')") }
      .to raise_error(Moxml::XPath::EvaluationError, /FOJS0001/)
  end

  it "integrates with map and array functions" do
    expect(ev("map:size(parse-json('{\"a\": 1, \"b\": 2}'))")).to eq(2)
    expect(ev("array:size(parse-json('[1, 2, 3]'))")).to eq(3)
    expect(ev("map:keys(parse-json('{\"a\": 1, \"b\": 2}'))")).to eq(%w[a b])
    expect(ev("parse-json('{\"a\": 1, \"b\": 2}')?*")).to eq([1.0, 2.0])
  end

  it "accepts the optional options argument" do
    expect(ev(%q{parse-json('{"a": 1}', map { "liberal": true() })?a}))
      .to eq(1.0)
  end
end
