# frozen_string_literal: true

# Processing model §Schema faces — JSON Schema 2020-12 and introspection (normative): pinned here.

require "json"
require "spec_helper"

RSpec.describe "Moxml::Introspection — Schema IR v1 (moxml#1004)" do
  let(:meta_schema) do
    Moxml::JSONSchema.compile(
      File.read("data/schema-introspection-v1.json"),
    )
  end

  def validate_document(document)
    meta_schema.validate(JSON.generate(document))
  end

  describe "JSON Schema 2020-12 introspection" do
    let(:schema_source) do
      <<~JSON
        {
          "$schema": "https://json-schema.org/draft/2020-12/schema",
          "$id": "https://example.com/order.json",
          "title": "Order",
          "description": "An order.",
          "type": "object",
          "required": ["name", "port"],
          "additionalProperties": false,
          "properties": {
            "name": {"type": "string", "minLength": 2, "maxLength": 64},
            "port": {"type": "integer", "minimum": 1, "maximum": 65535},
            "when": {"type": "string", "format": "date-time"},
            "tags": {
              "type": "array",
              "items": {"type": "string"},
              "uniqueItems": true
            },
            "server": {
              "type": "object",
              "properties": {"host": {"type": "string"}}
            },
            "items": {
              "type": "array",
              "items": {
                "type": "object",
                "properties": {"label": {"type": "string"}}
              }
            },
            "note": {"type": ["string", "null"]},
            "kind": {"enum": ["a", "b"], "default": "a"}
          },
          "$defs": {
            "port": {"type": "integer", "minimum": 1}
          }
        }
      JSON
    end

    it "produces the versioned envelope with the schema's identity" do
      document = Moxml::Introspection.json_schema(schema_source)

      expect(document["introspection_version"]).to eq(1)
      expect(document["schema_format"]).to eq("json_schema_2020_12")
      expect(document["dialect"])
        .to eq("https://json-schema.org/draft/2020-12/schema")
      expect(document["id"]).to eq("https://example.com/order.json")
      expect(document["title"]).to eq("Order")
      expect(document["description"]).to eq("An order.")
      expect(validate_document(document)).to eq([])
    end

    it "introspects the root node's structure and facets" do
      root = Moxml::Introspection.json_schema(schema_source)["schema"]["root"]

      expect(root["kind"]).to eq("object")
      expect(root["types"]).to eq(["object"])
      expect(root["required"]).to eq(%w[name port])
      expect(root["additional_properties"]).to be(false)
      expect(root["properties"].keys).to eq(
        %w[name port when tags server items note kind],
      )
      expect(root["properties"]["name"]).to include(
        "kind" => "string", "types" => ["string"],
        "min_length" => 2, "max_length" => 64
      )
      expect(root["properties"]["port"]).to include(
        "minimum" => 1, "maximum" => 65_535,
      )
    end

    it "introspects arrays, unions, enumerations and references" do
      schema = Moxml::Introspection.json_schema(schema_source)["schema"]

      tags = schema["root"]["properties"]["tags"]
      expect(tags["kind"]).to eq("array")
      expect(tags["items"]).to include("kind" => "string")
      expect(tags["unique_items"]).to be(true)

      expect(schema["root"]["properties"]["note"]["kind"]).to eq("union")
      expect(schema["root"]["properties"]["note"]["types"])
        .to eq(%w[string null])

      kind = schema["root"]["properties"]["kind"]
      expect(kind["kind"]).to eq("enumeration")
      expect(kind["enum"]).to eq(%w[a b])
      expect(kind["default"]).to eq("a")

      expect(schema["defs"]["port"])
        .to include("kind" => "integer", "minimum" => 1)
    end

    it "introspects combinators and $ref" do
      source = <<~JSON
        {"type": "object",
         "properties": {
           "a": {"anyOf": [{"type": "string"}, {"type": "integer"}]},
           "b": {"$ref": "#/$defs/port"},
           "c": {"allOf": [{"required": ["x"]}]},
           "d": {"not": {"type": "null"}}
         },
         "$defs": {"port": {"type": "integer"}}}
      JSON
      properties = Moxml::Introspection.json_schema(source)
        .dig("schema", "root", "properties")

      expect(properties["a"]["kind"]).to eq("combinator")
      expect(properties["a"]["any_of"].map { |node| node["kind"] })
        .to eq(%w[string integer])
      expect(properties["b"]["kind"]).to eq("reference")
      expect(properties["b"]["ref"]).to eq("#/$defs/port")
      expect(properties["c"]["all_of"].first["kind"]).to eq("object")
      expect(properties["d"]["not"]["kind"]).to eq("null")
    end

    it "accepts a Ruby Hash and boolean schemas" do
      doc = Moxml::Introspection.json_schema(
        { "type" => "string", "minLength" => 3 },
      )
      expect(doc["schema"]["root"]["min_length"]).to eq(3)
      expect(validate_document(doc)).to eq([])

      bool_doc = Moxml::Introspection.json_schema("true")
      expect(bool_doc["schema"]["root"])
        .to eq("kind" => "boolean_schema", "boolean" => true)
      expect(validate_document(bool_doc)).to eq([])
    end
  end

  describe "TOML↔JSON Schema mapping introspection" do
    let(:schema_source) do
      <<~JSON
        {
          "type": "object",
          "required": ["port"],
          "properties": {
            "port": {"type": "integer"},
            "ratio": {"type": "number"},
            "when": {"type": "string", "format": "date-time"},
            "local_when": {"type": "string", "format": "date-time-local"},
            "day": {"type": "string", "format": "date"},
            "at": {"type": "string", "format": "time-local"},
            "label": {"type": "string"},
            "items": {
              "type": "array",
              "items": {"type": "object", "properties": {"name": {"type": "string"}}}
            },
            "tags": {"type": "array", "items": {"type": "string"}},
            "note": {"type": ["string", "null"]}
          }
        }
      JSON
    end

    let(:root) do
      Moxml::Introspection.toml_schema(schema_source)["schema"]["root"]
    end

    it "produces the toml_mapping envelope and validates" do
      document = Moxml::Introspection.toml_schema(schema_source)

      expect(document["schema_format"]).to eq("toml_mapping")
      expect(validate_document(document)).to eq([])
      expect(root["toml"]).to eq("types" => ["table"])
    end

    it "maps JSON types to TOML-native types" do
      types = root["properties"].transform_values do |node|
        node["toml"]["types"]
      end

      expect(types["port"]).to eq(["integer"])
      expect(types["ratio"]).to eq(%w[integer float])
      expect(types["label"]).to eq(["string"])
      expect(types["tags"]).to eq(["array"])
      expect(types["items"]).to eq(["array_of_tables"])
    end

    it "maps string formats to the four TOML datetime kinds" do
      expect(root["properties"]["when"]["toml"]["types"])
        .to eq(["offset_datetime"])
      expect(root["properties"]["local_when"]["toml"]["types"])
        .to eq(["local_datetime"])
      expect(root["properties"]["day"]["toml"]["types"])
        .to eq(["local_date"])
      expect(root["properties"]["at"]["toml"]["types"])
        .to eq(["local_time"])
    end

    it "marks optional keys: not required, or nullable in the type array" do
      expect(root["toml"]["optional"]).to be_nil
      expect(root["properties"]["port"]["toml"]["optional"]).to be_nil
      expect(root["properties"]["label"]["toml"]["optional"]).to be(true)
      expect(root["properties"]["note"]["toml"])
        .to eq("types" => ["string"], "optional" => true)
    end
  end

  describe "XSD introspection" do
    let(:xsd_source) do
      <<~XSD
        <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema"
                   targetNamespace="urn:t" xmlns:t="urn:t"
                   elementFormDefault="qualified" version="1.0">
          <xs:element name="note" type="t:noteType" nillable="true"/>
          <xs:complexType name="noteType">
            <xs:sequence>
              <xs:element name="to" type="xs:string"/>
              <xs:element name="body" type="xs:string" minOccurs="0"
                          maxOccurs="unbounded"/>
              <xs:any namespace="##other" processContents="lax"/>
            </xs:sequence>
            <xs:attribute name="id" type="xs:ID" use="required"/>
            <xs:assert test="count(t:to) = 1"/>
          </xs:complexType>
          <xs:simpleType name="codeType">
            <xs:restriction base="xs:string">
              <xs:minLength value="2"/>
              <xs:enumeration value="A"/>
              <xs:enumeration value="B"/>
            </xs:restriction>
          </xs:simpleType>
          <xs:element name="root">
            <xs:complexType>
              <xs:choice>
                <xs:element ref="t:note"/>
                <xs:element name="code" type="t:codeType"/>
              </xs:choice>
            </xs:complexType>
            <xs:key name="k">
              <xs:selector xpath="t:note"/>
              <xs:field xpath="@id"/>
            </xs:key>
          </xs:element>
          <xs:include schemaLocation="more.xsd"/>
        </xs:schema>
      XSD
    end

    it "produces a validated envelope with schema identity" do
      document = Moxml::Introspection.xsd(xsd_source)

      expect(document["introspection_version"]).to eq(1)
      expect(document["schema_format"]).to eq("xsd")
      expect(document["id"]).to eq("urn:t")
      expect(validate_document(document)).to eq([])
    end

    it "introspects global declarations and forms" do
      schema = Moxml::Introspection.xsd(xsd_source)["schema"]

      expect(schema["target_namespace"]).to eq("urn:t")
      expect(schema["version"]).to eq("1.0")
      expect(schema["element_form_default"]).to eq("qualified")
      expect(schema["elements"].map { |row| row["name"] })
        .to eq(%w[note root])
      expect(schema["elements"][0]["nillable"]).to be(true)
      expect(schema["simple_types"].map { |row| row["name"] })
        .to eq(["codeType"])
      expect(schema["includes"]).to eq([{ "schema_location" => "more.xsd" }])
    end

    it "introspects content models, cardinality, wildcards and attributes" do
      complex = Moxml::Introspection.xsd(xsd_source)
        .dig("schema", "complex_types", 0)
      content = complex["content"]

      expect(content["kind"]).to eq("sequence")
      expect(content["particles"].map { |row| row["kind"] })
        .to eq(%w[element element any])
      body = content["particles"][1]
      expect(body).to include(
        "name" => "body", "type" => "xs:string",
        "min_occurs" => 0, "max_occurs" => "unbounded"
      )
      wildcard = content["particles"][2]
      expect(wildcard).to include(
        "kind" => "any", "namespace" => "##other",
        "process_contents" => "lax"
      )
      expect(complex["attributes"]).to eq(
        [{ "name" => "id", "type" => "xs:ID", "use" => "required" }],
      )
      expect(complex["asserts"]).to eq(["count(t:to) = 1"])
    end

    it "introspects simple types, facets and identity constraints" do
      schema = Moxml::Introspection.xsd(xsd_source)["schema"]

      code = schema["simple_types"].first
      expect(code["variety"]).to eq("restriction")
      expect(code["base"]).to eq("xs:string")
      expect(code["facets"]).to eq(
        "minLength" => ["2"], "enumeration" => %w[A B],
      )

      root = schema["elements"].last
      expect(root["type_definition"]["content"]["kind"]).to eq("choice")
      expect(root["identity_constraints"]).to eq(
        [{ "kind" => "key", "name" => "k", "selector" => "t:note",
           "fields" => ["@id"] }],
      )
    end

    it "rejects a non-schema source" do
      expect { Moxml::Introspection.xsd("<not-schema/>") }
        .to raise_error(Moxml::SchemaError)
    end
  end

  describe "DTD introspection" do
    let(:dtd_source) do
      "<!ELEMENT note (to, from?, body*)>" \
        "<!ELEMENT to (#PCDATA)>" \
        "<!ELEMENT br EMPTY>" \
        '<!ATTLIST note id ID #REQUIRED kind (a|b) "a">'
    end

    it "produces a validated envelope" do
      document = Moxml::Introspection.dtd(dtd_source)

      expect(document["introspection_version"]).to eq(1)
      expect(document["schema_format"]).to eq("dtd")
      expect(validate_document(document)).to eq([])
    end

    it "introspects element declarations and content models" do
      elements = Moxml::Introspection.dtd(dtd_source)["schema"]["elements"]
      note = elements["note"]

      expect(note["content_type"]).to eq("children")
      expect(note["content_model"]).to include(
        "kind" => "sequence", "occurrence" => "once",
      )
      expect(note["content_model"]["children"].map { |row| row["name"] })
        .to eq(%w[to from body])
      expect(note["content_model"]["children"].map { |row| row["occurrence"] })
        .to eq(%w[once optional zero_or_more])
      expect(elements["to"]["content_type"]).to eq("mixed")
      expect(elements["br"]["content_type"]).to eq("empty")
    end

    it "introspects attribute definitions" do
      note = Moxml::Introspection.dtd(dtd_source)
        .dig("schema", "elements", "note")

      expect(note["attributes"].map { |row| row.slice("name", "type", "default_kind", "enumeration") })
        .to eq([
                 { "name" => "id", "type" => "id",
                   "default_kind" => "required" },
                 { "name" => "kind", "type" => "enumeration",
                   "default_kind" => "default", "enumeration" => %w[a b] },
               ])
    end

    it "accepts a parsed DTD model" do
      model, = Moxml::DTD.parse(dtd_source)
      document = Moxml::Introspection.dtd(model)

      expect(document["schema"]["elements"].keys).to eq(%w[note to br])
    end
  end

  describe "RELAX NG introspection" do
    let(:rng_source) do
      <<~RNG
        <grammar xmlns="http://relaxng.org/ns/structure/1.0">
          <start><ref name="doc"/></start>
          <define name="doc">
            <element name="note">
              <attribute name="id"/>
              <optional><element name="to"><text/></element></optional>
            </element>
          </define>
        </grammar>
      RNG
    end

    it "produces a validated envelope with start and defines" do
      document = Moxml::Introspection.relax_ng(rng_source)

      expect(document["schema_format"]).to eq("relax_ng")
      expect(validate_document(document)).to eq([])
      expect(document["schema"]["start"])
        .to eq("kind" => "ref", "name" => "doc")
    end

    it "introspects element, attribute and occurrence patterns" do
      doc = Moxml::Introspection.relax_ng(rng_source)
        .dig("schema", "defines", "doc")

      expect(doc["kind"]).to eq("element")
      expect(doc["name"]).to eq("note")
      expect(doc["content"]["kind"]).to eq("group")
      patterns = doc["content"]["patterns"]
      expect(patterns[0]).to eq("kind" => "attribute", "name" => "id")
      expect(patterns[1]["kind"]).to eq("optional")
      expect(patterns[1]["pattern"]["kind"]).to eq("element")
      expect(patterns[1]["pattern"]["name"]).to eq("to")
      expect(patterns[1]["pattern"]["content"]["kind"]).to eq("text")
    end

    it "introspects choices, interleaves, data and value patterns" do
      source = <<~RNG
        <element name="n" xmlns="http://relaxng.org/ns/structure/1.0">
          <choice>
            <data type="integer"><param name="minInclusive">1</param></data>
            <value type="token">auto</value>
          </choice>
        </element>
      RNG
      doc = Moxml::Introspection.relax_ng(source)["schema"]["start"]
      choice = doc["content"]

      expect(choice["kind"]).to eq("choice")
      data = choice["patterns"][0]
      expect(data).to include("kind" => "data", "type" => "integer")
      expect(data["params"])
        .to eq([{ "name" => "minInclusive", "value" => "1" }])
      expect(choice["patterns"][1]).to include(
        "kind" => "value", "text" => "auto", "type" => "token",
      )
    end
  end

  describe "Schematron introspection" do
    let(:schematron_source) do
      <<~SCH
        <schema xmlns="http://purl.oclc.org/dsdl/schematron"
                queryBinding="xslt2" defaultPhase="p1">
          <ns prefix="ex" uri="urn:ex"/>
          <phase id="p1"><active pattern="main"/></phase>
          <pattern id="main">
            <rule context="item">
              <assert id="a1" test="@id" flag="fatal">need <value-of select="@id"/></assert>
              <report id="r1" test="@id">has id</report>
            </rule>
          </pattern>
        </schema>
      SCH
    end

    it "produces a validated envelope with query binding and phases" do
      document = Moxml::Introspection.schematron(schematron_source)

      expect(document["schema_format"]).to eq("schematron")
      expect(validate_document(document)).to eq([])
      schema = document["schema"]
      expect(schema["query_binding"]).to eq("xslt2")
      expect(schema["default_phase"]).to eq("p1")
      expect(schema["phases"]).to eq("p1" => ["main"])
      expect(schema["namespaces"]["ex"]).to eq("urn:ex")
    end

    it "introspects patterns, rules, asserts and structured messages" do
      schema = Moxml::Introspection.schematron(schematron_source)["schema"]
      rule = schema["patterns"].first["rules"].first

      expect(schema["patterns"].first["id"]).to eq("main")
      expect(rule["context"]).to eq("item")
      assert = rule["asserts"][0]
      expect(assert).to include(
        "kind" => "failed_assert", "id" => "a1", "flag" => "fatal",
        "test" => "@id"
      )
      expect(assert["message"]).to eq(
        [{ "kind" => "text", "text" => "need " },
         { "kind" => "value_of", "select" => "@id" }],
      )
      expect(rule["asserts"][1]["kind"]).to eq("successful_report")
    end
  end
end
