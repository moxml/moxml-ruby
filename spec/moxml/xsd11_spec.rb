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

  describe "XSD 1.1 facade acceptance" do
    it "accepts 1.1 schema attributes only under schema_version 1.1" do
      source = <<~XSD
        <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema"
          targetNamespace="urn:x" xmlns:t="urn:x"
          elementFormDefault="qualified" xpathDefaultNamespace="##targetNamespace"
          defaultAttributes="t:ag">
          <xs:attributeGroup name="ag">
            <xs:attribute name="a" type="xs:string" inheritable="true"/>
          </xs:attributeGroup>
          <xs:element name="e">
            <xs:complexType defaultAttributesApply="false">
              <xs:attribute name="b" type="xs:string" targetNamespace="urn:x"/>
            </xs:complexType>
          </xs:element>
        </xs:schema>
      XSD
      expect(ctx.xsd(source, schema_version: "1.1").version).to eq("1.1")
      expect { ctx.xsd(source, schema_version: "1.0") }
        .to raise_error(Moxml::XSD::SchemaError, /scc-attribute/)
    end

    it "accepts the minScale and maxScale facets and validates them" do
      schema = ctx.xsd(<<~XSD)
        <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema" #{vc_ns}>
          <xs:element name="n" type="t"/>
          <xs:simpleType name="t">
            <xs:restriction base="xs:decimal">
              <xs:minScale value="1"/>
              <xs:maxScale value="2"/>
            </xs:restriction>
          </xs:simpleType>
        </xs:schema>
      XSD
      expect(schema.valid?("<n>1.23</n>")).to be(true)
      expect(schema.valid?("<n>1.234</n>")).to be(false)
    end

    it "accepts relaxed xs:all occurrence constraints" do
      schema = ctx.xsd(<<~XSD)
        <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema" #{vc_ns}>
          <xs:element name="doc">
            <xs:complexType>
              <xs:all>
                <xs:element name="a" minOccurs="0" maxOccurs="5"/>
                <xs:element name="c" minOccurs="2" maxOccurs="unbounded"/>
              </xs:all>
            </xs:complexType>
          </xs:element>
        </xs:schema>
      XSD
      expect(schema.version).to eq("1.1")
    end

    it "accepts an inline complexType in an xs:alternative and resolves its type" do
      schema = ctx.xsd(<<~XSD)
        <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema" #{vc_ns}>
          <xs:element name="e" type="T">
            <xs:alternative test="@k = 'b'" type="B"/>
            <xs:alternative test="@k = 'i'">
              <xs:complexType>
                <xs:complexContent>
                  <xs:extension base="T">
                    <xs:sequence>
                      <xs:element name="i" type="xs:string"/>
                    </xs:sequence>
                  </xs:extension>
                </xs:complexContent>
              </xs:complexType>
            </xs:alternative>
          </xs:element>
          <xs:complexType name="T">
            <xs:attribute name="k" type="xs:string"/>
          </xs:complexType>
          <xs:complexType name="B">
            <xs:complexContent>
              <xs:extension base="T">
                <xs:sequence>
                  <xs:element name="b" type="xs:string"/>
                </xs:sequence>
              </xs:extension>
            </xs:complexContent>
          </xs:complexType>
        </xs:schema>
      XSD
      expect(schema.version).to eq("1.1")
    end

    it "accepts XSD 1.1 key and keyref @ref constraints" do
      schema = ctx.xsd(<<~XSD)
        <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema" #{vc_ns}
          targetNamespace="urn:p" xmlns:p="urn:p" elementFormDefault="qualified">
          <xs:element name="doc">
            <xs:complexType>
              <xs:choice maxOccurs="unbounded">
                <xs:element name="chap">
                  <xs:complexType>
                    <xs:sequence>
                      <xs:element name="sec" maxOccurs="unbounded">
                        <xs:complexType>
                          <xs:attribute name="nr" type="xs:string"/>
                        </xs:complexType>
                      </xs:element>
                    </xs:sequence>
                  </xs:complexType>
                  <xs:key name="u">
                    <xs:selector xpath="p:sec"/>
                    <xs:field xpath="@nr"/>
                  </xs:key>
                </xs:element>
                <xs:element name="appx">
                  <xs:complexType>
                    <xs:sequence>
                      <xs:element name="sec" maxOccurs="unbounded">
                        <xs:complexType>
                          <xs:attribute name="nr" type="xs:string"/>
                        </xs:complexType>
                      </xs:element>
                    </xs:sequence>
                  </xs:complexType>
                  <xs:key ref="p:u"/>
                </xs:element>
              </xs:choice>
            </xs:complexType>
          </xs:element>
        </xs:schema>
      XSD
      expect(schema.version).to eq("1.1")
    end

    it "ignores version-controlled elements above the active version" do
      schema = ctx.xsd(<<~XSD)
        <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema" #{vc_ns}>
          <xs:element name="d">
            <xs:simpleType>
              <xs:restriction base="xs:date">
                <xs:last-day-of-month value="true" vc:minVersion="5.0"/>
              </xs:restriction>
            </xs:simpleType>
          </xs:element>
        </xs:schema>
      XSD
      expect(schema.valid?("<d>2024-01-01</d>")).to be(true)
    end

    it "collapses whitespace in boolean schema attributes" do
      schema = ctx.xsd(<<~XSD)
        <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema" #{vc_ns}>
          <xs:element name="doc">
            <xs:complexType mixed=" 1 ">
              <xs:sequence>
                <xs:element name="a" type="xs:string" minOccurs="0"/>
              </xs:sequence>
            </xs:complexType>
          </xs:element>
        </xs:schema>
      XSD
      expect(schema.version).to eq("1.1")
    end
  end

  describe "XSD 1.1 second-pass validation" do
    it "rejects a circular simpleType derivation graph" do
      source = <<~XSD
        <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema" #{vc_ns}>
          <xs:simpleType name="chap">
            <xs:union memberTypes="dt xs:time"/>
          </xs:simpleType>
          <xs:simpleType name="dt">
            <xs:union memberTypes="xs:date chap"/>
          </xs:simpleType>
        </xs:schema>
      XSD
      expect { ctx.xsd(source, schema_version: "1.1") }
        .to raise_error(Moxml::XSD::SchemaError, /st-props-correct/)
    end

    it "rejects xs:anyAtomicType as restriction base, list item and union member" do
      restriction = <<~XSD
        <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema">
          <xs:simpleType name="t"><xs:restriction base="xs:anyAtomicType"/></xs:simpleType>
        </xs:schema>
      XSD
      list = <<~XSD
        <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema">
          <xs:simpleType name="t"><xs:list itemType="xs:anyAtomicType"/></xs:simpleType>
        </xs:schema>
      XSD
      union = <<~XSD
        <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema">
          <xs:simpleType name="t"><xs:union memberTypes="xs:anyAtomicType xs:string"/></xs:simpleType>
        </xs:schema>
      XSD
      [restriction, list, union].each do |source|
        expect { ctx.xsd(source, schema_version: "1.1") }
          .to raise_error(Moxml::XSD::SchemaError, /anyAtomicType/)
      end
    end

    it "requires an enumeration facet for xs:NOTATION restrictions" do
      source = <<~XSD
        <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema" #{vc_ns}>
          <xs:simpleType name="notationType">
            <xs:restriction base="xs:NOTATION">
              <xs:pattern value=".*"/>
            </xs:restriction>
          </xs:simpleType>
        </xs:schema>
      XSD
      expect { ctx.xsd(source, schema_version: "1.1") }
        .to raise_error(Moxml::XSD::SchemaError, /enumeration/)
    end

    it "rejects a default value that misses an enumeration facet" do
      source = <<~XSD
        <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema">
          <xs:element name="root">
            <xs:complexType>
              <xs:attribute name="id1" type="valueConstr" default="zxc"/>
            </xs:complexType>
          </xs:element>
          <xs:simpleType name="valueConstr">
            <xs:restriction base="xs:ID">
              <xs:enumeration value="asd"/>
            </xs:restriction>
          </xs:simpleType>
        </xs:schema>
      XSD
      expect { ctx.xsd(source, schema_version: "1.1") }
        .to raise_error(Moxml::XSD::SchemaError, /scc-value-constraint/)
    end

    it "rejects an identity constraint @ref of a different category" do
      source = <<~XSD
        <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema" #{vc_ns}
          targetNamespace="urn:p" xmlns:p="urn:p" elementFormDefault="qualified">
          <xs:element name="doc">
            <xs:complexType>
              <xs:sequence>
                <xs:element name="sec" maxOccurs="unbounded">
                  <xs:complexType><xs:attribute name="nr" type="xs:string"/></xs:complexType>
                </xs:element>
              </xs:sequence>
            </xs:complexType>
            <xs:key name="One"><xs:selector xpath="p:sec"/><xs:field xpath="@nr"/></xs:key>
            <xs:unique ref="p:One"/>
          </xs:element>
        </xs:schema>
      XSD
      expect { ctx.xsd(source, schema_version: "1.1") }
        .to raise_error(Moxml::XSD::SchemaError, /src-identity-constraint/)
    end

    it "rejects a multi-head substitution member not substitutable for every head" do
      source = <<~XSD
        <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema" #{vc_ns}>
          <xs:element name="elem0" type="xs:string"/>
          <xs:element name="elem1" type="xs:integer"/>
          <xs:element name="elem2" type="xs:string" substitutionGroup="elem0 elem1"/>
        </xs:schema>
      XSD
      expect { ctx.xsd(source, schema_version: "1.1") }
        .to raise_error(Moxml::XSD::SchemaError, /cos-equiv-derived-ok/)
    end

    it "keeps the engine CTA verdict instead of dismissing it" do
      schema = ctx.xsd(<<~XSD, schema_version: "1.1")
        <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema" #{vc_ns}>
          <xs:element name="message" type="T">
            <xs:alternative test="@min = 1" type="Treq"/>
          </xs:element>
          <xs:complexType name="T">
            <xs:sequence>
              <xs:element name="e" minOccurs="0" maxOccurs="unbounded" type="xs:decimal"/>
            </xs:sequence>
            <xs:attribute name="min" type="xs:integer"/>
          </xs:complexType>
          <xs:complexType name="Treq">
            <xs:complexContent>
              <xs:restriction base="T">
                <xs:sequence>
                  <xs:element name="e" minOccurs="1" maxOccurs="unbounded" type="xs:decimal"/>
                </xs:sequence>
              </xs:restriction>
            </xs:complexContent>
          </xs:complexType>
        </xs:schema>
      XSD
      expect(schema.valid?('<message min="1"><e>1</e></message>')).to be(true)
      expect(schema.valid?('<message min="1"></message>')).to be(false)
    end

    it "keeps version-controlled attribute pruning enforceable" do
      schema = ctx.xsd(<<~XSD, schema_version: "1.1")
        <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema" #{vc_ns}>
          <xs:element name="temp">
            <xs:complexType>
              <xs:sequence/>
              <xs:attribute name="x" use="required" vc:typeUnavailable="xs:integer"/>
              <xs:attribute name="y" use="optional"/>
            </xs:complexType>
          </xs:element>
        </xs:schema>
      XSD
      expect(schema.valid?('<temp x="204"/>')).to be(false)
    end

    it "allows multiple ID attributes under schema_version 1.1" do
      schema = ctx.xsd(<<~XSD, schema_version: "1.1")
        <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema" #{vc_ns}>
          <xs:element name="doc">
            <xs:complexType>
              <xs:attribute name="id-one" type="xs:ID"/>
              <xs:attribute name="id-two" type="xs:ID"/>
            </xs:complexType>
          </xs:element>
        </xs:schema>
      XSD
      expect(schema.valid?('<doc id-one="a" id-two="b"/>')).to be(true)
    end

    it "decodes UTF-16 schema files for facade validation" do
      Dir.mktmpdir do |dir|
        path = File.join(dir, "utf16.xsd")
        source = <<~XSD
          <?xml version="1.0" encoding="UTF-16"?>
          <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema">
            <xs:element name="root">
              <xs:complexType>
                <xs:attribute name="e1" type="entities" default="asd qws"/>
              </xs:complexType>
            </xs:element>
            <xs:simpleType name="entities">
              <xs:restriction base="xs:ENTITIES">
                <xs:enumeration value="asd qwe"/>
              </xs:restriction>
            </xs:simpleType>
          </xs:schema>
        XSD
        File.binwrite(path, "\xFF\xFE".b + source.encode("UTF-16LE").b)
        expect { ctx.xsd_file(path, schema_version: "1.1") }
          .to raise_error(Moxml::XSD::SchemaError, /scc-value-constraint/)
      end
    end
  end

  describe "XSD 1.1 final-pass validation and engine regressions" do
    it "rejects a CTA test referencing an undeclared variable" do
      source = <<~XSD
        <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema" #{vc_ns}>
          <xs:element name="message" type="xs:string">
            <xs:alternative test="$missing = 'x'" type="xs:string"/>
          </xs:element>
        </xs:schema>
      XSD
      expect { ctx.xsd(source, schema_version: "1.1") }
        .to raise_error(Moxml::XSD::SchemaError, /undeclared variable/)
    end

    it "rejects a CTA test using a user-defined type in instance of" do
      source = <<~XSD
        <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema" #{vc_ns}
          targetNamespace="urn:x" xmlns:tns="urn:x">
          <xs:element name="doc" type="xs:string">
            <xs:alternative test=". instance of tns:small" type="xs:string"/>
          </xs:element>
          <xs:simpleType name="small">
            <xs:restriction base="xs:int"><xs:maxInclusive value="1"/></xs:restriction>
          </xs:simpleType>
        </xs:schema>
      XSD
      expect { ctx.xsd(source, schema_version: "1.1") }
        .to raise_error(Moxml::XSD::SchemaError, /user-defined type/)
    end

    it "rejects an openContent restriction without an explicit particle" do
      source = <<~XSD
        <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema" #{vc_ns}>
          <xs:complexType name="ProductType">
            <xs:openContent><xs:any namespace="##any"/></xs:openContent>
            <xs:sequence>
              <xs:element name="child1" type="xs:string" minOccurs="0"/>
            </xs:sequence>
          </xs:complexType>
          <xs:complexType name="Restricted">
            <xs:complexContent>
              <xs:restriction base="ProductType">
                <xs:openContent><xs:any namespace="##other"/></xs:openContent>
              </xs:restriction>
            </xs:complexContent>
          </xs:complexType>
        </xs:schema>
      XSD
      expect { ctx.xsd(source, schema_version: "1.1") }
        .to raise_error(Moxml::XSD::SchemaError, /openContent/)
    end

    it "rejects extending an empty xs:all content model" do
      source = <<~XSD
        <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema" #{vc_ns}>
          <xs:complexType name="b" mixed="true"><xs:all/></xs:complexType>
          <xs:complexType name="ext">
            <xs:complexContent mixed="true">
              <xs:extension base="b">
                <xs:all>
                  <xs:element name="d" minOccurs="0" maxOccurs="2"/>
                  <xs:element name="e" minOccurs="0" maxOccurs="4"/>
                </xs:all>
              </xs:extension>
            </xs:complexContent>
          </xs:complexType>
          <xs:element name="doc" type="ext"/>
        </xs:schema>
      XSD
      expect { ctx.xsd(source, schema_version: "1.1") }
        .to raise_error(Moxml::XSD::SchemaError, /empty xs:all/)
    end

    it "merges extension attribute wildcard notQName exclusions" do
      source = <<~XSD
        <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema" #{vc_ns}>
          <xs:complexType name="B">
            <xs:sequence/>
            <xs:anyAttribute notQName="##defined no-surprise" processContents="skip"/>
          </xs:complexType>
          <xs:complexType name="E">
            <xs:complexContent>
              <xs:extension base="B">
                <xs:sequence/>
                <xs:anyAttribute notNamespace="http://www.w3.org/XML/1998/namespace"
                  notQName="surprise no-surprise" processContents="skip"/>
              </xs:extension>
            </xs:complexContent>
          </xs:complexType>
          <xs:element name="e" type="E"/>
          <xs:attribute name="surprise" type="xs:boolean"/>
        </xs:schema>
      XSD
      schema = ctx.xsd(source, schema_version: "1.1")
      expect(schema.valid?("<e surprise=\"true\"/>")).to be(true)
      expect(schema.valid?("<e no-surprise=\"true\"/>")).to be(false)
    end

    it "rejects an instance whose element type is an abstract complexType" do
      schema = ctx.xsd(<<~XSD, schema_version: "1.1")
        <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema" #{vc_ns}>
          <xs:complexType name="t_abs" abstract="true">
            <xs:sequence><xs:element name="el" type="xs:string"/></xs:sequence>
          </xs:complexType>
          <xs:element name="root" type="t_abs"/>
        </xs:schema>
      XSD
      expect(schema.valid?("<root><el>x</el></root>")).to be(false)
    end

    it "compares unique constraint doubles in the value space" do
      schema = ctx.xsd(<<~XSD, schema_version: "1.1")
        <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema" #{vc_ns}>
          <xs:element name="root">
            <xs:complexType>
              <xs:sequence>
                <xs:element name="sub" minOccurs="0" maxOccurs="unbounded">
                  <xs:complexType>
                    <xs:sequence><xs:element name="idelt" type="xs:double"/></xs:sequence>
                  </xs:complexType>
                </xs:element>
              </xs:sequence>
            </xs:complexType>
            <xs:unique name="u">
              <xs:selector xpath="sub"/>
              <xs:field xpath="idelt"/>
            </xs:unique>
          </xs:element>
        </xs:schema>
      XSD
      expect(schema.valid?("<root><sub><idelt>17.1e0</idelt></sub>" \
                           "<sub><idelt>171e-1</idelt></sub></root>")).to be(false)
    end

    it "rejects a QName attribute whose prefix is unbound in the instance" do
      schema = ctx.xsd(<<~XSD, schema_version: "1.1")
        <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema" #{vc_ns}>
          <xs:element name="message">
            <xs:complexType><xs:attribute name="kind" type="xs:QName"/></xs:complexType>
          </xs:element>
        </xs:schema>
      XSD
      expect(schema.valid?('<message kind="saxon:assign"/>')).to be(false)
      expect(schema.valid?('<message xmlns:saxon="urn:s" kind="saxon:assign"/>')).to be(true)
    end

    it "rejects XML 1.1 control references inside NMTOKENS" do
      schema = ctx.xsd(<<~XSD, schema_version: "1.1")
        <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema">
          <xs:element name="doc">
            <xs:complexType>
              <xs:sequence>
                <xs:element name="item" maxOccurs="unbounded" type="xs:NMTOKENS"/>
              </xs:sequence>
            </xs:complexType>
          </xs:element>
        </xs:schema>
      XSD
      expect(schema.valid?("<?xml version=\"1.1\"?><doc><item>ABC DEF</item></doc>")).to be(true)
      expect(schema.valid?("<?xml version=\"1.1\"?><doc><item>ABC&#xc;DEF</item></doc>")).to be(false)
      expect(schema.valid?("<?xml version=\"1.1\"?><doc><item>ABC&#x85;DEF</item></doc>")).to be(false)
    end

    it "selects CTA alternatives with resolve-QName and xs:QName" do
      schema = ctx.xsd(<<~XSD, schema_version: "1.1")
        <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema" #{vc_ns}>
          <xs:element name="message" type="T">
            <xs:alternative test="resolve-QName(@kind,.) = xs:QName('xs:int')" type="Tint"/>
          </xs:element>
          <xs:complexType name="T">
            <xs:attribute name="kind" type="xs:QName"/>
            <xs:attribute name="value" type="xs:string"/>
          </xs:complexType>
          <xs:complexType name="Tint">
            <xs:complexContent>
              <xs:restriction base="T">
                <xs:attribute name="value" type="xs:int"/>
              </xs:restriction>
            </xs:complexContent>
          </xs:complexType>
        </xs:schema>
      XSD
      expect(schema.valid?('<message xmlns:xsd="http://www.w3.org/2001/XMLSchema" ' \
                           'kind="xsd:int" value="12"/>')).to be(true)
      expect(schema.valid?('<message xmlns:xsd="http://www.w3.org/2001/XMLSchema" ' \
                           'kind="xsd:int" value="oops"/>')).to be(false)
    end

    it "rejects an assertion that calls doc()" do
      schema = ctx.xsd(<<~XSD, schema_version: "1.1")
        <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema" #{vc_ns}>
          <xs:element name="doc">
            <xs:complexType>
              <xs:sequence><xs:element name="a" type="xs:string"/></xs:sequence>
              <xs:assert test="doc('other.xml')//a = a"/>
            </xs:complexType>
          </xs:element>
        </xs:schema>
      XSD
      expect(schema.valid?("<doc><a>x</a></doc>")).to be(false)
    end

    it "accepts a valid union member restriction and rejects a union subset" do
      valid = <<~XSD
        <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema" #{vc_ns}>
          <xs:complexType name="doc-type">
            <xs:sequence><xs:element name="chap" type="chap"/></xs:sequence>
          </xs:complexType>
          <xs:complexType name="sub-doc-type">
            <xs:complexContent>
              <xs:restriction base="doc-type">
                <xs:sequence><xs:element name="chap" type="sub-chap"/></xs:sequence>
              </xs:restriction>
            </xs:complexContent>
          </xs:complexType>
          <xs:simpleType name="chap">
            <xs:union memberTypes="xs:date xs:dateTime xs:time"/>
          </xs:simpleType>
          <xs:simpleType name="sub-chap"><xs:restriction base="xs:date"/></xs:simpleType>
        </xs:schema>
      XSD
      expect(ctx.xsd(valid, schema_version: "1.1").version).to eq("1.1")
      invalid = valid.sub(
        '<xs:simpleType name="sub-chap"><xs:restriction base="xs:date"/></xs:simpleType>',
        '<xs:simpleType name="sub-chap">' \
        '<xs:union memberTypes="xs:date xs:time"/></xs:simpleType>',
      )
      expect { ctx.xsd(invalid, schema_version: "1.1") }
        .to raise_error(Moxml::XSD::SchemaError, /derivation-ok-restriction/)
    end
  end
end
