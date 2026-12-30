# frozen_string_literal: true

require "spec_helper"
require "tmpdir"

# Processing model §Validation (normative): pinned here.

# #916 Part B: XSD 1.1 core over the facade validator — assertions
# (complexType xs:assert and simpleType xs:assertion), conditional
# type assignment (xs:alternative), open content (xs:openContent /
# xs:defaultOpenContent), xs:override, explicitTimezone, and the
# public schema_version selection.
RSpec.describe "XSD 1.1 core and schema version selection (#916)" do
  let(:ctx) { Moxml.new(:leptris) }

  let(:vc_ns) do
    'xmlns:vc="http://www.w3.org/2007/XMLSchema-versioning" vc:minVersion="1.1"'
  end

  before do
    skip "leptris XSD engine required" unless
      Moxml::XSD.supported?(ctx) &&
        Moxml::Adapter::Leptris::XSD_SUPPORTED
  end

  describe "schema_version selection" do
    let(:plain) do
      '<xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema">' \
        '<xs:element name="a" type="xs:string"/></xs:schema>'
    end

    it "auto-detects 1.1 from vc:minVersion" do
      schema = ctx.xsd(
        %(<xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema" #{vc_ns}>\
          <xs:element name="a" type="xs:string"/></xs:schema>),
      )
      expect(schema.version).to eq("1.1")
    end

    it "defaults to 1.0 without a version declaration" do
      expect(ctx.xsd(plain).version).to eq("1.0")
    end

    it "pins the version with schema_version: 1.1" do
      expect(ctx.xsd(plain, schema_version: "1.1").version).to eq("1.1")
    end

    it "pins the version with schema_version: 1.0" do
      source = %(<xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema" #{vc_ns}>\
        <xs:element name="a" type="xs:string"/></xs:schema>)
      expect(ctx.xsd(source, schema_version: "1.0").version).to eq("1.0")
    end

    it "accepts :auto and 'auto' as source detection" do
      expect(ctx.xsd(plain, schema_version: :auto).version).to eq("1.0")
      expect(ctx.xsd(plain, schema_version: "auto").version).to eq("1.0")
    end

    it "rejects an unknown schema_version" do
      expect { ctx.xsd(plain, schema_version: "2.0") }
        .to raise_error(ArgumentError, /schema_version/)
    end

    it "threads schema_version through xsd_file" do
      Dir.mktmpdir do |dir|
        path = File.join(dir, "a.xsd")
        File.write(path, plain)
        expect(ctx.xsd_file(path, schema_version: "1.1").version)
          .to eq("1.1")
      end
    end

    it "threads schema_version through xsd_set" do
      Dir.mktmpdir do |dir|
        path = File.join(dir, "a.xsd")
        File.write(path, plain)
        expect(ctx.xsd_set(path, schema_version: "1.1").version)
          .to eq("1.1")
      end
    end
  end

  describe "xs:assert on complexType" do
    let(:source) do
      <<~XSD
        <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema" #{vc_ns}>
          <xs:element name="doc">
            <xs:complexType>
              <xs:sequence>
                <xs:element name="a" type="xs:int" maxOccurs="unbounded"/>
              </xs:sequence>
              <xs:assert test="sum(a) &gt; 0"/>
            </xs:complexType>
          </xs:element>
        </xs:schema>
      XSD
    end
    let(:schema) { ctx.xsd(source) }

    it "accepts an instance satisfying the assertion" do
      expect(schema.valid?("<doc><a>5</a><a>3</a></doc>")).to be(true)
    end

    it "rejects an instance violating the assertion" do
      errors = schema.validate("<doc><a>-5</a></doc>")
      expect(errors).not_to be_empty
      expect(errors.map(&:message).join).to include("assertion")
    end

    it "reports one assertion finding, not a facade duplicate" do
      errors = schema.validate("<doc><a>-5</a></doc>")
      assertion_rows = errors.select { |e| e.message.include?("assertion") }
      expect(assertion_rows.size).to eq(1)
    end
  end

  describe "xs:assertion on simpleType" do
    let(:source) do
      <<~XSD
        <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema" #{vc_ns}>
          <xs:element name="n" type="even"/>
          <xs:simpleType name="even">
            <xs:restriction base="xs:int">
              <xs:assertion test="$value mod 2 = 0"/>
            </xs:restriction>
          </xs:simpleType>
        </xs:schema>
      XSD
    end
    let(:schema) { ctx.xsd(source) }

    it "accepts a value satisfying the assertion" do
      expect(schema.valid?("<n>4</n>")).to be(true)
    end

    it "rejects a value violating the assertion" do
      expect(schema.valid?("<n>3</n>")).to be(false)
    end
  end

  describe "conditional type assignment (xs:alternative)" do
    let(:source) do
      <<~XSD
        <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema" #{vc_ns}>
          <xs:element name="e">
            <xs:alternative test="@kind='str'" type="xs:string"/>
            <xs:alternative type="xs:int"/>
          </xs:element>
        </xs:schema>
      XSD
    end
    let(:schema) { ctx.xsd(source) }

    it "selects the matching alternative type" do
      expect(schema.valid?('<e kind="str">abc</e>')).to be(true)
      expect(schema.valid?("<e>5</e>")).to be(true)
    end

    it "enforces the selected alternative type" do
      expect(schema.valid?('<e kind="str">5</e>')).to be(true)
      expect(schema.valid?("<e>abc</e>")).to be(false)
    end
  end

  describe "xs:openContent" do
    let(:suffix_schema) do
      <<~XSD
        <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema" #{vc_ns}>
          <xs:element name="doc">
            <xs:complexType>
              <xs:openContent mode="suffix">
                <xs:any processContents="lax"/>
              </xs:openContent>
              <xs:sequence><xs:element name="a" type="xs:string"/></xs:sequence>
            </xs:complexType>
          </xs:element>
        </xs:schema>
      XSD
    end

    it "accepts wildcard content after the declared content in suffix mode" do
      schema = ctx.xsd(suffix_schema)
      expect(schema.valid?("<doc><a>x</a><extra/></doc>")).to be(true)
    end

    it "rejects wildcard content before the declared content in suffix mode" do
      schema = ctx.xsd(suffix_schema)
      expect(schema.valid?("<doc><extra/><a>x</a></doc>")).to be(false)
    end

    it "accepts interleaved wildcard content with xs:defaultOpenContent" do
      schema = ctx.xsd(<<~XSD)
        <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema" #{vc_ns}>
          <xs:defaultOpenContent mode="interleave">
            <xs:any processContents="lax"/>
          </xs:defaultOpenContent>
          <xs:element name="doc">
            <xs:complexType>
              <xs:sequence><xs:element name="a" type="xs:string"/></xs:sequence>
            </xs:complexType>
          </xs:element>
        </xs:schema>
      XSD
      expect(schema.valid?("<doc><wild/><a>x</a></doc>")).to be(true)
      expect(schema.valid?("<doc><wild/></doc>")).to be(false)
    end
  end

  describe "xs:override" do
    it "applies the overriding declaration from a file composition" do
      Dir.mktmpdir do |dir|
        base = File.join(dir, "base.xsd")
        main = File.join(dir, "main.xsd")
        File.write(base, <<~XSD)
          <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema">
            <xs:element name="e" type="xs:string"/>
          </xs:schema>
        XSD
        File.write(main, <<~XSD)
          <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema" #{vc_ns}>
            <xs:override schemaLocation="base.xsd">
              <xs:element name="e" type="xs:int"/>
            </xs:override>
          </xs:schema>
        XSD
        schema = ctx.xsd_file(main)
        expect(schema.valid?("<e>5</e>")).to be(true)
        expect(schema.valid?("<e>abc</e>")).to be(false)
      end
    end
  end

  describe "explicitTimezone facet" do
    def schema_for(value)
      ctx.xsd(<<~XSD)
        <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema" #{vc_ns}>
          <xs:element name="d" type="dt"/>
          <xs:simpleType name="dt">
            <xs:restriction base="xs:date">
              <xs:explicitTimezone value="#{value}"/>
            </xs:restriction>
          </xs:simpleType>
        </xs:schema>
      XSD
    end

    it "requires a timezone when explicitTimezone is required" do
      schema = schema_for("required")
      expect(schema.valid?("<d>2024-01-01Z</d>")).to be(true)
      expect(schema.valid?("<d>2024-01-01</d>")).to be(false)
    end

    it "prohibits a timezone when explicitTimezone is prohibited" do
      schema = schema_for("prohibited")
      expect(schema.valid?("<d>2024-01-01</d>")).to be(true)
      expect(schema.valid?("<d>2024-01-01Z</d>")).to be(false)
    end

    it "rejects an invalid explicitTimezone value at compile" do
      expect { schema_for("sometimes") }
        .to raise_error(Moxml::XSD::SchemaError, /explicitTimezone/)
    end
  end
end
