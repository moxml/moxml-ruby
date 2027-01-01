# frozen_string_literal: true

# Processing model §Data format faces (JSON, YAML, TOML) (normative): pinned here.

require "spec_helper"

# The data-format faces commit one answer per model question — the
# strict JSON modes (duplicate keys, raw lexemes, non-finite
# serialization), the YAML 1.2 document model (tags, anchors,
# aliases, merge-key preservation, depth limit), the TOML 1.1
# document model (tables, arrays of tables, datetimes, statement
# spans) and the error taxonomy. These pins are engine-independent:
# the faces are their own layer over yeptris/teptris, so this suite
# runs no adapter.
RSpec.describe "data format faces (moxml#1002)" do
  describe "JSON strict modes" do
    it "commits duplicate-key rejection with reason :duplicate_key" do
      expect { Moxml::JSON.parse('{"a": 1, "a": 2}', strict: true) }
        .to raise_error(Moxml::FormatParseError) { |error|
          expect(error.format).to eq(:json)
          expect(error.reason).to eq(:duplicate_key)
        }
    end

    it "commits last-value-wins under allow_duplicate_key" do
      expect(
        Moxml::JSON.parse('{"a": 1, "a": 2}', allow_duplicate_key: true),
      ).to eq("a" => 2)
    end

    it "commits the token model: raw lexeme, byte span, decoded value" do
      tokens = Moxml::JSON.tokenize('{"n": 1.50e2, "s": "a\\nb"}')

      expect(tokens.map(&:kind)).to eq(
        %i[document object_start string float string string object_end],
      )
      expect(tokens[3].to_h).to eq(
        kind: :float, offset: 6, length: 6, raw: "1.50e2", value: 150.0,
      )
      expect(tokens[5].raw).to eq("a\\nb")
      expect(tokens[5].value).to eq("a\nb")
    end

    it "commits the non-finite serialization policy" do
      expect { Moxml::JSON.serialize({ "x" => [Float::NAN] }) }
        .to raise_error(Moxml::FormatSerializationError) { |error|
          expect(error.format).to eq(:json)
          expect(error.path).to eq("$.x[0]")
        }
      expect(Moxml::JSON.serialize({ "x" => Float::INFINITY },
                                   non_finite: :null))
        .to eq('{"x":null}')
    end

    it "commits JSON Lines as a named engine-blocked capability" do
      expect(Moxml::Formats.capabilities[:json_lines]).to be(false)
      expect { Moxml::JSON.parse_lines("1\n2\n") }
        .to raise_error(Moxml::NotImplementedError) { |error|
          expect(error.feature).to eq(:json_lines)
          expect(error.message).to include("leptris/yeptris#2032")
        }
    end
  end

  describe "YAML document model" do
    let(:source) do
      "base: &b\n  x: 1\nmerged:\n  <<: *b\n  y: 3\ntext: 'q'\n"
    end

    it "commits the core-schema values and the 1.2 merge-key reading" do
      value = Moxml::YAML.parse(source)

      expect(value).to eq(
        "base" => { "x" => 1 },
        "merged" => { "<<" => { "x" => 1 }, "y" => 3 },
        "text" => "q",
      )
      expect(value["base"]).to equal(value["merged"]["<<"])
    end

    it "commits the node model: tags, anchors, styles and alias targets" do
      doc = Moxml::YAML.document(source)
      root = doc.root
      base_value = root.pairs[0][1]
      merge_value = root.pairs[1][1].pairs[0][1]

      expect(root.kind).to eq(:mapping)
      expect(base_value.anchor).to eq("b")
      expect(root.pairs[2][1].style).to eq(:single_quoted)
      expect(merge_value.kind).to eq(:alias)
      expect(merge_value.alias_target.anchor).to eq("b")
      expect(merge_value.alias_target.kind).to eq(:mapping)
    ensure
      doc&.free
    end

    it "commits multi-document streams in order" do
      expect(Moxml::YAML.parse_stream("---\na: 1\n---\n- x\n---\nnull\n"))
        .to eq([{ "a" => 1 }, ["x"], nil])
      expect(Moxml::YAML.parse_stream("# only a comment\n")).to eq([])
    end

    it "commits the depth limit as reason :depth_limit" do
      nested = "a: #{'[' * 10}#{']' * 10}"

      expect { Moxml::YAML.parse(nested, max_depth: 3) }
        .to raise_error(Moxml::FormatParseError) { |error|
          expect(error.reason).to eq(:depth_limit)
        }
    end
  end

  describe "TOML document model" do
    let(:source) do
      "title = \"T\"\n[server]\nport = 8080\nd = 2024-01-02\n[[items]]\nn = 1\n"
    end

    it "commits the 1.1 value model: tables, arrays of tables, datetimes" do
      value = Moxml::TOML.parse(source)

      expect(value["title"]).to eq("T")
      expect(value["server"]["port"]).to eq(8080)
      expect(value["server"]["d"]).to eq(Date.new(2024, 1, 2))
      expect(value["items"]).to eq([{ "n" => 1 }])
    end

    it "commits TOML 1.0 strict mode as the grammar selector" do
      strict_10 = :toml_1_0 # rubocop:disable Naming/VariableNumber
      expect(Moxml::TOML.parse("a = 07:32\n")).to eq("a" => "07:32:00")
      expect { Moxml::TOML.parse("a = 07:32\n", strict: strict_10) }
        .to raise_error(Moxml::FormatParseError) { |error|
          expect(error.format).to eq(:toml)
        }
    end

    it "commits statement spans and path lookup" do
      doc = Moxml::TOML.document(source)
      keyvalue = doc.sourcemap.find { |span| span.key == "port" }

      expect(keyvalue.kind).to eq(:keyvalue)
      expect(source.byteslice(keyvalue.offset, keyvalue.length))
        .to eq("port = 8080")
      expect(source.byteslice(keyvalue.value_offset, keyvalue.value_length))
        .to eq("8080")
      expect(doc.span("server.port")).to eq(offset: 28, length: 4)
      expect(doc.get("items.0.n")).to eq(1)
      expect(doc.dump_preserving).to eq(source)
    end
  end

  describe "error taxonomy" do
    it "names the format and reason on every parse failure" do
      cases = {
        ["{", :json] => :syntax,
        ["a: [1, 2\n", :yaml] => :syntax,
        ["a = \n", :toml] => :syntax,
      }
      cases.each do |(source, format), reason|
        parser = {
          json: Moxml::JSON, yaml: Moxml::YAML, toml: Moxml::TOML
        }.fetch(format)
        expect { parser.parse(source) }
          .to raise_error(Moxml::FormatParseError) { |error|
            expect(error.format).to eq(format)
            expect(error.reason).to eq(reason)
          }
      end
    end

    it "classifies ill-formed UTF-8 as :invalid_utf8" do
      expect { Moxml::JSON.parse("{\"a\": \"\xFF\"}".b) }
        .to raise_error(Moxml::FormatParseError) { |error|
          expect(error.reason).to eq(:invalid_utf8)
        }
    end
  end

  describe "capability report" do
    it "commits the format-face capability names" do
      caps = Moxml::Formats.capabilities

      expect(caps.keys).to eq(%i[yaml json toml json_lines cbor jsonld rdf])
      expect(caps).to be_frozen
    end
  end
end
