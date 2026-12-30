# frozen_string_literal: true

require "spec_helper"
require "tempfile"

RSpec.describe "Moxml::YAML format face (moxml#941)" do
  describe ".parse" do
    it "parses mappings, sequences and YAML 1.2 core scalars" do
      value = Moxml::YAML.parse(<<~YAML)
        int: 42
        hex: 0x1f
        oct: 0o17
        float: 3.14
        yes: true
        no: false
        nothing: null
        text: hello
        list:
          - 1
          - two
        nested:
          key: value
      YAML

      expect(value).to eq(
        "int" => 42, "hex" => 31, "oct" => 15, "float" => 3.14,
        "yes" => true, "no" => false, "nothing" => nil, "text" => "hello",
        "list" => [1, "two"], "nested" => { "key" => "value" }
      )
    end

    it "keeps YAML 1.1 boolean spellings as strings (core 1.2)" do
      expect(Moxml::YAML.parse("a: yes\nb: no\n"))
        .to eq("a" => "yes", "b" => "no")
    end

    it "resolves anchors and aliases to the aliased value" do
      value = Moxml::YAML.parse("base: &b\n  x: 1\nderived: *b\n")

      expect(value).to eq("base" => { "x" => 1 }, "derived" => { "x" => 1 })
      expect(value["base"]).to equal(value["derived"])
    end

    it "parses only the first document of a stream" do
      expect(Moxml::YAML.parse("---\na: 1\n---\nb: 2\n")).to eq("a" => 1)
    end

    it "returns nil for an empty stream" do
      expect(Moxml::YAML.parse("")).to be_nil
    end

    it "converts scalars by their YAML 1.2 core tag" do
      value = Moxml::YAML.parse(<<~YAML)
        stamp: !!timestamp 2024-01-02
        binary: !!binary aGVsbG8=
        symbol_text: :foo
        plain: 2024-01-02
      YAML

      expect(value).to eq(
        "stamp" => "2024-01-02",
        "binary" => "aGVsbG8=",
        "symbol_text" => ":foo",
        "plain" => "2024-01-02",
      )
    end

    it "keeps the YAML 1.1 merge key literal (not part of core 1.2)" do
      value = Moxml::YAML.parse("base: &b\n  x: 1\nd: {<<: *b, y: 2}\n")

      expect(value["d"]).to eq("<<" => { "x" => 1 }, "y" => 2)
    end

    it "terminates on cyclic aliases" do
      value = Moxml::YAML.parse("a: &a [*a]\n")

      expect(value["a"].first).to equal(value["a"])
    end
  end

  describe ".parse_stream" do
    it "returns every document in order" do
      stream = "---\na: 1\n---\n- x\n- y\n---\nnull\n"

      expect(Moxml::YAML.parse_stream(stream))
        .to eq([{ "a" => 1 }, %w[x y], nil])
    end

    it "returns an empty array for a stream with no documents" do
      expect(Moxml::YAML.parse_stream("# comment\n")).to eq([])
    end
  end

  describe ".serialize" do
    it "round-trips mappings, sequences and scalars" do
      value = { "name" => "Ada", "items" => [1, true, nil, "x"],
                "nested" => { "n" => 2 } }
      dumped = Moxml::YAML.serialize(value)

      expect(dumped).to be_a(String)
      expect(Moxml::YAML.parse(dumped)).to eq(value)
    end

    it "raises FormatSerializationError for an unsupported value" do
      expect { Moxml::YAML.serialize(Object.new) }
        .to raise_error(Moxml::FormatSerializationError) { |error|
          expect(error.format).to eq(:yaml)
        }
    end
  end

  describe ".document" do
    it "exposes the stream's documents and canonical emit" do
      doc = Moxml::YAML.document("---\na: 1\n---\nb: [2, 3]\n")

      expect(doc).to be_a(Moxml::YAML::Document)
      expect(doc.document_count).to eq(2)
      expect(doc.value).to eq("a" => 1)
      expect(doc.value(1)).to eq("b" => [2, 3])
      expect(doc.documents).to eq([{ "a" => 1 }, { "b" => [2, 3] }])
      expect(doc.dump).to eq("---\na: 1\n---\nb: [2, 3]\n")
    end

    it "returns nil for an empty stream" do
      expect(Moxml::YAML.document("")).to be_nil
      expect(Moxml::YAML::Document.parse("")).to be_nil
    end

    it "releases the retained engine document on free" do
      doc = Moxml::YAML.document("a: 1\n")
      doc.free

      expect(doc.freed?).to be(true)
    end
  end

  describe "parse errors" do
    it "maps invalid YAML to FormatParseError with position" do
      expect { Moxml::YAML.parse("a: [1, 2\n") }
        .to raise_error(Moxml::FormatParseError) { |error|
          expect(error).to be_a(Moxml::ParseError)
          expect(error.format).to eq(:yaml)
          expect(error.line).to eq(2)
          expect(error.column).to eq(1)
          expect(error.message).to include("unexpected parser state")
          expect(error.to_s).to include("Hint: Check YAML syntax")
        }
    end

    it "derives position from an ill-formed UTF-8 encoding failure" do
      source = +"a: \xFF"
      source.force_encoding(Encoding::UTF_8)

      expect { Moxml::YAML.parse(source) }
        .to raise_error(Moxml::FormatParseError) { |error|
          expect(error.offset).to eq(3)
          expect(error.line).to eq(1)
          expect(error.column).to eq(4)
        }
    end

    it "rejects ill-formed UTF-8 binary input the fast loader would accept" do
      expect { Moxml::YAML.parse("a: \xFF".b) }
        .to raise_error(Moxml::FormatParseError) { |error|
          expect(error.format).to eq(:yaml)
          expect(error.message).to include("UTF-8")
          expect(error.offset).to eq(3)
        }
    end

    it "maps stream parse errors too" do
      expect { Moxml::YAML.parse_stream("---\na: 1\n---\nb: [1\n") }
        .to raise_error(Moxml::FormatParseError) { |error|
          expect(error.format).to eq(:yaml)
          expect(error.line).to eq(5)
        }
    end
  end

  describe "input coercion" do
    it "reads an IO to completion" do
      Tempfile.create(["face", ".yaml"]) do |file|
        file.write("a: 1\n")
        file.rewind

        expect(Moxml::YAML.parse(file)).to eq("a" => 1)
      end
    end

    it "rejects input that is neither String nor IO" do
      expect { Moxml::YAML.parse(123) }
        .to raise_error(ArgumentError, /String or IO/)
    end
  end
end
