# frozen_string_literal: true

# Processing model §Data format faces (JSON, YAML, TOML) (normative): pinned here.

require "date"
require "spec_helper"
require "tempfile"
require "time"
require "yaml"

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
      expect { Moxml::YAML.serialize(Object.new, header: true) }
        .to raise_error(Moxml::FormatSerializationError) { |error|
          expect(error.format).to eq(:yaml)
        }
    end

    it "keeps the header off by default (no document start)" do
      value = { "a" => 1, "b" => [1, 2] }

      expect(Moxml::YAML.serialize(value)).to eq("a: 1\nb:\n- 1\n- 2\n")
      expect(Moxml::YAML.serialize(value, header: true))
        .to eq("---\na: 1\nb:\n- 1\n- 2\n")
      expect(Moxml::YAML.serialize("abc")).to eq("abc\n")
      expect(Moxml::YAML.serialize(nil)).to eq("\n")
    end

    it "pins the canonical document-start bytes for nil and root scalars" do
      engine = Moxml::Formats.yeptris
      engine_nil = engine::YAML.dump(nil, header: true)

      expect(engine_nil).to eq("--- \n")
      expect(Moxml::YAML.serialize(nil, header: true)).to eq("--- \n")
      # Psych's own YAML.dump(nil) is "---\n"; canon's shared
      # cross-runtime canonical null document is the engine's "--- \n".
      expect(YAML.dump(nil)).to eq("---\n")
      expect(Moxml::YAML.serialize("abc", header: true)).to eq("--- abc\n")
      expect(Moxml::YAML.serialize(:sym, header: true)).to eq("--- :sym\n")
      expect(Moxml::YAML.serialize(42, header: true)).to eq("--- 42\n")
      expect(Moxml::YAML.serialize([1, 2], header: true))
        .to eq("---\n- 1\n- 2\n")
    end

    it "is byte-identical to Yeptris and Psych across the dump corpus" do
      engine = Moxml::Formats.yeptris
      corpus = {
        "mapping and sequence" => { "a" => 1, "b" => [1, 2] },
        "symbol keys" => { a: 1, b: [2, 3] },
        "time" => Time.utc(2024, 1, 2, 3, 4, 5),
        "date" => Date.new(2024, 1, 2),
        "nan" => Float::NAN,
        "infinity" => Float::INFINITY,
        "negative infinity" => -Float::INFINITY,
        "block scalar" => { "text" => "line one\nline two\n" },
        "root string" => "abc",
        "root integer" => 42,
        "root float" => 1.5,
        "root true" => true,
        "root false" => false,
        "root symbol" => :sym,
        "empty string" => "",
      }

      corpus.each do |name, value|
        canonical = Moxml::YAML.serialize(value, header: true)
        engine_bytes = engine::YAML.dump(value, header: true)
        psych_bytes = YAML.dump(value)

        expect(canonical).to eq(engine_bytes), "#{name}: engine header bytes"
        expect(canonical).to eq(psych_bytes), "#{name}: Psych header bytes"
        expect(Moxml::YAML.serialize(value))
          .to eq(engine::YAML.dump(value)), "#{name}: default bytes"
      end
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
          expect(error.reason).to eq(:syntax)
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
          expect(error.reason).to eq(:invalid_utf8)
          expect(error.offset).to eq(3)
          expect(error.line).to eq(1)
          expect(error.column).to eq(4)
        }
    end

    it "rejects ill-formed UTF-8 binary input the fast loader would accept" do
      expect { Moxml::YAML.parse("a: \xFF".b) }
        .to raise_error(Moxml::FormatParseError) { |error|
          expect(error.format).to eq(:yaml)
          expect(error.reason).to eq(:invalid_utf8)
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

  describe "max_depth" do
    it "bounds nesting and answers reason :depth_limit" do
      nested = "a: #{'[' * 10}#{']' * 10}"

      expect { Moxml::YAML.parse(nested, max_depth: 3) }
        .to raise_error(Moxml::FormatParseError) { |error|
          expect(error.format).to eq(:yaml)
          expect(error.reason).to eq(:depth_limit)
          expect(error.line).to eq(1)
        }
    end

    it "applies to parse_stream and document too" do
      nested = "a: #{'[' * 10}#{']' * 10}"
      stream = "---\na: 1\n---\n#{nested}\n"

      expect { Moxml::YAML.parse_stream(stream, max_depth: 3) }
        .to raise_error(Moxml::FormatParseError) { |error|
          expect(error.reason).to eq(:depth_limit)
        }
      expect { Moxml::YAML.document(nested, max_depth: 3) }
        .to raise_error(Moxml::FormatParseError) { |error|
          expect(error.reason).to eq(:depth_limit)
        }
      expect { Moxml.parse_yaml(nested, max_depth: 3) }
        .to raise_error(Moxml::FormatParseError) { |error|
          expect(error.reason).to eq(:depth_limit)
        }
    end

    it "accepts nesting within the bound" do
      nested = "a: #{'[' * 3}#{']' * 3}"

      expect(Moxml::YAML.parse(nested, max_depth: 10))
        .to eq("a" => [[[]]])
    end
  end

  describe "document node model" do
    let(:source) do
      <<~YAML
        base: &b
          x: 1
        merged:
          <<: *b
          y: 3
        text: 'quoted'
        block: |
          line
        tagged: !!timestamp 2024-01-02
      YAML
    end

    it "exposes the mapping structure and document order" do
      doc = Moxml::YAML.document(source)
      root = doc.root

      expect(root.kind).to eq(:mapping)
      expect(root.mapping?).to be(true)
      expect(root.scalar?).to be(false)
      expect(root.to_ruby).to eq(doc.value)
      expect(root.pairs.map { |key, _| key.value })
        .to eq(%w[base merged text block tagged])
    ensure
      doc&.free
    end

    it "exposes key nodes and anchored mapping children" do
      doc = Moxml::YAML.document(source)
      root = doc.root
      base_key, base_value = root.pairs[0]

      expect(base_key.text).to eq("base")
      expect(base_key.tag_id).to eq(:str)
      expect(base_key.tag).to be_nil
      expect(base_key.style).to eq(:plain)
      expect(base_value.kind).to eq(:mapping)
      expect(base_value.anchor).to eq("b")
      expect(base_value.to_ruby).to eq("x" => 1)
    ensure
      doc&.free
    end

    it "exposes scalar text, converted values and presentation styles" do
      doc = Moxml::YAML.document(source)

      text_key, text_value = doc.root.pairs[2]
      expect(text_key.value).to eq("text")
      expect(text_value.kind).to eq(:scalar)
      expect(text_value.style).to eq(:single_quoted)
      expect(text_value.text).to eq("quoted")
      expect(text_value.value).to eq("quoted")

      block_value = doc.root.pairs[3][1]
      expect(block_value.style).to eq(:literal)
      expect(block_value.value).to eq("line\n")
    ensure
      doc&.free
    end

    it "exposes explicit tags beside the resolved core tag" do
      doc = Moxml::YAML.document(source)
      tagged_key, tagged_value = doc.root.pairs[4]

      expect(tagged_key.value).to eq("tagged")
      expect(tagged_value.tag).to eq("tag:yaml.org,2002:timestamp")
      expect(tagged_value.tag_id).to eq(:timestamp)
      expect(tagged_value.to_ruby).to eq("2024-01-02")
    ensure
      doc&.free
    end

    it "preserves the merge key as a plain key whose value is an alias node" do
      doc = Moxml::YAML.document(source)
      merged = doc.root.pairs[1][1]
      merge_key, merge_value = merged.pairs[0]

      expect(merge_key.text).to eq("<<")
      expect(merge_key.tag_id).to eq(:str)
      expect(merge_value.kind).to eq(:alias)
      expect(merge_value.alias?).to be(true)
      expect(merge_value.alias_target.kind).to eq(:mapping)
      expect(merge_value.alias_target.anchor).to eq("b")
      expect(merge_value.to_ruby).to eq("x" => 1)
      expect(merged.to_ruby).to eq("<<" => { "x" => 1 }, "y" => 3)
    ensure
      doc&.free
    end

    it "exposes sequence items" do
      doc = Moxml::YAML.document("list: [1, two, 3]\n")
      list = doc.root.pairs[0][1]

      expect(list.kind).to eq(:sequence)
      expect(list.sequence?).to be(true)
      expect(list.items.map(&:value)).to eq([1, "two", 3])
      expect(list.to_ruby).to eq([1, "two", 3])
    ensure
      doc&.free
    end

    it "addresses each document of a stream" do
      doc = Moxml::YAML.document("---\na: 1\n---\n- x\n")

      expect(doc.root(0).kind).to eq(:mapping)
      expect(doc.root(1).kind).to eq(:sequence)
      expect(doc.root(2)).to be_nil
      expect(doc.root.to_ruby).to eq("a" => 1)
    ensure
      doc&.free
    end

    it "keeps alias nodes identity-shared in to_ruby" do
      doc = Moxml::YAML.document("a: &x [1]\nb: *x\n")
      value = doc.root.to_ruby

      expect(value["a"]).to equal(value["b"])
    ensure
      doc&.free
    end

    it "answers nil alias_target for non-alias nodes" do
      doc = Moxml::YAML.document("a: 1\n")

      expect(doc.root.pairs[0][1].alias_target).to be_nil
    ensure
      doc&.free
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
