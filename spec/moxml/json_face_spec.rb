# frozen_string_literal: true

# Processing model §Data format faces (JSON, YAML, TOML) (normative): pinned here.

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

    it "accepts binary-tagged UTF-8" do
      expect(Moxml::JSON.parse("{\"a\":\"caf\xC3\xA9\"}".b))
        .to eq("a" => "café")
    end

    it "rejects ill-formed UTF-8 binary input" do
      expect { Moxml::JSON.parse("{\"a\": \"\xFF\"}".b) }
        .to raise_error(Moxml::FormatParseError) { |error|
          expect(error.format).to eq(:json)
          expect(error.reason).to eq(:invalid_utf8)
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
          expect(error.reason).to eq(:syntax)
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
            expect(error.reason).to eq(:duplicate_key)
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

  describe ".parse strict duplicate-key mode" do
    it "rejects duplicate keys deterministically with reason :duplicate_key" do
      expect { Moxml::JSON.parse('{"a": 1, "a": 2}', strict: true) }
        .to raise_error(Moxml::FormatParseError) { |error|
          expect(error.format).to eq(:json)
          expect(error.reason).to eq(:duplicate_key)
          expect(error.message).to include("duplicate key")
          # Key spans are the engine deliverable (leptris/yeptris#2032).
          expect(error.offset).to be_nil
        }
    end

    it "rejects duplicate keys nested at any depth" do
      expect do
        Moxml::JSON.parse('{"outer": {"a": 1, "a": 2}}', strict: true)
      end.to raise_error(Moxml::FormatParseError) { |error|
        expect(error.reason).to eq(:duplicate_key)
      }
    end

    it "lets allow_duplicate_key win and keep the last value" do
      expect(
        Moxml::JSON.parse('{"a": 1, "a": 2}', strict: true,
                                              allow_duplicate_key: true),
      ).to eq("a" => 2)
    end

    it "reaches the options through the top-level convenience" do
      expect { Moxml.parse_json('{"a": 1, "a": 2}', strict: true) }
        .to raise_error(Moxml::FormatParseError)
      expect(
        Moxml.parse_json('{"a": 1, "a": 2}', allow_duplicate_key: true),
      ).to eq("a" => 2)
    end
  end

  describe ".tokenize" do
    it "exposes the token stream with byte spans and raw lexemes" do
      tokens = Moxml::JSON.tokenize('{"n": 1.50e2, "s": "a\\nb"}')

      expect(tokens.map(&:kind)).to eq(
        %i[document object_start string float string string object_end],
      )
      number = tokens[3]
      expect(number.offset).to eq(6)
      expect(number.length).to eq(6)
      expect(number.raw).to eq("1.50e2")
      expect(number.value).to eq(150.0)
      expect(number.end_offset).to eq(12)
      string = tokens[5]
      expect(string.raw).to eq("a\\nb")
      expect(string.value).to eq("a\nb")
    end

    it "leaves the structure tokens without a lexeme or value" do
      structure = Moxml::JSON.tokenize('{"a": 1}')[1]

      expect(structure.kind).to eq(:object_start)
      expect(structure.offset).to be_nil
      expect(structure.raw).to be_nil
      expect(structure.value).to be_nil
    end

    it "distinguishes objects, arrays, literals and integers" do
      tokens = Moxml::JSON.tokenize("[1, true, false, null, {}]")

      expect(tokens.map(&:kind)).to eq(
        %i[document array_start integer true false null object_start
           object_end array_end],
      )
      expect(tokens[2..5].map(&:value)).to eq([1, true, false, nil])
      expect(tokens[0].value).to be_nil
    end

    it "keeps integer lexemes lossless beyond int64" do
      tokens = Moxml::JSON.tokenize("[123456789012345678901234567890]")
      number = tokens[2]

      expect(number.raw).to eq("123456789012345678901234567890")
      expect(number.value).to eq(123456789012345678901234567890)
    end

    it "returns UTF-8 raw lexemes from binary-tagged UTF-8 input" do
      tokens = Moxml::JSON.tokenize("{\"é\":\"caf\xC3\xA9\"}".b)
      string = tokens[3]

      expect(string.raw).to eq("café")
      expect(string.raw.encoding).to eq(Encoding::UTF_8)
      expect(string.value).to eq("café")
    end

    it "raises the same parse error as parse" do
      expect { Moxml::JSON.tokenize("{\"a\": }") }
        .to raise_error(Moxml::FormatParseError) { |error|
          expect(error.format).to eq(:json)
          expect(error.reason).to eq(:syntax)
          expect(error.offset).to eq(6)
        }
    end
  end

  describe "non-finite serialization policy" do
    it "refuses NaN and Infinity by default with the value's path" do
      value = { "a" => { "b" => [Float::NAN] } }

      expect { Moxml::JSON.serialize(value) }
        .to raise_error(Moxml::FormatSerializationError) { |error|
          expect(error.format).to eq(:json)
          expect(error.path).to eq("$.a.b[0]")
          expect(error.message).to include("non-finite")
          expect(error.to_s).to include("Path: $.a.b[0]")
        }
      expect { Moxml::JSON.serialize(Float::INFINITY) }
        .to raise_error(Moxml::FormatSerializationError) { |error|
          expect(error.path).to eq("$")
        }
    end

    it "emits null for non-finite numbers with non_finite: :null" do
      value = { "a" => Float::NAN, "b" => [Float::INFINITY, -Float::INFINITY],
                "c" => 1.5 }

      out = Moxml::JSON.serialize(value, non_finite: :null)
      expect(out).to eq('{"a":null,"b":[null,null],"c":1.5}')
      expect(Moxml::JSON.parse(out)).to eq(
        "a" => nil, "b" => [nil, nil], "c" => 1.5,
      )
    end

    it "shares a container's normalized copy across repeated references" do
      shared = [Float::NAN]
      out = Moxml::JSON.serialize([shared, shared], non_finite: :null)

      expect(out).to eq("[[null],[null]]")
    end

    it "leaves finite values untouched and applies to serialize_with" do
      expect(Moxml::JSON.serialize({ "a" => 1.5 })).to eq('{"a":1.5}')

      expect { Moxml::JSON.serialize_with({ "x" => Float::NAN }, pretty: true) }
        .to raise_error(Moxml::FormatSerializationError)
      nullized = Moxml::JSON.serialize_with(
        { "x" => Float::NAN }, pretty: true, non_finite: :null
      )
      expect(nullized).to include('"x": null')
    end

    it "rejects an unknown policy" do
      expect { Moxml::JSON.serialize(1, non_finite: :maybe) }
        .to raise_error(ArgumentError, /non_finite/)
    end
  end

  describe ".parse_lines" do
    it "raises the named error naming the engine blocker" do
      expect { Moxml::JSON.parse_lines("1\n2\n") }
        .to raise_error(Moxml::NotImplementedError) { |error|
          expect(error.feature).to eq(:json_lines)
          expect(error.message).to include("leptris/yeptris#2032")
        }
    end
  end
end
