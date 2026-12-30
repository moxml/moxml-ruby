# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "pathname"
require "tmpdir"

# Processing model §XML catalogs (OASIS XML Catalogs 1.1) (normative): OASIS XML Catalogs 1.1
# resolution — system, rewriteSystem, systemSuffix, public, rewriteURI,
# uri, uriSuffix, delegate*, nextCatalog, group, prefer, xml:base,
# XML_CATALOG_FILES, cache, and the local-file / no_network / policy
# posture.
RSpec.describe Moxml::Catalog::Resolver do
  let(:dir) { Dir.mktmpdir("moxml-catalog") }
  let(:catalog) do
    write("catalog.xml", catalog_xml(<<~BODY))
      <system systemId="http://example.com/a.dtd" uri="a.dtd"/>
      <system systemId="http://example.com/b.dtd" uri="b.dtd"/>
      <system systemId="http://example.com/a.dtd" uri="duplicate.dtd"/>
      <rewriteSystem systemIdStartString="http://example.com/dtds/"
                     rewritePrefix="file:///share/dtds/"/>
      <rewriteSystem systemIdStartString="http://example.com/dtds/docbook/"
                     rewritePrefix="file:///share/docbook/"/>
      <systemSuffix systemIdSuffix="suffix.dtd" uri="suffix-short.dtd"/>
      <systemSuffix systemIdSuffix="4.3/suffix.dtd" uri="suffix-long.dtd"/>
      <public publicId="-//OASIS//DTD DocBook XML V4.1.2//EN"
              uri="docbookx.dtd"/>
      <public publicId="-//Example, Inc.//DTD Report//EN" uri="report.dtd"/>
      <uri name="http://example.com/schema.xsd" uri="schema.xsd"/>
      <uri name="http://example.com/styles/base.xsl" uri="base.xsl"/>
      <rewriteURI uriStartString="http://example.com/mirror/"
                  rewritePrefix="file:///share/mirror/"/>
      <rewriteURI uriStartString="http://example.com/mirror/sub/"
                  rewritePrefix="file:///share/mirror-sub/"/>
      <uriSuffix uriSuffix="/tail.xsl" uri="tail-short.xsl"/>
      <uriSuffix uriSuffix="/v2/tail.xsl" uri="tail-long.xsl"/>
    BODY
  end

  after { FileUtils.remove_entry(dir) }

  def write(name, content)
    path = File.join(dir, name)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, content)
    path
  end

  def catalog_xml(body, attributes = "")
    <<~XML
      <?xml version="1.0"?>
      <catalog xmlns="urn:oasis:names:tc:entity:xmlns:xml:catalog"#{attributes}>
      #{body}
      </catalog>
    XML
  end

  def file_uri(path)
    Moxml::Catalog::URIUtils.path_to_file_uri(path)
  end

  describe "coercion and configuration" do
    it "accepts catalogs, catalog_files and paths keywords" do
      [catalog].each do |path|
        first = described_class.new(catalogs: path)
        second = described_class.new(catalog_files: path)
        third = described_class.new(paths: [path])
        expect(first.catalog_paths).to eq([path])
        expect(second.catalog_paths).to eq([path])
        expect(third.catalog_paths).to eq([path])
      end
    end

    it "coerces catalog options through Moxml::Catalog.resolve" do
      resolver = described_class.new(catalogs: catalog)
      expect(Moxml::Catalog.resolve(resolver)).to equal(resolver)
      expect(Moxml::Catalog.resolve(catalog)).to be_a(described_class)
      expect(Moxml::Catalog.resolve([catalog])).to be_a(described_class)
      expect(Moxml::Catalog.resolve(catalogs: catalog)).to be_a(described_class)
      expect(Moxml::Catalog.resolve(Pathname.new(catalog))).to be_a(described_class)
      expect(Moxml::Catalog.resolve(nil)).to be_nil
      expect { Moxml::Catalog.resolve(42) }
        .to raise_error(ArgumentError, /catalog option/)
    end

    it "validates prefer" do
      expect(described_class.new(catalogs: catalog, prefer: :system)
        .prefer).to eq(:system)
      expect(described_class.new(catalogs: catalog).prefer).to eq(:public)
      expect { described_class.new(prefer: :bogus) }
        .to raise_error(ArgumentError, /prefer/)
    end

    it "distinguishes no_network and allow_local_files posture" do
      resolver = described_class.new(catalogs: catalog,
                                     no_network: false,
                                     allow_local_files: false)
      expect(resolver.no_network?).to be(false)
      expect(resolver.allow_local_files?).to be(false)
      expect(resolver.disabled?).to be(false)
    end
  end

  describe "system identifiers" do
    let(:resolver) { described_class.new(catalogs: catalog) }

    it "resolves an exact system entry (first match wins)" do
      expect(resolver.resolve_system("http://example.com/a.dtd"))
        .to eq(file_uri(File.join(dir, "a.dtd")))
      expect(resolver.resolve_system("http://example.com/b.dtd"))
        .to eq(file_uri(File.join(dir, "b.dtd")))
    end

    it "returns nil when no entry matches" do
      expect(resolver.resolve_system("http://example.com/missing.dtd"))
        .to be_nil
    end

    it "rewrites the longest matching prefix" do
      expect(resolver.resolve_system("http://example.com/dtds/x.dtd"))
        .to eq("file:///share/dtds/x.dtd")
      expect(
        resolver.resolve_system("http://example.com/dtds/docbook/x.dtd"),
      ).to eq("file:///share/docbook/x.dtd")
    end

    it "matches a system suffix, preferring the longest" do
      expect(resolver.resolve_system("file:/local/suffix.dtd"))
        .to eq(file_uri(File.join(dir, "suffix-short.dtd")))
      expect(resolver.resolve_system("file:/local/backup/4.3/suffix.dtd"))
        .to eq(file_uri(File.join(dir, "suffix-long.dtd")))
    end

    it "normalizes system identifiers (disallowed characters escaped)" do
      write("norm.xml", catalog_xml(
                          %(<system systemId="urn:spaced:/a b.dtd" uri="a.dtd"/>),
                        ))
      normal = described_class.new(catalogs: File.join(dir, "norm.xml"))
      expect(normal.resolve_system("urn:spaced:/a%20b.dtd"))
        .to eq(file_uri(File.join(dir, "a.dtd")))
    end

    it "honours delegateSystem, longest start string first" do
      write("delegated.xml", catalog_xml(
                               %(<system systemId="urn:delegated:x" uri="delegated.dtd"/>),
                             ))
      write("delegated-short.xml", catalog_xml(
                                     %(<system systemId="urn:short:x" uri="short.dtd"/>),
                                   ))
      delegating = write("delegating.xml", catalog_xml(<<~BODY))
        <delegateSystem systemIdStartString="urn:"
                        catalog="delegated.xml"/>
        <delegateSystem systemIdStartString="urn:delegated:"
                        catalog="delegated.xml"/>
        <nextCatalog catalog="delegated-short.xml"/>
      BODY
      resolver = described_class.new(catalogs: delegating)
      expect(resolver.resolve_system("urn:delegated:x"))
        .to eq(file_uri(File.join(dir, "delegated.dtd")))
      # Delegation that finds no match does not fall through to nextCatalog.
      expect(resolver.resolve_system("urn:short:x")).to be_nil
    end

    it "tries delegate catalogs from the longest matching start string" do
      write("del-short.xml", catalog_xml(
                               %(<system systemId="urn:delegated:order" uri="short.dtd"/>),
                             ))
      write("del-long.xml", catalog_xml(
                              %(<system systemId="urn:delegated:order" uri="long.dtd"/>),
                            ))
      delegating = write("del-order.xml", catalog_xml(<<~BODY))
        <delegateSystem systemIdStartString="urn:"
                        catalog="del-short.xml"/>
        <delegateSystem systemIdStartString="urn:delegated:"
                        catalog="del-long.xml"/>
      BODY
      resolver = described_class.new(catalogs: delegating)
      expect(resolver.resolve_system("urn:delegated:order"))
        .to eq(file_uri(File.join(dir, "long.dtd")))
    end

    it "tries multiple nextCatalog entries in document order" do
      write("first-next.xml", catalog_xml(
                                %(<system systemId="urn:multi:x" uri="first-next.dtd"/>),
                              ))
      write("second-next.xml", catalog_xml(
                                 %(<system systemId="urn:multi:x" uri="second-next.dtd"/>),
                               ))
      main = write("multi-next.xml", catalog_xml(<<~BODY))
        <nextCatalog catalog="first-next.xml"/>
        <nextCatalog catalog="second-next.xml"/>
      BODY
      resolver = described_class.new(catalogs: main)
      expect(resolver.resolve_system("urn:multi:x"))
        .to eq(file_uri(File.join(dir, "first-next.dtd")))
    end

    it "accepts catalog_path and catalog keywords" do
      expect(described_class.new(catalog_path: catalog).catalog_paths)
        .to eq([catalog])
      expect(described_class.new(catalog: catalog).catalog_paths)
        .to eq([catalog])
    end

    it "inserts nextCatalog entries after the current catalog" do
      write("next.xml", catalog_xml(<<~BODY))
        <system systemId="urn:next:x" uri="next.dtd"/>
        <system systemId="http://example.com/a.dtd" uri="next-a.dtd"/>
      BODY
      first = write("first.xml", catalog_xml(<<~BODY))
        <nextCatalog catalog="next.xml"/>
        <system systemId="http://example.com/a.dtd" uri="first-a.dtd"/>
      BODY
      resolver = described_class.new(catalogs: first)
      expect(resolver.resolve_system("http://example.com/a.dtd"))
        .to eq(file_uri(File.join(dir, "first-a.dtd")))
      expect(resolver.resolve_system("urn:next:x"))
        .to eq(file_uri(File.join(dir, "next.dtd")))
    end

    it "recovers from a missing or invalid catalog and cycled nextCatalog" do
      write("broken.xml", "<catalog><not-closed>")
      write("wrong-ns.xml",
            %(<catalog xmlns="urn:not-the-catalog-ns"><system systemId="urn:x" uri="x.dtd"/></catalog>))
      cycle = write("cycle.xml", catalog_xml(<<~BODY))
        <nextCatalog catalog="cycle.xml"/>
        <system systemId="urn:cycle:x" uri="cycle.dtd"/>
      BODY
      resolver = described_class.new(
        catalogs: [File.join(dir, "missing.xml"),
                   File.join(dir, "broken.xml"),
                   File.join(dir, "wrong-ns.xml"),
                   cycle],
      )
      expect(resolver.resolve_system("urn:cycle:x"))
        .to eq(file_uri(File.join(dir, "cycle.dtd")))
      expect(resolver.resolve_system("urn:x")).to be_nil
    end
  end

  describe "public identifiers" do
    let(:resolver) { described_class.new(catalogs: catalog) }

    it "resolves a public entry with whitespace normalization" do
      expect(
        resolver.resolve_public("-//OASIS//DTD   DocBook XML V4.1.2//EN"),
      ).to eq(file_uri(File.join(dir, "docbookx.dtd")))
      expect(
        resolver.resolve_public(" -//Example, Inc.//DTD Report//EN "),
      ).to eq(file_uri(File.join(dir, "report.dtd")))
    end

    it "unwraps urn:publicid identifiers on both sides" do
      urn_entry = write("urn.xml", catalog_xml(<<~BODY))
        <public
          publicId="urn:publicid:-:TEST:DTD+DocBook+XML+V4.1.2:EN"
          uri="urn-mapped.dtd"/>
      BODY
      urn_resolver = described_class.new(catalogs: urn_entry)
      expect(
        urn_resolver.resolve_public(
          "-//TEST//DTD DocBook XML V4.1.2//EN",
        ),
      ).to eq(file_uri(File.join(dir, "urn-mapped.dtd")))
      expect(
        urn_resolver.resolve_uri(
          "urn:publicid:-:TEST:DTD+DocBook+XML+V4.1.2:EN",
        ),
      ).to eq(file_uri(File.join(dir, "urn-mapped.dtd")))
    end

    it "delegates public identifiers" do
      write("pub-delegated.xml", catalog_xml(<<~BODY))
        <public publicId="-//Delegated//DTD//EN" uri="delegated-pub.dtd"/>
      BODY
      delegating = write("pub-delegating.xml", catalog_xml(<<~BODY))
        <delegatePublic publicIdStartString="-//Delegated//"
                        catalog="pub-delegated.xml"/>
      BODY
      resolver = described_class.new(catalogs: delegating)
      expect(resolver.resolve_public("-//Delegated//DTD//EN"))
        .to eq(file_uri(File.join(dir, "delegated-pub.dtd")))
      expect(resolver.resolve_public("-//Other//DTD//EN")).to be_nil
    end
  end

  describe "prefer" do
    let(:public_only) do
      write("public-only.xml", catalog_xml(<<~BODY))
        <public publicId="-//Both//EN" uri="public.dtd"/>
      BODY
    end

    it "considers a public entry for an external identifier by default" do
      resolver = described_class.new(catalogs: public_only)
      expect(
        resolver.resolve_external(public_id: "-//Both//EN",
                                  system_id: "http://example.com/doc.dtd"),
      ).to eq(file_uri(File.join(dir, "public.dtd")))
    end

    it "ignores public entries when prefer is system and a system id is given" do
      resolver = described_class.new(catalogs: public_only, prefer: :system)
      expect(
        resolver.resolve_external(public_id: "-//Both//EN",
                                  system_id: "http://example.com/doc.dtd"),
      ).to be_nil
      # Without a system identifier the public entry is still considered.
      expect(resolver.resolve_public("-//Both//EN"))
        .to eq(file_uri(File.join(dir, "public.dtd")))
    end

    it "honours catalog and group prefer attributes" do
      system_pref = write("system-pref.xml",
                          catalog_xml(%(<public publicId="-//Both//EN" uri="public.dtd"/>),
                                      ' prefer="system"'))
      resolver = described_class.new(catalogs: system_pref, prefer: :public)
      expect(
        resolver.resolve_external(public_id: "-//Both//EN",
                                  system_id: "http://example.com/doc.dtd"),
      ).to be_nil

      grouped = write("group-pref.xml", catalog_xml(<<~BODY, ' prefer="system"'))
        <group prefer="public">
          <public publicId="-//Both//EN" uri="public.dtd"/>
        </group>
        <public publicId="-//Other//EN" uri="other.dtd"/>
      BODY
      resolver = described_class.new(catalogs: grouped)
      expect(
        resolver.resolve_external(public_id: "-//Both//EN",
                                  system_id: "http://example.com/doc.dtd"),
      ).to eq(file_uri(File.join(dir, "public.dtd")))
      expect(
        resolver.resolve_external(public_id: "-//Other//EN",
                                  system_id: "http://example.com/doc.dtd"),
      ).to be_nil
    end

    it "lets a matching system entry win over a matching public entry" do
      both = write("both.xml", catalog_xml(<<~BODY))
        <public publicId="-//Both//EN" uri="public.dtd"/>
        <system systemId="http://example.com/doc.dtd" uri="system.dtd"/>
      BODY
      resolver = described_class.new(catalogs: both, prefer: :public)
      expect(
        resolver.resolve_external(public_id: "-//Both//EN",
                                  system_id: "http://example.com/doc.dtd"),
      ).to eq(file_uri(File.join(dir, "system.dtd")))
    end
  end

  describe "URI references" do
    let(:resolver) { described_class.new(catalogs: catalog) }

    it "resolves exact uri entries" do
      expect(resolver.resolve_uri("http://example.com/schema.xsd"))
        .to eq(file_uri(File.join(dir, "schema.xsd")))
    end

    it "rewrites the longest matching URI prefix" do
      expect(resolver.resolve_uri("http://example.com/mirror/a.xsd"))
        .to eq("file:///share/mirror/a.xsd")
      expect(resolver.resolve_uri("http://example.com/mirror/sub/a.xsd"))
        .to eq("file:///share/mirror-sub/a.xsd")
    end

    it "matches URI suffixes, preferring the longest" do
      expect(resolver.resolve_uri("http://example.com/tail.xsl"))
        .to eq(file_uri(File.join(dir, "tail-short.xsl")))
      expect(resolver.resolve_uri("http://example.com/v2/tail.xsl"))
        .to eq(file_uri(File.join(dir, "tail-long.xsl")))
    end

    it "delegates URI references" do
      write("uri-delegated.xml", catalog_xml(<<~BODY))
        <uri name="http://delegated.example/s.xsd" uri="delegated.xsd"/>
      BODY
      delegating = write("uri-delegating.xml", catalog_xml(<<~BODY))
        <delegateURI uriStartString="http://delegated.example/"
                     catalog="uri-delegated.xml"/>
      BODY
      resolver = described_class.new(catalogs: delegating)
      expect(resolver.resolve_uri("http://delegated.example/s.xsd"))
        .to eq(file_uri(File.join(dir, "delegated.xsd")))
      expect(resolver.resolve_href("http://other.example/s.xsd")).to be_nil
    end

    it "tries a relative reference before its absolute form" do
      write("relative.xml", catalog_xml(<<~BODY))
        <uri name="inc.xsd" uri="relative-inc.xsd"/>
        <uri name="http://example.com/base/abs.xsd" uri="abs.xsd"/>
      BODY
      resolver = described_class.new(catalogs: File.join(dir, "relative.xml"))
      expect(resolver.resolve_uri("inc.xsd",
                                  base_uri: "http://example.com/base/doc.xml"))
        .to eq(file_uri(File.join(dir, "relative-inc.xsd")))
      expect(resolver.resolve_uri("abs.xsd",
                                  base_uri: "http://example.com/base/doc.xml"))
        .to eq(file_uri(File.join(dir, "abs.xsd")))
    end

    it "supports the resolve dispatcher" do
      expect(resolver.resolve(uri: "http://example.com/schema.xsd"))
        .to eq(file_uri(File.join(dir, "schema.xsd")))
      expect(resolver.resolve(system_id: "http://example.com/a.dtd"))
        .to eq(file_uri(File.join(dir, "a.dtd")))
    end
  end

  describe "group and xml:base resolution" do
    it "applies xml:base on catalog, group, nested group and entry" do
      nested = write("base.xml", catalog_xml(<<~BODY, ' xml:base="http://base.example/root/"'))
        <group xml:base="group/">
          <system systemId="urn:g:x" uri="g.dtd"/>
          <group xml:base="nested/">
            <system systemId="urn:n:x" uri="n.dtd"/>
          </group>
          <system systemId="urn:e:x" uri="e.dtd" xml:base="entry/"/>
        </group>
        <system systemId="urn:r:x" uri="r.dtd"/>
      BODY
      resolver = described_class.new(catalogs: nested)
      expect(resolver.resolve_system("urn:g:x"))
        .to eq("http://base.example/root/group/g.dtd")
      expect(resolver.resolve_system("urn:n:x"))
        .to eq("http://base.example/root/group/nested/n.dtd")
      expect(resolver.resolve_system("urn:e:x"))
        .to eq("http://base.example/root/group/entry/e.dtd")
      expect(resolver.resolve_system("urn:r:x"))
        .to eq("http://base.example/root/r.dtd")
    end

    it "resolves nextCatalog and delegate catalog attributes against xml:base" do
      write("sub/next.xml", catalog_xml(
                              %(<system systemId="urn:sub:x" uri="sub.dtd"/>),
                            ))
      main = write("main.xml", catalog_xml(<<~BODY))
        <group xml:base="sub/">
          <nextCatalog catalog="next.xml"/>
        </group>
      BODY
      resolver = described_class.new(catalogs: main)
      expect(resolver.resolve_system("urn:sub:x"))
        .to eq(file_uri(File.join(dir, "sub", "sub.dtd")))
    end
  end

  describe "catalog document forms" do
    it "accepts prefixed catalogs and ignores foreign-namespace entries" do
      prefixed = write("prefixed.xml", <<~XML)
        <?xml version="1.0"?>
        <cat:catalog xmlns:cat="urn:oasis:names:tc:entity:xmlns:xml:catalog"
                     xmlns:ext="urn:ext">
          <cat:system systemId="urn:prefixed:x" uri="prefixed.dtd"/>
          <ext:system systemId="urn:ext:x" uri="ext.dtd"/>
        </cat:catalog>
      XML
      resolver = described_class.new(catalogs: prefixed)
      expect(resolver.resolve_system("urn:prefixed:x"))
        .to eq(file_uri(File.join(dir, "prefixed.dtd")))
      expect(resolver.resolve_system("urn:ext:x")).to be_nil
    end
  end

  describe "XML_CATALOG_FILES" do
    around do |example|
      saved = ENV.fetch("XML_CATALOG_FILES", nil)
      example.run
    ensure
      ENV["XML_CATALOG_FILES"] = saved
    end

    it "reads the environment catalog list when catalogs is nil" do
      second = write("second.xml", catalog_xml(
                                     %(<system systemId="urn:env:x" uri="env.dtd"/>),
                                   ))
      ENV["XML_CATALOG_FILES"] = " #{catalog}   #{second} "
      resolver = described_class.new
      expect(resolver.catalog_paths).to eq([catalog, second])
      expect(resolver.resolve_system("urn:env:x"))
        .to eq(file_uri(File.join(dir, "env.dtd")))
      expect(Moxml::Catalog.default.resolve_system("http://example.com/a.dtd"))
        .to eq(file_uri(File.join(dir, "a.dtd")))
      expect(Moxml::Catalog.from_env.resolve_system("urn:env:x"))
        .to eq(file_uri(File.join(dir, "env.dtd")))
    end

    it "ignores the environment when env: false or catalogs are explicit" do
      ENV["XML_CATALOG_FILES"] = catalog
      expect(described_class.new(env: false).catalog_paths).to eq([])
      explicit = write("explicit.xml", catalog_xml(
                                         %(<system systemId="urn:explicit:x" uri="explicit.dtd"/>),
                                       ))
      resolver = described_class.new(catalogs: explicit)
      expect(resolver.catalog_paths).to eq([explicit])
      expect(resolver.resolve_system("http://example.com/a.dtd")).to be_nil
    end

    it "treats an empty XML_CATALOG_FILES as no catalogs" do
      ENV["XML_CATALOG_FILES"] = ""
      expect(described_class.new.catalog_paths).to eq([])
    end
  end

  describe "catalog cache" do
    before { Moxml::Catalog::Cache.clear! }
    after { Moxml::Catalog::Cache.clear! }

    it "caches parsed catalog files and revalidates by file fingerprint" do
      first = write("cached.xml", catalog_xml(
                                    %(<system systemId="urn:cache:x" uri="one.dtd"/>),
                                  ))
      resolver = described_class.new(catalogs: first)
      expect(resolver.resolve_system("urn:cache:x"))
        .to eq(file_uri(File.join(dir, "one.dtd")))
      expect(Moxml::Catalog::Cache.size).to eq(1)

      # Same content: served from the cache.
      second_resolver = described_class.new(catalogs: first)
      expect(second_resolver.resolve_system("urn:cache:x"))
        .to eq(file_uri(File.join(dir, "one.dtd")))
      expect(Moxml::Catalog::Cache.size).to eq(1)

      # Rewritten catalog: fingerprint changes, resolution sees the new entry.
      sleep 0.01
      write("cached.xml", catalog_xml(
                            %(<system systemId="urn:cache:x" uri="two-different.dtd"/>),
                          ))
      expect(resolver.resolve_system("urn:cache:x"))
        .to eq(file_uri(File.join(dir, "two-different.dtd")))
      expect(Moxml::Catalog::Cache.size).to eq(1)

      Moxml::Catalog::Cache.clear!
      expect(Moxml::Catalog::Cache.size).to eq(0)
    end

    it "can run without the cache" do
      first = write("uncached.xml", catalog_xml(
                                      %(<system systemId="urn:nocache:x" uri="x.dtd"/>),
                                    ))
      resolver = described_class.new(catalogs: first, cache: false)
      expect(resolver.resolve_system("urn:nocache:x"))
        .to eq(file_uri(File.join(dir, "x.dtd")))
      expect(Moxml::Catalog::Cache.size).to eq(0)
    end
  end

  describe "platform path normalization" do
    it "treats Windows drive paths as paths, not URI schemes" do
      utils = Moxml::Catalog::URIUtils
      expect(utils.has_scheme?("D:/a/catalog.xml")).to be(false)
      expect(utils.has_scheme?("D:\\a\\catalog.xml")).to be(false)
      expect(utils.drive_path?("D:/a/catalog.xml")).to be(true)
      expect(utils.network_uri?("D:/a/catalog.xml")).to be(false)
      expect(utils.network_uri?("https://example.com/a.dtd")).to be(true)
    end

    it "normalizes local locations to file URIs and back" do
      target = write("spaced catalog.xml", "<catalog/>")
      location = Moxml::Catalog::URIUtils.normalize_location(target)
      expect(location).to eq(file_uri(target))
      expect(Moxml::Catalog::URIUtils.to_path(location))
        .to eq(File.expand_path(target))
    end

    it "keeps relative references free of native separators" do
      base = file_uri(File.join(dir, "sub", "doc.xml"))
      target = file_uri(File.join(dir, "sub", "inc.xml"))
      ref = Moxml::Catalog::URIUtils.relative_reference(target, base)
      expect(ref).to eq("inc.xml")
      expect(ref).not_to include("\\")
    end
  end

  describe "resource access posture" do
    let(:resolver) { described_class.new(catalogs: catalog) }

    it "reads local files through file: URIs and plain paths" do
      target = write("a.dtd", "<!ENTITY a 'b'>")
      expect(resolver.read(file_uri(target))).to eq("<!ENTITY a 'b'>")
      expect(resolver.read(target)).to eq("<!ENTITY a 'b'>")
      expect(resolver.read_local(file_uri(target))).to eq("<!ENTITY a 'b'>")
      expect(resolver.read_local(target)).to eq("<!ENTITY a 'b'>")
    end

    it "rejects non-local schemes on read_local and non-network on read_remote" do
      expect { resolver.read_local("https://example.com/a.dtd") }
        .to raise_error(Moxml::CatalogError) { |error|
          expect(error.reason).to eq(:unsupported_scheme)
        }
      expect { resolver.read_remote(file_uri(catalog)) }
        .to raise_error(Moxml::CatalogError) { |error|
          expect(error.reason).to eq(:unsupported_scheme)
        }
      expect { resolver.read_remote("https://example.com/a.dtd") }
        .to raise_error(Moxml::CatalogError) { |error|
          expect(error.reason).to eq(:network_disabled)
        }
    end

    it "raises CatalogError on missing files and unsupported schemes" do
      expect { resolver.read(file_uri(File.join(dir, "nope.dtd"))) }
        .to raise_error(Moxml::CatalogError) { |error|
          expect(error.reason).to eq(:resource_error)
        }
      expect { resolver.read("gopher://example.com/x") }
        .to raise_error(Moxml::CatalogError) { |error|
          expect(error.reason).to eq(:unsupported_scheme)
        }
      expect { resolver.read("") }
        .to raise_error(Moxml::CatalogError) { |error|
          expect(error.reason).to eq(:resource_error)
        }
    end

    it "refuses network access when no_network is true" do
      expect { resolver.read("http://127.0.0.1:1/x.dtd") }
        .to raise_error(Moxml::CatalogError) { |error|
          expect(error.reason).to eq(:network_disabled)
        }
    end

    it "refuses local file reads when allow_local_files is false" do
      target = write("local.dtd", "<!ENTITY a 'b'>")
      strict = described_class.new(catalogs: [], allow_local_files: false)
      expect { strict.read(file_uri(target)) }
        .to raise_error(Moxml::CatalogError) { |error|
          expect(error.reason).to eq(:local_file_disabled)
        }
      expect(strict.resolve_system(file_uri(target))).to be_nil
    end

    it "still resolves from a preloaded catalog document when files are off" do
      document = Moxml::Catalog::Document.parse(
        catalog_xml(%(<system systemId="urn:preloaded:x" uri="p.dtd"/>)),
        uri: nil,
      )
      strict = described_class.new(catalogs: [document],
                                   allow_local_files: false)
      expect(strict.resolve_system("urn:preloaded:x")).to eq("p.dtd")
    end
  end

  describe "untrusted-document profile integration" do
    let(:resolver) { described_class.new(catalogs: catalog) }

    it "disables catalogs and resource access under a parse policy" do
      disabled = described_class.new(catalogs: catalog,
                                     policy: :untrusted)
      expect(disabled.disabled?).to be(true)
      expect(disabled.resolve_system("http://example.com/a.dtd")).to be_nil
      expect(disabled.resolve_uri("http://example.com/schema.xsd")).to be_nil
      expect { disabled.read(file_uri(catalog)) }
        .to raise_error(Moxml::CatalogError) { |error|
          expect(error.reason).to eq(:policy_disabled)
        }
    end

    it "derives an inert resolver through with_policy" do
      expect(resolver.with_policy(nil)).to equal(resolver)
      inert = resolver.with_policy(Moxml::ParsePolicy::UNTRUSTED)
      expect(inert.disabled?).to be(true)
      expect(inert.resolve_system("http://example.com/a.dtd")).to be_nil
      expect { inert.read(file_uri(catalog)) }
        .to raise_error(Moxml::CatalogError) { |error|
          expect(error.reason).to eq(:policy_disabled)
        }
    end
  end
end
