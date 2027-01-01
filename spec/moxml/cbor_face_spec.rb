# frozen_string_literal: true

# Processing model §Data format faces — CBOR, JSON-LD and RDF (normative): pinned here.

require "spec_helper"
require "tempfile"

RSpec.describe "Moxml::CBOR format face (moxml#1003)" do
  def bytes(hex)
    [hex.delete(" ")].pack("H*")
  end

  describe ".available?" do
    it "reports the engine's CBOR codec" do
      expect(Moxml::CBOR.available?).to be(true)
    end
  end

  describe ".parse" do
    it "decodes the RFC 8949 Appendix A fixed points" do
      vectors = {
        "00" => 0, "01" => 1, "0a" => 10, "17" => 23, "1818" => 24,
        "1864" => 100, "1903e8" => 1000, "1a000f4240" => 1_000_000,
        "20" => -1, "29" => -10, "3863" => -100,
        "fb3ff199999999999a" => 1.1, "f93e00" => 1.5,
        "f4" => false, "f5" => true, "f6" => nil,
        "6568656c6c6f" => "hello",
        "83010203" => [1, 2, 3],
        "a26161016162820203" => { "a" => 1, "b" => [2, 3] }
      }
      vectors.each do |hex, expected|
        expect(Moxml::CBOR.parse(bytes(hex))).to eq(expected), hex
      end
    end

    it "decodes indefinite-length items and byte strings into the model" do
      expect(Moxml::CBOR.parse(bytes("5f42010243030405ff")))
        .to eq("\u0001\u0002\u0003\u0004\u0005")
      expect(Moxml::CBOR.parse(bytes("7f657374726561646d696e67ff")))
        .to eq("streaming")
      expect(Moxml::CBOR.parse(bytes("9fff"))).to eq([])
    end

    it "decodes semantic tags into their JSON data model values" do
      expect(Moxml::CBOR.parse(bytes("c074323031332d30332d32315432303a30343a30305a")))
        .to eq("2013-03-21T20:04:00Z")
      expect(Moxml::CBOR.parse(bytes("c11a514b67b0"))).to eq(1_363_896_240)
      expect(Moxml::CBOR.parse(bytes("c249010000000000000000")))
        .to eq("\u0001\u0000\u0000\u0000\u0000\u0000\u0000\u0000\u0000")
    end

    it "renders undefined and unassigned simple values as diagnostic text" do
      expect(Moxml::CBOR.parse(bytes("f7"))).to eq("undefined")
      expect(Moxml::CBOR.parse(bytes("f820"))).to eq("simple(32)")
    end

    it "decodes special floats and int64-overflowing integers" do
      expect(Moxml::CBOR.parse(bytes("f97e00"))).to be_nan
      expect(Moxml::CBOR.parse(bytes("f97c00"))).to eq(Float::INFINITY)
      expect(Moxml::CBOR.parse(bytes("1bffffffffffffffff")))
        .to eq(1.8446744073709552e19)
    end

    it "refuses trailing bytes after one item" do
      expect { Moxml::CBOR.parse(bytes("0102")) }
        .to raise_error(Moxml::FormatParseError) { |error|
          expect(error.format).to eq(:cbor)
          expect(error.reason).to eq(:syntax)
          expect(error.offset).to eq(1)
        }
    end

    it "rejects non-minimal arguments in strict mode" do
      expect(Moxml::CBOR.parse(bytes("1801"))).to eq(1)
      expect { Moxml::CBOR.parse(bytes("1801"), strict: true) }
        .to raise_error(Moxml::FormatParseError) { |error|
          expect(error.format).to eq(:cbor)
          expect(error.reason).to eq(:syntax)
          expect(error.offset).to eq(2)
          expect(error.message).to include("non-minimal")
        }
    end

    it "maps malformed input to FormatParseError with the engine offset" do
      expect { Moxml::CBOR.parse(bytes("ff")) }
        .to raise_error(Moxml::FormatParseError) { |error|
          expect(error).to be_a(Moxml::ParseError)
          expect(error.format).to eq(:cbor)
          expect(error.offset).to eq(1)
          expect(error.to_s).to include("Hint: Check CBOR syntax")
        }
    end

    it "answers :depth_limit with the engine's offset past 1000 levels" do
      deep = "#{"\x81" * 1001}\x00"

      expect { Moxml::CBOR.parse(deep) }
        .to raise_error(Moxml::FormatParseError) { |error|
          expect(error.reason).to eq(:depth_limit)
          expect(error.offset).to eq(1001)
        }
    end

    it "reads an IO and rejects other input types" do
      Tempfile.create(["face", ".cbor"]) do |file|
        file.binmode
        file.write(bytes("83010203"))
        file.rewind

        expect(Moxml::CBOR.parse(file)).to eq([1, 2, 3])
      end

      expect { Moxml::CBOR.parse(123) }
        .to raise_error(ArgumentError, /String or IO/)
    end
  end

  describe ".serialize" do
    it "emits the RFC 8949 §4.2.1 deterministic encoding by default" do
      vectors = {
        0 => "00", 1 => "01", 10 => "0a", 23 => "17", 24 => "1818",
        100 => "1864", 1000 => "1903e8", 1_000_000 => "1a000f4240",
        -1 => "20", -10 => "29", -100 => "3863",
        1.1 => "fb3ff199999999999a", 1.5 => "f93e00",
        false => "f4", true => "f5", nil => "f6",
        "hello" => "6568656c6c6f",
        [1, 2, 3] => "83010203",
        { "a" => 1, "b" => [2, 3] } => "a26161016162820203"
      }
      vectors.each do |value, hex|
        expect(Moxml::CBOR.serialize(value).unpack1("H*")).to eq(hex)
      end
      # Signed zeros are distinct bit patterns (binary16 preferred).
      expect(Moxml::CBOR.serialize(0.0).unpack1("H*")).to eq("f90000")
      expect(Moxml::CBOR.serialize(-0.0).unpack1("H*")).to eq("f98000")
    end

    it "sorts map keys bytewise on their encoded forms" do
      out = Moxml::CBOR.serialize(
        { "zzz" => 4, "aa" => 1, "b" => 2, "a" => 3 },
      )

      expect(out.unpack1("H*")).to eq("a461610361620262616101637a7a7a04")
      expect(Moxml::CBOR.parse(out)).to eq(
        "a" => 3, "b" => 2, "aa" => 1, "zzz" => 4,
      )
    end

    it "keeps insertion order and shortest forms with canonical: false" do
      out = Moxml::CBOR.serialize({ "b" => 1, "a" => 2 }, canonical: false)

      expect(out.unpack1("H*")).to eq("a2616201616102")
    end

    it "round-trips the JSON data model" do
      value = {
        "list" => [1, 2.5, nil, true, "x"],
        "nested" => { "n" => -3, "big" => 2**40 },
        "empty" => {},
      }

      expect(Moxml::CBOR.parse(Moxml::CBOR.serialize(value))).to eq(value)
    end

    it "refuses non-finite floats and unsupported values" do
      expect { Moxml::CBOR.serialize(Float::NAN) }
        .to raise_error(Moxml::FormatSerializationError) { |error|
          expect(error.format).to eq(:cbor)
        }
      expect { Moxml::CBOR.serialize(Float::INFINITY) }
        .to raise_error(Moxml::FormatSerializationError)
      expect { Moxml::CBOR.serialize(Object.new) }
        .to raise_error(Moxml::FormatSerializationError) { |error|
          expect(error.format).to eq(:cbor)
        }
    end
  end

  describe "CBOR Sequences (RFC 8742)" do
    it "round-trips a sequence of items" do
      items = [1, { "k" => "v" }, [true], nil, "tail"]
      out = Moxml::CBOR.serialize_sequence(items)

      expect(Moxml::CBOR.parse_sequence(out)).to eq(items)
    end

    it "treats an empty sequence as empty" do
      expect(Moxml::CBOR.parse_sequence("".b)).to eq([])
      expect(Moxml::CBOR.serialize_sequence([])).to eq("".b)
    end

    it "refuses a malformed trailing item instead of returning a prefix" do
      expect { Moxml::CBOR.parse_sequence("\x01\xff".b) }
        .to raise_error(Moxml::FormatParseError) { |error|
          expect(error.format).to eq(:cbor)
          expect(error.reason).to eq(:syntax)
          expect(error.offset).to eq(1)
          expect(error.message).to include("item 1")
        }
    end

    it "passes strict mode to the sequence decoder" do
      expect { Moxml::CBOR.parse_sequence("\x18\x01".b, strict: true) }
        .to raise_error(Moxml::FormatParseError) { |error|
          expect(error.format).to eq(:cbor)
          expect(error.reason).to eq(:syntax)
          expect(error.offset).to eq(0)
        }
      expect(Moxml::CBOR.parse_sequence("\x18\x01".b)).to eq([1])
    end
  end

  describe ".document" do
    it "exposes the semantic tag chain on the node model" do
      doc = Moxml::CBOR.document(
        bytes("d9d9f7c074323031332d30332d32315432303a30343a30305a"),
      )
      root = doc.root

      expect(root.kind).to eq(:scalar)
      expect(root.scalar?).to be(true)
      expect(root.tag).to eq("55799 0")
      expect(root.tags).to eq([55_799, 0])
      expect(root.tag_id).to eq(:str)
      expect(root.text).to eq("2013-03-21T20:04:00Z")
      expect(root.value).to eq("2013-03-21T20:04:00Z")
      expect(doc.value).to eq("2013-03-21T20:04:00Z")
    ensure
      doc&.free
    end

    it "exposes untagged scalars, pairs and items" do
      doc = Moxml::CBOR.document(bytes("a26161016162820203"))
      root = doc.root

      expect(root.kind).to eq(:mapping)
      expect(root.mapping?).to be(true)
      pairs = root.pairs
      expect(pairs.map { |key, _| key.to_ruby }).to eq(%w[a b])
      expect(pairs[0][1].value).to eq(1)
      expect(pairs[1][1].kind).to eq(:sequence)
      expect(pairs[1][1].items.map(&:value)).to eq([2, 3])
      expect(root.tags).to eq([])
      expect(root.tag).to be_nil
      expect(root.to_ruby).to eq("a" => 1, "b" => [2, 3])
    ensure
      doc&.free
    end

    it "exposes the bignum tag chain and the decoded scalar kind" do
      doc = Moxml::CBOR.document(bytes("c249010000000000000000"))
      root = doc.root

      expect(root.tag).to eq("2")
      expect(root.tags).to eq([2])
      expect(root.tag_id).to eq(:str)
      expect(root.text).to eq("\u0001\u0000\u0000\u0000\u0000\u0000\u0000\u0000\u0000")
    ensure
      doc&.free
    end

    it "rejects malformed input and releases on free" do
      expect { Moxml::CBOR.document(bytes("ff")) }
        .to raise_error(Moxml::FormatParseError) { |error|
          expect(error.offset).to eq(1)
        }

      doc = Moxml::CBOR.document(bytes("01"))
      expect(Moxml::CBOR::Document.parse(bytes("01")).value).to eq(1)
      doc.free
      expect(doc.freed?).to be(true)
    end
  end

  describe "top-level convenience" do
    it "delegates parse_cbor and serialize_cbor to the face" do
      expect(Moxml.parse_cbor(bytes("83010203"))).to eq([1, 2, 3])
      expect(Moxml.serialize_cbor([1, 2, 3]).unpack1("H*"))
        .to eq("83010203")
    end
  end
end
