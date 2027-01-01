# frozen_string_literal: true

# Processing model § Schema faces — JSON Schema 2020-12,
# introspection and TOML mapping (normative, moxml#1004): pinned here.

require "json"
require "spec_helper"

RSpec.describe "schema faces and introspection (moxml#1004)" do
  let(:schema_source) do
    <<~JSON
      {
        "$schema": "https://json-schema.org/draft/2020-12/schema",
        "type": "object",
        "required": ["port"],
        "properties": {
          "port": {"type": "integer", "minimum": 1},
          "when": {"type": "string", "format": "date-time"},
          "items": {
            "type": "array",
            "items": {"type": "object", "properties": {"n": {"type": "string"}}}
          },
          "note": {"type": ["string", "null"]}
        }
      }
    JSON
  end

  describe "JSON Schema 2020-12 validation" do
    it "commits structured findings with JSON Pointer paths" do
      schema = Moxml::JSONSchema.compile(schema_source)

      expect(schema.valid?('{"port": 1}')).to be(true)
      findings = schema.validate('{"port": 0}', format: :json)
      expect(findings.map(&:path)).to eq(["/port"])
      expect(findings.map(&:keyword)).to eq(["minimum"])
      expect(findings.first.line).to eq(1)
      expect(findings.first.offset).to be_a(Integer)
    end

    it "commits the same JSON Pointer paths across JSON, YAML and TOML" do
      schema = Moxml::JSONSchema.compile(schema_source)

      json = schema.validate('{"port": 0}').map(&:path)
      yaml = schema.validate("port: 0\n", format: :yaml).map(&:path)
      toml = schema.validate("port = 0\n", format: :toml).map(&:path)

      expect(json).to eq(["/port"])
      expect(yaml).to eq(["/port"])
      expect(toml).to eq(["/port"])
    end

    it "commits strict RFC 8259 instance syntax for format: :json" do
      schema = Moxml::JSONSchema.compile(schema_source)

      expect { schema.validate("port: 1\n", format: :json) }
        .to raise_error(Moxml::FormatParseError) { |error|
          expect(error.format).to eq(:json)
        }
    end

    it "commits no-network reference resolution" do
      remote = Moxml::JSONSchema.compile(
        '{"$ref": "https://example.com/schema.json"}',
      )

      expect(remote.validate("{}").map(&:keyword)).to eq(["$ref"])
    end

    it "commits SchemaError for a schema that does not compile" do
      expect { Moxml::JSONSchema.compile("{bad") }
        .to raise_error(Moxml::SchemaError) { |error|
          expect(error.format).to eq(:json)
          expect(error.line).to eq(1)
          expect(error.column).to eq(5)
        }
    end
  end

  describe "TOML↔JSON Schema mapping" do
    it "commits the TOML-native policies" do
      schema = Moxml::JSONSchema.compile(
        '{"type":"object","required":["port"],' \
        '"properties":{"port":{"type":"integer"},' \
        '"at":{"type":"string","format":"date-time"},' \
        '"day":{"type":"string","format":"date"},' \
        '"note":{"type":["string",null]}}}',
      )
      expect(schema.valid?("port = 1\n", format: :toml)).to be(true)
      expect(schema.valid?("port = 1.0\n", format: :toml)).to be(true)
      expect(schema.valid?("port = 1\nat = 2024-01-02T03:04:05Z\n",
                           format: :toml)).to be(true)
      expect(schema.valid?("port = 1\nat = 2024-01-02\n",
                           format: :toml)).to be(false)
      expect(schema.valid?("port = 1\nday = 2024-01-02\n",
                           format: :toml)).to be(true)
      # null in the type array means the key may be absent (TOML has no null).
      expect(schema.valid?("port = 1\n", format: :toml)).to be(true)
      expect(schema.valid?("port = 1\nnote = 3\n", format: :toml))
        .to be(false)
    end
  end

  describe "Schema IR v1 introspection" do
    let(:meta_schema) do
      Moxml::JSONSchema.compile(
        File.read("data/schema-introspection-v1.json"),
      )
    end

    it "commits the envelope for every schema format" do
      documents = {
        "json_schema_2020_12" => Moxml::Introspection.json_schema(schema_source),
        "toml_mapping" => Moxml::Introspection.toml_schema(schema_source),
        "xsd" => Moxml::Introspection.xsd(
          '<xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema">' \
          '<xs:element name="a" type="xs:string"/></xs:schema>',
        ),
        "dtd" => Moxml::Introspection.dtd("<!ELEMENT a EMPTY>"),
        "relax_ng" => Moxml::Introspection.relax_ng(
          '<element name="a" xmlns="http://relaxng.org/ns/structure/1.0">' \
          "<empty/></element>",
        ),
        "schematron" => Moxml::Introspection.schematron(
          '<schema xmlns="http://purl.oclc.org/dsdl/schematron">' \
          '<pattern id="p"><rule context="a"><assert test="true()">ok</assert>' \
          "</rule></pattern></schema>",
        ),
      }
      documents.each do |format, document|
        expect(document["introspection_version"]).to eq(1), format
        expect(document["schema_format"]).to eq(format), format
        expect(meta_schema.validate(JSON.generate(document))).to eq([]), format
      end
    end

    it "commits the JSON Schema node structure" do
      root = Moxml::Introspection.json_schema(schema_source)["schema"]["root"]

      expect(root["kind"]).to eq("object")
      expect(root["required"]).to eq(["port"])
      expect(root["properties"]["port"]).to include(
        "kind" => "integer", "minimum" => 1,
      )
      expect(root["properties"]["when"]["format"]).to eq("date-time")
      expect(root["properties"]["note"]["types"]).to eq(%w[string null])
    end

    it "commits the TOML mapping annotations" do
      root = Moxml::Introspection.toml_schema(schema_source)["schema"]["root"]

      expect(root["toml"]).to eq("types" => ["table"])
      expect(root["properties"]["port"]["toml"]).to eq("types" => ["integer"])
      expect(root["properties"]["when"]["toml"])
        .to eq("types" => ["offset_datetime"], "optional" => true)
      expect(root["properties"]["items"]["toml"])
        .to eq("types" => ["array_of_tables"], "optional" => true)
      expect(root["properties"]["note"]["toml"])
        .to eq("types" => ["string"], "optional" => true)
    end
  end

  describe "SHACL and ShEx engine blockers" do
    it "commits loud named degradation" do
      expect { Moxml::SHACL.parse("{}") }
        .to raise_error(Moxml::NotImplementedError) { |error|
          expect(error.feature).to eq(:shacl)
          expect(error.message).to include("leptris/reptirs#3")
        }
      expect { Moxml::ShEx.parse("{}") }
        .to raise_error(Moxml::NotImplementedError) { |error|
          expect(error.feature).to eq(:shex)
          expect(error.message).to include("leptris/reptirs#3")
        }
    end
  end
end
