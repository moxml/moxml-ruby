# frozen_string_literal: true

RSpec.shared_examples "Moxml::Parse Behavior" do
  let(:context) { Moxml.new }

  describe "#build" do
    it "builds a document model from native document" do
      xml = "<root><child>text</child></root>"
      doc = context.config.adapter.parse(xml)

      expect(doc).to be_a(Moxml::Document)
      expect(doc.root).to be_a(Moxml::Element)
      expect(doc.root.name).to eq("root")
      expect(doc.root.children.first).to be_a(Moxml::Element)
      expect(doc.root.children.first.text).to eq("text")
    end

    it "handles complex documents" do
      xml = <<~XML
        <?xml version="1.0" encoding="UTF-8"?>
        <root xmlns="http://example.org">
          <!-- comment -->
          <child id="1">
            <![CDATA[cdata content]]>
          </child>
          <?pi target data?>
        </root>
      XML

      doc = context.config.adapter.parse(xml)

      expect(doc.root.namespaces.count).to eq(1)
      expect(doc.root.namespaces.first.uri).to eq("http://example.org")
      # Whitespace text nodes are preserved between elements
      non_ws_children = doc.root.children.reject { |c| c.is_a?(Moxml::Text) && c.content.strip.empty? }
      expect(non_ws_children[0]).to be_a(Moxml::Comment)
      expect(non_ws_children[1]).to be_a(Moxml::Element)
      expect(non_ws_children[1].name).to eq("child")
      expect(non_ws_children[1]["id"]).to eq("1")
      expect(non_ws_children[1].children.find do |c|
        c.is_a?(Moxml::Cdata)
      end).to be_a(Moxml::Cdata)
      expect(non_ws_children[2]).to be_a(Moxml::ProcessingInstruction)
    end
  end

  describe "named entities in literal constructs" do
    it "keeps a CDATA section with a named entity as one node" do
      doc = context.parse("<a><![CDATA[A&trade; B]]></a>")

      expect(doc.root.children.to_a).to contain_exactly(be_a(Moxml::Cdata))
      expect(doc.root.children.first.content).to eq("A&trade; B")
      expect(doc.root.text).to eq("A&trade; B")
      expect(doc.root.to_xml).to include("<![CDATA[A&trade; B]]>")
    end

    it "keeps a named entity verbatim in a comment" do
      doc = context.parse("<a><!--A&trade; B--></a>")

      expect(doc.root.children.first.content).to eq("A&trade; B")
      expect(doc.root.to_xml).to include("<!--A&trade; B-->")
    end

    it "keeps a named entity verbatim in a processing instruction" do
      doc = context.parse("<a><?p A&trade; B?></a>")

      expect(doc.root.children.first.content).to eq("A&trade; B")
      expect(doc.root.to_xml).to match(/<\?p\s+A&trade; B\?>/)
    end

    it "preserves references outside a CDATA section that holds an entity" do
      doc = context.parse("<a>x&copy;y<![CDATA[A&trade; B]]>z&nbsp;</a>")

      expect(doc.root.children.grep(Moxml::Cdata).map(&:content))
        .to eq(["A&trade; B"])
      expect(doc.root.to_xml)
        .to include("x&copy;y<![CDATA[A&trade; B]]>z&nbsp;")
    end

    it "keeps a CDATA section with a named entity in a fragment" do
      nodes = context.parse_fragment("<![CDATA[A&trade; B]]>").to_a

      expect(nodes).to contain_exactly(be_a(Moxml::Cdata))
      expect(nodes.first.content).to eq("A&trade; B")
    end
  end
end
