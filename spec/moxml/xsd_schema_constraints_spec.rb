# frozen_string_literal: true

require "spec_helper"
require "tmpdir"

# Processing model §Validation (normative): pinned here.

# #916: the facade's schema compile gate. XSD Schema Component
# Constraints the engine does not model are re-checked from the
# schema source (Moxml::XSD::SchemaCheck) and rejected with
# Moxml::XSD::SchemaError; the engine's own compile errors are
# trusted except for the classes the facade re-evaluates itself.
RSpec.describe "Moxml::XSD schema compile constraints (#916)" do
  let(:ctx) { Moxml.new(:leptris) }

  before do
    skip "leptris XSD engine required" unless
      Moxml::XSD.supported?(ctx) &&
        Moxml::Adapter::Leptris::XSD_SUPPORTED
  end

  def wrap(body, attrs = "")
    %(<xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema" #{attrs}>#{body}</xs:schema>)
  end

  def expect_invalid(source, rule = nil)
    expect { ctx.xsd(source) }.to raise_error(Moxml::XSD::SchemaError) do |error|
      expect(error.findings).not_to be_empty
      expect(error.message).to start_with("schema compile failed:")
      if rule
        expect("#{error.message}\n#{error.findings.join('\n')}")
          .to include(rule)
      end
    end
  end

  def expect_valid(source)
    expect { ctx.xsd(source) }.not_to raise_error
  end

  describe "naming and declarations" do
    it "rejects non-NCName component names" do
      expect_invalid(wrap('<xs:element name=":bar" type="xs:string"/>'),
                     "scc-name")
    end

    it "rejects duplicate global declarations" do
      expect_invalid(wrap(
                       '<xs:element name="a" type="xs:string"/>' \
                       '<xs:element name="a" type="xs:string"/>',
                     ), "scc-duplicate")
    end

    it "rejects a name shared by a complexType and a simpleType" do
      expect_invalid(wrap(
                       '<xs:simpleType name="t"><xs:restriction base="xs:string"/></xs:simpleType>' \
                       '<xs:complexType name="t"><xs:sequence/></xs:complexType>',
                     ), "ct-props-correct")
    end

    it "rejects an empty targetNamespace" do
      expect_invalid(wrap("", 'targetNamespace=""'), "scc-targetNamespace")
    end

    it "rejects an invalid elementFormDefault" do
      expect_invalid(wrap("", 'elementFormDefault=""'), "scc-schema")
    end
  end

  describe "occurrence and particles" do
    it "rejects minOccurs exceeding maxOccurs" do
      expect_invalid(wrap(
                       '<xs:element name="r"><xs:complexType><xs:sequence minOccurs="2" ' \
                       'maxOccurs="1"><xs:element name="a"/></xs:sequence>' \
                       "</xs:complexType></xs:element>",
                     ), "occurrence")
    end

    it "rejects a named group definition carrying maxOccurs" do
      expect_invalid(wrap(
                       '<xs:group name="g" maxOccurs="2"><xs:sequence>' \
                       '<xs:element name="a"/></xs:sequence></xs:group>',
                     ), "scc-group")
    end

    it "rejects a duplicated element inside xs:all" do
      expect_invalid(wrap(
                       '<xs:element name="r"><xs:complexType><xs:all>' \
                       '<xs:element name="a"/><xs:element name="a"/>' \
                       "</xs:all></xs:complexType></xs:element>",
                     ), "scc-all")
    end

    it "rejects an element declared with inconsistent types" do
      expect_invalid(wrap(
                       '<xs:element name="r"><xs:complexType><xs:sequence>' \
                       '<xs:element name="a" type="xs:string"/>' \
                       '<xs:element name="a" type="xs:integer"/>' \
                       "</xs:sequence></xs:complexType></xs:element>",
                     ), "cos-element-consistent")
    end
  end

  describe "complexType derivation and content" do
    it "rejects attributes before the content model particle" do
      expect_invalid(wrap(
                       '<xs:complexType name="t"><xs:attribute name="a"/>' \
                       '<xs:sequence><xs:element name="e"/></xs:sequence></xs:complexType>',
                     ), "scc-complexType")
    end

    it "rejects extending a non-empty xs:all content model" do
      expect_invalid(wrap(
                       '<xs:complexType name="b"><xs:all><xs:element name="a"/></xs:all>' \
                       "</xs:complexType>" \
                       '<xs:complexType name="d"><xs:complexContent>' \
                       '<xs:extension base="b"><xs:all><xs:element name="c"/></xs:all>' \
                       "</xs:extension></xs:complexContent></xs:complexType>",
                     ), "cos-ct-extends")
    end

    it "rejects a simpleContent restriction whose base is a simple type" do
      expect_invalid(wrap(
                       '<xs:complexType name="t"><xs:simpleContent>' \
                       '<xs:restriction base="xs:string"/></xs:simpleContent></xs:complexType>',
                     ), "scc-simpleContent")
    end

    it "rejects deriving a type from itself outside a redefine" do
      expect_invalid(wrap(
                       '<xs:complexType name="t"><xs:complexContent>' \
                       '<xs:extension base="t"/></xs:complexContent></xs:complexType>',
                     ), "derivation-circular")
    end

    it "rejects an xs:all extension particle on a sequence base" do
      expect_invalid(wrap(
                       '<xs:complexType name="b"><xs:sequence><xs:element name="a"/>' \
                       "</xs:sequence></xs:complexType>" \
                       '<xs:complexType name="d"><xs:complexContent>' \
                       '<xs:extension base="b"><xs:all><xs:element name="c"/></xs:all>' \
                       "</xs:extension></xs:complexContent></xs:complexType>",
                     ), "cos-ct-extends")
    end

    it "accepts an attribute-only extension of a mixed base type" do
      # NISO STS shape (#952): the extension's effective content is empty,
      # so it inherits the mixed content type of its base.
      schema = ctx.xsd(wrap(
                         '<xs:complexType name="mixedBase" mixed="true">' \
                         '<xs:sequence minOccurs="0" maxOccurs="unbounded">' \
                         '<xs:element name="em" type="xs:string"/></xs:sequence>' \
                         "</xs:complexType>" \
                         '<xs:complexType name="derived"><xs:complexContent>' \
                         '<xs:extension base="mixedBase">' \
                         '<xs:attribute name="lang" type="xs:string"/>' \
                         "</xs:extension></xs:complexContent></xs:complexType>" \
                         '<xs:element name="p" type="derived"/>',
                       ))
      expect(schema.compile_error).to be_nil
    end

    it "accepts a mixed extension of a mixed base type" do
      expect_valid(wrap(
                     '<xs:complexType name="b" mixed="true"><xs:sequence>' \
                     '<xs:element name="a" type="xs:string"/></xs:sequence>' \
                     "</xs:complexType>" \
                     '<xs:complexType name="d" mixed="true"><xs:complexContent>' \
                     '<xs:extension base="b"><xs:sequence>' \
                     '<xs:element name="c" type="xs:string"/></xs:sequence>' \
                     "</xs:extension></xs:complexContent></xs:complexType>",
                   ))
    end

    it "rejects an element-only extension of a mixed base type" do
      expect_invalid(wrap(
                       '<xs:complexType name="b" mixed="true"><xs:sequence>' \
                       '<xs:element name="a" type="xs:string"/></xs:sequence>' \
                       "</xs:complexType>" \
                       '<xs:complexType name="d"><xs:complexContent>' \
                       '<xs:extension base="b"><xs:sequence>' \
                       '<xs:element name="c" type="xs:string"/></xs:sequence>' \
                       "</xs:extension></xs:complexContent></xs:complexType>",
                     ), "derivation-ok")
    end

    it "rejects a mixed extension of an element-only base type" do
      expect_invalid(wrap(
                       '<xs:complexType name="b"><xs:sequence>' \
                       '<xs:element name="a" type="xs:string"/></xs:sequence>' \
                       "</xs:complexType>" \
                       '<xs:complexType name="d" mixed="true"><xs:complexContent>' \
                       '<xs:extension base="b"><xs:sequence>' \
                       '<xs:element name="c" type="xs:string"/></xs:sequence>' \
                       "</xs:extension></xs:complexContent></xs:complexType>",
                     ), "derivation-ok")
    end

    it "rejects a mixed extension with no particle of an element-only base type" do
      expect_invalid(wrap(
                       '<xs:complexType name="b"><xs:sequence>' \
                       '<xs:element name="a" type="xs:string"/></xs:sequence>' \
                       "</xs:complexType>" \
                       '<xs:complexType name="d" mixed="true"><xs:complexContent>' \
                       '<xs:extension base="b">' \
                       '<xs:attribute name="x" type="xs:string"/>' \
                       "</xs:extension></xs:complexContent></xs:complexType>",
                     ), "derivation-ok")
    end

    it "accepts an empty-content extension of a mixed base type" do
      expect_valid(wrap(
                     '<xs:complexType name="b" mixed="true"><xs:sequence>' \
                     '<xs:element name="a" type="xs:string"/></xs:sequence>' \
                     "</xs:complexType>" \
                     '<xs:complexType name="d"><xs:complexContent>' \
                     '<xs:extension base="b"><xs:sequence/>' \
                     "</xs:extension></xs:complexContent></xs:complexType>",
                   ))
    end

    it "accepts a mixed extension of an empty base type" do
      expect_valid(wrap(
                     '<xs:complexType name="b">' \
                     '<xs:attribute name="x" type="xs:string"/></xs:complexType>' \
                     '<xs:complexType name="d" mixed="true"><xs:complexContent>' \
                     '<xs:extension base="b"><xs:sequence>' \
                     '<xs:element name="c" type="xs:string"/></xs:sequence>' \
                     "</xs:extension></xs:complexContent></xs:complexType>",
                   ))
    end
  end

  describe "simple types and facets" do
    it "rejects a restriction whose base is xs:anySimpleType" do
      expect_invalid(wrap(
                       '<xs:simpleType name="t"><xs:restriction base="xs:anySimpleType"/>' \
                       "</xs:simpleType>",
                     ), "cos-st-restricts")
    end

    it "rejects a simpleType with two content children" do
      expect_invalid(wrap(
                       '<xs:simpleType name="t"><xs:restriction base="xs:string"/>' \
                       '<xs:list itemType="xs:string"/></xs:simpleType>',
                     ), "scc-simpleType")
    end

    it "rejects a list whose item type is itself a list" do
      expect_invalid(wrap(
                       '<xs:simpleType name="l"><xs:list itemType="xs:int"/></xs:simpleType>' \
                       '<xs:simpleType name="ll"><xs:list itemType="l"/></xs:simpleType>',
                     ), "scc-list")
    end

    it "rejects a facet not applicable to the base type" do
      expect_invalid(wrap(
                       '<xs:simpleType name="t"><xs:restriction base="xs:boolean">' \
                       '<xs:length value="2"/></xs:restriction></xs:simpleType>',
                     ), "facet-applicability")
    end

    it "rejects an invalid facet value lexical" do
      expect_invalid(wrap(
                       '<xs:simpleType name="t"><xs:restriction base="xs:string">' \
                       '<xs:minLength value="-1"/></xs:restriction></xs:simpleType>',
                     ), "facet-value")
    end

    it "rejects an empty value space from crossing min/max facets" do
      expect_invalid(wrap(
                       '<xs:simpleType name="t"><xs:restriction base="xs:integer">' \
                       '<xs:minExclusive value="7"/><xs:maxExclusive value="1"/>' \
                       "</xs:restriction></xs:simpleType>",
                     ), "cross-facet")
    end

    it "rejects an invalid XSD regular expression pattern" do
      expect_invalid(wrap(
                       '<xs:simpleType name="t"><xs:restriction base="xs:string">' \
                       '<xs:pattern value="a**"/></xs:restriction></xs:simpleType>',
                     ), "pattern facet")
    end

    it "accepts a valid XSD pattern the engine's dialect rejects" do
      source = wrap(
        '<xs:element name="a" type="greek"/>' \
        '<xs:simpleType name="greek"><xs:restriction base="xs:string">' \
        '<xs:pattern value="\p{IsGreek}+"/></xs:restriction></xs:simpleType>',
      )
      schema = ctx.xsd(source)
      expect(schema.compile_error).to be_nil
      expect(schema.valid?("<a>αβ</a>")).to be(true)
      expect(schema.valid?("<a>ab</a>")).to be(false)
    end

    it "rejects an oversized integer bound facet value" do
      expect_invalid(wrap(
                       '<xs:simpleType name="t"><xs:restriction base="xs:int">' \
                       '<xs:maxInclusive value="2147483648"/></xs:restriction>' \
                       "</xs:simpleType>",
                     ), "facet-value")
    end

    it "rejects a whiteSpace facet less restrictive than the base" do
      expect_invalid(wrap(
                       '<xs:simpleType name="a"><xs:restriction base="xs:string">' \
                       '<xs:whiteSpace value="collapse"/></xs:restriction></xs:simpleType>' \
                       '<xs:simpleType name="b"><xs:restriction base="a">' \
                       '<xs:whiteSpace value="replace"/></xs:restriction></xs:simpleType>',
                     ), "whiteSpace-valid-restriction")
    end
  end

  describe "attributes and attribute groups" do
    it "rejects an attribute ref pointing at a complex type" do
      expect_invalid(wrap(
                       '<xs:attribute name="bar" type="ct"/>' \
                       '<xs:complexType name="ct"/>',
                     ), "scc-type-ref")
    end

    it "rejects a prohibited attribute use with a default" do
      expect_invalid(wrap(
                       '<xs:complexType name="t"><xs:attribute name="a" ' \
                       'use="prohibited" default="x"/></xs:complexType>',
                     ), "scc-attribute")
    end

    it "rejects an xs:ID attribute carrying a fixed value" do
      expect_invalid(wrap(
                       '<xs:complexType name="t"><xs:attribute name="id" ' \
                       'type="xs:ID" fixed="a"/></xs:complexType>',
                     ), "a-props-correct")
    end

    it "rejects a circular attributeGroup reference" do
      expect_invalid(wrap(
                       '<xs:attributeGroup name="g"><xs:attributeGroup ref="g"/>' \
                       "</xs:attributeGroup>",
                     ), "ct-props-correct")
    end

    it "rejects the same attribute declared twice in an attributeGroup" do
      expect_invalid(wrap(
                       '<xs:attributeGroup name="g"><xs:attribute name="a"/>' \
                       '<xs:attribute name="a"/></xs:attributeGroup>',
                     ), "ct-props-correct")
    end

    it "rejects an attribute declaration in the XMLSchema-instance namespace" do
      expect_invalid(wrap(
                       '<xs:attribute name="a" type="xs:string"/>',
                       'targetNamespace="http://www.w3.org/2001/XMLSchema-instance"',
                     ), "scc-no-xsi")
    end
  end

  describe "wildcards" do
    it "rejects an unknown ## namespace token" do
      expect_invalid(wrap(
                       '<xs:element name="r"><xs:complexType><xs:sequence>' \
                       '<xs:any namespace="##anyAttribute"/></xs:sequence>' \
                       "</xs:complexType></xs:element>",
                     ), "scc-wildcard")
    end

    it "rejects ##any combined with other namespace tokens" do
      expect_invalid(wrap(
                       '<xs:element name="r"><xs:complexType><xs:sequence>' \
                       '<xs:any namespace="##any ##targetNamespace"/></xs:sequence>' \
                       "</xs:complexType></xs:element>",
                     ), "scc-wildcard")
    end

    it "rejects two xs:anyAttribute declarations" do
      expect_invalid(wrap(
                       '<xs:element name="r"><xs:complexType><xs:simpleContent>' \
                       '<xs:extension base="xs:string"><xs:anyAttribute/>' \
                       "<xs:anyAttribute/></xs:extension></xs:simpleContent>" \
                       "</xs:complexType></xs:element>",
                     ), "scc-simpleContent")
    end
  end

  describe "identity constraints" do
    it "rejects duplicate identity constraint names" do
      expect_invalid(wrap(
                       '<xs:element name="r"><xs:complexType><xs:sequence>' \
                       '<xs:element name="a" maxOccurs="unbounded"><xs:complexType>' \
                       '<xs:attribute name="k" type="xs:string"/></xs:complexType>' \
                       "</xs:element></xs:sequence></xs:complexType>" \
                       '<xs:unique name="u"><xs:selector xpath=".//a"/>' \
                       '<xs:field xpath="@k"/></xs:unique>' \
                       '<xs:unique name="u"><xs:selector xpath=".//a"/>' \
                       '<xs:field xpath="@k"/></xs:unique></xs:element>',
                     ), "src-identity-constraint-definition")
    end

    it "rejects a selector that follows a field" do
      expect_invalid(wrap(
                       '<xs:element name="r"><xs:complexType><xs:sequence>' \
                       '<xs:element name="a" maxOccurs="unbounded"><xs:complexType>' \
                       '<xs:attribute name="k" type="xs:string"/></xs:complexType>' \
                       "</xs:element></xs:sequence></xs:complexType>" \
                       '<xs:unique name="u"><xs:field xpath="@k"/>' \
                       '<xs:selector xpath=".//a"/></xs:unique></xs:element>',
                     ), "scc-ic")
    end

    it "rejects selector XPath outside the restricted subset" do
      expect_invalid(wrap(
                       '<xs:element name="r"><xs:complexType><xs:sequence>' \
                       '<xs:element name="a" maxOccurs="unbounded"/></xs:sequence>' \
                       "</xs:complexType>" \
                       '<xs:unique name="u"><xs:selector xpath="self::*"/>' \
                       '<xs:field xpath="."/></xs:unique></xs:element>',
                     ), "c-selector-xpath")
    end

    it "accepts the child axis in a selector" do
      expect_valid(wrap(
                     '<xs:element name="r"><xs:complexType><xs:sequence>' \
                     '<xs:element name="a" maxOccurs="unbounded"><xs:complexType>' \
                     '<xs:attribute name="k" type="xs:string"/></xs:complexType>' \
                     "</xs:element></xs:sequence></xs:complexType>" \
                     '<xs:unique name="u"><xs:selector xpath="child::a"/>' \
                     '<xs:field xpath="@k"/></xs:unique></xs:element>',
                   ))
    end
  end

  describe "schemas with local composition" do
    it "rejects an include whose target namespace differs" do
      Dir.mktmpdir do |dir|
        File.write(File.join(dir, "b.xsd"), wrap(
                                              '<xs:element name="e" type="xs:string"/>', 'targetNamespace="a"'
                                            ))
        main = File.join(dir, "a.xsd")
        File.write(main, wrap(
                           '<xs:include schemaLocation="b.xsd"/>', 'targetNamespace="b"'
                         ))
        expect { ctx.xsd_file(main) }
          .to raise_error(Moxml::XSD::SchemaError, /scc-include-tns/)
      end
    end

    it "rejects an import whose namespace does not match the target" do
      Dir.mktmpdir do |dir|
        File.write(File.join(dir, "b.xsd"), wrap(
                                              '<xs:element name="e" type="xs:string"/>', 'targetNamespace="b"'
                                            ))
        main = File.join(dir, "a.xsd")
        File.write(main, wrap(
                           '<xs:import namespace="c" schemaLocation="b.xsd"/>',
                           'targetNamespace="a"',
                         ))
        expect { ctx.xsd_file(main) }
          .to raise_error(Moxml::XSD::SchemaError, /import|namespace/)
      end
    end

    it "rejects a QName referencing an un-imported namespace" do
      Dir.mktmpdir do |dir|
        File.write(File.join(dir, "b.xsd"), wrap(
                                              '<xs:element name="e" type="xs:string"/>', 'targetNamespace="b"'
                                            ))
        main = File.join(dir, "a.xsd")
        File.write(main, wrap(
                           '<xs:import namespace="b" schemaLocation="b.xsd"/>' \
                           '<xs:complexType name="t"><xs:sequence>' \
                           '<xs:element name="c" type="c:ct"/></xs:sequence>' \
                           "</xs:complexType>",
                           'targetNamespace="a" xmlns:c="c"',
                         ))
        expect { ctx.xsd_file(main) }
          .to raise_error(Moxml::XSD::SchemaError, /scc-import/)
      end
    end
  end

  describe "engine error classification" do
    it "trusts genuine engine compile errors" do
      expect_invalid(
        wrap('<xs:element name="a" type="xs:nope"/>'),
        "xs:nope",
      )
    end

    it "wraps adapter compile exceptions in SchemaError" do
      nokogiri = Moxml.new(:nokogiri)
      skip "nokogiri XSD engine unavailable" unless
        Moxml::XSD.supported?(nokogiri)

      expect do
        nokogiri.xsd(wrap('<xs:element name="a" type="xs:nope"/>'))
      end.to raise_error(Moxml::XSD::SchemaError)
    end

    it "re-evaluates an engine pattern limitation instead of trusting it" do
      source = wrap(
        '<xs:simpleType name="t"><xs:restriction base="xs:string">' \
        '<xs:pattern value="[2-\\[]+"/></xs:restriction></xs:simpleType>',
      )
      expect { ctx.xsd(source) }.not_to raise_error
    end

    it "exposes findings on SchemaError" do
      expect { ctx.xsd(wrap('<xs:element name=":a"/>')) }
        .to raise_error(Moxml::XSD::SchemaError) do |error|
          expect(error.findings).to all(be_a(String))
          expect(error.is_a?(Moxml::Error)).to be(true)
        end
    end
  end
end
