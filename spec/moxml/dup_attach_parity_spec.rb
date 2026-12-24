# frozen_string_literal: true

require "open3"
require "rbconfig"
require "spec_helper"

# Nokogiri-parity batch surfaced by the metanorma Moxml port
# (metanorma/metanorma#1913): dup stays in the source document, attaches
# move cross-document nodes and reconcile redundant namespace
# declarations, sibling inserts answer installed wrappers, and
# children= retires a warmed children memo.
RSpec.describe "Nokogiri dup and attach parity" do
  let(:context) { Moxml.new(:leptris) }

  describe "Node#dup" do
    it "keeps the copy in the source document" do
      doc = context.parse('<r xmlns="urn:x"><a id="1"><b>t</b></a></r>')
      original = doc.root.at("./*")
      copy = original.dup

      expect(copy.document).to eq(doc)
      expect(copy.parent).to be_nil
      expect(copy.to_xml).to eq('<a xmlns="urn:x" id="1"><b>t</b></a>')

      copy["id"] = "2"
      expect(original["id"]).to eq("1")
    end

    it "materializes inherited prefix bindings on the copy root" do
      doc = context.parse(
        '<r xmlns="u" xmlns:p="urn:p" xmlns:q="urn:q">' \
        '<a x="1"><p:b/></a></r>',
      )

      expect(doc.root.at("./*").dup.to_xml).to eq(
        '<a xmlns="u" xmlns:p="urn:p" x="1"><p:b></p:b></a>',
      )
    end
  end

  describe "attach-time namespace reconciliation" do
    it "drops a redundant declaration the parent scope already binds" do
      doc = context.parse('<r xmlns="u"><a/></r>')
      doc.root.at("./*") << context.parse('<semx xmlns="u">hi</semx>').root

      expect(doc.to_xml.chomp).to eq('<r xmlns="u"><a><semx>hi</semx></a></r>')
    end

    it "drops redundant declarations across the attached subtree" do
      doc = context.parse('<r xmlns="u"><a/></r>')
      doc.root.at("./*") << context.parse(
        '<wrap xmlns="u"><inner xmlns="u"/><other xmlns="v"/></wrap>',
      ).root

      expect(doc.to_xml.chomp).to eq(
        '<r xmlns="u"><a><wrap><inner></inner>' \
        '<other xmlns="v"></other></wrap></a></r>',
      )
    end
  end

  describe "the FFI-only leptris lane (no NativeNode)" do
    # A leptris install without the per-minor native bundle (Ruby 4.1 on
    # the released platform gems today) falls back to the FFI lane, where
    # Leptris::XML::NativeNode is not defined. The attach path must not
    # name the native constant directly.
    it "attaches across documents without the native layer" do
      script = <<~RUBY
        require "leptris"
        Leptris::XML.send(:remove_const, :NativeNode) if Leptris::XML.const_defined?(:NativeNode, false)
        require "moxml"
        doc = Moxml.new(:leptris)
        target = doc.parse('<a xmlns:x="urn:x"><x:b/></a>')
        source = doc.parse('<c xmlns:x="urn:x"/>')
        target.root.add_child(source.root)
        puts target.to_xml.include?("<c") ? "attached" : "missing"
      RUBY
      stdout, stderr, status = Open3.capture3(
        RbConfig.ruby, "-I", File.expand_path("../../lib", __dir__), "-e", script
      )

      expect(status.success?).to be(true), stderr
      expect(stdout).to eq("attached\n")
    end
  end

  describe "cross-document attach moves nodes" do
    it "moves a text node out of its old parent" do
      source = context.parse("<semx>text</semx>").root
      doc = context.parse("<root/>")
      y = doc.create_element("fmt-xref")
      source.children.each { |c| y << c }
      source << y

      expect(source.to_xml).to eq("<semx><fmt-xref>text</fmt-xref></semx>")
      expect(source.children.size).to eq(1)
    end

    it "moves an element out of its old parent" do
      source = context.parse("<r><x/></r>").root
      doc = context.parse("<s/>").root
      doc << source.at("./*")

      expect(source.to_xml).to eq("<r></r>")
      expect(doc.to_xml).to eq("<s><x></x></s>")
    end
  end

  describe "sibling inserts answer installed wrappers" do
    it "returns a usable wrapper for parsed markup inserted before a node" do
      doc = context.parse(
        '<metanorma><sections><foreword id="F"><p>hi</p></foreword>' \
        "</sections></metanorma>",
      )
      sect = doc.at("//sections")
      preface = sect.add_previous_sibling("<preface/>").first
      foreword = doc.at("//foreword")
      preface.add_child(foreword.remove)

      expect(doc.to_xml.chomp).to eq(
        '<metanorma><preface><foreword id="F"><p>hi</p></foreword>' \
        "</preface><sections></sections></metanorma>",
      )
    end

    it "homes every parsed node inserted after a node to the document" do
      doc = context.parse("<root><a/></root>")
      nodes = doc.root.at("./*").add_next_sibling("<b/><c/>")

      expect(doc.to_xml.chomp).to eq("<root><a></a><b></b><c></c></root>")
      expect(nodes.map { |n| n.document == doc }).to eq([true, true])
    end
  end

  describe "children= memo invalidation" do
    it "retires a warmed children memo" do
      doc = context.parse("<r><a><p>(x)</p></a></r>")
      a = doc.root.at("./*")
      a.children.to_a
      expect(a.text).to eq("(x)")

      a.children = " "

      expect(a.children.first.text).to eq(" ")
      expect(a.to_xml).to eq("<a> </a>")
    end
  end
end
