# frozen_string_literal: true

require "spec_helper"
require "precono"

# Processing model §Source spans and diagnostics (normative): error
# and diagnostic classes map to declared Precono codes; diagnostics
# built from errors carry their 1-based line/column location.
RSpec.describe "diagnostic codes for errors" do
  it "declares the parse and validation codes in the profile" do
    codes = Moxml.precono_profile["codes"]
    expect(codes.keys).to include(
      "MOXML_PARSE_ERROR",
      "MOXML_PARSE_DIAGNOSTIC",
      "MOXML_VALIDATION_ERROR",
    )
    expect(codes["MOXML_PARSE_ERROR"]["default_severity"]).to eq("error")
    expect(codes["MOXML_VALIDATION_ERROR"]["default_severity"]).to eq("error")
    expect(Precono.validate_profile(Moxml.precono_profile)).to be_empty
  end

  it "maps error classes to their declared codes" do
    parse_error = Moxml::ParseError.new("bad")
    validation = Moxml::ValidationError.new("bad")
    xsd_error = Moxml::XSD::ValidationError.new(message: "bad", line: 2)
    expect(Moxml::Diagnostics.error_code(parse_error)).to eq("MOXML_PARSE_ERROR")
    expect(Moxml::Diagnostics.error_code(validation)).to eq("MOXML_VALIDATION_ERROR")
    expect(Moxml::Diagnostics.error_code(xsd_error)).to eq("MOXML_VALIDATION_ERROR")
    expect(Moxml::Diagnostics.error_code(Moxml::XPathError.new("bad"))).to be_nil
  end

  it "builds a valid diagnostic with a line/column location for a ParseError" do
    error = Moxml::ParseError.new("bad XML", line: 3, column: 5, offset: 14)
    diagnostic = Moxml::Diagnostics.error_diagnostic(error, adapter: :leptris)
    expect(diagnostic).to be_a(Precono::Diagnostic)
    expect(diagnostic.code).to eq("MOXML_PARSE_ERROR")
    expect(diagnostic.severity).to eq("error")
    expect(diagnostic.message).to include("bad XML")
    expect(diagnostic.metadata).to eq({ "moxml.adapter" => "leptris" })
    range = diagnostic.location.to_h["range"]
    expect(range["start"]).to eq({ "line" => 3, "column" => 5 })
    expect(range["end"]).to eq({ "line" => 3, "column" => 5 })
    expect(
      Precono.validate_with_registry(
        "diagnostic", diagnostic.to_h, [Moxml.precono_profile]
      ),
    ).to be_empty
  end

  it "omits the location when the error has no line" do
    diagnostic = Moxml::Diagnostics.error_diagnostic(
      Moxml::ParseError.new("bad XML"),
    )
    expect(diagnostic.location).to be_nil
    expect(diagnostic.metadata).to be_nil
  end

  it "carries an XSD finding's line/column as the location" do
    error = Moxml::XSD::ValidationError.new(message: "bad", line: 4, column: 2)
    diagnostic = Moxml::Diagnostics.error_diagnostic(error)
    expect(diagnostic.code).to eq("MOXML_VALIDATION_ERROR")
    expect(diagnostic.location.to_h["range"]["start"])
      .to eq({ "line" => 4, "column" => 2 })
  end

  it "refuses an error class with no declared code" do
    expect do
      Moxml::Diagnostics.error_diagnostic(Moxml::XPathError.new("bad"))
    end.to raise_error(ArgumentError, /no declared moxml diagnostic code/)
  end

  it "builds parse diagnostics with MOXML_PARSE_DIAGNOSTIC and location" do
    diagnostic = Moxml::Diagnostics.parse_diagnostic(
      { kind: :error, message: "Attribute x redefined", line: 2, column: 17 },
      adapter: :nokogiri,
    )
    expect(diagnostic.code).to eq("MOXML_PARSE_DIAGNOSTIC")
    expect(diagnostic.severity).to eq("warning")
    expect(diagnostic.location.to_h["range"]["start"])
      .to eq({ "line" => 2, "column" => 17 })
    expect(diagnostic.metadata).to eq({ "moxml.adapter" => "nokogiri" })
  end
end
