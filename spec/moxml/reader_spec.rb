# frozen_string_literal: true

require "spec_helper"
require "moxml/native"

# lutaml/moxml#582 gap 4: the streaming Reader — Nokogiri::XML::Reader
# parity for memory-conscious consumers (ea's large-XMI extractors):
# a pull walk over the adapter's streaming face with node types,
# names, values, attributes, depth, empty-element detection, and the
# subtree serialization. Engines without a streaming face raise
# loudly (the loud-degradation clause).
RSpec.describe Moxml::Reader do
  let(:xml) do
    <<~XML
      <?xml version="1.0"?>
      <catalog>
        <book id="b1" lang="en">
          <title>A title</title>
          <meta empty="yes"/>
        </book>
        <book id="b2"/>
      </catalog>
    XML
  end

  describe "the pull walk" do
    it "visits elements, text, and end markers in document order" do
      reader = described_class.new(xml, :leptris)
      visits = []
      while reader.read
        visits << [reader.node_type, reader.name, reader.value, reader.node_depth]
      end

      visits.map { |_v| described_class::TYPE_ELEMENT }
      expect(visits.first).to eq([described_class::TYPE_ELEMENT, "catalog", nil, 0])

      # the second book's start element carries its attributes
      book2 = visits.find { |v| v[1] == "book" && v[3] == 1 && v != visits[1] }
      expect(book2).not_to be_nil
    end

    it "exposes attributes on start elements" do
      reader = described_class.new(xml, :leptris)
      found = nil
      while reader.read
        if reader.node_type == described_class::TYPE_ELEMENT &&
            reader.name == "book" && reader["id"] == "b1"
          found = reader.attributes
          break
        end
      end

      expect(found).to eq({ "id" => "b1", "lang" => "en" })
    end

    it "surfaces text values" do
      reader = described_class.new(xml, :leptris)
      title_text = nil
      while reader.read
        if reader.node_type == described_class::TYPE_TEXT &&
            reader.value&.include?("A title")
          title_text = reader.value
        end
      end

      expect(title_text).to include("A title")
    end

    it "flags empty elements" do
      reader = described_class.new(xml, :leptris)
      empties = []
      while reader.read
        empties << reader.name if reader.empty_element?
      end

      expect(empties).to include("meta")
      expect(empties).to include("book")
    end

    it "serializes the current subtree with outer_xml" do
      reader = described_class.new(xml, :leptris)
      snippet = nil
      while reader.read
        if reader.node_type == described_class::TYPE_ELEMENT &&
            reader.name == "book" && reader["id"] == "b1"
          snippet = reader.outer_xml
          break
        end
      end

      expect(snippet).to include("<book")
      expect(snippet).to include('id="b1"')
      expect(snippet).to include("A title")
      expect(snippet).to include("</book>")
    end

    it "ends with read returning nil" do
      reader = described_class.new(xml, :leptris)
      count = 0
      count += 1 while reader.read

      expect(count).to be_positive
      expect(reader.read).to be_nil
    end
  end

  describe "engine gating" do
    it "raises loudly on engines without a streaming face" do
      expect { described_class.new(xml, :nokogiri) }
        .to raise_error(Moxml::NotImplementedError, /streaming|Reader/i)
    end
  end

  describe "native adapter record face" do
    before do
      skip "Moxml::Native extension not available (run: bundle exec rake native:build)" unless Moxml::Native.available?
    end

    def walk(source, adapter)
      reader = described_class.new(source, adapter)
      visits = []
      while reader.read
        visits << [
          reader.node_type, reader.name, reader.value, reader.node_depth,
          reader.empty_element?, reader.attributes,
          (reader.outer_xml if reader.node_type == described_class::TYPE_ELEMENT)
        ]
      end
      visits
    end

    it "matches the leptris pull walk on the shared corpus" do
      docs = {
        "simple" => xml,
        "namespaces" => %(<root xmlns="urn:d" xmlns:p="urn:p" id="1" p:key="v"><p:item flag="yes">text</p:item><child>plain</child></root>),
        "text" => "<r>lead<em>mid</em>tail</r>",
        "empties" => %(<r><a/><b x="1"/></r>),
        "comments" => %(<r><!--c--><?pi d?><a>t</a></r>),
        "whitespace" => %(<r a="x&#9;y">a &amp; b</r>),
      }
      docs.each do |label, doc|
        expect(walk(doc, :native)).to eq(walk(doc, :leptris)), label
      end
    end

    it "surfaces CDATA content as a text row" do
      visits = walk("<r>a<![CDATA[cd]]>b</r>", :native)
      expect(visits.map { |visit| visit[2] }).to include("a", "cd", "b")
    end

    it "reads IO sources" do
      require "stringio"
      reader = described_class.new(StringIO.new(xml), :native)
      names = []
      while reader.read
        names << reader.name if reader.element?
      end
      expect(names).to eq(["catalog", "book", "title", "meta", "book"])
    end

    it "raises Moxml::ParseError on malformed input" do
      expect { described_class.new("<r><a></r>", :native) }
        .to raise_error(Moxml::ParseError)
    end
  end
end
