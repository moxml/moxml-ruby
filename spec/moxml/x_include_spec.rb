# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "tmpdir"

# Processing model §XInclude (XInclude 1.0) (normative): XInclude 1.0 processing —
# xi:include parse="xml"|"text", xi:fallback, xml:base and namespace
# fixup, inclusion-loop detection, xpointer element()/xpointer()/
# xpath(), accept/accept-language ignored, opt-in activation and the
# untrusted-document profile posture.
RSpec.describe Moxml::XInclude do
  let(:dir) { Dir.mktmpdir("moxml-xinclude") }
  let(:xi_doc) do
    '<r xmlns:xi="http://www.w3.org/2001/XInclude">' \
      '<a/><xi:include href="inc.xml"/><c/></r>'
  end

  after { FileUtils.remove_entry(dir) }

  def write(name, content)
    path = File.join(dir, name)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, content)
    path
  end

  def adapters
    %i[nokogiri rexml leptris].select do |name|
      Moxml::Adapter.load(name)
      true
    rescue StandardError, LoadError
      false
    end
  end

  def parse(context, xml, name: "main.xml", **options)
    path = write(name, xml)
    context.parse(xml, **options, base_uri: path)
  end

  before do
    write("inc.xml", "<inc><b>included</b></inc>")
  end

  describe "activation" do
    it "leaves xi:include untouched unless requested" do
      adapters.each do |name|
        context = Moxml.new(name)
        doc = parse(context, xi_doc)
        expect(doc.root.elements.map(&:name)).to include("include")
        expect(doc.at_xpath("//*[local-name()='b']")).to be_nil
      end
    end

    it "processes xi:include with the xinclude: true parse option" do
      adapters.each do |name|
        context = Moxml.new(name)
        doc = parse(context, xi_doc, xinclude: true)
        expect(doc.root.elements.map(&:name)).to eq(%w[a inc c])
        expect(doc.at_xpath("//inc/b").text).to eq("included")
      end
    end

    it "processes through Context#xinclude for documents and strings" do
      adapters.each do |name|
        context = Moxml.new(name)
        doc = parse(context, xi_doc)
        returned = context.xinclude(doc)
        expect(returned).to equal(doc)
        expect(doc.root.elements.map(&:name)).to eq(%w[a inc c])

        from_string = context.xinclude(xi_doc,
                                       base_uri: File.join(dir, "main.xml"))
        expect(from_string.root.elements.map(&:name)).to eq(%w[a inc c])
      end
    end

    it "processes through Moxml::XInclude.process" do
      context = Moxml.new(adapters.first)
      doc = parse(context, xi_doc)
      expect(described_class.process(doc)).to equal(doc)
      expect(doc.root.elements.map(&:name)).to eq(%w[a inc c])
      expect { described_class.process("not a document") }
        .to raise_error(ArgumentError, /Moxml::Document/)
    end

    it "keeps xi:include inert under the untrusted-document profile" do
      write("secret.xml", "<secret/>")
      adapters.each do |name|
        context = Moxml.new(name)
        doc = parse(
          context,
          '<r xmlns:xi="http://www.w3.org/2001/XInclude">' \
          '<xi:include href="secret.xml"/></r>',
          xinclude: true, policy: :untrusted,
        )
        expect(doc.root.elements.map(&:name)).to include("include")
        expect(doc.at_xpath("//secret")).to be_nil
      end
    end
  end

  describe "parse modes" do
    it "includes XML resources and recursively processes nested includes" do
      write("nested.xml", '<outer><xi:include xmlns:xi="http://www.w3.org/2001/XInclude" href="inc.xml"/></outer>')
      adapters.each do |name|
        context = Moxml.new(name)
        doc = parse(
          context,
          '<r xmlns:xi="http://www.w3.org/2001/XInclude">' \
          '<xi:include href="nested.xml"/></r>',
          xinclude: true,
        )
        expect(doc.root.elements.map(&:name)).to eq(["outer"])
        expect(doc.at_xpath("//outer/inc/b").text).to eq("included")
      end
    end

    it "includes text resources without parsing markup" do
      write("snippet.xml", "<raw>text</raw>")
      adapters.each do |name|
        context = Moxml.new(name)
        doc = parse(
          context,
          '<r xmlns:xi="http://www.w3.org/2001/XInclude">' \
          '<xi:include href="snippet.xml" parse="text"/></r>',
          xinclude: true,
        )
        expect(doc.root.elements).to be_empty
        expect(doc.root.text).to eq("<raw>text</raw>")
      end
    end

    it "decodes text resources with the encoding attribute" do
      path = File.join(dir, "latin1.txt")
      File.binwrite(path, "caf\xE9".b)
      adapters.each do |name|
        context = Moxml.new(name)
        doc = parse(
          context,
          '<r xmlns:xi="http://www.w3.org/2001/XInclude">' \
          '<xi:include href="latin1.txt" parse="text" encoding="ISO-8859-1"/></r>',
          xinclude: true,
        )
        expect(doc.root.text).to eq("café")
      end
    end

    it "includes inline content without href for parse=text" do
      adapters.each do |name|
        context = Moxml.new(name)
        xml = '<r xmlns:xi="http://www.w3.org/2001/XInclude">' \
              '<xi:include parse="text"/></r>'
        doc = parse(context, xml, xinclude: true)
        expect(doc.root.text).to include("<r")
      end
    end

    it "rejects invalid parse modes and xpointer with parse=text" do
      adapters.each do |name|
        context = Moxml.new(name)
        expect do
          parse(
            context,
            '<r xmlns:xi="http://www.w3.org/2001/XInclude">' \
            '<xi:include href="inc.xml" parse="json"/></r>',
            xinclude: true,
          )
        end.to raise_error(Moxml::XIncludeError) { |error|
          expect(error.reason).to eq(:malformed_include)
        }
        expect do
          parse(
            context,
            '<r xmlns:xi="http://www.w3.org/2001/XInclude">' \
            '<xi:include href="inc.xml" parse="text" ' \
            'xpointer="element(/1)"/></r>',
            xinclude: true,
          )
        end.to raise_error(Moxml::XIncludeError) { |error|
          expect(error.reason).to eq(:malformed_include)
        }
      end
    end

    it "ignores accept and accept-language attributes" do
      adapters.each do |name|
        context = Moxml.new(name)
        doc = parse(
          context,
          '<r xmlns:xi="http://www.w3.org/2001/XInclude">' \
          '<xi:include href="inc.xml" accept="application/xml" ' \
          'accept-language="en"/></r>',
          xinclude: true,
        )
        expect(doc.at_xpath("//inc/b").text).to eq("included")
      end
    end
  end

  describe "xi:fallback" do
    it "uses fallback on a missing resource" do
      adapters.each do |name|
        context = Moxml.new(name)
        doc = parse(
          context,
          '<r xmlns:xi="http://www.w3.org/2001/XInclude">' \
          '<xi:include href="missing.xml">' \
          "<xi:fallback><fb>used</fb></xi:fallback>" \
          "</xi:include></r>",
          xinclude: true,
        )
        expect(doc.root.elements.map(&:name)).to eq(["fb"])
        expect(doc.at_xpath("//fb").text).to eq("used")
      end
    end

    it "processes xi:include elements inside fallback content" do
      adapters.each do |name|
        context = Moxml.new(name)
        doc = parse(
          context,
          '<r xmlns:xi="http://www.w3.org/2001/XInclude">' \
          '<xi:include href="missing.xml"><xi:fallback>' \
          '<xi:include href="inc.xml"/>' \
          "</xi:fallback></xi:include></r>",
          xinclude: true,
        )
        expect(doc.at_xpath("//inc/b").text).to eq("included")
      end
    end

    it "uses fallback on a failing XPointer" do
      adapters.each do |name|
        context = Moxml.new(name)
        doc = parse(
          context,
          '<r xmlns:xi="http://www.w3.org/2001/XInclude">' \
          '<xi:include href="inc.xml" xpointer="element(/1/9)">' \
          "<xi:fallback><fb/></xi:fallback></xi:include></r>",
          xinclude: true,
        )
        expect(doc.root.elements.map(&:name)).to eq(["fb"])
      end
    end

    it "raises a resource error when no fallback is present" do
      adapters.each do |name|
        context = Moxml.new(name)
        expect do
          parse(
            context,
            '<r xmlns:xi="http://www.w3.org/2001/XInclude">' \
            '<xi:include href="missing.xml"/></r>',
            xinclude: true,
          )
        end.to raise_error(Moxml::XIncludeError) { |error|
          expect(error.reason).to eq(:resource_error)
        }
      end
    end

    it "rejects more than one fallback and stray fallback elements" do
      adapters.each do |name|
        context = Moxml.new(name)
        expect do
          parse(
            context,
            '<r xmlns:xi="http://www.w3.org/2001/XInclude">' \
            '<xi:include href="inc.xml">' \
            "<xi:fallback/><xi:fallback/></xi:include></r>",
            xinclude: true,
          )
        end.to raise_error(Moxml::XIncludeError) { |error|
          expect(error.reason).to eq(:malformed_include)
        }
        expect do
          parse(
            context,
            '<r xmlns:xi="http://www.w3.org/2001/XInclude">' \
            "<xi:fallback/></r>",
            xinclude: true,
          )
        end.to raise_error(Moxml::XIncludeError) { |error|
          expect(error.reason).to eq(:malformed_include)
        }
      end
    end
  end

  describe "inclusion loops" do
    it "detects direct and indirect loops across documents" do
      write("a.xml", '<a xmlns:xi="http://www.w3.org/2001/XInclude">' \
                     '<xi:include href="b.xml"/></a>')
      write("b.xml", '<b xmlns:xi="http://www.w3.org/2001/XInclude">' \
                     '<xi:include href="a.xml"/></b>')
      adapters.each do |name|
        context = Moxml.new(name)
        path = File.join(dir, "a.xml")
        doc = context.parse(File.read(path), base_uri: path)
        expect { described_class.process(doc) }
          .to raise_error(Moxml::XIncludeError) { |error|
            expect(error.reason).to eq(:inclusion_loop)
          }
      end
    end

    it "detects same-document inclusion loops" do
      adapters.each do |name|
        context = Moxml.new(name)
        expect do
          parse(
            context,
            '<r xmlns:xi="http://www.w3.org/2001/XInclude">' \
            '<xi:include href="" xpointer="element(/1)"/></r>',
            xinclude: true,
          )
        end.to raise_error(Moxml::XIncludeError) { |error|
          expect(error.reason).to eq(:inclusion_loop)
        }
      end
    end

    it "allows the same resource with a different xpointer when not nested" do
      write("twice.xml", "<t><one>1</one><two>2</two></t>")
      adapters.each do |name|
        context = Moxml.new(name)
        doc = parse(
          context,
          '<r xmlns:xi="http://www.w3.org/2001/XInclude">' \
          '<xi:include href="twice.xml" xpointer="element(/1/1)"/>' \
          '<xi:include href="twice.xml" xpointer="element(/1/2)"/></r>',
          xinclude: true,
        )
        expect(doc.root.elements.map(&:name)).to eq(%w[one two])
      end
    end
  end

  describe "xml:base fixup" do
    before do
      write("sub/inc.xml", "<inc><b>hi</b></inc>")
    end

    it "adds an xml:base relative to the include parent" do
      adapters.each do |name|
        context = Moxml.new(name)
        doc = parse(
          context,
          '<r xmlns:xi="http://www.w3.org/2001/XInclude">' \
          '<xi:include href="sub/inc.xml"/></r>',
          xinclude: true,
        )
        inc = doc.at_xpath("//inc")
        expect(inc["xml:base"]).to eq("sub/inc.xml")
      end
    end

    it "combines an included element's own xml:base" do
      write("sub/baseinc.xml",
            '<inc xml:base="other/"><b>hi</b></inc>')
      adapters.each do |name|
        context = Moxml.new(name)
        doc = parse(
          context,
          '<r xmlns:xi="http://www.w3.org/2001/XInclude">' \
          '<xi:include href="sub/baseinc.xml"/></r>',
          xinclude: true,
        )
        inc = doc.at_xpath("//inc")
        expect(inc["xml:base"]).to eq("sub/other/")
      end
    end

    it "resolves hrefs against xml:base on ancestors and the include" do
      write("sub/real.xml", "<real/>")
      adapters.each do |name|
        context = Moxml.new(name)
        doc = parse(
          context,
          '<r xmlns:xi="http://www.w3.org/2001/XInclude" xml:base="sub/">' \
          '<xi:include href="real.xml"/></r>',
          xinclude: true,
        )
        real = doc.at_xpath("//real")
        expect(real).not_to be_nil
        expect(real["xml:base"]).to eq("real.xml")
      end
    end

    it "preserves the base URI of an xpointer-selected element" do
      adapters.each do |name|
        context = Moxml.new(name)
        doc = parse(
          context,
          '<r xmlns:xi="http://www.w3.org/2001/XInclude">' \
          '<xi:include href="inc.xml" xpointer="element(/1/1)"/></r>',
          xinclude: true,
        )
        b = doc.at_xpath("//b")
        expect(b["xml:base"]).to eq("inc.xml")
      end
    end
  end

  describe "namespace fixup" do
    it "preserves an included prefix that shadows the host prefix" do
      write("pinc.xml", '<p:inc xmlns:p="urn:src"><p:b>hi</p:b></p:inc>')
      adapters.each do |name|
        context = Moxml.new(name)
        doc = parse(
          context,
          '<r xmlns:xi="http://www.w3.org/2001/XInclude" ' \
          'xmlns:p="urn:host"><xi:include href="pinc.xml"/></r>',
          xinclude: true,
        )
        inc = doc.root.elements.first
        expect(inc.name).to eq("inc")
        expect(inc.namespace_uri).to eq("urn:src")
        expect(doc.at_xpath("//*[local-name()='b']").namespace_uri)
          .to eq("urn:src")
      end
    end

    it "preserves default namespaces and undeclares them against a host default" do
      write("dflt.xml", '<inc xmlns="urn:src"><b>hi</b></inc>')
      adapters.each do |name|
        context = Moxml.new(name)
        doc = parse(
          context,
          '<r xmlns:xi="http://www.w3.org/2001/XInclude" ' \
          'xmlns="urn:host"><xi:include href="dflt.xml"/></r>',
          xinclude: true,
        )
        inc = doc.root.elements.first
        expect(inc.namespace_uri).to eq("urn:src")
        expect(inc["xmlns"]).to be_nil
        expect(inc.children.find(&:element?).namespace_uri).to eq("urn:src")
      end
    end

    it "retains namespace declarations inherited from an ancestor on selection" do
      write("deep.xml",
            '<inc xmlns:p="urn:src" xmlns="urn:dflt">' \
            "<wrap><p:b>hi</p:b></wrap></inc>")
      adapters.each do |name|
        context = Moxml.new(name)
        doc = parse(
          context,
          '<r xmlns:xi="http://www.w3.org/2001/XInclude">' \
          '<xi:include href="deep.xml" ' \
          'xpointer="element(/1/1/1)"/></r>',
          xinclude: true,
        )
        b = doc.root.elements.first
        expect(b.namespace_uri).to eq("urn:src")
        expect(b.namespace_prefix).to eq("p")
      end
    end
  end

  describe "xpointer" do
    before do
      write("sel.xml", "<doc><a>1</a><b><c>2</c></b></doc>")
    end

    def include_with(xpointer)
      '<r xmlns:xi="http://www.w3.org/2001/XInclude">' \
        "<xi:include href=\"sel.xml\" xpointer=\"#{xpointer}\"/></r>"
    end

    it "supports element() child sequences" do
      adapters.each do |name|
        context = Moxml.new(name)
        doc = parse(context, include_with("element(/1/2)"), xinclude: true)
        expect(doc.root.elements.map(&:name)).to eq(["b"])
        expect(doc.at_xpath("//b/c").text).to eq("2")

        root_doc = parse(context, include_with("element(/1)"), xinclude: true)
        expect(root_doc.root.elements.map(&:name)).to eq(["doc"])
      end
    end

    it "supports xpointer() XPath expressions" do
      adapters.each do |name|
        context = Moxml.new(name)
        doc = parse(context, include_with("xpointer(/doc/b/c)"),
                    xinclude: true)
        expect(doc.root.elements.map(&:name)).to eq(["c"])
        expect(doc.root.elements.first.text).to eq("2")
      end
    end

    it "supports full XPointer pointers with xmlns() parts" do
      write("ns.xml",
            '<doc xmlns:m="urn:m"><m:item>ns</m:item></doc>')
      adapters.each do |name|
        context = Moxml.new(name)
        doc = parse(
          context,
          '<r xmlns:xi="http://www.w3.org/2001/XInclude">' \
          '<xi:include href="ns.xml" ' \
          'xpointer="xmlns(m=urn:m)xpointer(/doc/m:item)"/></r>',
          xinclude: true,
        )
        item = doc.root.elements.first
        expect(item.name).to eq("item")
        expect(item.namespace_uri).to eq("urn:m")
        expect(item.text).to eq("ns")
      end
    end

    it "supports the xpath() scheme" do
      adapters.each do |name|
        context = Moxml.new(name)
        doc = parse(context, include_with("xpath(/doc/a)"), xinclude: true)
        expect(doc.root.elements.map(&:name)).to eq(["a"])
      end
    end

    it "supports xpointer(/) as the whole document" do
      adapters.each do |name|
        context = Moxml.new(name)
        doc = parse(context, include_with("xpointer(/)"), xinclude: true)
        expect(doc.root.elements.map(&:name)).to eq(["doc"])
      end
    end

    it "supports element() by xml:id and xpointer(id())" do
      write("ids.xml", '<doc><item xml:id="target">found</item></doc>')
      adapters.each do |name|
        context = Moxml.new(name)
        doc = parse(
          context,
          '<r xmlns:xi="http://www.w3.org/2001/XInclude">' \
          '<xi:include href="ids.xml" xpointer="element(target)"/></r>',
          xinclude: true,
        )
        expect(doc.at_xpath("//item").text).to eq("found")

        doc2 = parse(
          context,
          '<r xmlns:xi="http://www.w3.org/2001/XInclude">' \
          '<xi:include href="ids.xml" ' \
          'xpointer="xpointer(id(\'target\'))"/></r>',
          xinclude: true,
        )
        expect(doc2.at_xpath("//item").text).to eq("found")
      end
    end

    it "supports same-document references (href omitted with xpointer)" do
      adapters.each do |name|
        context = Moxml.new(name)
        doc = parse(
          context,
          '<r xmlns:xi="http://www.w3.org/2001/XInclude">' \
          "<src><v>same</v></src>" \
          '<xi:include xpointer="element(/1/1/1)"/></r>',
          xinclude: true,
        )
        expect(doc.root.elements.map(&:name)).to eq(%w[src v])
        expect(doc.at_xpath("//v").text).to eq("same")
      end
    end

    it "treats an unknown pointer scheme as a resource error" do
      adapters.each do |name|
        context = Moxml.new(name)
        expect do
          parse(context, include_with("bogus(/1)"), xinclude: true)
        end.to raise_error(Moxml::XIncludeError) { |error|
          expect(error.reason).to eq(:resource_error)
        }
      end
    end
  end

  describe "root-level include and catalog integration" do
    it "replaces a document-level xi:include" do
      adapters.each do |name|
        context = Moxml.new(name)
        doc = parse(
          context,
          '<xi:include xmlns:xi="http://www.w3.org/2001/XInclude" ' \
          'href="inc.xml"/>',
          xinclude: true,
        )
        expect(doc.root.name).to eq("inc")
        expect(doc.at_xpath("//inc/b").text).to eq("included")
      end
    end

    it "resolves xi:include hrefs through a catalog resolver" do
      catalog_path = write("catalog.xml", <<~XML)
        <?xml version="1.0"?>
        <catalog xmlns="urn:oasis:names:tc:entity:xmlns:xml:catalog">
          <uri name="http://example.invalid/inc.xml" uri="inc.xml"/>
        </catalog>
      XML
      resolver = Moxml::Catalog::Resolver.new(catalogs: catalog_path)
      adapters.each do |name|
        context = Moxml.new(name)
        doc = parse(
          context,
          '<r xmlns:xi="http://www.w3.org/2001/XInclude">' \
          '<xi:include href="http://example.invalid/inc.xml"/></r>',
          xinclude: true, catalog: resolver,
        )
        expect(doc.at_xpath("//inc/b").text).to eq("included")
        expect(doc.at_xpath("//inc")["xml:base"])
          .to eq("inc.xml")
      end
    end

    it "applies resource errors when the catalog has no mapping" do
      catalog_path = write("catalog.xml", <<~XML)
        <?xml version="1.0"?>
        <catalog xmlns="urn:oasis:names:tc:entity:xmlns:xml:catalog">
          <uri name="http://other.invalid/x.xml" uri="x.xml"/>
        </catalog>
      XML
      resolver = Moxml::Catalog::Resolver.new(catalogs: catalog_path,
                                              no_network: true)
      adapters.each do |name|
        context = Moxml.new(name)
        expect do
          parse(
            context,
            '<r xmlns:xi="http://www.w3.org/2001/XInclude">' \
            '<xi:include href="http://unmapped.invalid/x.xml"/></r>',
            xinclude: true, catalog: resolver,
          )
        end.to raise_error(Moxml::XIncludeError) { |error|
          expect(error.reason).to eq(:resource_error)
        }
      end
    end
  end
end
