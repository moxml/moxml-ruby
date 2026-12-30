# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "socket"
require "tmpdir"

# Processing model §XML catalogs (OASIS XML Catalogs 1.1) (normative): catalog resolution wired
# into external DTD/entity resolution, XSD include/import and XSLT
# include/import; the untrusted-document profile keeps catalogs off.
RSpec.describe "catalog resolution integration" do
  let(:dir) { Dir.mktmpdir("moxml-catalog-int") }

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

  def with_http_server(routes)
    server = TCPServer.new("127.0.0.1", 0)
    port = server.addr[1]
    thread = Thread.new do
      loop do
        client = server.accept
        request = client.gets.to_s
        while (line = client.gets) && line != "\r\n"
          # Drain the request headers.
        end
        body = routes[request.split[1]]
        if body
          client.write(
            "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\n" \
            "Content-Length: #{body.bytesize}\r\nConnection: close\r\n\r\n" \
            "#{body}",
          )
        else
          client.write(
            "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\n" \
            "Connection: close\r\n\r\n",
          )
        end
        client.close
      rescue IOError, SystemCallError
        break
      end
    end
    yield "http://127.0.0.1:#{port}"
  ensure
    server&.close
    thread&.kill
    thread&.join(1)
  end

  def adapters
    %i[nokogiri rexml leptris].select do |name|
      Moxml::Adapter.load(name)
      true
    rescue StandardError, LoadError
      false
    end
  end

  def xsd_adapters
    %i[leptris nokogiri].select do |name|
      next false unless adapters.include?(name)

      Moxml::Adapter.load(name)
      context = Moxml.new(name)
      Moxml::XSD.supported?(context)
    rescue StandardError, LoadError
      false
    end
  end

  def xslt_adapters
    %i[leptris nokogiri].select do |name|
      next false unless adapters.include?(name)

      Moxml::Adapter.load(name)
      Moxml::XSLT.supported?(Moxml.new(name))
    rescue StandardError, LoadError
      false
    end
  end

  describe "external DTD subset and external entities" do
    let(:dtd) do
      write("dtd/main.dtd", <<~DTD)
        <!ENTITY greeting "hello">
        <!ENTITY ext SYSTEM "urn:test:entity">
      DTD
    end
    let(:entity) { write("dtd/note.ent", "<em>external-&greeting;</em>") }

    let(:resolver) do
      catalog_for(<<~BODY)
        <system systemId="urn:test:dtd" uri="#{file_uri(dtd)}"/>
        <system systemId="urn:test:entity" uri="#{file_uri(entity)}"/>
      BODY
      Moxml::Catalog::Resolver.new(catalogs: File.join(dir, "catalog.xml"))
    end

    let(:xml) do
      '<!DOCTYPE r SYSTEM "urn:test:dtd"><r>&ext;</r>'
    end

    it "folds external subset declarations into the DOCTYPE" do
      adapters.each do |name|
        context = Moxml.new(name)
        doc = context.parse(xml, catalog: resolver)
        xml_out = doc.to_xml
        expect(xml_out).to include('<!ENTITY greeting "hello">')
        expect(xml_out).not_to include("urn:test:dtd")
      end
    end

    it "resolves external general entity references into the document" do
      adapters.each do |name|
        context = Moxml.new(name)
        doc = context.parse(xml, catalog: resolver)
        names = doc.root.elements.map(&:name)
        expect(names).to include("em")
        expect(doc.at_xpath("//em").text).to include("external-")
      end
    end

    it "resolves external entities through Moxml::Reference.parse" do
      document = Moxml::Reference.parse(xml, resolver: resolver)
      expect(document.entities["greeting"]).to eq("hello")
      expect(Moxml::Reference.element_names(document)).to include("r", "em")
    end

    it "resolves parameter entities in an external subset (modules)" do
      write("dtd/part.mod", <<~DTD)
        <!ENTITY % inner "<!ENTITY part 'from-module'>">
      DTD
      write("dtd/modular.dtd", <<~DTD)
        <!ENTITY % m SYSTEM "urn:test:module">
        %m;
        %inner;
      DTD
      catalog_for(<<~BODY)
        <system systemId="urn:test:modular" uri="#{file_uri(File.join(dir, 'dtd/modular.dtd'))}"/>
        <system systemId="urn:test:module" uri="#{file_uri(File.join(dir, 'dtd/part.mod'))}"/>
      BODY
      resolver = Moxml::Catalog::Resolver.new(
        catalogs: File.join(dir, "catalog.xml"),
      )
      doc = Moxml::Reference.parse(
        '<!DOCTYPE r SYSTEM "urn:test:modular"><r>&part;</r>',
        resolver: resolver,
      )
      expect(doc.entities["part"]).to eq("from-module")
    end

    it "resolves a relative external subset without a catalog entry" do
      write("local.dtd", '<!ENTITY local "resolved">')
      document = Moxml::Reference.parse(
        '<!DOCTYPE r SYSTEM "local.dtd"><r>&local;</r>',
        resolver: Moxml::Catalog::Resolver.new(catalogs: []),
        base_uri: File.join(dir, "doc.xml"),
      )
      expect(document.entities["local"]).to eq("resolved")
    end

    it "supports resolve_external: true without an explicit catalog" do
      write("local.dtd", '<!ENTITY local "resolved">')
      context = Moxml.new(adapters.first)
      doc = context.parse(
        '<!DOCTYPE r SYSTEM "local.dtd"><r>&local;</r>',
        resolve_external: true,
        base_uri: File.join(dir, "doc.xml"),
      )
      expect(doc.to_xml).to include('<!ENTITY local "resolved">')
    end

    it "raises CatalogError for an unresolved external subset" do
      context = Moxml.new(adapters.first)
      expect do
        context.parse(
          '<!DOCTYPE r SYSTEM "urn:missing:dtd"><r/>',
          catalog: Moxml::Catalog::Resolver.new(catalogs: []),
        )
      end.to raise_error(Moxml::CatalogError) { |error|
        expect(error.reason).to eq(:unresolved_dtd)
      }
    end

    it "detects recursive external entities" do
      loop_file = write("dtd/loop.ent", "&loop;")
      catalog_for(<<~BODY)
        <system systemId="urn:test:loop-dtd"
                uri="#{file_uri(write('dtd/loop.dtd', '<!ENTITY loop SYSTEM "urn:test:loop">'))}"/>
        <system systemId="urn:test:loop" uri="#{file_uri(loop_file)}"/>
      BODY
      resolver = Moxml::Catalog::Resolver.new(
        catalogs: File.join(dir, "catalog.xml"),
      )
      expect do
        Moxml::Reference.parse(
          '<!DOCTYPE r SYSTEM "urn:test:loop-dtd"><r>&loop;</r>',
          resolver: resolver,
        )
      end.to raise_error(Moxml::CatalogError, /recursive/)
    end

    it "reads the catalog list from XML_CATALOG_FILES with catalog: true" do
      write("env.dtd", '<!ENTITY env "from-env">')
      env_catalog = catalog_for(
        %(<system systemId="urn:test:env" uri="#{file_uri(File.join(dir, 'env.dtd'))}"/>),
      )
      saved = ENV.fetch("XML_CATALOG_FILES", nil)
      ENV["XML_CATALOG_FILES"] = env_catalog
      document = Moxml::Reference.parse(
        '<!DOCTYPE r SYSTEM "urn:test:env"><r>&env;</r>',
        resolver: Moxml::Catalog.resolve(true),
      )
      expect(document.entities["env"]).to eq("from-env")
    ensure
      ENV["XML_CATALOG_FILES"] = saved
    end

    it "refuses local resources named by a remote DTD" do
      secret = write("secret.txt", "top-secret")
      routes = {
        "/evil.dtd" => %(<!ENTITY secret SYSTEM "#{file_uri(secret)}">),
      }
      with_http_server(routes) do |base|
        resolver = Moxml::Catalog::Resolver.new(
          catalogs: [], no_network: false, allow_local_files: true,
        )
        expect do
          Moxml::Reference.parse(
            %(<!DOCTYPE r SYSTEM "#{base}/evil.dtd"><r>&secret;</r>),
            resolver: resolver,
          )
        end.to raise_error(Moxml::CatalogError) { |error|
          expect(error.reason).to eq(:local_file_disabled)
        }
      end
    end

    it "resolves relative entity references in a remote DTD" do
      routes = {
        "/dtd/remote.dtd" => '<!ENTITY remote SYSTEM "part.ent">',
        "/dtd/part.ent" => "from-remote",
      }
      with_http_server(routes) do |base|
        resolver = Moxml::Catalog::Resolver.new(catalogs: [],
                                                no_network: false)
        document = Moxml::Reference.parse(
          %(<!DOCTYPE r SYSTEM "#{base}/dtd/remote.dtd"><r>&remote;</r>),
          resolver: resolver,
        )
        expect(Moxml::Reference.to_xml(document)).to include("from-remote")
      end
    end
  end

  describe "untrusted-document profile" do
    it "never consults catalogs or resolves external subsets" do
      resolver = Moxml::Catalog::Resolver.new(
        catalogs: File.join(dir, "does-not-exist.xml"),
      )
      xml = '<!DOCTYPE r SYSTEM "urn:test:dtd"><r/>'
      adapters.each do |name|
        context = Moxml.new(name)
        expect do
          context.parse(xml, catalog: resolver, policy: :untrusted,
                             allow_doctype: true)
        end.to raise_error(Moxml::ExternalEntityError)
      end
    end

    it "keeps xinclude inert under the untrusted profile" do
      write("inc.xml", "<included/>")
      xml = '<r xmlns:xi="http://www.w3.org/2001/XInclude">' \
            '<xi:include href="inc.xml"/></r>'
      adapters.each do |name|
        context = Moxml.new(name)
        doc = context.parse(xml, xinclude: true, policy: :untrusted,
                                 base_uri: File.join(dir, "main.xml"))
        expect(doc.root.elements.map(&:name)).to eq(["xi:include"])
          .or eq(["include"])
      end
    end
  end

  describe "XSD include/import resolution" do
    let(:main_xsd) do
      write("schemas/main.xsd", <<~XSD)
        <?xml version="1.0"?>
        <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema">
          <xs:include schemaLocation="http://example.invalid/inc.xsd"/>
          <xs:element name="item" type="codeType"/>
        </xs:schema>
      XSD
    end

    let(:resolver) do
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
      catalog_for(<<~BODY)
        <uri name="http://example.invalid/inc.xsd" uri="schemas/inc.xsd"/>
        <uri name="http://example.invalid/main.xsd" uri="schemas/main.xsd"/>
        <uri name="http://example.invalid/root.xsd" uri="schemas/root.xsd"/>
        <uri name="http://example.invalid/aux.xsd" uri="schemas/aux.xsd"/>
      BODY
      Moxml::Catalog::Resolver.new(catalogs: File.join(dir, "catalog.xml"))
    end

    it "resolves xs:include schemaLocation through the catalog" do
      main_xsd
      resolver
      xsd_adapters.each do |name|
        context = Moxml.new(name)
        schema = context.xsd_file(File.join(dir, "schemas/main.xsd"),
                                  catalog: resolver)
        expect(schema.valid?(context.parse("<item>ab</item>"))).to be(true)
        expect(schema.valid?(context.parse("<item>abc</item>"))).to be(false)
      end
    end

    it "resolves a catalog-mapped schema path and relative includes" do
      write("schemas/aux.xsd", <<~XSD)
        <?xml version="1.0"?>
        <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema">
          <xs:simpleType name="auxType">
            <xs:restriction base="xs:string">
              <xs:length value="3"/>
            </xs:restriction>
          </xs:simpleType>
        </xs:schema>
      XSD
      write("schemas/root.xsd", <<~XSD)
        <?xml version="1.0"?>
        <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema">
          <xs:include schemaLocation="aux.xsd"/>
          <xs:element name="item" type="auxType"/>
        </xs:schema>
      XSD
      resolver
      xsd_adapters.each do |name|
        context = Moxml.new(name)
        schema = context.xsd_file("http://example.invalid/root.xsd",
                                  catalog: resolver)
        expect(schema.valid?(context.parse("<item>abc</item>"))).to be(true)
        expect(schema.valid?(context.parse("<item>ab</item>"))).to be(false)
      end
    end

    it "raises CatalogError when an included schema cannot be resolved" do
      write("schemas/broken.xsd", <<~XSD)
        <?xml version="1.0"?>
        <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema">
          <xs:include schemaLocation="http://example.invalid/missing.xsd"/>
        </xs:schema>
      XSD
      xsd_adapters.each do |name|
        context = Moxml.new(name)
        expect do
          context.xsd_file(File.join(dir, "schemas/broken.xsd"),
                           catalog: Moxml::Catalog::Resolver.new(catalogs: []))
        end.to raise_error(Moxml::CatalogError)
      end
    end
  end

  describe "XSLT include/import resolution" do
    let(:resolver) do
      write("templates/tmpl.xsl", <<~XSL)
        <xsl:stylesheet xmlns:xsl="http://www.w3.org/1999/XSL/Transform"
                        xmlns:m="urn:m" version="1.0">
          <xsl:template match="/">
            <out><xsl:apply-templates select="doc/*"/></out>
          </xsl:template>
          <xsl:template match="m:x">
            <hit><xsl:value-of select="."/></hit>
          </xsl:template>
        </xsl:stylesheet>
      XSL
      catalog_for(<<~BODY)
        <uri name="http://example.invalid/tmpl.xsl" uri="templates/tmpl.xsl"/>
        <uri name="http://example.invalid/imported.xsl" uri="templates/imported.xsl"/>
      BODY
      Moxml::Catalog::Resolver.new(catalogs: File.join(dir, "catalog.xml"))
    end

    it "resolves xsl:include through the catalog and keeps prefixes" do
      resolver
      write("styles/main.xsl", <<~XSL)
        <xsl:stylesheet xmlns:xsl="http://www.w3.org/1999/XSL/Transform" version="1.0">
          <xsl:include href="http://example.invalid/tmpl.xsl"/>
        </xsl:stylesheet>
      XSL
      xslt_adapters.each do |name|
        context = Moxml.new(name)
        sheet = context.xslt_file(File.join(dir, "styles/main.xsl"),
                                  catalog: resolver)
        doc = context.parse('<doc><m:x xmlns:m="urn:m">hi</m:x></doc>')
        output = sheet.apply_to_string(doc)
        expect(output).to include("<hit>hi</hit>")
      end
    end

    it "resolves xsl:import and lets the importing stylesheet override" do
      resolver
      write("templates/imported.xsl", <<~XSL)
        <xsl:stylesheet xmlns:xsl="http://www.w3.org/1999/XSL/Transform" version="1.0">
          <xsl:template match="/"><out><xsl:apply-templates select="doc/*"/></out></xsl:template>
          <xsl:template match="x"><hit>imported</hit></xsl:template>
        </xsl:stylesheet>
      XSL
      write("styles/importing.xsl", <<~XSL)
        <xsl:stylesheet xmlns:xsl="http://www.w3.org/1999/XSL/Transform" version="1.0">
          <xsl:import href="http://example.invalid/imported.xsl"/>
          <xsl:template match="x"><hit>local</hit></xsl:template>
        </xsl:stylesheet>
      XSL
      xslt_adapters.each do |name|
        context = Moxml.new(name)
        sheet = context.xslt_file(File.join(dir, "styles/importing.xsl"),
                                  catalog: resolver)
        doc = context.parse("<doc><x>hi</x></doc>")
        expect(sheet.apply_to_string(doc)).to include("<hit>local</hit>")
      end
    end

    it "resolves relative xsl:include against the stylesheet base URI" do
      write("styles/main.xsl", <<~XSL)
        <xsl:stylesheet xmlns:xsl="http://www.w3.org/1999/XSL/Transform" version="1.0">
          <xsl:include href="../templates/tmpl.xsl"/>
        </xsl:stylesheet>
      XSL
      write("templates/tmpl.xsl", <<~XSL)
        <xsl:stylesheet xmlns:xsl="http://www.w3.org/1999/XSL/Transform" version="1.0">
          <xsl:template match="/"><out/></xsl:template>
        </xsl:stylesheet>
      XSL
      xslt_adapters.each do |name|
        context = Moxml.new(name)
        sheet = context.xslt_file(File.join(dir, "styles/main.xsl"))
        expect(sheet.apply_to_string(context.parse("<doc/>"))).to include("<out")
      end
    end

    it "detects stylesheet include loops" do
      write("styles/a.xsl", <<~XSL)
        <xsl:stylesheet xmlns:xsl="http://www.w3.org/1999/XSL/Transform" version="1.0">
          <xsl:include href="b.xsl"/>
        </xsl:stylesheet>
      XSL
      write("styles/b.xsl", <<~XSL)
        <xsl:stylesheet xmlns:xsl="http://www.w3.org/1999/XSL/Transform" version="1.0">
          <xsl:include href="a.xsl"/>
        </xsl:stylesheet>
      XSL
      xslt_adapters.each do |name|
        context = Moxml.new(name)
        expect do
          context.xslt_file(File.join(dir, "styles/a.xsl"))
        end.to raise_error(Moxml::XsltError, /loop/)
      end
    end

    it "raises XsltError when an included module cannot be resolved" do
      write("styles/broken.xsl", <<~XSL)
        <xsl:stylesheet xmlns:xsl="http://www.w3.org/1999/XSL/Transform" version="1.0">
          <xsl:include href="http://example.invalid/missing.xsl"/>
        </xsl:stylesheet>
      XSL
      xslt_adapters.each do |name|
        context = Moxml.new(name)
        expect do
          context.xslt_file(File.join(dir, "styles/broken.xsl"),
                            catalog: Moxml::Catalog::Resolver.new(catalogs: []))
        end.to raise_error(Moxml::XsltError, /cannot resolve/)
      end
    end
  end
end
