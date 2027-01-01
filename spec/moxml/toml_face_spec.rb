# frozen_string_literal: true

# Processing model §Data format faces (JSON, YAML, TOML) (normative): pinned here.

require "date"
require "spec_helper"

RSpec.describe "Moxml::TOML format face (moxml#942)" do
  # The teptris grammar-mode symbol (the engine's own spelling).
  let(:strict_10) { :toml_1_0 } # rubocop:disable Naming/VariableNumber

  let(:source) do
    <<~TOML
      title = "TOML Example"
      n = 42
      f = 3.14
      ok = true
      arr = [1, 2, 3]
      date = 2024-01-02
      dt = 2024-01-02T03:04:05Z
      lt = 03:04:05

      [owner]
      name = "Ada"

      [[products]]
      name = "Hammer"
    TOML
  end

  describe ".parse" do
    it "parses scalars, arrays, tables and arrays of tables" do
      value = Moxml::TOML.parse(source)

      expect(value["title"]).to eq("TOML Example")
      expect(value["n"]).to eq(42)
      expect(value["f"]).to eq(3.14)
      expect(value["ok"]).to be(true)
      expect(value["arr"]).to eq([1, 2, 3])
      expect(value["owner"]).to eq("name" => "Ada")
      expect(value["products"]).to eq([{ "name" => "Hammer" }])
    end

    it "materializes datetimes as Date/Time and local times as String" do
      value = Moxml::TOML.parse(source)

      expect(value["date"]).to be_a(Date)
      expect(value["date"].iso8601).to eq("2024-01-02")
      expect(value["dt"]).to be_a(Time)
      expect(value["dt"].utc_offset).to eq(0)
      expect(value["dt"]).to eq(Time.utc(2024, 1, 2, 3, 4, 5))
      expect(value["lt"]).to eq("03:04:05")
    end

    it "defaults to TOML 1.1 and selects TOML 1.0 with strict:" do
      # Omitted seconds in a local time is a TOML 1.1 extension.
      expect(Moxml::TOML.parse("a = 07:32\n")).to eq("a" => "07:32:00")

      expect { Moxml::TOML.parse("a = 07:32\n", strict: strict_10) }
        .to raise_error(Moxml::FormatParseError) { |error|
          expect(error.format).to eq(:toml)
          expect(error.line).to eq(1)
          expect(error.column).to eq(5)
          expect(error.offset).to eq(4)
        }
      expect { Moxml::TOML.document("a = 07:32\n", strict: strict_10) }
        .to raise_error(Moxml::FormatParseError)
    end
  end

  describe ".serialize" do
    it "round-trips a parsed document" do
      value = Moxml::TOML.parse(source)
      dumped = Moxml::TOML.serialize(value)

      expect(dumped).to be_a(String)
      expect(Moxml::TOML.parse(dumped)).to eq(value)
    end

    it "raises FormatSerializationError for a non-table root" do
      expect { Moxml::TOML.serialize([1, 2]) }
        .to raise_error(Moxml::FormatSerializationError) { |error|
          expect(error.format).to eq(:toml)
        }
    end
  end

  describe ".serialize_json" do
    it "emits natural JSON with RFC 3339 datetimes" do
      value = Moxml::TOML.parse(
        "a = 1\nok = true\nd = 2024-01-02T03:04:05Z\n",
      )
      out = Moxml::TOML.serialize_json(value)

      expect(Moxml::JSON.parse(out)).to eq(
        "a" => 1, "ok" => true, "d" => "2024-01-02T03:04:05Z",
      )
    end
  end

  describe ".document" do
    it "exposes the value, canonical TOML and natural JSON" do
      doc = Moxml::TOML.document("a = 1\n# note\n[t]\nx = true\n")

      expect(doc).to be_a(Moxml::TOML::Document)
      expect(doc.value).to eq("a" => 1, "t" => { "x" => true })
      expect(doc.dump).to eq("a = 1\n[t]\nx = true\n")
      expect(doc.dump_json).to eq('{"a":1,"t":{"x":true}}')
      expect(Moxml::TOML::Document.parse("a = 1\n").value).to eq("a" => 1)
    end
  end

  describe "retained document model (moxml#1002)" do
    let(:doc_source) do
      "# c\nmsg = \"hi\"\n[server]\nport = 8080\n[[items]]\nname = 'a'\n"
    end

    it "reads values by path through get" do
      doc = Moxml::TOML.document(doc_source)

      expect(doc.get("msg")).to eq("hi")
      expect(doc.get("server.port")).to eq(8080)
      expect(doc.get("items.0.name")).to eq("a")
      expect(doc.get("missing")).to be_nil
    end

    it "exposes every statement span in document order" do
      doc = Moxml::TOML.document(doc_source)
      spans = doc.sourcemap

      expect(spans).to all(be_a(Moxml::TOML::Span))
      expect(spans.map(&:kind))
        .to eq(%i[comment keyvalue table keyvalue table_array keyvalue])
      expect(spans.map(&:key))
        .to eq([nil, "msg", "server", "port", "items", "name"])
    end

    it "locates a statement's bytes, key, value and position" do
      doc = Moxml::TOML.document(doc_source)
      spans = doc.sourcemap
      msg = spans[1]

      expect(doc_source.byteslice(msg.offset, msg.length))
        .to eq("msg = \"hi\"")
      expect(msg.line).to eq(2)
      expect(msg.column).to eq(1)
      expect(msg.keyvalue?).to be(true)
      expect(doc_source.byteslice(msg.key_offset, msg.key_length)).to eq("msg")
      expect(doc_source.byteslice(msg.value_offset, msg.value_length))
        .to eq('"hi"')
      expect(msg.end_offset).to eq(msg.offset + msg.length)
      expect(spans[0].keyvalue?).to be(false)
    end

    it "locates the value span of a path" do
      doc = Moxml::TOML.document(doc_source)
      span = doc.span("server.port")

      expect(doc_source.byteslice(span[:offset], span[:length])).to eq("8080")
      expect(doc.span("missing")).to be_nil
    end

    it "emits canonical and format-preserving bytes" do
      doc = Moxml::TOML.document(doc_source)

      expect(doc.dump_preserving).to eq(doc_source)
      expect(doc.dump)
        .to eq("msg = 'hi'\n[server]\nport = 8080\n[[items]]\nname = 'a'\n")
    end

    it "gives Span value semantics" do
      span = Moxml::TOML.document("a = 1\n").sourcemap.first
      other = Moxml::TOML.document("a = 1\n").sourcemap.first

      expect(span).to eq(other)
      expect(span.hash).to eq(other.hash)
      expect(span.to_h).to include(
        kind: :keyvalue, offset: 0, length: 5, line: 1, column: 1,
        key: "a", key_offset: 0, key_length: 1,
        value_offset: 4, value_length: 1
      )
    end
  end

  describe "parse errors" do
    it "maps invalid TOML to FormatParseError with line/column/offset" do
      expect { Moxml::TOML.parse("a = 1\na = 2\n") }
        .to raise_error(Moxml::FormatParseError) { |error|
          expect(error).to be_a(Moxml::ParseError)
          expect(error.format).to eq(:toml)
          expect(error.line).to eq(2)
          expect(error.column).to eq(6)
          expect(error.offset).to eq(11)
          expect(error.to_s).to include("Hint: Check TOML syntax")
        }
    end

    it "reports the failing construct's position" do
      expect { Moxml::TOML.parse("a = \n") }
        .to raise_error(Moxml::FormatParseError) { |error|
          expect(error.line).to eq(1)
          expect(error.column).to eq(5)
          expect(error.offset).to eq(4)
        }
    end
  end

  describe "input coercion" do
    it "rejects input that is neither String nor IO" do
      expect { Moxml::TOML.parse(123) }
        .to raise_error(ArgumentError, /String or IO/)
    end
  end
end
