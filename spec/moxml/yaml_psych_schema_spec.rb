# frozen_string_literal: true

# rubocop:disable Naming/VariableNumber -- YAML schema names core_12 /
# compat_11 are cross-runtime contract names (moxml#1035)

# Processing model §Data format faces — YAML Psych-compatible schema
# (moxml#1035): pinned against Yeptris::YAML.load, Psych safe_load and
# canon's yaml_canon conformance vectors.

require "date"
require "json"
require "spec_helper"
require "time"
require "yaml"

RSpec.describe "Moxml::YAML Psych-compatible schema (moxml#1035)" do
  let(:corpus) do
    path = File.expand_path("../fixtures/yaml_canon.json", __dir__)
    JSON.parse(File.read(path)).fetch("cases")
  end

  def engine
    Moxml::Formats.yeptris
  end

  def psych_load(input)
    YAML.safe_load(input, permitted_classes: [Symbol, Date, Time],
                          aliases: true)
  end

  # canon's YAML canonical key order: total order over [class name,
  # to_s] at every mapping (canon sorts; the face owns parse/emit).
  def canonicalize_yaml(value)
    case value
    when Hash
      value.keys.sort_by { |key| [key.class.name, key.to_s] }
        .to_h { |key| [key, canonicalize_yaml(value[key])] }
    when Array
      value.map { |item| canonicalize_yaml(item) }
    else
      value
    end
  end

  # Compares NaN values equal (Float::NAN != Float::NAN) while keeping
  # every other value exact.
  def normalized(value)
    case value
    when Float
      value.nan? ? :nan : value
    when Hash
      value.to_h { |key, entry| [normalized(key), normalized(entry)] }
    when Array
      value.map { |item| normalized(item) }
    else
      value
    end
  end

  describe "yaml_canon corpus parity" do
    it "matches Yeptris::YAML.load and Psych safe_load on every vector" do
      corpus.each do |row|
        next if row["error"]

        input = row.fetch("input")
        parsed = Moxml::YAML.parse(input, schema: :psych)

        expect(normalized(parsed)).to eq(normalized(engine::YAML.load(input))),
                                      "#{row['id']}: Yeptris::YAML.load"
        expect(normalized(parsed)).to eq(normalized(psych_load(input))),
                                      "#{row['id']}: Psych safe_load"
      end
    end

    it "emits canon canonical bytes for every vector" do
      corpus.each do |row|
        next if row["error"]

        parsed = Moxml::YAML.parse(row.fetch("input"), schema: :psych)
        sorted = canonicalize_yaml(parsed)
        out = Moxml::YAML.serialize(sorted, header: true)

        expect(out).to eq(row.fetch("expected")), row["id"]
      end
    end

    it "refuses the invalid yaml vector with FormatParseError" do
      row = corpus.find { |entry| entry["error"] }

      expect { Moxml::YAML.parse(row.fetch("input"), schema: :psych) }
        .to raise_error(Moxml::FormatParseError) { |error|
          expect(error.format).to eq(:yaml)
          expect(error.reason).to eq(:syntax)
          expect(error.line).to eq(2)
          expect(error.column).to eq(1)
        }
    end
  end

  describe ".parse with schema: :psych" do
    it "resolves YAML 1.1 booleans like Psych safe_load" do
      value = Moxml::YAML.parse(
        "a: yes\nb: no\nc: on\nd: off\ne: TRUE\nf: False\n", schema: :psych
      )

      expect(value).to eq(
        "a" => true, "b" => false, "c" => true,
        "d" => false, "e" => true, "f" => false
      )
    end

    it "resolves dates, timestamps and symbols to Ruby classes" do
      value = Moxml::YAML.parse(
        "d: 2020-01-02\nt: 2020-01-02T03:04:05Z\ns: :foo\n", schema: :psych
      )

      expect(value["d"]).to be_a(Date)
      expect(value["d"]).to eq(Date.new(2020, 1, 2))
      expect(value["t"]).to be_a(Time)
      expect(value["t"]).to eq(Time.utc(2020, 1, 2, 3, 4, 5))
      expect(value["s"]).to eq(:foo)
      expect(value["s"]).to be_a(Symbol)
    end

    it "resolves hetero keys and symbols in keys" do
      value = Moxml::YAML.parse(
        "1: one\ntrue: yes\n\"1\": str\nnull: nilv\n" \
        "2.5: float\n:foo: sym\n", schema: :psych
      )

      expect(value).to eq(
        1 => "one", true => true, "1" => "str",
        nil => "nilv", 2.5 => "float", foo: "sym"
      )
    end

    it "keeps y/n and quoted symbols as strings" do
      value = Moxml::YAML.parse(
        "a: y\nb: Y\nc: n\nd: N\nq: \":foo\"\ns: :foo\n", schema: :psych
      )

      expect(value).to eq(
        "a" => "y", "b" => "Y", "c" => "n", "d" => "N",
        "q" => ":foo", "s" => :foo
      )
    end

    it "resolves aliases and merge keys, last value wins on duplicates" do
      aliased = Moxml::YAML.parse(
        "base: &b\n  x: 1\nderived: *b\n", schema: :psych
      )
      expect(aliased).to eq(
        "base" => { "x" => 1 }, "derived" => { "x" => 1 },
      )
      expect(aliased["base"]).to equal(aliased["derived"])

      merged = Moxml::YAML.parse(
        "base: &b\n  a: 1\n  b: 2\nd: {<<: *b, b: 3}\n", schema: :psych
      )
      expect(merged["d"]).to eq("a" => 1, "b" => 3)

      expect(Moxml::YAML.parse("a: 1\na: 2\n", schema: :psych))
        .to eq("a" => 2)
    end

    it "leaves the default schema at YAML 1.2 core" do
      yaml = "a: yes\nd: 2020-01-02\ns: :foo\n"
      core = { "a" => "yes", "d" => "2020-01-02", "s" => ":foo" }

      expect(Moxml::YAML.parse(yaml)).to eq(core)
      expect(Moxml::YAML.parse(yaml, schema: :core_12)).to eq(core)
      expect(Moxml::YAML.parse(yaml, schema: :compat_11))
        .to eq("a" => true, "d" => Date.new(2020, 1, 2), "s" => :foo)
    end

    it "matches engine and Psych on yaml-test-suite style documents" do
      cases = {
        "null spellings" =>
          "a: ~\nb: null\nc: Null\nd: NULL\ne:\nf: \"null\"\ng: \"~\"\n",
        "case-insensitive booleans" =>
          "a: y\nb: Y\nc: n\nd: N\ne: Yes\nf: NO\ng: On\nh: OFF\n",
        "sexagesimal" => "i: 190:20:30\nf: 190:20:30.15\n",
        "timestamps" =>
          "d: 2020-1-2\nt: 2020-01-02 03:04:05\n" \
          "t2: 2020-01-02T03:04:05.123+02:00\n",
        "symbols" => "a: :foo\nb: \":foo\"\nc: :\"foo bar\"\n",
        "merge sequence" =>
          "a: &a\n  x: 1\nb: &b\n  y: 2\nc:\n  <<: [*a, *b]\n  z: 3\n",
        "flow collections" =>
          "a: {x: yes, y: [no, 2020-01-02, \":sym\"]}\n",
      }

      cases.each do |name, yaml|
        parsed = Moxml::YAML.parse(yaml, schema: :psych)

        expect(normalized(parsed))
          .to eq(normalized(engine::YAML.load(yaml))), name
        expect(normalized(parsed)).to eq(normalized(psych_load(yaml))), name
      end
    end
  end

  describe "schema options" do
    it "accepts permitted_classes and aliases as the Psych mode selectors" do
      expect(Moxml::YAML.parse("a: yes\n", permitted_classes: [Symbol]))
        .to eq("a" => true)
      expect(Moxml::YAML.parse("a: &a 1\nb: *a\n", aliases: true))
        .to eq("a" => 1, "b" => 1)
    end

    it "validates the schema and option combination" do
      expect { Moxml::YAML.parse("a: 1\n", schema: :bogus) }
        .to raise_error(ArgumentError, /schema:/)
      expect do
        Moxml::YAML.parse("a: 1\n", schema: :core_12, permitted_classes: [])
      end.to raise_error(ArgumentError, /permitted_classes/)
      expect do
        Moxml::YAML.parse("a: 1\n", schema: :core_12, aliases: true)
      end.to raise_error(ArgumentError, /aliases/)
    end

    it "reaches the Psych schema through the top-level conveniences" do
      expect(Moxml.parse_yaml("a: yes\n", schema: :psych))
        .to eq("a" => true)
      expect(
        Moxml.parse_yaml_all("---\na: yes\n---\nb: no\n", schema: :psych),
      ).to eq([{ "a" => true }, { "b" => false }])
    end
  end

  describe "permitted_classes" do
    it "resolves the default classes (Symbol, Date, Time)" do
      yaml = "a: yes\nd: 2020-01-02\ns: :foo\n"

      expect(
        Moxml::YAML.parse(yaml, schema: :psych,
                                permitted_classes: [Symbol, Date, Time]),
      ).to eq("a" => true, "d" => Date.new(2020, 1, 2), "s" => :foo)
      expect(Moxml::YAML.parse("a: yes\n", permitted_classes: []))
        .to eq("a" => true)
    end

    it "refuses classes outside the permitted set" do
      {
        "d: 2020-01-02\n" => [],
        "t: 2020-01-02T03:04:05Z\n" => [Symbol, Date],
        "s: :foo\n" => [],
      }.each do |yaml, classes|
        expect do
          Moxml::YAML.parse(yaml, schema: :psych,
                                  permitted_classes: classes)
        end.to raise_error(Moxml::FormatParseError) { |error|
          expect(error.format).to eq(:yaml)
          expect(error.reason).to eq(:disallowed_class)
          expect(error.message).to include("Tried to load unspecified class")
        }
      end
    end

    it "admits each class when it is named" do
      expect(
        Moxml::YAML.parse("d: 2020-01-02\n", permitted_classes: [Date]),
      ).to eq("d" => Date.new(2020, 1, 2))
      expect(
        Moxml::YAML.parse("t: 2020-01-02T03:04:05Z\n",
                          permitted_classes: [Time]),
      ).to eq("t" => Time.utc(2020, 1, 2, 3, 4, 5))
      expect(Moxml::YAML.parse("s: :foo\n", permitted_classes: [Symbol]))
        .to eq("s" => :foo)
    end

    it "applies to parse_stream and document too" do
      expect do
        Moxml::YAML.parse_stream("---\nd: 2020-01-02\n", schema: :psych,
                                                         permitted_classes: [])
      end.to raise_error(Moxml::FormatParseError) { |error|
        expect(error.reason).to eq(:disallowed_class)
      }
      expect do
        Moxml::YAML.document("s: :foo\n", schema: :psych,
                                          permitted_classes: [])
      end.to raise_error(Moxml::FormatParseError) { |error|
        expect(error.reason).to eq(:disallowed_class)
      }
    end
  end

  describe "aliases" do
    let(:aliased) { "base: &b\n  x: 1\nderived: *b\n" }
    let(:merged) { "a: &a\n  x: 1\nb:\n  <<: *a\n" }

    it "resolves aliases by default and with aliases: true" do
      value = Moxml::YAML.parse(aliased, schema: :psych)

      expect(value["base"]).to equal(value["derived"])
      expect(Moxml::YAML.parse(aliased, schema: :psych, aliases: true))
        .to eq(value)
    end

    it "refuses aliases when aliases: false on every entry point" do
      expect { Moxml::YAML.parse(aliased, schema: :psych, aliases: false) }
        .to raise_error(Moxml::FormatParseError) { |error|
          expect(error.format).to eq(:yaml)
          expect(error.reason).to eq(:aliases_disabled)
        }
      expect do
        Moxml::YAML.parse_stream(aliased, schema: :psych, aliases: false)
      end.to raise_error(Moxml::FormatParseError) { |error|
        expect(error.reason).to eq(:aliases_disabled)
      }
      expect do
        Moxml::YAML.document(aliased, schema: :psych, aliases: false)
      end.to raise_error(Moxml::FormatParseError) { |error|
        expect(error.reason).to eq(:aliases_disabled)
      }
      expect { Moxml::YAML.parse(merged, schema: :psych, aliases: false) }
        .to raise_error(Moxml::FormatParseError) { |error|
          expect(error.reason).to eq(:aliases_disabled)
        }
      expect(Moxml::YAML.parse("a: 1\n", schema: :psych, aliases: false))
        .to eq("a" => 1)
    end
  end

  describe ".parse_stream and document with schema: :psych" do
    let(:psych_document_source) do
      <<~YAML
        base: &b
          a: 1
        derived:
          <<: *b
          b: 2
        yes_word: yes
        date: 2020-01-02
        sym: :foo
      YAML
    end

    it "returns every document with its Psych value" do
      stream = "---\na: yes\n---\nb: 2020-01-02\n---\nc: :foo\n"
      values = Moxml::YAML.parse_stream(stream, schema: :psych)

      expect(values).to eq(
        [{ "a" => true }, { "b" => Date.new(2020, 1, 2) }, { "c" => :foo }],
      )
      expect(values).to eq(engine::YAML.load_stream(stream))
    end

    it "keeps the empty-stream and empty-document contracts" do
      expect(Moxml::YAML.parse("", schema: :psych)).to be_nil
      expect(Moxml::YAML.parse_stream("", schema: :psych)).to eq([])
      expect(Moxml::YAML.parse_stream("# comment\n", schema: :psych))
        .to eq([])
      expect(Moxml::YAML.parse_stream("---\n", schema: :psych)).to eq([nil])
    end

    it "exposes Psych values through the document and node model" do
      doc = Moxml::YAML.document(psych_document_source, schema: :psych)
      expected = Moxml::YAML.parse(psych_document_source, schema: :psych)

      expect(doc).to be_a(Moxml::YAML::Document)
      expect(doc.schema).to eq(:psych)
      expect(doc.value).to eq(expected)
      expect(doc.documents).to eq([expected])
      expect(doc.root.to_ruby).to eq(expected)
    ensure
      doc&.free
    end

    it "converts Psych schema scalars in the node model" do
      doc = Moxml::YAML.document(psych_document_source, schema: :psych)
      pairs = doc.root.pairs.to_h { |key, node| [key.value, node] }

      expect(pairs["yes_word"].value).to be(true)
      expect(pairs["yes_word"].tag_id).to eq(:bool)
      expect(pairs["date"].value).to eq(Date.new(2020, 1, 2))
      expect(pairs["date"].value).to be_a(Date)
      expect(pairs["date"].tag_id).to eq(:timestamp)
      expect(pairs["sym"].value).to eq(:foo)
      expect(pairs["sym"].value).to be_a(Symbol)
    ensure
      doc&.free
    end

    it "expands merges in node values while preserving the alias node" do
      doc = Moxml::YAML.document(psych_document_source, schema: :psych)
      derived = doc.root.pairs.to_h { |key, node| [key.value, node] }
        .fetch("derived")
      merge_key, merge_value = derived.pairs[0]

      expect(derived.to_ruby).to eq("a" => 1, "b" => 2)
      expect(merge_key.text).to eq("<<")
      expect(merge_value.kind).to eq(:alias)
    ensure
      doc&.free
    end

    it "matches parse on soft booleans and binary ints mixed with dates" do
      source = "n: y\nd: 2020-01-02\nb: 0b1010\n"
      doc = Moxml::YAML.document(source, schema: :psych)
      expected = { "n" => "y", "d" => Date.new(2020, 1, 2),
                   "b" => "0b1010" }

      expect(doc.value).to eq(expected)
      expect(doc.root.to_ruby).to eq(expected)
      expect(Moxml::YAML.parse(source, schema: :psych)).to eq(expected)
    ensure
      doc&.free
    end

    it "addresses each document of a Psych stream" do
      doc = Moxml::YAML.document(
        "---\na: yes\n---\nb: 2020-01-02\n", schema: :psych
      )

      expect(doc.document_count).to eq(2)
      expect(doc.value(0)).to eq("a" => true)
      expect(doc.value(1)).to eq("b" => Date.new(2020, 1, 2))
      expect(doc.value(2)).to be_nil
      expect(doc.root(1).to_ruby).to eq("b" => Date.new(2020, 1, 2))
    ensure
      doc&.free
    end

    it "forwards the schema options through Document.parse" do
      doc = Moxml::YAML::Document.parse(
        "a: yes\nd: 2020-01-02\n", schema: :psych
      )

      expect(doc.schema).to eq(:psych)
      expect(doc.value).to eq("a" => true, "d" => Date.new(2020, 1, 2))
    ensure
      doc&.free
    end

    it "returns nil for an empty document stream" do
      expect(Moxml::YAML.document("", schema: :psych)).to be_nil
      expect(Moxml::YAML::Document.parse("", schema: :psych)).to be_nil
    end
  end

  describe "max_depth and errors under schema: :psych" do
    let(:nested) { "a: #{'[' * 10}#{']' * 10}" }

    it "bounds nesting and answers reason :depth_limit" do
      expect { Moxml::YAML.parse(nested, schema: :psych, max_depth: 3) }
        .to raise_error(Moxml::FormatParseError) { |error|
          expect(error.format).to eq(:yaml)
          expect(error.reason).to eq(:depth_limit)
        }
      expect do
        Moxml::YAML.parse_stream("---\n#{nested}\n", schema: :psych,
                                                     max_depth: 3)
      end.to raise_error(Moxml::FormatParseError) { |error|
        expect(error.reason).to eq(:depth_limit)
      }
      expect do
        Moxml::YAML.document(nested, schema: :psych, max_depth: 3)
      end.to raise_error(Moxml::FormatParseError) { |error|
        expect(error.reason).to eq(:depth_limit)
      }
      expect(Moxml::YAML.parse("a: [[[]]]\n", schema: :psych, max_depth: 10))
        .to eq("a" => [[[]]])
    end

    it "maps syntax failures with positions" do
      expect { Moxml::YAML.parse("a: [1, 2\n", schema: :psych) }
        .to raise_error(Moxml::FormatParseError) { |error|
          expect(error.format).to eq(:yaml)
          expect(error.reason).to eq(:syntax)
          expect(error.line).to eq(2)
          expect(error.column).to eq(1)
        }
      expect do
        Moxml::YAML.parse_stream("---\na: 1\n---\nb: [1\n", schema: :psych)
      end.to raise_error(Moxml::FormatParseError) { |error|
        expect(error.reason).to eq(:syntax)
        expect(error.line).to eq(5)
      }
    end

    it "maps encoding failures with positions" do
      source = +"a: \xFF"
      source.force_encoding(Encoding::UTF_8)

      expect { Moxml::YAML.parse(source, schema: :psych) }
        .to raise_error(Moxml::FormatParseError) { |error|
          expect(error.reason).to eq(:invalid_utf8)
          expect(error.offset).to eq(3)
          expect(error.line).to eq(1)
          expect(error.column).to eq(4)
        }
      expect { Moxml::YAML.parse("a: \xFF".b, schema: :psych) }
        .to raise_error(Moxml::FormatParseError) { |error|
          expect(error.reason).to eq(:invalid_utf8)
        }
    end

    it "maps a Psych safe_load refusal to the face taxonomy" do
      expect do
        Moxml::YAML.parse("d: 2020-01-02\n", schema: :psych,
                                             permitted_classes: [Symbol])
      end.to raise_error(Moxml::FormatParseError) { |error|
        expect(error.format).to eq(:yaml)
        expect(error.reason).to eq(:disallowed_class)
        expect(error.message).to include("Date")
      }
    end
  end
end
# rubocop:enable Naming/VariableNumber
