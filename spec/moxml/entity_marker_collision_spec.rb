# frozen_string_literal: true

require "spec_helper"

# Processing model §Parsing (normative) — entity markers are keyed; a
# marker that fails verification is data.
#
# GHSA-rxc2-66gj-vrmx: the in-band entity marker is two ordinary
# characters, so untrusted text can carry it — raw or as numeric
# character references — and a pattern-only restore turned that data
# into an entity reference the input never contained. Markers are keyed
# to their entity name now; a marker that fails verification is data.
RSpec.describe "entity marker collision (GHSA-rxc2-66gj-vrmx)" do
  payloads = [
    "#{Moxml::Entity::MARKER}evil;",
    "&#xFFFC;&#xFEFF;evil;",
    "a #{Moxml::Entity::MARKER}evil; b",
  ].freeze

  %i[leptris nokogiri rexml].each do |adapter_name|
    describe "on #{adapter_name}" do
      let(:context) { Moxml.new(adapter_name) }

      payloads.each do |payload|
        it "keeps #{payload.inspect} as text across a round-trip" do
          doc = context.parse("<r><x>#{payload}</x><y>&copy; ok</y></r>")
          x = doc.root.at("x")

          expect(doc.to_xml).not_to include("&evil;")
          expect(x.inner_text).to eq(Moxml::Entity.decode_entities(payload))
          expect(x.children).to all(be_a(Moxml::Text))
          expect(x.children.none?(Moxml::EntityReference)).to be(true)
        end
      end

      it "still round-trips a reference the input did contain" do
        doc = context.parse("<r>#{Moxml::Entity::MARKER}evil; &copy; tail</r>")

        expect(doc.to_xml).not_to include("&evil;")
        expect(doc.root.inner_text).to eq("#{Moxml::Entity::MARKER}evil; &copy; tail")
        expect(doc.to_xml).to include("&copy;")
      end
    end
  end

  describe "the leptris child split" do
    let(:context) { Moxml.new(:leptris) }

    it "yields text only for an unkeyed marker and a reference for a keyed one" do
      doc = context.parse("<r>#{Moxml::Entity::MARKER}evil; &copy;</r>")
      types = doc.root.children.map { |c| c.is_a?(Moxml::EntityReference) ? :ref : :text }

      expect(types).to eq(%i[text ref])
      expect(doc.root.children.first.text).to eq("#{Moxml::Entity::MARKER}evil; ")
    end
  end
end
