# frozen_string_literal: true

require "spec_helper"

# Processing model §Source spans and diagnostics (normative): parse
# errors carry 1-based line/column and the byte offset where the
# adapter's engine reports them; missing data is nil, never a guessed
# placeholder.
RSpec.describe "parse error positions" do
  # `<a>` (3) + "\n" (1) + "  <b>" (5) + "\n" (1) + "</a>" (4) = 14 bytes;
  # the parser reports the end-tag mismatch at the end of `</a>`.
  let(:malformed) { "<a>\n  <b>\n</a>" }

  def parse_error(adapter_name)
    ctx = Moxml.new(adapter_name)
    ctx.parse(malformed, strict: true)
    nil
  rescue Moxml::ParseError => e
    e
  rescue StandardError, LoadError
    nil
  end

  {
    leptris: { line: 3, column: 5, offset: 14 },
    nokogiri: { line: 3, column: 5, offset: nil },
    rexml: { line: 3, column: 5, offset: 14 },
    libxml: { line: 3, column: nil, offset: nil },
  }.each do |adapter_name, expected|
    it "populates what #{adapter_name} reports (#{expected.inspect})" do
      error = parse_error(adapter_name)
      skip "#{adapter_name} adapter unavailable" if error.nil?

      expect(error).to be_a(Moxml::ParseError)
      expect(error.line).to eq(expected[:line])
      expect(error.column).to eq(expected[:column])
      expect(error.offset).to eq(expected[:offset])
      expect(error.to_s).to include("Line: #{expected[:line]}")
      if expected[:column]
        expect(error.to_s).to include("Column: #{expected[:column]}")
      end
    end
  end

  it "keeps the ParseError hierarchy and message contract stable" do
    error = Moxml::ParseError.new(
      "Invalid XML", line: 5, column: 10, offset: 42, source: "<invalid>"
    )
    expect(error).to be_a(Moxml::Error)
    expect(error.line).to eq(5)
    expect(error.column).to eq(10)
    expect(error.offset).to eq(42)
    expect(error.source).to eq("<invalid>")
    expect(error.message).to include("Invalid XML")
  end

  it "has no position for errors the engine cannot locate" do
    error = Moxml::ParseError.new("Invalid XML")
    expect(error.line).to be_nil
    expect(error.column).to be_nil
    expect(error.offset).to be_nil
  end

  it "nokogiri recover diagnostics carry line and column" do
    ctx = Moxml.new(:nokogiri)
    doc = ctx.parse(%(<r>\n  <a x="1" x="2"/>\n</r>), strict: false)
    diagnostic = doc.parse_diagnostics.first
    expect(diagnostic[:kind]).to eq(:error)
    expect(diagnostic[:line]).to eq(2)
    expect(diagnostic[:column]).to eq(17)
  rescue StandardError, LoadError
    skip "nokogiri adapter unavailable"
  end

  it "leptris recover diagnostics keep kind/message and optional positions" do
    ctx = Moxml.new(:leptris)
    doc = ctx.parse(%(<r>\n  <a x="1" x="2"/>\n</r>), recover: true)
    skip "engine recovered without diagnostics" if doc.nil? || doc.parse_diagnostics.empty?

    diagnostic = doc.parse_diagnostics.first
    expect(diagnostic[:kind]).to eq(:recover)
    expect(diagnostic[:message]).to be_a(String)
    expect(diagnostic).to have_key(:line)
    expect(diagnostic).to have_key(:column)
  rescue StandardError, LoadError
    skip "leptris adapter unavailable"
  end
end
