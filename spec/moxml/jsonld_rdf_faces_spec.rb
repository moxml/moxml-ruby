# frozen_string_literal: true

# Processing model §Data format faces — CBOR, JSON-LD and RDF (normative): pinned here.

require "spec_helper"

# The JSON-LD and RDF faces are engine-blocked (moxml#1003): the
# surfaces are declared and degrade loudly with the model's named
# error — never a missing-constant error and never a silent partial
# implementation. The engine prerequisites are leptris/reptirs#1 (RDF
# engine bootstrap) and leptris/reptirs#2 (RDF dataset model, syntax
# parsers and JSON-LD 1.1/1.2 processor).
RSpec.describe "JSON-LD and RDF blocked faces (moxml#1003)" do
  describe "Moxml::JSONLD" do
    it "raises the named error on expand naming the engine blockers" do
      expect { Moxml::JSONLD.expand('{"@context":{}}') }
        .to raise_error(Moxml::NotImplementedError) { |error|
          expect(error.feature).to eq(:jsonld)
          expect(error.message).to include("leptris/reptirs#1")
          expect(error.message).to include("leptris/reptirs#2")
          expect(error.message).to include("JSON-LD 1.1/1.2")
        }
    end

    it "raises the named error on to_rdf naming the engine blockers" do
      expect { Moxml::JSONLD.to_rdf('{"@context":{}}') }
        .to raise_error(Moxml::NotImplementedError) { |error|
          expect(error.feature).to eq(:jsonld)
          expect(error.message).to include("toRdf")
          expect(error.message).to include("leptris/reptirs#2")
        }
    end
  end

  describe "Moxml::RDF" do
    it "declares the syntax formats the face will accept" do
      expect(Moxml::RDF::FORMATS)
        .to eq(%i[nquads ntriples turtle trig rdfxml])
    end

    it "raises the named error on parse naming the format and blockers" do
      expect do
        Moxml::RDF.parse("<a> <b> <c> .\n", format: :nquads)
      end.to raise_error(Moxml::NotImplementedError) { |error|
        expect(error.feature).to eq(:rdf)
        expect(error.message).to include("nquads")
        expect(error.message).to include("leptris/reptirs#1")
        expect(error.message).to include("leptris/reptirs#2")
      }
    end

    it "routes parse_nquads through the named blocker" do
      expect { Moxml::RDF.parse_nquads("<a> <b> <c> .\n") }
        .to raise_error(Moxml::NotImplementedError) { |error|
          expect(error.feature).to eq(:rdf)
          expect(error.message).to include("RDF dataset model")
        }
    end
  end

  describe "capability report" do
    it "reports cbor served and jsonld and rdf blocked" do
      caps = Moxml::Formats.capabilities

      expect(caps[:cbor]).to be(true)
      expect(caps[:jsonld]).to be(false)
      expect(caps[:rdf]).to be(false)
    end

    it "keeps the report frozen and Ractor-shareable" do
      expect(Moxml::Formats.capabilities).to be_frozen
      skip "Ractor unavailable" unless defined?(Ractor) &&
        Ractor.respond_to?(:shareable?)

      expect(Ractor.shareable?(Moxml::Formats.capabilities)).to be(true)
    end
  end
end
