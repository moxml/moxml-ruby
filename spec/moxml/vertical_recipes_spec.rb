# frozen_string_literal: true

require "spec_helper"
require "json"

# Exercises every vertical recipe in examples/verticals/recipes.json:
# EN 16931 UBL/CII, Factur-X 1.10, XRechnung 3.0.2, XBRL 2.1,
# NISO STS 1.2, JATS 1.4, TEI P5 and the OOXML/ODF/EPUB
# canonicalization examples.
RSpec.describe "vertical recipes" do
  before(:all) do # rubocop:disable RSpec/BeforeAfterAll -- the recipes script defines constants once
    load File.expand_path("../../examples/verticals/run.rb", __dir__)
  end

  it "pins valid, invalid, and canonicalization expectations for every recipe" do
    results = VerticalRecipes.run
    expect(results).not_to be_empty
    failures = results.reject { |result| result["ok"] }
    details = failures.map { |failure| "#{failure['id']}: #{failure['detail']}" }
    expect(failures).to be_empty, details.join("\n")
    ids = results.map { |result| result["id"] }
    expect(ids).to include(
      "en16931-ubl-valid",
      "en16931-ubl-invalid-BR-52",
      "en16931-cii-valid",
      "factur-x-1.10-valid",
      "xrechnung-3.0-ubl-valid",
      "xrechnung-3.0-ubl-invalid-BR-DE-15",
      "xbrl-2.1-instance",
      "xbrl-2.1-linkbase-xpath",
      "niso-sts-1.2-minimal",
      "jats-1.4-article",
      "tei-p5-document",
      "ooxml-document-canonicalize",
      "odf-content-canonicalize",
      "epub-package-canonicalize",
    )
  end

  it "ships provenance and license notices with the vendored schemas" do
    base = File.expand_path("../../examples/verticals", __dir__)
    provenance = File.read(File.join(base, "schemas/PROVENANCE.md"))
    %w[EN16931 UBL Factur-X XRechnung XBRL NISO\ STS JATS TEI].each do |name|
      expect(provenance).to include(name)
    end
    expect(File).to exist(File.join(base, "schemas/en16931/LICENSE.txt"))
    expect(File).to exist(File.join(base, "schemas/factur-x-1.10/LICENSE"))
    expect(File).to exist(File.join(base, "schemas/xrechnung/LICENSE"))
  end
end
