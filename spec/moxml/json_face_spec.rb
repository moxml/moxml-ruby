# frozen_string_literal: true

require "spec_helper"

RSpec.describe "Moxml::JSON format face (moxml#941)" do
  describe ".parse" do
    it "parses JSON values to plain Ruby objects" do
      json = '{"name":"Ada","n":1,"f":1.5,"ok":true,"no":false,' \
             '"nil":null,"list":[1,"two"],"nested":{"k":"v"}}'

      expect(Moxml::JSON.parse(json)).to eq(
        "name" => "Ada", "n" => 1, "f" => 1.5, "ok" => true,
        "no" => false, "nil" => nil, "list" => [1, "two"],
        "nested" => { "k" => "v" }
      )
    end

    it "decodes unicode escapes" do
      expect(Moxml::JSON.parse('"caf\u00e9"')).to eq("café")
    end

    it "rejects non-JSON YAML" do
      expect { Moxml::JSON.parse("a: 1\n") }
        .to raise_error(Moxml::FormatParseError) { |error|
          expect(error.format).to eq(:json)
          expect(error.offset).to eq(0)
        }
    end

    it "accepts binary-tagged UTF-8 and rejects ill-formed UTF-8" do
      expect(Moxml::JSON.parse("{\"a\":\"caf\xC3\xA9\"}".b))
        .to eq("a" => "café")

      expect { Moxml::JSON.parse("{\"a\": \"\xFF\"}".b) }
        .to raise_error(Moxml::FormatParseError) { |error|
          expect(error.format).to eq(:json)
          expect(error.message).to include("UTF-8")
          expect(error.offset).to eq(7)
          expect(error.line).to eq(1)
          expect(error.column).to eq(8)
        }
    end
  end

  describe ".serialize" do
    it "emits compact JSON that round-trips" do
      value = { "name" => "Ada", "items" => [1, true, nil], "n" => 2 }
      out = Moxml::JSON.serialize(value)

      expect(out).to eq('{"name":"Ada","items":[1,true,null],"n":2}')
      expect(Moxml::JSON.parse(out)).to eq(value)
    end

    it "raises FormatSerializationError for an unsupported value" do
      expect { Moxml::JSON.serialize(Object.new) }
        .to raise_error(Moxml::FormatSerializationError) { |error|
          expect(error.format).to eq(:json)
        }
    end
  end

  describe ".serialize_with" do
    it "emits pretty JSON with the requested indent" do
      out = Moxml::JSON.serialize_with(
        { "a" => [1, 2] }, pretty: true, indent: "    "
      )

      expect(out).to eq("{\n    \"a\": [\n        1,\n        2\n    ]\n}")
      expect(Moxml::JSON.parse(out)).to eq("a" => [1, 2])
    end

    it "defaults to compact output" do
      expect(Moxml::JSON.serialize_with({ "a" => 1 })).to eq('{"a":1}')
    end
  end

  describe "parse errors" do
    it "carries the byte offset and derived line/column" do
      expect { Moxml::JSON.parse("{\n  \"a\": 1,\n  \"b\": \n}") }
        .to raise_error(Moxml::FormatParseError) { |error|
          expect(error).to be_a(Moxml::ParseError)
          expect(error.format).to eq(:json)
          expect(error.offset).to eq(20)
          expect(error.line).to eq(4)
          expect(error.column).to eq(1)
          expect(error.to_s).to include("Hint: Check JSON syntax")
        }
    end

    it "counts columns in Unicode scalar values" do
      expect { Moxml::JSON.parse('{"é": "ü", "a": }') }
        .to raise_error(Moxml::FormatParseError) { |error|
          expect(error.offset).to eq(18)
          expect(error.line).to eq(1)
          expect(error.column).to eq(17)
        }
    end

    it "follows the resolved json gem's duplicate-key strictness" do
      if Gem::Version.new(JSON::VERSION) >= Gem::Version.new("3")
        expect { Moxml::JSON.parse('{"a": 1, "a": 2}') }
          .to raise_error(Moxml::FormatParseError) { |error|
            expect(error.format).to eq(:json)
            expect(error.message).to include("duplicate key")
            expect(error.line).to be_nil
            expect(error.column).to be_nil
            expect(error.offset).to be_nil
          }
      else
        expect(Moxml::JSON.parse('{"a": 1, "a": 2}')).to eq("a" => 2)
      end
    end
  end
end
