# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "tmpdir"

RSpec.describe "native ParseConfig, Catalog::Preprocessor and XInclude" do
  before do
    skip "Moxml::Native extension not available" unless Moxml::Native.available?
  end

  let(:dir) { Dir.mktmpdir("moxml-native-parse-config") }
  let(:xml) { '<!DOCTYPE r SYSTEM "urn:test:dtd"><r>&ext;</r>' }

  after { FileUtils.remove_entry(dir) }

  def write(name, content)
    path = File.join(dir, name)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, content)
    path
  end

  def file_uri(path)
    Moxml::Catalog::URIUtils.path_to_file_uri(path)
  end

  def catalog_for(entries)
    write("catalog.xml", <<~XML)
      <?xml version="1.0"?>
      <catalog xmlns="urn:oasis:names:tc:entity:xmlns:xml:catalog">
      #{entries}
      </catalog>
    XML
  end

  def catalog_fixture
    dtd = write("dtd/main.dtd", <<~DTD)
      <!ENTITY greeting "hello">
      <!ENTITY ext SYSTEM "urn:test:entity">
    DTD
    entity = write("dtd/note.ent", "<em>external-&greeting;</em>")
    catalog_for(<<~BODY)
      <system systemId="urn:test:dtd" uri="#{file_uri(dtd)}"/>
      <system systemId="urn:test:entity" uri="#{file_uri(entity)}"/>
    BODY
    File.join(dir, "catalog.xml")
  end

  describe "Moxml::Native::Catalog::Preprocessor" do
    it "folds external DTD declarations and expands external entities" do
      resolver = Moxml::Native::Resolver.new(catalogs: catalog_fixture)
      preprocessor = Moxml::Native::Catalog::Preprocessor.new(resolver)
      processed = preprocessor.process(xml)
      expect(processed).to include('<!ENTITY greeting "hello">')
      expect(processed).to include("<em>external-&greeting;</em>")
      expect(processed).not_to include("urn:test:dtd")

      expect(preprocessor.process("<r/>", base_uri: File.join(dir, "plain.xml")))
        .to eq("<r/>")
    end

    it "resolves relative external subsets against base_uri and raises typed errors" do
      write("local.dtd", '<!ENTITY local "resolved">')
      resolver = Moxml::Native::Resolver.new(catalogs: [])
      preprocessor = Moxml::Native::Catalog::Preprocessor.new(resolver)
      processed = preprocessor.process(
        '<!DOCTYPE r SYSTEM "local.dtd"><r>&local;</r>',
        base_uri: File.join(dir, "doc.xml"),
      )
      expect(processed).to include('<!ENTITY local "resolved">')

      expect do
        preprocessor.process('<!DOCTYPE r SYSTEM "urn:missing"><r/>')
      end.to raise_error(Moxml::Native::CatalogError, /unresolved_dtd/)
    end
  end

  describe "Moxml::Native.parse ParseConfig fields" do
    let(:native) { Moxml::Native }

    it "accepts catalog:, resolve_external:, xinclude: and untrusted_profile:" do
      catalog = catalog_fixture
      resolver = native::Resolver.new(catalogs: catalog)
      doc = native.parse(xml, allow_doctype: true, catalog: resolver)
      expect(doc.at_xpath("//em").text).to include("external-")

      write("inc.xml", "<inc><b>included</b></inc>")
      xi = '<r xmlns:xi="http://www.w3.org/2001/XInclude">' \
           '<a/><xi:include href="inc.xml"/><c/></r>'
      xdoc = native.parse(
        xi,
        xinclude: true,
        base_uri: File.join(dir, "main.xml"),
        catalog: resolver,
      )
      expect(xdoc.root.elements.map(&:name)).to eq(%w[a inc c])

      write("local.dtd", '<!ENTITY local "resolved">')
      relative = native.parse(
        '<!DOCTYPE r SYSTEM "local.dtd"><r>&local;</r>',
        allow_doctype: true,
        resolve_external: true,
        base_uri: File.join(dir, "doc.xml"),
      )
      expect(relative.at_xpath("//r").text).to eq("resolved")

      expect do
        native.parse(xml, allow_doctype: true, catalog: resolver,
                          resolve_external: false)
      end.to raise_error(Moxml::Native::ParseError, /external/)
    end

    it "keeps catalogs and XInclude inert under untrusted_profile" do
      resolver = native::Resolver.new(catalogs: catalog_fixture)
      expect do
        native.parse(xml, allow_doctype: true, catalog: resolver,
                          untrusted_profile: true)
      end.to raise_error(Moxml::Native::ParseError, /external/)

      write("inc.xml", "<included/>")
      xi = '<r xmlns:xi="http://www.w3.org/2001/XInclude">' \
           '<xi:include href="inc.xml"/></r>'
      doc = native.parse(
        xi,
        xinclude: true,
        untrusted_profile: true,
        base_uri: File.join(dir, "main.xml"),
        catalog: resolver,
      )
      expect(doc.root.elements.map(&:name)).to eq(["include"])
    end

    it "maps engine catalog and XInclude failures to typed native errors" do
      resolver = native::Resolver.new(catalogs: [])
      expect do
        native.parse(xml, allow_doctype: true, catalog: resolver)
      end.to raise_error(Moxml::Native::CatalogError, /unresolved_dtd/)

      expect do
        native.parse(
          '<r xmlns:xi="http://www.w3.org/2001/XInclude">' \
          '<xi:include href="missing.xml"/></r>',
          xinclude: true,
          base_uri: File.join(dir, "main.xml"),
        )
      end.to raise_error(Moxml::Native::XIncludeError, /resource_error/)
    end
  end

  describe "Context#parse on the native adapter" do
    let(:context) { Moxml.new(:native) }

    it "resolves catalogs and preserves error reason and URI" do
      resolver = Moxml::Catalog::Resolver.new(catalogs: catalog_fixture)
      doc = context.parse(xml, catalog: resolver)
      expect(doc.at_xpath("//em").text).to include("external-")
      expect(doc.to_xml).not_to include("urn:test:dtd")

      expect do
        context.parse(xml,
                      catalog: Moxml::Catalog::Resolver.new(catalogs: []))
      end.to raise_error(Moxml::CatalogError) { |error|
        expect(error.reason).to eq(:unresolved_dtd)
        expect(error.uri).to eq("urn:test:dtd")
      }
    end

    it "supports resolve_external: true relative subsets and catalog objects" do
      write("local.dtd", '<!ENTITY local "resolved">')
      doc = context.parse(
        '<!DOCTYPE r SYSTEM "local.dtd"><r>&local;</r>',
        resolve_external: true,
        base_uri: File.join(dir, "doc.xml"),
      )
      expect(doc.at_xpath("//r").text).to eq("resolved")

      resolver = Moxml::Catalog::Resolver.new(catalogs: catalog_fixture)
      doc2 = context.parse(xml, catalog: resolver)
      expect(doc2.at_xpath("//em").text).to include("external-")
    end

    it "processes XInclude through ParseConfig and reports typed failures" do
      write("inc.xml", "<inc><b>included</b></inc>")
      xi = '<r xmlns:xi="http://www.w3.org/2001/XInclude">' \
           '<a/><xi:include href="inc.xml"/><c/></r>'
      doc = context.parse(xi, xinclude: true,
                              base_uri: File.join(dir, "main.xml"))
      expect(doc.root.elements.map(&:name)).to eq(%w[a inc c])
      expect(doc.at_xpath("//inc/b").text).to eq("included")

      expect do
        context.parse(
          '<r xmlns:xi="http://www.w3.org/2001/XInclude">' \
          '<xi:include href="missing.xml"/></r>',
          xinclude: true,
          base_uri: File.join(dir, "main.xml"),
        )
      end.to raise_error(Moxml::XIncludeError) { |error|
        expect(error.reason).to eq(:resource_error)
        expect(error.href).to eq("missing.xml")
      }
    end

    it "keeps catalogs and XInclude inert under the untrusted profile" do
      resolver = Moxml::Catalog::Resolver.new(catalogs: catalog_fixture)
      expect do
        context.parse(xml, catalog: resolver, policy: :untrusted,
                           allow_doctype: true)
      end.to raise_error(Moxml::ExternalEntityError)

      write("inc.xml", "<included/>")
      xi = '<r xmlns:xi="http://www.w3.org/2001/XInclude">' \
           '<xi:include href="inc.xml"/></r>'
      doc = context.parse(xi, xinclude: true, policy: :untrusted,
                              base_uri: File.join(dir, "main.xml"))
      expect(doc.root.elements.map(&:name)).to eq(["include"])

      doc2 = context.parse(
        xi,
        xinclude: true,
        untrusted_profile: true,
        base_uri: File.join(dir, "main.xml"),
      )
      expect(doc2.root.elements.map(&:name)).to eq(["include"])
    end

    it "still processes Context#xinclude and Moxml::XInclude.process on native docs" do
      write("inc.xml", "<inc><b>included</b></inc>")
      xi = '<r xmlns:xi="http://www.w3.org/2001/XInclude">' \
           '<a/><xi:include href="inc.xml"/><c/></r>'
      doc = context.parse(xi, base_uri: File.join(dir, "main.xml"))
      expect(context.xinclude(doc, base_uri: File.join(dir, "main.xml")))
        .to equal(doc)
      expect(doc.root.elements.map(&:name)).to eq(%w[a inc c])
      expect(doc.at_xpath("//inc/b").text).to eq("included")
    end

    it "uses catalog resolution on native XSD and XSLT file compile hooks" do
      write("schemas/inc.xsd", <<~XSD)
        <?xml version="1.0"?>
        <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema">
          <xs:simpleType name="codeType">
            <xs:restriction base="xs:string">
              <xs:length value="2"/>
            </xs:restriction>
          </xs:simpleType>
        </xs:schema>
      XSD
      write("schemas/main.xsd", <<~XSD)
        <?xml version="1.0"?>
        <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema">
          <xs:include schemaLocation="http://example.invalid/inc.xsd"/>
          <xs:element name="item" type="codeType"/>
        </xs:schema>
      XSD
      write("templates/tmpl.xsl", <<~XSL)
        <xsl:stylesheet xmlns:xsl="http://www.w3.org/1999/XSL/Transform" version="1.0">
          <xsl:template match="/"><out>included</out></xsl:template>
        </xsl:stylesheet>
      XSL
      write("styles/main.xsl", <<~XSL)
        <xsl:stylesheet xmlns:xsl="http://www.w3.org/1999/XSL/Transform" version="1.0">
          <xsl:include href="http://example.invalid/tmpl.xsl"/>
        </xsl:stylesheet>
      XSL
      catalog_for(<<~BODY)
        <uri name="http://example.invalid/inc.xsd" uri="schemas/inc.xsd"/>
        <uri name="http://example.invalid/tmpl.xsl" uri="templates/tmpl.xsl"/>
      BODY
      resolver = Moxml::Catalog::Resolver.new(catalogs: File.join(dir, "catalog.xml"))

      schema = context.xsd_file(File.join(dir, "schemas/main.xsd"),
                                catalog: resolver)
      expect(schema.valid?(context.parse("<item>ab</item>"))).to be(true)
      expect(schema.valid?(context.parse("<item>abc</item>"))).to be(false)

      sheet = context.xslt_file(File.join(dir, "styles/main.xsl"),
                                catalog: resolver)
      expect(sheet.apply_to_string(context.parse("<doc/>")))
        .to include("<out>included</out>")
    end
  end
end
