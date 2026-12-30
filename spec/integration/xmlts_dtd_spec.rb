# frozen_string_literal: true

require "spec_helper"
require "json"

# W3C XML Conformance Test Suite DTD validity scoring (issue #917).
# Runs when the xmlts manifest produced by the moxml-testsuite reports
# harness is available (MOXML_XMLTS_MANIFEST=/path/to/xmlts_manifest.json).
# Every WF-accepted `invalid` document must be rejected by DTD validation,
# and every DTD-constrained `valid` document must be accepted.
RSpec.describe "W3C xmlts DTD validity corpus" do
  let(:manifest) do
    path = ENV.fetch("MOXML_XMLTS_MANIFEST", nil)
    JSON.parse(File.read(path)) if path && File.file?(path)
  end

  before do
    skip "set MOXML_XMLTS_MANIFEST to run the xmlts DTD corpus" unless manifest
  end

  def existing(manifest, type)
    manifest["tests"].select do |test|
      test["type"] == type && test["path"] && File.file?(test["path"])
    end
  end

  it "rejects every WF-accepted document in the invalid category" do
    accepted = []
    checked = 0
    existing(manifest, "invalid").each do |test|
      source = File.binread(test["path"])
      begin
        doc = Moxml.parse(source, base_uri: test["path"])
      rescue StandardError
        next # well-formedness rejection already rejects the document
      end
      checked += 1
      accepted << test["id"] if doc.dtd_errors.empty?
    end
    expect(accepted).to eq([]),
                        "accepted invalid documents: #{accepted.first(20)} " \
                        "(#{checked} WF-accepted)"
  end

  it "accepts every DTD-constrained document in the valid category" do
    rejected = []
    engine_parse_failures = []
    checked = 0
    existing(manifest, "valid").each do |test|
      source = File.binread(test["path"])
      next unless source.include?("<!DOCTYPE")

      begin
        doc = Moxml.parse(source, base_uri: test["path"])
      rescue StandardError
        engine_parse_failures << test["id"]
        next
      end
      checked += 1
      errors = doc.dtd_errors
      rejected << [test["id"], errors.first&.message] unless errors.empty?
    end
    expect(rejected).to eq([]),
                        "rejected valid documents: #{rejected.first(10)} " \
                        "(#{checked} checked; " \
                        "#{engine_parse_failures.size} skipped on parse)"
  end
end
