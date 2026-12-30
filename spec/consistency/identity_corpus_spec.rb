# frozen_string_literal: true

require "digest"
require "json"
require "spec_helper"

module IdentityCorpusResults
  @results = {}

  class << self
    attr_reader :results

    def record(family, failures)
      @results[family] = failures.empty? ? "pass" : "fail"
      write
    end

    private

    def write
      out = ENV.fetch("IDENTITY_RESULTS", nil)
      return unless out

      File.write(out, JSON.pretty_generate({ "ruby" => @results }))
    end
  end
end

RSpec.describe "identity corpus (moxml#878)" do
  let(:corpus_path) do
    ENV.fetch(
      "IDENTITY_CORPUS",
      File.expand_path("../../conformance/identity-corpus.json", __dir__),
    )
  end
  let(:corpus) { JSON.parse(File.read(corpus_path)) }
  let(:roundtrip_rows) { corpus.dig("cases", "roundtrip") || [] }
  let(:xpath_rows) { corpus.dig("cases", "xpath") || [] }
  let(:c14n_rows) { corpus.dig("cases", "c14n") || [] }
  let(:error_rows) { corpus.dig("cases", "error_taxonomy") || [] }
  let(:entity_rows) { corpus.dig("cases", "entity_namespace") || [] }
  let(:html5_rows) { corpus.dig("cases", "html5") || [] }
  let(:xsd_rows) { corpus.dig("cases", "xsd") || [] }
  let(:relaxng_rows) { corpus.dig("cases", "relaxng") || [] }
  let(:xslt_rows) { corpus.dig("cases", "xslt") || [] }
  let(:streaming_rows) { corpus.dig("cases", "streaming_c14n") || [] }

  def xpath_answer(value)
    case value
    when Moxml::NodeSet
      {
        "type" => "nodeset",
        "nodes" => value.map do |node|
          {
            "path" => Moxml::IdentityCases.node_path(node),
            "kind" => Moxml::IdentityCases.node_kind(node),
            "value" => Moxml::IdentityCases.node_value(node),
          }
        end,
      }
    when true, false
      { "type" => "boolean", "value" => value }
    when Numeric
      normalized = value == value.to_i ? value.to_i : value
      { "type" => "number", "value" => normalized }
    when String
      { "type" => "string", "value" => value }
    end
  end

  it "carries the schema version and declared families" do
    expect(corpus["schema"]).to eq(Moxml::IdentityCases::SCHEMA)
    expect(corpus["generator"]).to match(/\Amoxml \S+\z/)
    families = corpus["cases"].keys
    expect(families - Moxml::IdentityCases::FAMILIES).to be_empty
    core = %w[roundtrip xpath c14n error_taxonomy entity_namespace]
    (core + (families - core)).each do |family|
      expect(corpus.dig("cases", family)).not_to be_empty, family
    end
  end

  it "matches the generator's current export (case-level)" do
    generated = JSON.parse(JSON.generate(Moxml::IdentityCases.build))
    expect(corpus["cases"].keys - generated["cases"].keys).to be_empty
    corpus["cases"].each do |family, rows|
      expect(JSON.generate(rows))
        .to eq(JSON.generate(generated["cases"][family])), family
    end
  end

  it "round-trips every document to the committed bytes" do
    failures = []
    roundtrip_rows.each do |row|
      got = Moxml.new.parse(row["input"]).root.to_xml(indent: 0)
      unless got == row["output"]
        failures << "#{row['id']}: got #{got.inspect}, " \
                    "want #{row['output'].inspect}"
      end
    rescue StandardError => e
      failures << "#{row['id']}: errored #{e.class}: #{e.message.lines.first}"
    end
    IdentityCorpusResults.record("roundtrip", failures)
    expect(failures).to be_empty, "roundtrip failures:\n#{failures.join("\n")}"
  end

  it "answers every XPath evaluation as the committed result" do
    failures = []
    xpath_rows.each do |row|
      doc = Moxml.new.parse(row["xml"])
      got = xpath_answer(doc.xpath(row["expression"]))
      unless got == row["result"]
        failures << "#{row['id']}: got #{got.inspect}, " \
                    "want #{row['result'].inspect}"
      end
    rescue StandardError => e
      failures << "#{row['id']}: errored #{e.class}: #{e.message.lines.first}"
    end
    IdentityCorpusResults.record("xpath", failures)
    expect(failures).to be_empty, "xpath failures:\n#{failures.join("\n")}"
  end

  it "canonicalizes and digests every row byte-identically" do
    failures = []
    c14n_rows.each do |row|
      doc = Moxml.new.parse(row["input"])
      canonical = Moxml::C14n.canonicalize(
        doc, with_comments: row["with_comments"]
      )
      if canonical != row["canonical"]
        failures << "#{row['id']}: canonical got #{canonical.inspect}, " \
                    "want #{row['canonical'].inspect}"
      end
      digest = Digest::SHA256.hexdigest(canonical)
      unless digest == row["digest"]
        failures << "#{row['id']}: digest got #{digest.inspect}, " \
                    "want #{row['digest'].inspect}"
      end
    rescue StandardError => e
      failures << "#{row['id']}: errored #{e.class}: #{e.message.lines.first}"
    end
    IdentityCorpusResults.record("c14n", failures)
    expect(failures).to be_empty, "c14n failures:\n#{failures.join("\n")}"
  end

  it "maps every malformed input to the committed model code" do
    failures = []
    error_rows.each do |row|
      Moxml.new.parse(row["input"])
      failures << "#{row['id']}: parsed without error, " \
                  "want code #{row['code']}"
    rescue Moxml::ParseError => e
      got = Moxml::IdentityCases.error_code(e.message)
      unless got == row["code"]
        failures << "#{row['id']}: got code #{got}, " \
                    "want #{row['code']} (#{e.message.lines.first})"
      end
    end
    IdentityCorpusResults.record("error_taxonomy", failures)
    expect(failures).to be_empty,
                        "error_taxonomy failures:\n#{failures.join("\n")}"
  end

  it "resolves namespaces and expands entities to the committed observations" do
    failures = []
    entity_rows.each do |row|
      observation = Moxml::IdentityCases.observe(
        Moxml.new.parse(row["xml"]),
      )
      if observation["elements"] != row["elements"]
        failures << "#{row['id']}: elements got " \
                    "#{observation['elements'].inspect}, " \
                    "want #{row['elements'].inspect}"
      end
      unless observation["attributes"] == row["attributes"]
        failures << "#{row['id']}: attributes got " \
                    "#{observation['attributes'].inspect}, " \
                    "want #{row['attributes'].inspect}"
      end
    rescue StandardError => e
      failures << "#{row['id']}: errored #{e.class}: #{e.message.lines.first}"
    end
    IdentityCorpusResults.record("entity_namespace", failures)
    expect(failures).to be_empty,
                        "entity_namespace failures:\n#{failures.join("\n")}"
  end

  it "parses and serializes every HTML5 row to the committed bytes" do
    rows = html5_rows
    skip "corpus does not carry the HTML5 family" if rows.empty?

    failures = []
    rows.each do |row|
      got = Moxml.new(:leptris).parse_html(row["input"]).to_html
      unless got == row["output"]
        failures << "#{row['id']}: got #{got.inspect}, " \
                    "want #{row['output'].inspect}"
      end
    rescue StandardError => e
      failures << "#{row['id']}: errored #{e.class}: #{e.message.lines.first}"
    end
    IdentityCorpusResults.record("html5", failures)
    expect(failures).to be_empty, "html5 failures:\n#{failures.join("\n")}"
  end

  it "answers every XSD verdict as the committed result" do
    rows = xsd_rows
    skip "corpus does not carry the XSD family" if rows.empty?

    failures = []
    rows.each do |row|
      schema = Moxml.new(:leptris).xsd(row["schema"])
      got = schema.valid?(Moxml.new(:leptris).parse(row["xml"]))
      unless got == row["valid"]
        failures << "#{row['id']}: valid got #{got.inspect}, " \
                    "want #{row['valid'].inspect}"
      end
    rescue StandardError => e
      failures << "#{row['id']}: errored #{e.class}: #{e.message.lines.first}"
    end
    IdentityCorpusResults.record("xsd", failures)
    expect(failures).to be_empty, "xsd failures:\n#{failures.join("\n")}"
  end

  it "answers every RELAX NG verdict as the committed result" do
    rows = relaxng_rows
    skip "corpus does not carry the RELAX NG family" if rows.empty?

    failures = []
    rows.each do |row|
      schema = Moxml.new(:leptris).relaxng(row["schema"])
      got = schema.valid?(Moxml.new(:leptris).parse(row["xml"]))
      unless got == row["valid"]
        failures << "#{row['id']}: valid got #{got.inspect}, " \
                    "want #{row['valid'].inspect}"
      end
    rescue StandardError => e
      failures << "#{row['id']}: errored #{e.class}: #{e.message.lines.first}"
    end
    IdentityCorpusResults.record("relaxng", failures)
    expect(failures).to be_empty, "relaxng failures:\n#{failures.join("\n")}"
  end

  it "transforms every XSLT row to the committed output" do
    rows = xslt_rows
    skip "corpus does not carry the XSLT family" if rows.empty?

    failures = []
    rows.each do |row|
      sheet = Moxml.new(:leptris).xslt(row["stylesheet"])
      got = sheet.apply_to_string(Moxml.new(:leptris).parse(row["xml"]))
      unless got == row["output"]
        failures << "#{row['id']}: got #{got.inspect}, " \
                    "want #{row['output'].inspect}"
      end
    rescue StandardError => e
      failures << "#{row['id']}: errored #{e.class}: #{e.message.lines.first}"
    end
    IdentityCorpusResults.record("xslt", failures)
    expect(failures).to be_empty, "xslt failures:\n#{failures.join("\n")}"
  end

  it "streams canonicalization and digest as the committed bytes" do
    rows = streaming_rows
    skip "corpus does not carry the streaming_c14n family" if rows.empty?

    failures = []
    rows.each do |row|
      with_comments = row["with_comments"]
      canonical = Moxml::Streaming.canonicalize(
        row["input"], with_comments: with_comments, adapter: :leptris
      )
      unless canonical == row["canonical"]
        failures << "#{row['id']}: canonical got #{canonical.inspect}, " \
                    "want #{row['canonical'].inspect}"
      end
      digest = Moxml::Streaming.digest(
        row["input"], with_comments: with_comments, adapter: :leptris
      )
      unless digest == row["digest"]
        failures << "#{row['id']}: digest got #{digest.inspect}, " \
                    "want #{row['digest'].inspect}"
      end
    rescue StandardError => e
      failures << "#{row['id']}: errored #{e.class}: #{e.message.lines.first}"
    end
    IdentityCorpusResults.record("streaming_c14n", failures)
    expect(failures).to be_empty,
                        "streaming_c14n failures:\n#{failures.join("\n")}"
  end

end
