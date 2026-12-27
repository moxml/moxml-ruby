# frozen_string_literal: true

require "spec_helper"

# Processing model §Parsing (normative) — entity markers are keyed per
# document.
#
# #835: entity markers are keyed per document. A marker minted for one
# document does not verify in another document of the same process, and
# the marker text a split entity reference came from can be removed again.
RSpec.describe "entity marker keys" do
  %i[leptris nokogiri rexml].each do |adapter_name|
    describe "on #{adapter_name}" do
      let(:context) { Moxml.new(adapter_name) }

      it "keys each document's markers separately" do
        first = context.parse("<r>&copy;</r>")
        second = context.parse("<r>&trade;</r>")

        expect(first.entity_marker_key).not_to be_nil
        expect(second.entity_marker_key).not_to be_nil
        expect(first.entity_marker_key).not_to eq(second.entity_marker_key)
        expect(Moxml::Entity.tag("copy", first.entity_marker_key))
          .not_to eq(Moxml::Entity.tag("copy", second.entity_marker_key))
      end

      it "keeps one document's marker literal text in another document" do
        first = context.parse("<r>&copy;</r>")
        marker = Moxml::Entity.reference_marker("evil", first.entity_marker_key)

        other = context.parse("<r>#{marker}x</r>")

        expect(other.to_xml).not_to include("&evil;")
        expect(other.root.inner_text).to eq("#{marker}x")
        expect(other.root.children.none?(&:entity_reference?)).to be(true)
      end

      it "restores the markers of content moved in from another document" do
        source = context.parse("<r><a>x&nbsp;y</a></r>")
        destination = context.create_document
        destination.add_element("root").add_child(source.at_xpath("//a"))

        expect(destination.at_xpath("//a").text).to eq("x&nbsp;y")
      end
    end
  end

  describe "leptris entity reference nodes" do
    let(:context) { Moxml.new(:leptris) }

    it "removes a reference split out of a parsed text node" do
      doc = context.parse("<a>x&copy;y&trade;z</a>")
      doc.root.children.find { |c| c.entity_reference? && c.name == "copy" }.remove

      expect(doc.to_xml).to include("xy")
      expect(doc.to_xml).to include("&trade;")

      doc.root.children.find { |c| c.entity_reference? && c.name == "trade" }.remove

      expect(doc.to_xml).to include("xyz")
      expect(doc.root.children.none?(&:entity_reference?)).to be(true)
    end

    it "removes a reference built through the builder" do
      doc = context.build do
        element("r") do
          text("a")
          entity_reference("trade")
          text("b")
        end
      end
      doc.root.children.find(&:entity_reference?).remove

      expect(doc.to_xml).to include("<r>ab</r>")
    end

    it "moves a parsed reference into another document" do
      source = context.parse("<a>&copy;x</a>")
      reference = source.root.children.find(&:entity_reference?)
      doc = context.parse("<b>y</b>")

      doc.root.add_child(reference)

      expect(doc.to_xml).to include("y&copy;")
      expect(doc.to_xml).not_to include(Moxml::Entity::MARKER)
    end
  end
end
