# frozen_string_literal: true

require "spec_helper"

RSpec.describe Moxml::Builder do
  let(:context) { Moxml.new }

  describe "#document" do
    it "exposes the underlying document via document accessor" do
      builder = described_class.new(context)
      expect(builder.document).to be_a(Moxml::Document)
    end

    it "exposes the underlying document via doc alias" do
      builder = described_class.new(context)
      expect(builder.doc).to be_a(Moxml::Document)
      expect(builder.doc).to equal(builder.document)
    end

    it "returns the same document before and after build" do
      builder = described_class.new(context)
      doc_before = builder.document
      builder.build do
        element "root"
      end
      expect(builder.document).to equal(doc_before)
    end
  end

  describe ".with" do
    it "builds children into an existing node" do
      doc = Moxml.parse("<r><td/></r>")
      td = doc.root.element_children.first
      described_class.with(td) do |xml|
        xml.span(class: "x") { |s| s.text("hi") }
        xml.p(id: "p1")
      end
      expect(td.element_children.map(&:name)).to eq(%w[span p])
      expect(td.at("./span").text).to eq("hi")
      expect(doc.at("//r/td/p")["id"]).to eq("p1")
    end
  end

  describe "#<<" do
    it "ignores nil like Nokogiri's Builder" do
      builder = described_class.new(Moxml.new)
      builder.build do |xml|
        xml.root do |r|
          r << nil
          r << "text"
        end
      end
      expect(builder.doc.root.text).to eq("text")
    end
  end

  describe "#build" do
    it "builds a document with DSL" do
      doc = described_class.new(context).build do
        element "root" do
          element "child" do
            text "text"
          end
        end
      end

      expect(doc).to be_a(Moxml::Document)
      expect(doc.root.name).to eq("root")
    end

    it "creates nested elements" do
      doc = described_class.new(context).build do
        element "parent" do
          element "child1"
          element "child2"
        end
      end

      expect(doc.root.children.length).to eq(2)
    end
  end

  describe "#element with no arguments" do
    it "creates an <element> tag like Nokogiri" do
      doc = described_class.new(context).build { element }

      expect(doc.root.name).to eq("element")
    end
  end

  describe "#element with Hash (tag name collision)" do
    it "creates an <element> tag when called with a Hash" do
      doc = described_class.new(context).build do
        element(name: "foo", type: "bar")
      end

      el = doc.root
      expect(el.name).to eq("element")
      expect(el["name"]).to eq("foo")
      expect(el["type"]).to eq("bar")
    end
  end

  describe "method_missing DSL" do
    it "creates elements via bare method calls inside build block" do
      doc = described_class.new(context).build do
        root do
          title("Hello")
        end
      end

      expect(doc.root.name).to eq("root")
      expect(doc.root.children.first.name).to eq("title")
      expect(doc.root.children.first.text).to eq("Hello")
    end

    it "creates elements via explicit receiver" do
      builder = described_class.new(context)
      doc = builder.build do
        element "root" do
          builder.title("Hello")
        end
      end

      title_el = doc.root.children.first
      expect(title_el.name).to eq("title")
      expect(title_el.text).to eq("Hello")
    end

    it "creates elements with attributes" do
      builder = described_class.new(context)
      doc = builder.build do
        element "root" do
          builder.item(id: "1", class: "active")
        end
      end

      item_el = doc.root.children.first
      expect(item_el.name).to eq("item")
      expect(item_el["id"]).to eq("1")
      expect(item_el["class"]).to eq("active")
    end

    it "creates elements with both text content and attributes" do
      builder = described_class.new(context)
      doc = builder.build do
        element "root" do
          builder.title("Hello", lang: "en")
        end
      end

      title_el = doc.root.children.first
      expect(title_el.name).to eq("title")
      expect(title_el.text).to eq("Hello")
      expect(title_el["lang"]).to eq("en")
    end

    it "creates nested elements with blocks" do
      builder = described_class.new(context)
      doc = builder.build do
        element "root" do
          element "parent" do
            builder.child("text")
          end
        end
      end

      parent_el = doc.root.children.first
      expect(parent_el.name).to eq("parent")
      child_el = parent_el.children.first
      expect(child_el.name).to eq("child")
      expect(child_el.text).to eq("text")
    end

    it "creates elements with namespace attributes" do
      builder = described_class.new(context)
      doc = builder.build do
        element "root" do
          builder.schema(xmlns: "http://www.w3.org/2001/XMLSchema")
        end
      end

      schema_el = doc.root.children.first
      expect(schema_el.name).to eq("schema")
    end
  end

  describe "trailing underscore stripping (special tags)" do
    it "strips trailing underscore to allow reserved method names as tags" do
      builder = described_class.new(context)
      doc = builder.build do
        element "root" do
          builder.type_("Object")
          builder.class_("String")
          builder.id_("42")
        end
      end

      children = doc.root.children
      expect(children[0].name).to eq("type")
      expect(children[0].text).to eq("Object")
      expect(children[1].name).to eq("class")
      expect(children[1].text).to eq("String")
      expect(children[2].name).to eq("id")
      expect(children[2].text).to eq("42")
    end

    it "strips trailing underscore with attributes" do
      builder = described_class.new(context)
      doc = builder.build do
        element "root" do
          builder.type_(name: "foo")
        end
      end

      el = doc.root.children.first
      expect(el.name).to eq("type")
      expect(el["name"]).to eq("foo")
    end

    it "strips trailing underscore with block" do
      builder = described_class.new(context)
      doc = builder.build do
        element "root" do
          builder.class_ do
            builder.name_("MyClass")
          end
        end
      end

      class_el = doc.root.children.first
      expect(class_el.name).to eq("class")
      expect(class_el.children.first.name).to eq("name")
    end

    it "works with bare method calls inside build block" do
      doc = described_class.new(context).build do
        root do
          type_("Object")
        end
      end

      expect(doc.root.children.first.name).to eq("type")
      expect(doc.root.children.first.text).to eq("Object")
    end

    it "does not strip underscore from middle of name" do
      builder = described_class.new(context)
      doc = builder.build do
        element "root" do
          builder.my_element("text")
        end
      end

      expect(doc.root.children.first.name).to eq("my_element")
    end
  end

  describe "respond_to_missing?" do
    it "returns true for arbitrary element names" do
      builder = described_class.new(context)
      expect(builder.respond_to?(:schema)).to be true
      expect(builder.respond_to?(:custom_element)).to be true
    end

    it "returns false for reserved Ruby conversion and protocol methods" do
      builder = described_class.new(context)
      expect(builder.respond_to?(:to_ary)).to be false
      expect(builder.respond_to?(:to_hash)).to be false
      expect(builder.respond_to?(:to_str)).to be false
    end

    # #584: to_xml is a REAL method now (the fragment serialization;
    # nokogiri-builder API parity for #noko) — it cannot silently
    # become a tag, which is the #371 law's intent. The
    # method_missing guard for the reserved pattern stays: an
    # unknown tag never materializes under a reserved name.
    it "answers to_xml as the real serialization, never a tag" do
      builder = described_class.new(context)
      expect(builder.respond_to?(:to_xml)).to be true
      expect { builder.create_tag("to_xml") }.not_to raise_error
    end
  end

  describe "method_missing argument normalization (#718)" do
    it "accepts attributes before the content argument" do
      builder = described_class.new(context)
      doc = builder.build do |xml|
        xml.root { xml.a({ b: 1 }, "t") }
      end

      a = doc.root.children.first
      expect(a.name).to eq("a")
      expect(a["b"]).to eq("1")
      expect(a.text).to eq("t")
    end

    it "skips nil placeholders and takes the last content argument" do
      builder = described_class.new(context)
      doc = builder.build do |xml|
        xml.root do
          xml.title(nil, "hello")
          xml.from(2026)
          xml.c("one", "two")
          xml.e(nil, { b: 1 }, "t")
        end
      end

      children = doc.root.children.to_a
      expect(children.map(&:name)).to eq(%w[title from c e])
      expect(children[0].text).to eq("hello")
      expect(children[1].text).to eq("2026")
      expect(children[2].text).to eq("two")
      expect(children[3]["b"]).to eq("1")
      expect(children[3].text).to eq("t")
    end

    it "appends block children after the text content" do
      builder = described_class.new(context)
      doc = builder.build do |xml|
        xml.root do
          xml.a("t") { |a| a.em("y") }
        end
      end

      a = doc.root.children.first
      expect(a.name).to eq("a")
      expect(a.text).to include("t")
      expect(a.element_children.map(&:name)).to eq(["em"])
    end
  end

  describe "Builder#build block scope (#710)" do
    it "keeps the caller's self for a block that takes the builder argument" do
      klass = Class.new do
        def helper(builder) = builder.p("x")
        def run(ctx) = Moxml::Builder.new(ctx).build { |b| helper(b) }
      end
      doc = klass.new.run(context)
      expect(doc.root.name).to eq("p")
      expect(doc.root.text).to eq("x")
    end

    it "still evaluates an argument-less block against the builder" do
      doc = described_class.new(context).build do
        element("root") { element("child") }
      end
      expect(doc.root.children.first.name).to eq("child")
    end
  end

  describe "Builder#parent (#711)" do
    it "returns the node currently being built" do
      builder = described_class.new(context)
      seen = nil
      builder.build do |xml|
        xml.root do
          xml.item
          seen = xml.parent
          xml.parent.add_child("<added/>")
        end
      end
      expect(seen).to be_a(Moxml::Node)
      expect(seen.name).to eq("root")
      expect(builder.document.root.children.map(&:name)).to eq(%w[item added])
    end

    it "returns the document at top level" do
      builder = described_class.new(context)
      expect(builder.parent).to equal(builder.document)
    end

    it "spills the leptris builder face to the tree on access" do
      ctx = Moxml.new(:leptris)
      doc = described_class.new(ctx).build do |xml|
        xml.root do
          xml.item
          xml.parent.add_child("<added/>")
          xml.after
        end
      end
      expect(doc.root.children.map(&:name)).to eq(%w[item added after])
    end
  end

  describe "#entity_reference" do
    it "creates entity references via DSL" do
      doc = described_class.new(context).build do
        element "p" do
          entity_reference "nbsp"
        end
      end
      ref = doc.root.children.first
      expect(ref).to be_a(Moxml::EntityReference)
      expect(ref.name).to eq("nbsp")
      expect(doc.to_xml).to include("&nbsp;")
    end
  end

  describe "@current restoration on error" do
    it "restores @current when block raises" do
      builder = described_class.new(context)
      expect do
        builder.build do
          element "root" do
            element "child" do
              raise "test error"
            end
          end
        end
      end.to raise_error(RuntimeError, "test error")

      # Restoration contract, observed behaviorally: the cursor is
      # fully unwound to the document — an empty build on the same
      # builder completes against the document and returns it, and
      # the root built before the failure is intact. (The partially
      # built subtree stays; restoration moves the cursor, it does
      # not roll back the tree.)
      expect(builder.build { nil }).to equal(builder.document)
      expect(builder.document.root.name).to eq("root")
    end
  end

  describe "Nokogiri sticky block arity (#729)" do
    let(:converter_class) do
      Class.new do
        def helper(builder)
          builder.tag("from-helper")
        end

        def run(context)
          Moxml::Builder.new(context).build do |xml|
            xml.ext do
              helper(xml)
            end
          end
        end

        def run_fragment(adapter)
          Moxml.fragment(adapter) do |xml|
            xml.ext do
              helper(xml)
            end
          end.to_xml
        end
      end
    end

    it "keeps the caller's self for a zero-arity inner block (face path)" do
      doc = converter_class.new.run(Moxml.new(:leptris))

      expect(doc.root.name).to eq("ext")
      expect(doc.root.element_children.map(&:name)).to eq(["tag"])
    end

    it "keeps the caller's self for a zero-arity inner block (tree path)" do
      expect(converter_class.new.run_fragment(:leptris))
        .to eq("<ext><tag>from-helper</tag></ext>")
    end

    it "keeps the sticky arity through nested zero-arity blocks" do
      nested_class = Class.new do
        def helper(builder)
          builder.tag("from-helper")
        end

        def run(context)
          Moxml::Builder.new(context).build do |xml|
            xml.root do
              xml.mid do
                helper(xml)
              end
            end
          end
        end
      end

      doc = nested_class.new.run(Moxml.new(:leptris))
      expect(doc.root.element_children.map(&:name)).to eq(["mid"])
      expect(doc.root.element_children.first.element_children.map(&:name))
        .to eq(["tag"])
    end

    it "delegates unknown methods to the caller context for a zero-arity top-level block" do
      delegating_class = Class.new do
        def helper(builder)
          builder.child("delegated")
        end

        def run(context)
          Moxml::Builder.new(context).build do
            root { helper(self) }
          end
        end
      end

      doc = delegating_class.new.run(Moxml.new(:leptris))
      expect(doc.root.element_children.map(&:name)).to eq(["child"])
    end

    it "delegates to a private helper of the caller context (#813)" do
      converter_class = Class.new do
        def run(context)
          Moxml::Builder.new(context).build do
            root { child(helper_text) }
          end
        end

        private

        def helper_text
          "from-private-helper"
        end
      end

      doc = converter_class.new.run(Moxml.new(:leptris))
      child = doc.root.element_children.first
      expect(child.name).to eq("child")
      expect(child.text).to eq("from-private-helper")
    end

    it "delegates to the caller context for a zero-arity block on a direct builder (#813)" do
      converter_class = Class.new do
        def run(context)
          builder = Moxml::Builder.new(context)
          emit = lambda do |xml|
            xml.declaration
            xml.grammar { child(helper_text) }
          end
          emit.call(builder)
          builder.document
        end

        private

        def helper_text
          "from-direct-builder"
        end
      end

      doc = converter_class.new.run(Moxml.new(:leptris))
      child = doc.root.element_children.first
      expect(doc.root.name).to eq("grammar")
      expect(child.text).to eq("from-direct-builder")
    end

    it "still creates an element for a tag-shaped name the caller does not define (#813)" do
      converter_class = Class.new do
        def run(context)
          builder = Moxml::Builder.new(context)
          emit = lambda do |xml|
            xml.declaration
            xml.grammar { child("kept") }
          end
          emit.call(builder)
          builder.document
        end
      end

      doc = converter_class.new.run(Moxml.new(:leptris))
      expect(doc.root.element_children.map(&:name)).to eq(["child"])
      expect(doc.root.element_children.first.text).to eq("kept")
    end

    it "accepts a symbol-to-proc block, which has no binding" do
      doc = Moxml.new(:leptris).build(&:wrapper)

      expect(doc.root.name).to eq("wrapper")
    end
  end

  describe "Nokogiri tag-name shadowing (#734)" do
    it "creates a <doctype> element instead of a DOCTYPE declaration" do
      builder = Moxml.fragment(:leptris)
      builder.build do |xml|
        xml.doctype { |n| n << "x" }
      end

      expect(builder.to_xml).to eq("<doctype>x</doctype>")
    end

    it "passes attributes and content to the <doctype> element" do
      builder = Moxml.fragment(:leptris)
      builder.build do |xml|
        xml.doctype(abbreviation: "x") { |n| n << "y" }
      end

      expect(builder.to_xml).to eq('<doctype abbreviation="x">y</doctype>')
    end

    it "creates <doctype> inside a document builder" do
      ctx = Moxml.new(:leptris)
      doc = described_class.new(ctx).build do |xml|
        xml.root do
          xml.doctype(abbreviation: "x") { |n| n << "y" }
        end
      end

      expect(doc.to_xml).to include('<doctype abbreviation="x">y</doctype>')
    end

    it "routes tag-shaped calls for the other helper names to elements" do
      builder = Moxml.fragment(:leptris)
      builder.build do |xml|
        xml.root do
          xml.element { |n| n << "e" }
          xml.build { |n| n << "b" }
          xml.document { |n| n << "d" }
          xml.declaration { |n| n << "decl" }
          xml.namespace(abbreviation: "x") { |n| n << "ns" }
          xml.entity_reference { |n| n << "er" }
          xml.processing_instruction { |n| n << "pi" }
        end
      end

      expect(builder.to_xml).to eq(
        "<root>" \
        "<element>e</element>" \
        "<build>b</build>" \
        "<document>d</document>" \
        "<declaration>decl</declaration>" \
        '<namespace abbreviation="x">ns</namespace>' \
        "<entity_reference>er</entity_reference>" \
        "<processing_instruction>pi</processing_instruction>" \
        "</root>",
      )
    end

    it "keeps the renamed DOCTYPE declaration helper" do
      ctx = Moxml.new(:leptris)
      doc = described_class.new(ctx).build do
        doctype_declaration("root", nil, "test.dtd")
        element("root") { text "x" }
      end

      expect(doc.to_xml).to include('<!DOCTYPE root SYSTEM "test.dtd">')
      expect(doc.root.name).to eq("root")
    end
  end

  describe "Builder#<<" do
    it "parses a String operand as markup (#712)" do
      builder = Moxml.fragment(:leptris)
      builder.build do
        element("p") do |n|
          n << "<em>hi</em>"
        end
      end
      expect(builder.to_xml).to eq("<p><em>hi</em></p>")
    end

    it "parses markup through the leptris builder face" do
      ctx = Moxml.new(:leptris)
      doc = described_class.new(ctx).build do |xml|
        xml.root { xml.p { |p| p << "<em>hi</em>" } }
      end
      expect(doc.to_xml).to include("<em>hi</em>")
    end

    it "keeps #text as the escaped text face" do
      builder = Moxml.fragment(:leptris)
      builder.build do
        element("p") do |n|
          n.text("A & B")
        end
      end
      expect(builder.to_xml).to eq("<p>A &amp; B</p>")
    end
  end
end
