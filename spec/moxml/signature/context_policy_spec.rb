# frozen_string_literal: true

require "spec_helper"
require "moxml/signature"
require "json"

RSpec.describe Moxml::Signature::ContextPolicy do
  let(:fixtures_dir) { File.expand_path("../../fixtures/or13_rfc9231bis", __dir__) }
  let(:ctx) { Moxml.new(:nokogiri) }
  let(:cases) do
    JSON.parse(File.read(File.join(fixtures_dir, "contexts.json")))["vectors"]
  end

  it "matches all 18 OR13 SignatureContext policy cases" do
    expect(cases.size).to eq(18)
    failures = []
    cases.each do |test_case|
      document = ctx.parse(test_case["xml"])
      method = document.root
      app = if test_case["application_context_hex"].nil?
              nil
            else
              [test_case["application_context_hex"]].pack("H*")
            end
      bytes, error = described_class.resolve_element(
        method, algorithm: method["Algorithm"], application_context: app
      )
      valid = error.nil?
      expected_valid = test_case["valid"]
      expected_context = [test_case["expected_context_hex"]].pack("H*")
      ok = valid == expected_valid &&
        (!valid || bytes == expected_context)
      failures << [test_case["id"], error, valid, expected_valid, bytes] unless ok
    end
    expect(failures).to eq([])
  end

  it "rejects non-XML whitespace in the base64 payload" do
    document = ctx.parse(
      '<ds:SignatureMethod xmlns:ds="http://www.w3.org/2000/09/xmldsig#" ' \
      'xmlns:more="http://www.w3.org/2026/08/xmldsig-more#" ' \
      'Algorithm="http://www.w3.org/2026/08/xmldsig-more#ml-dsa-65">' \
      "<more:SignatureContext>AA\u00a0==</more:SignatureContext>" \
      "</ds:SignatureMethod>",
    )
    bytes, error = described_class.resolve_element(document.root)
    expect(bytes).to be_nil
    expect(error).to include("non-XML whitespace")
  end

  it "distinguishes absent, explicit empty and non-empty contexts on the wire" do
    alg = "http://www.w3.org/2026/08/xmldsig-more#ml-dsa-65"
    method = Moxml::Signature::Model::AlgorithmMethod.new(
      algorithm: alg, parameters: { signature_context: "".b },
    )
    signature = Moxml::Signature::Model::Signature.new(
      id: nil,
      signed_info: Moxml::Signature::Model::SignedInfo.new(
        canonicalization_method: Moxml::Signature::Model::AlgorithmMethod.new(
          algorithm: "http://www.w3.org/2001/10/xml-exc-c14n#",
        ),
        signature_method: method,
        references: [],
      ),
      signature_value: nil,
      key_info: nil,
      objects: [],
    )
    xml = Moxml::Signature::Serializer.new(context: ctx).serialize(signature).to_xml
    expect(xml).to include("SignatureContext")
    expect(xml).to include("http://www.w3.org/2026/08/xmldsig-more#")
    document = ctx.parse(xml)
    method_el = document.at_xpath(
      "//ds:SignatureMethod", "ds" => Moxml::Signature::DSIG_NS
    )
    extraction = described_class.parse_method_element(method_el)
    expect(extraction.present).to be(true)
    expect(extraction.bytes).to eq("".b)
    expect(extraction.error).to be_nil
  end
end
