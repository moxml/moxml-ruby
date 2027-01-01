# frozen_string_literal: true

require "spec_helper"
require "moxml/native"
require "tmpdir"
require "fileutils"
require "openssl"

# Follow-up binding coverage for the moxml-rs parity faces merged after
# 0.1.29 (moxml-rs#131, #132, #135, #142): OASIS XML Catalogs,
# XInclude, NamespaceFixup, XPath 2.0/3.1, XML Encryption model/RSA key
# transport and schema-aware/streaming XSLT.
RSpec.describe "Moxml::Native parity bindings (moxml-rs 0.1.30)" do
  before do
    skip "Moxml::Native extension not available (run: bundle exec rake native:build)" unless Moxml::Native.available?
  end

  let(:native) { Moxml::Native }

  describe "OASIS XML Catalogs 1.1" do
    def write(dir, name, content)
      path = File.join(dir, name)
      FileUtils.mkdir_p(File.dirname(path))
      File.write(path, content)
      path
    end

    let(:catalog_body) do
      <<~XML
        <?xml version="1.0"?>
        <catalog xmlns="urn:oasis:names:tc:entity:xmlns:xml:catalog">
          <system systemId="http://example.com/a.dtd" uri="a.dtd"/>
          <public publicId="-//Example//DTD//EN" uri="public.dtd"/>
          <rewriteURI uriStartString="http://example.com/ns/" rewritePrefix="local/"/>
          <uri name="http://example.com/schema.xsd" uri="schema.xsd"/>
        </catalog>
      XML
    end

    it "resolves system, public and URI identifiers" do # rubocop:disable RSpec/MultipleExpectations
      Dir.mktmpdir do |dir|
        catalog = write(dir, "catalog.xml", catalog_body)
        resolver = native::Resolver.new(catalogs: [catalog])
        expect(resolver.prefer).to eq(:public)
        expect(resolver.resolve_system("http://example.com/a.dtd"))
          .to end_with("/a.dtd")
        expect(resolver.resolve_public("-//Example//DTD//EN"))
          .to end_with("/public.dtd")
        expect(resolver.resolve_uri("http://example.com/schema.xsd"))
          .to end_with("/schema.xsd")
        expect(resolver.resolve_uri("http://example.com/ns/x.xsd"))
          .to end_with("/local/x.xsd")
        expect(resolver.resolve_uri("http://example.com/ns/sub/x.xsd"))
          .to end_with("/local/sub/x.xsd")
        expect(resolver.resolve_external("-//Example//DTD//EN", "http://example.com/other.dtd"))
          .to end_with("/public.dtd")
        expect(resolver.resolve_external("-//Example//DTD//EN", "http://example.com/a.dtd"))
          .to end_with("/a.dtd")
        expect(resolver.resolve_system("http://example.com/missing.dtd")).to be_nil
        expect(resolver.catalog_paths.size).to eq(1)
        expect(resolver.catalog_paths.first).to end_with("/catalog.xml")
        expect(resolver.catalog_locations.first).to start_with("file://")
        expect(resolver.no_network?).to be(true)
        expect(resolver.allow_local_files?).to be(true)
        expect(resolver.disabled?).to be(false)
      end
    end

    it "honours prefer, posture and untrusted policy" do
      Dir.mktmpdir do |dir|
        catalog = write(dir, "catalog.xml", catalog_body)
        system = native::Resolver.with_catalogs([catalog], prefer: :system)
        expect(system.prefer).to eq(:system)
        public_only = write(dir, "public-only.xml", <<~XML)
          <?xml version="1.0"?>
          <catalog xmlns="urn:oasis:names:tc:entity:xmlns:xml:catalog">
            <public publicId="-//Example//DTD//EN" uri="public.dtd"/>
          </catalog>
        XML
        expect(native::Resolver.with_catalogs([catalog], prefer: :system)
          .resolve_external("-//Example//DTD//EN", "http://example.com/a.dtd"))
          .to end_with("/a.dtd")
        expect(native::Resolver.with_catalogs([public_only], prefer: :system)
          .resolve_external("-//Example//DTD//EN", "http://example.com/other.dtd")).to be_nil
        expect(native::Resolver.with_catalogs([public_only])
          .resolve_external("-//Example//DTD//EN", "http://example.com/other.dtd"))
          .to end_with("/public.dtd")

        untrusted = native::Resolver.new(catalogs: [catalog], policy: :untrusted)
        expect(untrusted.disabled?).to be(true)
        expect(untrusted.resolve_system("http://example.com/a.dtd")).to be_nil
        expect(untrusted.no_network?).to be(true)
        expect(untrusted.allow_local_files?).to be(false)
        expect { untrusted.read(File.join(dir, "a.dtd")) }
          .to raise_error(Moxml::Native::CatalogError, /policy_disabled/)
      end
    end

    it "reads local and remote resources under the resolver posture" do
      Dir.mktmpdir do |dir|
        catalog = write(dir, "catalog.xml", catalog_body)
        dtd = write(dir, "a.dtd", "<!ELEMENT a EMPTY>\n")
        resolver = native::Resolver.new(catalogs: [catalog])
        expect(resolver.read(dtd)).to eq("<!ELEMENT a EMPTY>\n")
        expect(resolver.read_local(dtd)).to eq("<!ELEMENT a EMPTY>\n")
        expect(resolver.read_bytes(dtd)).to eq("<!ELEMENT a EMPTY>\n".b)
        expect(resolver.read_local_bytes("file://#{dtd}")).to eq("<!ELEMENT a EMPTY>\n".b)
        expect { resolver.read(File.join(dir, "missing.dtd")) }
          .to raise_error(Moxml::Native::CatalogError, /resource_error/)
        expect { resolver.read_remote("https://example.com/x.dtd") }
          .to raise_error(Moxml::Native::CatalogError, /network_disabled/)
        open_resolver = resolver.with_no_network(false)
        expect(open_resolver.no_network?).to be(false)
        expect { open_resolver.read_remote("https://example.com/x.dtd") }
          .to raise_error(Moxml::Native::CatalogError, /unsupported_scheme/)
      end
    end

    it "parses catalog documents, supports pre-parsed documents and the cache" do # rubocop:disable RSpec/MultipleExpectations
      Dir.mktmpdir do |dir|
        catalog = write(dir, "catalog.xml", catalog_body)
        document = native::CatalogDocument.parse(File.read(catalog), uri: catalog)
        expect(document.uri).to eq(catalog)
        expect(document.entries.size).to eq(4)
        systems = document.entries_of(:system)
        expect(systems.size).to eq(1)
        entry = systems.first
        expect(entry.kind).to eq(:system)
        expect(entry.match_value).to eq("http://example.com/a.dtd")
        expect(entry.value).to end_with("/a.dtd")
        expect(entry.value).to start_with("file://")
        expect(entry.prefer).to be_nil
        expect(entry.order).to eq(0)
        expect(entry.to_h[:kind]).to eq("system")
        expect(document.entries_of("rewrite_uri").size).to eq(1)

        resolver = native::Resolver.new.with_document(document)
        expect(resolver.resolve_system("http://example.com/a.dtd")).to end_with("/a.dtd")
        expect(native::Catalog.cache_len).to be >= 0
        native::Catalog.clear_cache
        expect(native::Catalog.cache_len).to eq(0)
      end
    end

    it "reads XML_CATALOG_FILES from the environment" do
      Dir.mktmpdir do |dir|
        catalog = write(dir, "catalog.xml", catalog_body)
        previous = ENV.fetch("XML_CATALOG_FILES", nil)
        ENV["XML_CATALOG_FILES"] = catalog
        begin
          resolver = native::Resolver.from_env
          expect(resolver.resolve_system("http://example.com/a.dtd"))
            .to end_with("/a.dtd")
        ensure
          if previous
            ENV["XML_CATALOG_FILES"] = previous
          else
            ENV.delete("XML_CATALOG_FILES")
          end
        end
      end
    end

    it "exposes the URI helpers" do # rubocop:disable RSpec/MultipleExpectations
      expect(native::URIUtils.has_scheme("http://x")).to be(true)
      expect(native::URIUtils.file_uri("file:///tmp/a")).to be(true)
      expect(native::URIUtils.network_uri("https://x")).to be(true)
      expect(native::URIUtils.absolute_reference("http://x/a")).to be(true)
      expect(native::URIUtils.normalize_public_id("  -//A//  ")).to eq("-//A//")
      expect(native::URIUtils.unwrap_publicid_urn("urn:publicid:-//A//B")).to eq("-//A//B")
      expect(native::URIUtils.resolve("b.xml", "file:///tmp/dir/a.xml"))
        .to eq("file:///tmp/dir/b.xml")
      uri = native::URIUtils.path_to_file_uri("/tmp/dir/a.xml")
      expect(uri).to eq("file:///tmp/dir/a.xml")
      expect(native::URIUtils.file_uri_to_path(uri)).to eq("/tmp/dir/a.xml")
      expect(native::URIUtils.to_path("/tmp/dir/a.xml")).to eq("/tmp/dir/a.xml")
      expect(native::URIUtils.canonical_location("http://example.com/a#frag"))
        .to eq("http://example.com/a")
      Dir.mktmpdir do |dir|
        path = File.join(dir, "a.xml")
        File.write(path, "<a/>")
        expect(native::URIUtils.canonical_location(path)).to start_with("file://")
        expect(native::URIUtils.canonical_location(path)).to end_with("/a.xml")
      end
      expect(native::URIUtils.same_location("file:///tmp/a", "file:///tmp/a")).to be(true)
      expect(native::URIUtils.relative_reference("file:///tmp/dir/b.xml", "file:///tmp/dir/a.xml"))
        .to eq("b.xml")
      expect(native::URIUtils.escape_attr('a"&<')).to eq("a&quot;&amp;&lt;")
    end

    it "computes XML Base for an element" do
      doc = native.parse('<r xml:base="http://example.com/base/"><a xml:base="sub/"/></r>')
      node = doc.root.element_children.first
      expect(native::URIUtils.base_uri_for(doc, node, document_base: "http://example.com/root.xml"))
        .to eq("http://example.com/base/sub/")
    end
  end

  describe "XInclude 1.0" do
    def write(dir, name, content)
      path = File.join(dir, name)
      FileUtils.mkdir_p(File.dirname(path))
      File.write(path, content)
      path
    end

    it "processes xml and text includes relative to the base URI" do
      Dir.mktmpdir do |dir|
        main = write(dir, "main.xml", <<~XML)
          <r xmlns:xi="http://www.w3.org/2001/XInclude"><xi:include href="inc.xml"/><xi:include href="note.txt" parse="text"/></r>
        XML
        write(dir, "inc.xml", "<inc>ok</inc>")
        write(dir, "note.txt", "plain text")
        doc = native.parse(File.read(main), base_uri: main)
        result = native::XInclude.process(doc, base_uri: main)
        expect(result).to be(doc)
        expect(doc.to_xml).to include(">ok</inc>")
        expect(doc.to_xml).to include('xml:base="inc.xml"')
        expect(doc.to_xml).to include("plain text")
      end
    end

    it "uses xi:fallback on a missing resource" do
      Dir.mktmpdir do |dir|
        main = write(dir, "main.xml", <<~XML)
          <r xmlns:xi="http://www.w3.org/2001/XInclude"><xi:include href="missing.xml"><xi:fallback><fb>here</fb></xi:fallback></xi:include></r>
        XML
        doc = native.parse(File.read(main), base_uri: main)
        native::XInclude.process(doc, base_uri: main)
        expect(doc.to_xml).to include("<fb>here</fb>")
      end
    end

    it "resolves hrefs through a catalog resolver" do
      Dir.mktmpdir do |dir|
        main = write(dir, "main.xml", <<~XML)
          <r xmlns:xi="http://www.w3.org/2001/XInclude"><xi:include href="http://example.com/inc.xml"/></r>
        XML
        write(dir, "inc.xml", "<inc>from catalog</inc>")
        catalog = write(dir, "catalog.xml", <<~XML)
          <?xml version="1.0"?>
          <catalog xmlns="urn:oasis:names:tc:entity:xmlns:xml:catalog">
            <uri name="http://example.com/inc.xml" uri="inc.xml"/>
          </catalog>
        XML
        resolver = native::Resolver.new(catalogs: [catalog])
        doc = native.parse(File.read(main), base_uri: main)
        native::XInclude.process(doc, base_uri: main, resolver: resolver)
        expect(doc.to_xml).to include(">from catalog</inc>")
      end
    end

    it "reports inclusion loops and malformed includes" do
      Dir.mktmpdir do |dir|
        a = write(dir, "a.xml", <<~XML)
          <a xmlns:xi="http://www.w3.org/2001/XInclude"><xi:include href="b.xml"/></a>
        XML
        write(dir, "b.xml", <<~XML)
          <b xmlns:xi="http://www.w3.org/2001/XInclude"><xi:include href="a.xml"/></b>
        XML
        doc = native.parse(File.read(a), base_uri: a)
        expect { native::XInclude.process(doc, base_uri: a) }
          .to raise_error(Moxml::Native::XIncludeError, /inclusion_loop/)

        bad = native.parse('<r xmlns:xi="http://www.w3.org/2001/XInclude"><xi:include parse="bogus" href="a.xml"/></r>')
        expect { native::XInclude.process(bad, base_uri: File.join(dir, "main.xml")) }
          .to raise_error(Moxml::Native::XIncludeError, /malformed_include/)
      end
    end
  end

  describe "NamespaceFixup" do
    let(:doc) do
      native.parse('<a xmlns="urn:d" xmlns:p="urn:p"><b p:x="1"><p:c/></b></a>')
    end
    let(:b) { doc.root.element_children.first }

    it "reports in-scope, needed and declared bindings" do
      expect(native::NamespaceFixup.in_scope_bindings(doc, b))
        .to eq({ "" => "urn:d", "p" => "urn:p" })
      expect(native::NamespaceFixup.needed_bindings(doc, b))
        .to eq({ "" => "urn:d", "p" => "urn:p" })
      expect(native::NamespaceFixup.declared_prefixes(doc, b)).to eq([])
      expect(native::NamespaceFixup.declared_prefixes(doc, doc.root)).to contain_exactly("", "p")
      expect(native::NamespaceFixup.default_binding(doc, b)).to eq("urn:d")
    end

    it "serializes fixup markup and copies nodes into a host document" do # rubocop:disable RSpec/MultipleExpectations
      markup = native::NamespaceFixup.markup(doc, b)
      expect(markup).to start_with("<b")
      expect(markup).to include('xmlns="urn:d"')
      expect(markup).to include('xmlns:p="urn:p"')

      host = native.parse("<root/>")
      parent = host.root
      copied = native::NamespaceFixup.copy(doc, b, host, parent: parent)
      expect(copied).to be_a(Moxml::Native::Node)
      expect(copied.name).to eq("b")
      expect(copied.namespace_uri).to eq("urn:d")
      expect(copied.to_xml).to include('xmlns="urn:d"')
      expect(copied.to_xml).to include('xmlns:p="urn:p"')
      expect(host.root.children.size).to eq(0)
      host.root.add_child(copied)
      expect(host.root.children.size).to eq(1)

      for_markup = native::NamespaceFixup.markup_for(doc, b, host, parent)
      expect(for_markup).to include('xmlns="urn:d"')
      expect { native::NamespaceFixup.markup(doc, b, all: true) }
        .to raise_error(Moxml::Native::Error, /markup_for/)
    end
  end

  describe "XPath 2.0/3.1" do
    let(:doc) { native.parse('<r><a id="1">1</a><a id="2">2</a></r>') }

    it "evaluates sequences, FLWOR, maps and arrays" do # rubocop:disable RSpec/MultipleExpectations
      expect(native::XPath2.evaluate(doc, "for $a in //a return string($a/@id)"))
        .to eq(["1", "2"])
      expect(native::XPath2.evaluate_sequence(doc, "count(//a) + 1"))
        .to eq([3.0])
      expect(native::XPath2.evaluate(doc, "count(//a)")).to eq(2.0)
      expect(native::XPath2.evaluate(doc, "some $x in //a satisfies $x = 2"))
        .to be(true)
      expect(native::XPath2.evaluate(doc, "if (count(//a) = 2) then 'yes' else 'no'"))
        .to eq("yes")
      expect(native::XPath2.evaluate(doc, "()")).to be_nil
      expect(native::XPath2.evaluate_sequence(doc, "()")).to eq([])
      expect(native::XPath2.evaluate(doc, "1 to 3")).to eq(["1", "2", "3"])
      expect(native::XPath2.evaluate(doc, "map { 'a': 1, 'b': 'x' }"))
        .to eq({ "a" => "1", "b" => "x" })
      expect(native::XPath2.evaluate(doc, "map { 'a': map { 'b': 'c' } }"))
        .to eq({ "a" => { "b" => "c" } })
      expect(native::XPath2.evaluate(doc, "array { 1, 2 }")).to eq(["1", "2"])
      expect(native::XPath2.evaluate(doc, "map { 'a': 1 }?a")).to eq("1")
      expect(native::XPath2.evaluate(doc, "string-join(//a, ',')")).to eq("1,2")
    end

    it "returns document nodes and synthetic attribute nodes" do
      items = native::XPath2.evaluate_sequence(doc, "//a")
      expect(items.size).to eq(2)
      expect(items.first).to be_a(Moxml::Native::Node)
      expect(items.first.name).to eq("a")
      expect(items.first.text).to eq("1")
      attrs = native::XPath2.evaluate_sequence(doc, "//a/@id")
      expect(attrs.size).to eq(2)
      expect(attrs.first.attribute?).to be(true)
      expect(attrs.first.value).to eq("1")
      mixed = native::XPath2.evaluate_sequence(doc, "(//a[1], 'x')")
      expect(mixed.first).to be_a(Moxml::Native::Node)
      expect(mixed.last).to eq("x")
    end

    it "supports context nodes, namespaces, variables, versions and functions" do # rubocop:disable RSpec/MultipleExpectations
      ns_doc = native.parse('<r xmlns:m="urn:m"><m:a>v</m:a></r>')
      expect(native::XPath2.evaluate_sequence(ns_doc, "//p:a", { "p" => "urn:m" }).size)
        .to eq(1)
      first = doc.xpath("//a").first
      expect(native::XPath2.evaluate(doc, "string(.)", context: first)).to eq("1")
      expect(native::XPath2.evaluate_from(doc, first, "string(.)")).to eq("1")
      expect(native::XPath2.evaluate_from_sequence(doc, first, "., 'x'").size).to eq(2)
      expect(native::XPath2.evaluate(doc, "$x * 3", variables: { "x" => 2 })).to eq(6.0)
      expect(native::XPath2.evaluate(doc, "1 + 1", version: "3.1")).to eq(2.0)
      expect(native::XPath2.evaluate(doc, "1 + 1", version: 2.0)).to eq(2.0)
      expect { native::XPath2.evaluate(doc, "1", version: "4.0") }
        .to raise_error(ArgumentError, /XPath version/)
      expect(native::XPath2.default_version).to eq("3.1")
      expect(native::XPath2.supported?).to be(true)
      expect(native.capabilities[:xpath2]).to be(true)
      expect { native::XPath2.evaluate(doc, "//a[") }
        .to raise_error(Moxml::Native::XPathError)
    end

    it "registers extension functions for one evaluation" do
      doc = native.parse('<r xmlns:u="urn:u"><a>21</a></r>')
      result = native::XPath2.evaluate(
        doc,
        "u:double(//a)",
        { "u" => "urn:u" },
        functions: { "u:double" => ->(value) { (value.to_f * 2).to_i.to_s } },
      )
      expect(result).to eq("42")
    end
  end

  describe "XML Encryption 1.1" do
    let(:rsa) { OpenSSL::PKey::RSA.generate(1024) }
    let(:private_key) { native::Key.from_pem(rsa.to_pem) }
    let(:public_key) { native::Key.from_pem(rsa.public_key.to_pem) }
    let(:method) do
      { algorithm: native::Encryption.constants[:rsa_oaep_mgf1p_uri] }
    end

    it "round-trips EncryptedData and EncryptedKey models" do # rubocop:disable RSpec/MultipleExpectations
      model = {
        id: "ENC-1",
        type_uri: native::Encryption.constants[:enc_element_type],
        mime_type: "application/xml",
        encoding: "UTF-8",
        encryption_method: {
          algorithm: native::Encryption.constants[:aes256_gcm_uri],
          key_size: 256,
          digest_method: native::Encryption.constants[:sha256_uri],
          mgf_algorithm: native::Encryption.constants[:mgf1_sha256_uri],
          oaep_params: "label",
        },
        key_info: {
          key_name: "shared-key",
          key_value: {
            rsa_key_value: { modulus: "bW9kdWx1cw==", exponent: "AQAB" },
          },
        },
        cipher_value: "\xDE\xAD\xBE\xEF".b,
      }
      xml = native::Encryption.to_xml_data(model)
      expect(xml).to include("EncryptedData")
      expect(xml).to include("ENC-1")
      expect(xml).to include("<enc:KeySize>256</enc:KeySize>")
      expect(xml).to include("<enc:OAEPparams>bGFiZWw=</enc:OAEPparams>")
      parsed = native::Encryption.parse(xml)
      expect(parsed[:id]).to eq("ENC-1")
      expect(parsed[:type_uri]).to eq(model[:type_uri])
      expect(parsed[:mime_type]).to eq("application/xml")
      expect(parsed[:cipher_value]).to eq("\xDE\xAD\xBE\xEF".b)
      expect(parsed[:encryption_method][:algorithm])
        .to eq(native::Encryption.constants[:aes256_gcm_uri])
      expect(parsed[:encryption_method][:key_size]).to eq(256)
      expect(parsed[:encryption_method][:mgf_algorithm])
        .to eq(native::Encryption.constants[:mgf1_sha256_uri])
      expect(parsed[:key_info][:key_name]).to eq("shared-key")
      expect(parsed[:key_info][:key_value][:rsa_key_value][:exponent]).to eq("AQAB")

      key_model = {
        recipient: "RecipientA",
        encryption_method: method,
        cipher_value: "\x01\x02".b,
        reference_list: { data_references: ["#ENC-1"], key_references: [] },
        carried_key_name: "content-key",
      }
      key_xml = native::Encryption.to_xml_key(key_model)
      expect(key_xml).to include("RecipientA")
      parsed_key = native::Encryption.parse_encrypted_key(key_xml)
      expect(parsed_key[:recipient]).to eq("RecipientA")
      expect(parsed_key[:reference_list][:data_references]).to eq(["#ENC-1"])
      expect(parsed_key[:carried_key_name]).to eq("content-key")
      expect(parsed_key[:cipher_value]).to eq("\x01\x02".b)
    end

    it "parses documents, elements and locates encryption elements" do
      xml = <<~XML
        <env xmlns:enc="http://www.w3.org/2001/04/xmlenc#">
          <enc:EncryptedData Id="D1"><enc:CipherData><enc:CipherValue>AQID</enc:CipherValue></enc:CipherData></enc:EncryptedData>
        </env>
      XML
      doc = native.parse(xml)
      parsed = native::Encryption.parse_document(doc)
      expect(parsed[:id]).to eq("D1")
      expect(parsed[:cipher_value]).to eq("\x01\x02\x03".b)
      located = native::Encryption.locate(doc, "EncryptedData")
      expect(located).to be_a(Moxml::Native::Node)
      expect(native::Encryption.parse_element(doc, located)[:id]).to eq("D1")
      expect(native::Encryption.locate(doc, "EncryptedKey")).to be_nil
    end

    it "exposes algorithm aliases and blocked arms" do
      uris = native::Encryption.constants
      expect(native::Encryption.algorithm_uri("aes256-gcm")).to eq(uris[:aes256_gcm_uri])
      expect(native::Encryption.algorithm_uri("rsa-oaep-mgf1p"))
        .to eq(uris[:rsa_oaep_mgf1p_uri])
      expect(native::Encryption.algorithm_uri("sha256")).to eq(uris[:sha256_uri])
      expect(native::Encryption.alias_uri("rsa-1_5")).to eq(uris[:rsa_pkcs1_uri])
      expect(native::Encryption.alias_uri("rot13")).to be_nil
      expect { native::Encryption.algorithm_uri("rot13") }
        .to raise_error(Moxml::Native::EncryptionError)
      expect(native::Encryption.is_content_cipher_uri?(uris[:aes256_gcm_uri])).to be(true)
      expect(native::Encryption.is_content_cipher_uri?(uris[:aes256_cbc_uri])).to be(true)
      expect(native::Encryption.is_blocked_algorithm_uri?(uris[:kw_aes256_uri])).to be(true)
      expect(native::Encryption.is_blocked_algorithm_uri?(uris[:rsa_oaep_uri])).to be(false)
    end

    it "wraps and unwraps content keys with RSA-OAEP and RSA-PKCS1v1.5" do # rubocop:disable RSpec/MultipleExpectations
      content_key = OpenSSL::Random.random_bytes(32)
      labelled = method.merge(oaep_params: "label")
      expect { native::Encryption.wrap_key(content_key, labelled, public_key) }
        .to raise_error(Moxml::Native::EncryptionError, /caller-supplied RNG/)
      wrapped = native::Encryption.wrap_key(content_key, method, public_key)
      expect(wrapped.encoding).to eq(Encoding::BINARY)
      expect(wrapped.bytesize).to eq(128)
      unwrapped = native::Encryption.unwrap_key(wrapped, method, private_key)
      expect(unwrapped).to eq(content_key)

      encrypted = native::Encryption.encrypt_key(content_key, method, public_key)
      expect(encrypted[:encryption_method][:algorithm]).to eq(method[:algorithm])
      expect(encrypted[:cipher_value].bytesize).to eq(128)
      expect(native::Encryption.decrypt_key_model(encrypted, private_key)).to eq(content_key)

      xml = native::Encryption.to_xml_key(encrypted)
      expect(native::Encryption.decrypt_key(xml, private_key)).to eq(content_key)
      expect(native::Encryption.decrypt_key(encrypted, private_key)).to eq(content_key)
      doc = native.parse(xml)
      expect(native::Encryption.parse_encrypted_key_document(doc)[:cipher_value])
        .to eq(encrypted[:cipher_value])
      expect(native::Encryption.decrypt_key_document(doc, private_key)).to eq(content_key)

      pkcs1 = { algorithm: native::Encryption.constants[:rsa_pkcs1_uri] }
      pkcs1_wrapped = native::Encryption.wrap_key(content_key, pkcs1, public_key)
      expect(native::Encryption.unwrap_key(pkcs1_wrapped, pkcs1, private_key))
        .to eq(content_key)
    end

    it "reports blocked content-cipher arms as typed unsupported errors" do
      content_key = OpenSSL::Random.random_bytes(32)
      gcm = { algorithm: native::Encryption.constants[:aes256_gcm_uri] }
      expect { native::Encryption.wrap_key(content_key, gcm, public_key) }
        .to raise_error(Moxml::Native::EncryptionError, /owner-gated|Unsupported/i)
    end
  end

  describe "schema-aware and streaming XSLT" do
    let(:xsl_ns) { 'xmlns:xsl="http://www.w3.org/1999/XSL/Transform"' }

    it "reports the schema-aware and streaming-mode capabilities" do
      caps = native.xslt_capabilities
      expect(caps[:transform]).to be(true)
      expect(caps[:schema_aware]).to be(true)
      expect(caps[:streaming_mode]).to be(true)
      expect(caps[:result_streaming]).to be(true)
      expect(native.xslt_supported?).to be(true)
      expect(native.xslt_schema_aware_supported?).to be(true)
    end

    it "compiles schema-aware stylesheets, validates sources and transforms" do
      schema = '<xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema"><xs:element name="r" type="xs:integer"/></xs:schema>'
      stylesheet = <<~XSL
        <xsl:stylesheet #{xsl_ns} xmlns:xs="http://www.w3.org/2001/XMLSchema" version="3.0">
          <xsl:template match="/"><out><xsl:value-of select="count(/r)"/></out></xsl:template>
        </xsl:stylesheet>
      XSL
      sheet = native::SchemaAwareStylesheet.compile(schema, stylesheet)
      expect(sheet.is_schema_aware?).to be(true)
      valid = native.parse("<r>7</r>")
      expect(sheet.validate_source(valid)).to be(true)
      expect(sheet.apply_to_string(valid)).to include(">1</out>")
      out = sheet.apply(valid)
      expect(out).to be_a(Moxml::Native::Document)
      expect(out.root.name).to eq("out")
      invalid = native.parse("<r>not-an-integer</r>")
      expect { sheet.validate_source(invalid) }
        .to raise_error(Moxml::Native::XsltError, /schema validation failed/i)
      expect { sheet.validate_source(invalid, mode: :lax) }
        .to raise_error(Moxml::Native::XsltError, /schema validation failed/i)
      expect(sheet.validate_source(valid, mode: :lax)).to be(true)
      expect { sheet.validate_source(invalid, mode: :bogus) }
        .to raise_error(ArgumentError, /validation mode/)
    end

    it "supports xsl:import-schema via a resolver and into_schema_aware" do
      schema = '<xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema" targetNamespace="urn:t" xmlns:t="urn:t" elementFormDefault="qualified"><xs:element name="doc" type="xs:string"/></xs:schema>'
      stylesheet = <<~XSL
        <xsl:stylesheet #{xsl_ns} version="3.0">
          <xsl:import-schema namespace="urn:t" schema-location="s/core.xsd"/>
          <xsl:template match="/"><out/></xsl:template>
        </xsl:stylesheet>
      XSL
      seen = []
      resolver = lambda do |location, base_uri|
        seen << [location, base_uri]
        schema
      end
      sheet = native::Stylesheet.compile_with_options(
        stylesheet,
        base_uri: "file:///bundled/styles/main.xsl",
        resolver: resolver,
      )
      expect(seen).to eq([["s/core.xsd", "file:///bundled/styles/main.xsl"]])
      expect(sheet.is_schema_aware?).to be(true)
      aware = sheet.into_schema_aware
      expect(aware).to be_a(Moxml::Native::SchemaAwareStylesheet)
      doc = native.parse('<t:doc xmlns:t="urn:t">x</t:doc>')
      expect(aware.validate_source(doc)).to be(true)

      null_resolver = ->(_location, _base) {}
      expect do
        native::Stylesheet.compile_with_options(stylesheet, resolver: null_resolver)
      end.to raise_error(Moxml::Native::XsltError)
      raising = ->(_location, _base) { raise "boom" }
      expect do
        native::Stylesheet.compile_with_options(stylesheet, resolver: raising)
      end.to raise_error(Moxml::Native::XsltError, /boom|schema resolver/i)

      plain = native::Stylesheet.compile(
        %(<xsl:stylesheet #{xsl_ns} version="1.0"><xsl:template match="/"><out/></xsl:template></xsl:stylesheet>),
      )
      expect(plain.is_schema_aware?).to be(false)
      expect { plain.validate_source(doc) }
        .to raise_error(Moxml::Native::XsltError)
      expect { plain.into_schema_aware }
        .to raise_error(Moxml::Native::XsltError, /schema-aware/i)
    end

    it "streams XSLT 3.0 transforms from a string, a file and a document" do
      stylesheet = <<~XSL
        <xsl:stylesheet #{xsl_ns} version="3.0">
          <xsl:mode streamable="yes"/>
          <xsl:template match="/"><out><xsl:apply-templates select="root/item"/></out></xsl:template>
          <xsl:template match="item"><x><xsl:value-of select="@id"/></x></xsl:template>
        </xsl:stylesheet>
      XSL
      sheet = native::Stylesheet.compile(stylesheet)
      expect(sheet.check_streamable).to be(true)
      xml = '<root><item id="1"/><item id="2"/><item id="3"/></root>'
      streamed = sheet.apply_stream(xml, require_streamable: true, output_chunk: 8)
      expect(streamed).to include("<x>1</x>")
      expect(streamed).to include("<x>3</x>")
      doc = native.parse(xml)
      expect(sheet.apply_to_writer(doc)).to include("<x>2</x>")
      Dir.mktmpdir do |dir|
        path = File.join(dir, "input.xml")
        File.write(path, xml)
        expect(sheet.apply_stream_file(path)).to include("<x>1</x>")
      end
      plain = native::Stylesheet.compile(
        %(<xsl:stylesheet #{xsl_ns} version="1.0"><xsl:template match="/"><out/></xsl:template></xsl:stylesheet>),
      )
      expect { plain.apply_stream(xml, require_streamable: true) }
        .to raise_error(Moxml::Native::XsltError)
      expect(plain.check_streamable).to be(true)
      expect(plain.apply_stream(xml)).to include("<out")
    end

    it "wires schema-aware and streaming XSLT through the Ruby facade" do # rubocop:disable RSpec/MultipleExpectations
      context = Moxml.new(:native)
      facade_caps = Moxml::XSLT.capabilities(context)
      expect(facade_caps[:schema_aware]).to be(true)
      expect(facade_caps[:result_streaming]).to be(true)
      expect(Moxml::XSLT.capabilities[:schema_aware]).to be(false)

      schema = '<xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema"><xs:element name="r" type="xs:integer"/></xs:schema>'
      stylesheet = <<~XSL
        <xsl:stylesheet #{xsl_ns} version="3.0">
          <xsl:template match="/"><out><xsl:value-of select="count(/r)"/></out></xsl:template>
        </xsl:stylesheet>
      XSL
      sheet = Moxml::XSLT::SchemaAwareStylesheet.compile(
        schema, stylesheet, context: context
      )
      expect(sheet).to be_a(Moxml::XSLT::Stylesheet)
      expect(sheet.schema_aware?).to be(true)
      valid = context.parse("<r>7</r>")
      expect(sheet.validate_source(valid)).to be(true)
      expect(sheet.apply_to_string(valid)).to include(">1</out>")
      invalid = context.parse("<r>bad</r>")
      expect { sheet.validate_source(invalid) }
        .to raise_error(Moxml::XsltError, /schema validation failed/i)

      expect do
        Moxml::XSLT::SchemaAwareStylesheet.compile(
          schema, stylesheet, context: Moxml.new(:leptris)
        )
      end.to raise_error(Moxml::XsltError, /not supported/)

      stream_sheet = Moxml::XSLT::Stylesheet.new(
        native::Stylesheet.compile(<<~XSL),
          <xsl:stylesheet #{xsl_ns} version="3.0">
            <xsl:mode streamable="yes"/>
            <xsl:template match="/"><out><xsl:apply-templates select="root/item"/></out></xsl:template>
            <xsl:template match="item"><x><xsl:value-of select="@id"/></x></xsl:template>
          </xsl:stylesheet>
        XSL
        context,
      )
      xml = '<root><item id="1"/><item id="2"/></root>'
      expect(stream_sheet.apply_stream(xml, require_streamable: true)).to include("<x>2</x>")
      expect(stream_sheet.apply_stream(context.parse(xml))).to include("<x>1</x>")
    end
  end
end
