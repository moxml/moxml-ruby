# frozen_string_literal: true

require "spec_helper"
require "open3"
require "rbconfig"

RSpec.describe "Moxml::Compat::Nokogiri" do
  let(:compat) { Moxml::Compat::Nokogiri }

  # Pin the adapter the shim runs on so serialization/fixture
  # expectations are exact and independent of the runtime default.
  around do |example|
    previous = Moxml::Compat::Nokogiri.adapter
    Moxml::Compat::Nokogiri.adapter = :nokogiri
    example.run
  ensure
    Moxml::Compat::Nokogiri.adapter = previous
  end

  describe "XML parsing" do
    it "parses XML and exposes root, text and serialization" do # rubocop:disable RSpec/MultipleExpectations
      doc = compat.XML("<root><a id=\"1\">hi</a><b>yo</b></root>")

      expect(doc).to be_a(Moxml::Compat::Nokogiri::XML::Document)
      expect(doc).to be_a(Moxml::Compat::Nokogiri::XML::Node)
      expect(doc.root).to be_a(Moxml::Compat::Nokogiri::XML::Element)
      expect(doc.root.name).to eq("root")
      expect(doc.root.text).to eq("hiyo")
      expect(doc.root.inner_text).to eq("hiyo")
      expect(doc.root.content).to eq("hiyo")
      expect(doc.root.at_css("a").text).to eq("hi")
      expect(doc.root.at_css("a").name).to eq("a")
      expect(doc.to_xml).to eq(
        "<root>\n  <a id=\"1\">hi</a>\n  <b>yo</b>\n</root>\n",
      )
      expect(doc.to_s).to eq(doc.to_xml)
      expect(doc.root.to_xml).to eq(
        "<root>\n  <a id=\"1\">hi</a>\n  <b>yo</b>\n</root>",
      )
      expect(doc.errors).to eq([])
    end

    it "exposes XML.parse, XML::Document.parse and XML::Node.new" do
      expect(compat::XML.parse("<a/>").root.name).to eq("a")
      expect(compat::XML::Document.parse("<a/>").root.name).to eq("a")

      empty = compat::XML::Document.new
      node = compat::XML::Node.new("item", empty)
      expect(node.name).to eq("item")
      expect(node.element?).to be(true)
    end

    it "accepts an IO source" do
      doc = compat.XML(StringIO.new("<root>stream</root>"))
      expect(doc.root.text).to eq("stream")
    end

    it "rejects a nil source" do
      expect { compat.XML(nil) }.to raise_error(ArgumentError, /source/)
    end
  end

  describe "Atom feed and namespaced selection" do
    let(:atom) do
      <<~XML
        <feed xmlns="http://www.w3.org/2005/Atom" xmlns:dc="http://purl.org/dc/elements/1.1/"><entry id="e1"><title>One</title><dc:creator>Ada</dc:creator></entry><entry id="e2"><title>Two</title></entry></feed>
      XML
    end
    let(:atom_ns) { "http://www.w3.org/2005/Atom" }
    let(:dc_ns) { "http://purl.org/dc/elements/1.1/" }

    it "selects namespaced elements with CSS by local name" do
      doc = compat.XML(atom)

      expect(doc.root.name).to eq("feed")
      expect(doc.css("entry").map { |node| node["id"] }).to eq(%w[e1 e2])
      expect(doc.css("entry title").map(&:text)).to eq(%w[One Two])
      expect(doc.at_css("entry")["id"]).to eq("e1")
      expect(doc.at_css("entry title").text).to eq("One")
      expect(doc.css("title").length).to eq(2)
    end

    it "selects namespaced elements with XPath and a namespace hash" do
      doc = compat.XML(atom)
      namespaces = { "atom" => atom_ns }

      entries = doc.xpath("//atom:entry", namespaces)
      expect(entries).to be_a(Moxml::Compat::Nokogiri::XML::NodeSet)
      expect(entries.map { |node| node["id"] }).to eq(%w[e1 e2])
      expect(doc.at_xpath("//atom:title", namespaces).text).to eq("One")
      expect(
        doc.at_xpath("//dc:creator", { "dc" => dc_ns }).text,
      ).to eq("Ada")
      expect(
        doc.at_xpath("//dc:creator", { "dc" => dc_ns }).name,
      ).to eq("creator")

      entry = entries.first
      expect(
        entry.xpath(".//atom:title", namespaces).map(&:text),
      ).to eq(["One"])
      expect(entry.at_xpath(".//atom:title", namespaces).text)
        .to eq("One")
      expect(entry.css("title").map(&:text)).to eq(["One"])
    end

    it "search auto-detects XPath versus CSS like Nokogiri" do
      doc = compat.XML(atom)
      namespaces = { "atom" => atom_ns }

      expect(doc.search("entry").map { |node| node["id"] })
        .to eq(%w[e1 e2])
      expect(doc.search("//atom:entry", namespaces).map { |node| node["id"] })
        .to eq(%w[e1 e2])
      expect(doc.search("entry[id='e2']").map(&:text)).to eq(["Two"])
    end

    it "refuses namespace-prefixed CSS selectors instead of mis-matching" do
      doc = compat.XML(atom)

      expect { doc.css("atom|entry") }
        .to raise_error(Moxml::Compat::Nokogiri::UnsupportedError,
                        /namespace-prefixed CSS selector/)
      expect { doc.css("*|title") }
        .to raise_error(Moxml::Compat::Nokogiri::UnsupportedError,
                        /namespace-prefixed CSS selector/)
    end

    it "still accepts attribute |= selectors" do
      doc = compat.XML("<root><p lang=\"en-US\">x</p></root>")

      expect(doc.css("p[lang|=en]").map(&:text)).to eq(["x"])
    end

    it "raises UnsupportedError for unsupported CSS pseudos" do
      doc = compat.XML(atom)

      expect { doc.css("title:contains(One)") }
        .to raise_error(Moxml::Compat::Nokogiri::UnsupportedError,
                        /unsupported CSS selector/)
    end

    it "supports namespaces on element nodes and XPath scalars" do
      doc = compat.XML(atom)

      expect(doc.xpath("count(//atom:entry)",
                       { "atom" => atom_ns })).to eq(2.0)
      expect(doc.at_xpath("count(//atom:entry)",
                          { "atom" => atom_ns })).to eq(2.0)
    end
  end

  describe "attributes" do
    let(:doc) do
      compat.XML("<root id=\"r1\" xml:lang=\"en\"><item n=\"1\"/></root>")
    end
    let(:root) { doc.root }

    it "reads attributes through [], attr, attributes and attribute_nodes" do # rubocop:disable RSpec/MultipleExpectations
      expect(root["id"]).to eq("r1")
      expect(root.attr("id")).to eq("r1")
      expect(root.get_attribute("id")).to eq("r1")
      expect(root.attributes.keys).to eq(%w[id lang])
      expect(root.attributes["id"]).to be_a(
        Moxml::Compat::Nokogiri::XML::Attribute,
      )
      expect(root.attributes["id"].value).to eq("r1")
      expect(root.attributes["id"].name).to eq("id")
      expect(root.attributes["id"].parent).to be(root)
      expect(root.attribute_nodes.map(&:name)).to eq(%w[id lang])
      expect(root.keys).to eq(%w[id lang])
      expect(root.values).to eq(%w[r1 en])
    end

    it "finds prefixed attributes by namespace" do
      attribute = root.attribute_with_ns(
        "lang", "http://www.w3.org/XML/1998/namespace"
      )

      expect(attribute).to be_a(
        Moxml::Compat::Nokogiri::XML::Attribute,
      )
      expect(attribute.name).to eq("lang")
      expect(attribute.node_name).to eq("lang")
      expect(attribute.value).to eq("en")
      expect(attribute.to_s).to eq("en")
    end

    it "writes and removes attributes" do
      root["id"] = "r2"
      expect(root["id"]).to eq("r2")
      expect(root.attributes["id"].value).to eq("r2")

      root.set_attribute("data-x", 7)
      expect(root["data-x"]).to eq("7")

      expect(root.remove_attribute("id")).to be_nil
      expect(root["id"]).to be_nil
      expect(root.attributes.keys).to eq(%w[lang data-x])
    end

    it "answers nil for attribute reads on non-elements" do
      text = compat.XML("<root>text</root>").root.children.first

      expect(text).to be_a(Moxml::Compat::Nokogiri::XML::Text)
      expect(text["id"]).to be_nil
      expect(text.attr("id")).to be_nil
      expect(text.attribute_nodes).to eq([])
      expect(text.attributes).to eq({})
    end
  end

  describe "node traversal and mutation" do
    let(:doc) do
      compat.XML("<root><a id=\"1\">one</a><a id=\"2\">two</a><!--c--></root>")
    end

    it "exposes children, element_children, siblings and parent" do # rubocop:disable RSpec/MultipleExpectations
      root = doc.root
      first = root.at_css("a")

      expect(root.children.map(&:name)).to eq(%w[a a comment])
      expect(root.children.first).to be_a(
        Moxml::Compat::Nokogiri::XML::Element,
      )
      expect(root.children.last).to be_a(
        Moxml::Compat::Nokogiri::XML::Comment,
      )
      expect(root.element_children.map(&:name)).to eq(%w[a a])
      expect(root.elements.map(&:name)).to eq(%w[a a])
      expect(root.first_element_child["id"]).to eq("1")
      expect(root.last_element_child["id"]).to eq("2")
      expect(root.parent).to be(doc)
      expect(first.parent).to be(root)
      expect(first.next_sibling["id"]).to eq("2")
      expect(first.next_sibling.previous_sibling["id"]).to eq("1")
      expect(first.document).to be(doc)
    end

    it "does not alias distinct wrappers of different nodes" do
      a, b = doc.root.element_children.to_a

      expect(a).not_to eq(b)
      expect(a.document.root.at_css("a")).to eq(a)
    end

    it "mutates content and removes nodes" do
      node = doc.root.at_css("a")
      node.content = "changed"
      expect(node.text).to eq("changed")

      node.remove
      expect(doc.root.element_children.map { |e| e["id"] }).to eq(["2"])
      expect(doc.root.children.map(&:name)).to eq(%w[a comment])
    end

    it "reports blank? and nil? like Nokogiri" do
      doc = compat.XML("<root><a> </a><b></b></root>")

      expect(doc.root.at_css("a").blank?).to be(true)
      expect(doc.root.at_css("b").blank?).to be(true)
      expect(doc.root.at_css("b").nil?).to be(false)
      expect(doc.at_css("missing")).to be_nil
      expect(doc.at_css("missing").nil?).to be(true)
    end
  end

  describe "building and serializing" do
    it "builds a document from scratch and serializes it" do
      doc = compat::XML::Document.new
      root = doc.create_element("catalog")
      root["version"] = "1"
      doc.root = root

      item = doc.create_element("item", "Widget")
      item.set_attribute("sku", "A-1")
      root.add_child(item)
      root.add_child(doc.create_comment("generated"))

      expect(doc.to_xml).to eq(
        [
          "<catalog version=\"1\">",
          "  <item sku=\"A-1\">Widget</item>",
          "  <!--generated-->",
          "</catalog>",
          "",
        ].join("\n"),
      )
      expect(doc.to_xml(indent: 0)).to eq(
        "<catalog version=\"1\"><item sku=\"A-1\">Widget</item>" \
        "<!--generated--></catalog>\n",
      )
    end

    it "appends markup strings and NodeSets through add_child" do
      doc = compat.XML("<root><a id=\"1\"/><a id=\"2\"/></root>")
      target = doc.create_element("target")
      doc.root.add_child(target)

      markup = target.add_child("<extra>x</extra>")
      expect(markup).to be_a(Moxml::Compat::Nokogiri::XML::NodeSet)
      expect(markup.length).to eq(1)
      expect(markup.first.name).to eq("extra")
      expect(target.at_css("extra").text).to eq("x")

      entries = doc.css("a")
      expect(target.add_child(entries)).to be(entries)
      expect(target.element_children.map(&:name))
        .to eq(%w[extra a a])
      expect(target.css("a").map { |e| e["id"] }).to eq(%w[1 2])

      child = doc.create_element("last")
      expect(target.add_child(child)).to be(child)
      expect(target.last_element_child).to be(child)
    end

    it "creates text, comment, CDATA and processing instruction nodes" do
      doc = compat::XML::Document.new
      root = doc.create_element("root")
      doc.root = root
      root.add_child(doc.create_text_node("text"))
      root.add_child(doc.create_comment("comment"))
      root.add_child(doc.create_cdata("cdata"))
      root.add_child(doc.create_processing_instruction("pi", "data"))

      expect(root.children.map(&:name))
        .to eq(["text", "comment", "#cdata-section", "pi"])
      expect(root.children.map(&:text))
        .to eq(["text", "comment", "cdata", "data"])
      expect(doc.to_xml(indent: 0)).to eq(
        "<root>text<!--comment--><![CDATA[cdata]]>" \
        "<?pi data?></root>\n",
      )
    end

    it "maps save_with NO_DECLARATION and refuses AS_HTML" do
      doc = compat.XML("<root><a/></root>")

      expect(
        doc.to_xml(
          save_with: Moxml::Compat::Nokogiri::XML::Node::SaveOptions::
            NO_DECLARATION |
            Moxml::Compat::Nokogiri::XML::Node::SaveOptions::AS_XML,
        ),
      ).to eq("<root>\n  <a/>\n</root>\n")
      expect { doc.to_xml(save_with: 71) }
        .to raise_error(Moxml::Compat::Nokogiri::UnsupportedError, /AS_HTML/)
    end

    it "refuses node-level HTML serialization" do
      doc = compat.XML("<root><a/></root>")

      expect { doc.root.to_html }
        .to raise_error(Moxml::Compat::Nokogiri::UnsupportedError,
                        /node-level HTML/)
    end
  end

  describe "HTML parsing" do
    it "parses HTML into an HTML::Document" do
      doc = compat.HTML("<p>hi<br>x")

      expect(doc).to be_a(Moxml::Compat::Nokogiri::HTML::Document)
      expect(doc).to be_a(Moxml::Compat::Nokogiri::XML::Document)
      expect(doc.html?).to be(true)
      expect(doc.root.name).to eq("html")
      expect(doc.at_css("p").text).to eq("hix")
      expect(doc.css("br").length).to eq(1)
      expect(doc.to_html).to eq(
        "<html><body><p>hi<br>x</p></body></html>\n",
      )
    end

    it "supports HTML.parse and HTML::Document.parse" do
      expect(compat::HTML.parse("<p>x</p>").at_css("p").text).to eq("x")
      expect(compat::HTML::Document.parse("<p>x</p>").html?).to be(true)
    end

    it "refuses strict HTML parsing" do
      expect do
        compat.HTML("<p>x", &:strict)
      end.to raise_error(Moxml::Compat::Nokogiri::UnsupportedError, /strict HTML/)
    end

    it "supports Moxml's WHATWG HTML5 mode as an explicit extension" do
      doc = compat.HTML("<p>hi", mode: :whatwg)

      expect(doc.root.name).to eq("html")
      expect(doc.css("p").text).to eq("hi")
    end
  end

  describe "malformed XML and errors" do
    it "recovers by default and reports errors with line and column" do
      doc = compat.XML("<root><a></root>")

      expect(doc.root.name).to eq("root")
      expect(doc.root.at_css("a")).to be_a(
        Moxml::Compat::Nokogiri::XML::Element,
      )
      expect(doc.errors.length).to eq(1)
      error = doc.errors.first
      expect(error).to be_a(Moxml::Compat::Nokogiri::XML::SyntaxError)
      expect(error).to be_a(Moxml::ParseError)
      expect(error.message).to eq(
        "1:17: FATAL: Opening and ending tag mismatch: a line 1 and root",
      )
      expect(error.to_s).to eq(error.message)
      expect(error.line).to eq(1)
      expect(error.column).to eq(17)
      expect(error.level).to eq(3)
    end

    it "raises SyntaxError in strict mode via ParseOptions" do
      expect do
        compat.XML("<root><a></root>", nil, nil,
                   compat::XML::ParseOptions::STRICT)
      end.to raise_error(compat::XML::SyntaxError) { |error|
        expect(error.message).to eq(
          "1:17: FATAL: Opening and ending tag mismatch: a line 1 and root",
        )
        expect(error.line).to eq(1)
        expect(error.column).to eq(17)
      }
    end

    it "raises SyntaxError in strict mode via the config block" do
      expect do
        compat.XML("<root><a></root>", &:strict)
      end.to raise_error(compat::XML::SyntaxError, /tag mismatch/)
    end

    it "raises SyntaxError in strict mode via keyword options" do
      expect { compat.XML("<root><a></root>", strict: true) }
        .to raise_error(compat::XML::SyntaxError, /tag mismatch/)
    end

    it "reports ParseOptions flags like Nokogiri" do
      options = compat::XML::ParseOptions.new(
        compat::XML::ParseOptions::DEFAULT_XML,
      )

      expect(options.recover?).to be(true)
      expect(options.strict?).to be(false)
      expect(options.noblanks?).to be(false)

      options.strict.noblanks
      expect(options.strict?).to be(true)
      expect(options.noblanks?).to be(true)
    end

    it "refuses unsupported encodings and parse options" do
      expect { compat.XML("<a/>", nil, "ISO-8859-1") }
        .to raise_error(Moxml::Compat::Nokogiri::UnsupportedError, /encoding/)
      expect { compat.XML("<a/>", bogus_option: true) }
        .to raise_error(Moxml::Compat::Nokogiri::UnsupportedError,
                        /unsupported parse option/)
    end
  end

  describe "NodeSet operations" do
    let(:doc) do
      compat.XML(
        "<feed xmlns=\"http://www.w3.org/2005/Atom\">" \
        "<entry id=\"e1\"><title>One</title></entry>" \
        "<entry id=\"e2\"><title>Two</title></entry>" \
        "</feed>",
      )
    end
    let(:nodes) { doc.css("entry") }
    let(:atom_ns) { { "atom" => "http://www.w3.org/2005/Atom" } }

    it "supports length, size, each, first, last, [] and to_a" do # rubocop:disable RSpec/MultipleExpectations
      expect(nodes.length).to eq(2)
      expect(nodes.size).to eq(2)
      expect(nodes.empty?).to be(false)
      expect(nodes).to be_a(Moxml::Compat::Nokogiri::XML::NodeSet)

      collected = []
      result = nodes.each { |node| collected << node["id"] }
      expect(result).to be(nodes)
      expect(collected).to eq(%w[e1 e2])

      expect(nodes.first["id"]).to eq("e1")
      expect(nodes.last["id"]).to eq("e2")
      expect(nodes.first(2).map { |node| node["id"] }).to eq(%w[e1 e2])
      expect(nodes.last(1).map { |node| node["id"] }).to eq(["e2"])
      expect(nodes[0]["id"]).to eq("e1")
      expect(nodes[-1]["id"]).to eq("e2")
      expect(nodes[0..0]).to be_a(Moxml::Compat::Nokogiri::XML::NodeSet)
      expect(nodes[0..0].length).to eq(1)
      expect(nodes.to_a.map(&:name)).to eq(%w[entry entry])
      expect(nodes.map { |node| node["id"] }).to eq(%w[e1 e2])
    end

    it "supports text, css and xpath" do
      expect(nodes.text).to eq("OneTwo")
      expect(nodes.inner_text).to eq("OneTwo")
      expect(nodes.css("title").text).to eq("OneTwo")
      expect(nodes.css("title").map(&:text)).to eq(%w[One Two])
      expect(nodes.at_css("title").text).to eq("One")
      expect(nodes.xpath(".//atom:title", atom_ns).map(&:text))
        .to eq(%w[One Two])
      expect(nodes.at_xpath(".//atom:title", atom_ns).text).to eq("One")
      expect(nodes.first.css("title").map(&:text)).to eq(["One"])
    end

    it "returns an empty NodeSet when nothing matches" do
      empty = doc.css("missing")

      expect(empty.length).to eq(0)
      expect(empty.empty?).to be(true)
      expect(empty.first).to be_nil
      expect(empty.at_css("title")).to be_nil
      expect(empty.text).to eq("")
    end

    it "exposes the underlying Moxml::NodeSet" do
      expect(nodes.to_moxml).to be_a(Moxml::NodeSet)
      expect(nodes.to_moxml.size).to eq(2)
    end
  end

  describe "opt-in installation" do
    def run_isolated(script)
      lib_dir = File.expand_path("../../../lib", __dir__)
      Open3.capture3(RbConfig.ruby, "-I", lib_dir, "-e", script)
    end

    # The ruby-platform leptris gem announces its FFI-only fallback on
    # stderr at load; that platform notice is not the shim's output.
    def stderr_without_platform_notice(stderr)
      stderr.lines.reject do |line|
        line.start_with?("leptris: native acceleration unavailable")
      end.join
    end

    it "installs ::Nokogiri when none is defined" do
      script = <<~RUBY
        require "moxml/compat/nokogiri"
        shim = Moxml::Compat::Nokogiri
        shim.adapter = :rexml
        raise "not defined" unless defined?(::Nokogiri)
        raise "wrong constant" unless ::Nokogiri.equal?(shim)
        raise "not installed?" unless shim.installed?
        doc = Nokogiri::XML("<root><item id='1'>text</item></root>")
        raise "root" unless doc.root.name == "root"
        raise "css" unless doc.at_css("item")["id"] == "1"
        puts "installed"
      RUBY

      stdout, stderr, status = run_isolated(script)
      expect(stderr_without_platform_notice(stderr)).to eq("")
      expect(status).to be_success
      expect(stdout).to eq("installed\n")
    end

    it "leaves the real nokogiri gem untouched when already loaded" do
      script = <<~RUBY
        require "nokogiri"
        real = ::Nokogiri
        require "moxml/compat/nokogiri"
        shim = Moxml::Compat::Nokogiri
        raise "clobbered" unless ::Nokogiri.equal?(real)
        raise "install! returned true" if shim.install!
        raise "installed?" if shim.installed?
        shim.adapter = :nokogiri
        raise "parse" unless shim::XML("<a/>").root.name == "a"
        puts "coexisted"
      RUBY

      stdout, stderr, status = run_isolated(script)
      expect(stderr_without_platform_notice(stderr)).to eq("")
      expect(status).to be_success
      expect(stdout).to eq("coexisted\n")
    end

    it "does not install over a loaded real Nokogiri in this process" do
      expect(compat).not_to be(Nokogiri)
      expect(compat.installed?).to be(false)
      expect(compat.install!).to be(false)
      expect(Nokogiri).not_to be(compat)
    end

    it "refuses the :nokogiri Moxml adapter while installed as ::Nokogiri" do
      script = <<~RUBY
        require "moxml/compat/nokogiri"
        shim = Moxml::Compat::Nokogiri
        shim.adapter = :nokogiri
        begin
          shim::XML("<a/>")
          puts "no-error"
        rescue Moxml::Compat::Nokogiri::UnsupportedError => e
          puts e.message.include?("real nokogiri gem") ? "refused" : e.message
        end
      RUBY

      stdout, stderr, status = run_isolated(script)
      expect(stderr_without_platform_notice(stderr)).to eq("")
      expect(status).to be_success
      expect(stdout).to eq("refused\n")
    end
  end
end
