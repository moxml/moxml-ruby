# frozen_string_literal: true

# Processing model § Data format faces — CBOR, JSON-LD and RDF
# (normative, moxml#1003): pinned here.

require "spec_helper"

# CBOR commits one answer per model question (value model, deterministic
# RFC 8949 §4.2.1 encoding, strict decode, tag chain, sequences, depth
# guard); JSON-LD and RDF commit to loud named degradation until the
# engine faces ship (leptris/reptirs#1, #2). The pins are
# engine-independent: the faces are their own layer over yeptris.
RSpec.describe "CBOR, JSON-LD and RDF format faces (moxml#1003)" do
  def bytes(hex)
    [hex.delete(" ")].pack("H*")
  end

  describe "CBOR deterministic encoding (RFC 8949 §4.2.1)" do
    it "commits the Appendix A fixed points and preferred floats" do
      vectors = {
        0 => "00", 10 => "0a", 24 => "1818", 100 => "1864",
        1000 => "1903e8", 1_000_000 => "1a000f4240",
        -1 => "20", -10 => "29", -100 => "3863",
        1.1 => "fb3ff199999999999a", 1.5 => "f93e00",
        false => "f4", true => "f5", nil => "f6",
        "hello" => "6568656c6c6f",
        [1, 2, 3] => "83010203",
        { "a" => 1, "b" => [2, 3] } => "a26161016162820203"
      }
      vectors.each do |value, hex|
        expect(Moxml::CBOR.serialize(value).unpack1("H*")).to eq(hex)
        expect(Moxml::CBOR.parse(bytes(hex))).to eq(value)
      end
      # Signed zeros are distinct bit patterns (binary16 preferred).
      expect(Moxml::CBOR.serialize(0.0).unpack1("H*")).to eq("f90000")
      expect(Moxml::CBOR.serialize(-0.0).unpack1("H*")).to eq("f98000")
    end

    it "commits bytewise map-key ordering and deterministic float width" do
      out = Moxml::CBOR.serialize(
        { "zzz" => 4, "aa" => 1, "b" => 2, "a" => 3 },
      )

      expect(out.unpack1("H*")).to eq("a461610361620262616101637a7a7a04")
      expect(Moxml::CBOR.serialize(1.5).unpack1("H*")).to eq("f93e00")
    end

    it "commits insertion order when canonical is false" do
      out = Moxml::CBOR.serialize({ "b" => 1, "a" => 2 }, canonical: false)

      expect(out.unpack1("H*")).to eq("a2616201616102")
    end
  end

  describe "CBOR strict decode and errors" do
    it "commits strict mode as the deterministic profile's input side" do
      expect(Moxml::CBOR.parse(bytes("1801"))).to eq(1)
      expect { Moxml::CBOR.parse(bytes("1801"), strict: true) }
        .to raise_error(Moxml::FormatParseError) { |error|
          expect(error.format).to eq(:cbor)
          expect(error.reason).to eq(:syntax)
          expect(error.offset).to eq(2)
        }
    end

    it "commits the depth guard at 1000 levels with reason :depth_limit" do
      ok = "#{"\x81" * 1000}\x00"
      deep = "#{"\x81" * 1001}\x00"

      expect(Moxml::CBOR.parse(ok)).to be_a(Array)

      expect { Moxml::CBOR.parse(deep) }
        .to raise_error(Moxml::FormatParseError) { |error|
          expect(error.reason).to eq(:depth_limit)
          expect(error.offset).to eq(1001)
        }
    end

    it "commits malformed input with the engine's byte offset" do
      expect { Moxml::CBOR.parse(bytes("ff")) }
        .to raise_error(Moxml::FormatParseError) { |error|
          expect(error.format).to eq(:cbor)
          expect(error.reason).to eq(:syntax)
          expect(error.offset).to eq(1)
        }
      expect { Moxml::CBOR.parse(bytes("0102")) }
        .to raise_error(Moxml::FormatParseError) { |error|
          expect(error.offset).to eq(1)
        }
    end

    it "commits serialization refusal for non-finite floats" do
      expect { Moxml::CBOR.serialize(Float::NAN) }
        .to raise_error(Moxml::FormatSerializationError) { |error|
          expect(error.format).to eq(:cbor)
        }
    end
  end

  describe "CBOR sequences and tag model" do
    it "commits CBOR Sequences (RFC 8742) with full-consumption errors" do
      items = [1, { "k" => "v" }, [true], nil, "tail"]
      out = Moxml::CBOR.serialize_sequence(items)

      expect(Moxml::CBOR.parse_sequence(out)).to eq(items)
      expect(Moxml::CBOR.parse_sequence("".b)).to eq([])
      expect { Moxml::CBOR.parse_sequence("\x01\xff".b) }
        .to raise_error(Moxml::FormatParseError) { |error|
          expect(error.offset).to eq(1)
        }
    end

    it "commits the tag chain on the document node model" do
      doc = Moxml::CBOR.document(
        bytes("d9d9f7c074323031332d30332d32315432303a30343a30305a"),
      )

      expect(doc.root.tags).to eq([55_799, 0])
      expect(doc.root.tag).to eq("55799 0")
      expect(doc.root.to_ruby).to eq("2013-03-21T20:04:00Z")
      expect(doc.root.tag_id).to eq(:str)
    ensure
      doc&.free
    end

    it "keeps the value face's JSON data model mapping" do
      expect(Moxml::CBOR.parse(bytes("f7"))).to eq("undefined")
      expect(Moxml::CBOR.parse(bytes("c11a514b67b0"))).to eq(1_363_896_240)
    end
  end

  describe "JSON-LD and RDF engine blockers" do
    it "commits loud named degradation and false capabilities" do
      caps = Moxml::Formats.capabilities
      expect(caps[:cbor]).to be(true)
      expect(caps[:jsonld]).to be(false)
      expect(caps[:rdf]).to be(false)

      expect { Moxml::JSONLD.expand("{}") }
        .to raise_error(Moxml::NotImplementedError) { |error|
          expect(error.feature).to eq(:jsonld)
        }
      expect { Moxml::JSONLD.to_rdf("{}") }
        .to raise_error(Moxml::NotImplementedError) { |error|
          expect(error.feature).to eq(:jsonld)
        }
      expect { Moxml::RDF.parse_nquads("<a> <b> <c> .\n") }
        .to raise_error(Moxml::NotImplementedError) { |error|
          expect(error.feature).to eq(:rdf)
        }
    end
  end

  describe "capability report" do
    it "commits the format-face capability names" do
      caps = Moxml::Formats.capabilities

      expect(caps.keys).to eq(%i[yaml json toml cbor jsonld rdf])
      expect(caps).to be_frozen
    end
  end
end
