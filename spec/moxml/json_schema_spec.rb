# frozen_string_literal: true

# Processing model §Schema faces — JSON Schema 2020-12 and introspection (normative): pinned here.

require "spec_helper"

RSpec.describe "Moxml::JSONSchema validation face (moxml#1004)" do
  let(:schema_source) do
    <<~JSON
      {
        "$schema": "https://json-schema.org/draft/2020-12/schema",
        "$id": "https://example.com/order.json",
        "title": "Order",
        "description": "An order.",
        "type": "object",
        "required": ["name", "port"],
        "properties": {
          "name": {"type": "string", "minLength": 2},
          "port": {"type": "integer", "minimum": 1},
          "tags": {"type": "array", "items": {"type": "string"}, "uniqueItems": true},
          "server": {
            "type": "object",
            "properties": {"host": {"type": "string"}}
          },
          "items": {
            "type": "array",
            "items": {
              "type": "object",
              "properties": {"label": {"type": "string", "minLength": 2}}
            }
          }
        }
      }
    JSON
  end

  let(:schema) { Moxml::JSONSchema.compile(schema_source) }

  describe ".available?" do
    it "reports the engine's JSON Schema validator" do
      expect(Moxml::JSONSchema.available?).to be(true)
    end
  end

  describe ".compile" do
    it "exposes the schema's metadata" do
      expect(schema.dialect)
        .to eq("https://json-schema.org/draft/2020-12/schema")
      expect(schema.id).to eq("https://example.com/order.json")
      expect(schema.title).to eq("Order")
      expect(schema.description).to eq("An order.")
      expect(schema.value).to be_a(Hash)
    end

    it "defaults the dialect to 2020-12 when $schema is absent" do
      expect(Moxml::JSONSchema.compile('{"type":"object"}').dialect)
        .to eq(Moxml::JSONSchema::DIALECT)
    end

    it "accepts a Ruby Hash and a YAML schema source" do
      from_hash = Moxml::JSONSchema.compile(
        { "type" => "object", "required" => ["a"] },
      )
      expect(from_hash.valid?('{"a": 1}')).to be(true)

      from_yaml = Moxml::JSONSchema.compile(
        "type: object\nrequired: [a]\nproperties:\n  a: {type: integer}\n",
      )
      expect(from_yaml.valid?('{"a": 1}')).to be(true)
      expect(from_yaml.valid?('{"a": "x"}')).to be(false)
    end

    it "raises SchemaError with position on an invalid schema" do
      expect { Moxml::JSONSchema.compile("{bad") }
        .to raise_error(Moxml::SchemaError) { |error|
          expect(error).to be_a(Moxml::Error)
          expect(error.format).to eq(:json)
          expect(error.line).to eq(1)
          expect(error.column).to eq(5)
          expect(error.to_s).to include("Format: JSON")
        }
    end

    it "accepts a boolean schema" do
      expect(Moxml::JSONSchema.compile("true").valid?("1")).to be(true)
      expect(Moxml::JSONSchema.compile("false").valid?("1")).to be(false)
    end
  end

  describe "#validate (JSON)" do
    it "returns no findings for a valid instance" do
      expect(schema.validate('{"name":"ab","port":8080}')).to eq([])
      expect(schema.valid?('{"name":"ab","port":8080}')).to be(true)
    end

    it "returns structured findings with positions" do
      findings = schema.validate('{"name":"x","port":0}')

      expect(findings.map(&:format)).to eq(%i[json json])
      expect(findings.map(&:path)).to eq(%w[/name /port])
      expect(findings.map(&:keyword)).to eq(%w[minLength minimum])
      expect(findings.first.message).to eq("length 1 is shorter than 2")
      expect(findings.first.line).to eq(1)
      expect(findings.first.column).to be_a(Integer)
      expect(findings.first.offset).to be_a(Integer)
      expect(findings.first.to_s)
        .to eq("$/name minLength: length 1 is shorter than 2")
    end

    it "answers a JSON Pointer path for nested members and arrays" do
      findings = schema.validate(
        '{"name":"ab","port":1,"server":{"host":1},"items":[{"label":"x"}]}',
      )

      expect(findings.map(&:path)).to eq(["/server/host", "/items/0/label"])
    end

    it "holds format: :json to strict RFC 8259 instance syntax" do
      expect { schema.validate("name: ab\nport: 1\n", format: :json) }
        .to raise_error(Moxml::FormatParseError) { |error|
          expect(error.format).to eq(:json)
        }
    end

    it "reports invalid JSON instance syntax as FormatParseError" do
      expect { schema.validate("{bad", format: :json) }
        .to raise_error(Moxml::FormatParseError) { |error|
          expect(error.format).to eq(:json)
          expect(error.offset).to eq(1)
        }
    end
  end

  describe "#validate (YAML)" do
    it "validates a YAML instance" do
      expect(schema.valid?("name: ab\nport: 8080\n", format: :yaml))
        .to be(true)
      findings = schema.validate("name: x\nport: 0\n", format: :yaml)

      expect(findings.map(&:format)).to eq(%i[yaml yaml])
      expect(findings.map(&:path)).to eq(%w[/name /port])
      expect(findings.first.line).to eq(1)
      expect(findings.last.line).to eq(2)
    end

    it "reports invalid YAML instance syntax as FormatParseError" do
      expect { schema.validate("name: [\n", format: :yaml) }
        .to raise_error(Moxml::FormatParseError) { |error|
          expect(error.format).to eq(:yaml)
          expect(error.line).to eq(2)
        }
    end
  end

  describe "#validate (TOML)" do
    it "validates a TOML instance through the TOML↔JSON Schema mapping" do
      expect(schema.valid?("name = \"ab\"\nport = 8080\n", format: :toml))
        .to be(true)
    end

    it "normalizes dotted TOML paths to JSON Pointers" do
      findings = schema.validate(
        "name = \"ab\"\nport = 1\nserver = { host = 1 }\n" \
        "[[items]]\nlabel = \"x\"\n",
        format: :toml,
      )

      expect(findings.map(&:format)).to eq(%i[toml toml])
      expect(findings.map(&:path)).to eq(["/server/host", "/items/0/label"])
      expect(findings.map(&:schema_path)).to eq(
        ["/properties/server/properties/host",
         "/properties/items/items/properties/label"],
      )
      expect(findings.first.message).to include("type")
    end

    it "enforces the TOML datetime format mapping" do
      time_schema = Moxml::JSONSchema.compile(
        '{"type":"object","properties":{' \
        '"at":{"type":"string","format":"date-time"},' \
        '"day":{"type":"string","format":"date"},' \
        '"clock":{"type":"string","format":"time-local"}}}',
      )

      expect(time_schema.valid?("at = 2024-01-02T03:04:05Z\n", format: :toml))
        .to be(true)
      expect(time_schema.valid?("at = 2024-01-02T03:04:05\n",
                                format: :toml)).to be(false)
      expect(time_schema.valid?("day = 2024-01-02\n", format: :toml))
        .to be(true)
      expect(time_schema.valid?("clock = 03:04:05\n", format: :toml))
        .to be(true)
    end

    it "reads null in a TOML type array as an optional key" do
      nullable = Moxml::JSONSchema.compile(
        '{"type":"object","properties":' \
        '{"note":{"type":["string",null]}}}',
      )

      expect(nullable.valid?("", format: :toml)).to be(true)
      expect(nullable.valid?("note = \"x\"\n", format: :toml)).to be(true)
      expect(nullable.valid?("note = 1\n", format: :toml)).to be(false)
    end

    it "raises SchemaError when the TOML validator refuses the schema" do
      expect { Moxml::JSONSchema.compile('{"type":"nope"}').validate("a = 1\n", format: :toml) }
        .to raise_error(Moxml::SchemaError) { |error|
          expect(error.format).to eq(:toml)
        }
    end

    it "reports invalid TOML instance syntax as FormatParseError" do
      expect { schema.validate("name = \n", format: :toml) }
        .to raise_error(Moxml::FormatParseError) { |error|
          expect(error.format).to eq(:toml)
          expect(error.line).to eq(1)
          expect(error.column).to eq(8)
        }
    end
  end

  describe "references and network policy" do
    it "reports an unresolved external $ref as a finding, never a fetch" do
      remote = Moxml::JSONSchema.compile(
        '{"$ref": "https://example.com/schema.json"}',
      )
      findings = remote.validate("{}")

      expect(findings.map(&:keyword)).to eq(["$ref"])
      expect(findings.first.message).to include("does not resolve")
    end
  end

  describe "one-shot module functions" do
    it "compiles and validates in one call" do
      expect(Moxml::JSONSchema.valid?(schema_source, '{"name":"ab","port":1}'))
        .to be(true)
      expect(
        Moxml::JSONSchema.validate(schema_source, '{"name":"x","port":1}')
          .map(&:keyword),
      ).to eq(["minLength"])
    end
  end

  describe "invalid arguments" do
    it "rejects an unknown instance format" do
      expect { schema.validate("{}", format: :xml) }
        .to raise_error(ArgumentError, /format must be one of/)
    end

    it "rejects a non-schema source" do
      expect { Moxml::JSONSchema.compile(123) }
        .to raise_error(ArgumentError, /schema String, IO or Hash/)
    end

    it "rejects non-text instances" do
      expect { schema.validate(123) }
        .to raise_error(ArgumentError, /String or IO/)
    end
  end

  describe "lifecycle" do
    it "releases the retained engine schema on free" do
      compiled = Moxml::JSONSchema.compile('{"type":"object"}')

      expect(compiled.freed?).to be(false)
      compiled.free
      expect(compiled.freed?).to be(true)
    end
  end
end
