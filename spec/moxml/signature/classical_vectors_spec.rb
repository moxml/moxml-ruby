# frozen_string_literal: true

require "spec_helper"
require "moxml/signature"
require "openssl"
require "json"

RSpec.describe "OR13 classical XML Signature controls and wrapping mitigations" do
  let(:fixtures_dir) { File.expand_path("../../fixtures/or13_rfc9231bis", __dir__) }
  let(:ctx) { Moxml.new(:nokogiri) }
  let(:vectors) do
    JSON.parse(File.read(File.join(fixtures_dir, "xml-signatures.json")))["vectors"]
  end
  let(:controls) do
    JSON.parse(File.read(File.join(fixtures_dir, "harness-controls.json")))["controls"]
  end

  it "verifies all 24 OR13 classical XML signatures (RSA, RSA-PSS/SHA-3, ECDSA)" do
    expect(vectors.size).to eq(24)
    failures = []
    vectors.each do |vector|
      document = ctx.parse(File.read(File.join(fixtures_dir, vector["file"])))
      key = OpenSSL::PKey.read(vector["public_key_pem"])
      result = Moxml::Signature.verify(context: ctx, document: document, key: key)
      failures << [vector["file"], result.results.first&.error&.message] unless result.valid?
    end
    expect(failures).to eq([])
  end

  it "verifies the three matched classical controls using the PQ XML template" do
    expect(controls.size).to eq(3)
    controls.each do |control|
      fixture = control["fixture"]
      document = ctx.parse(File.read(File.join(fixtures_dir, fixture["file"])))
      key = OpenSSL::PKey.read(control["primitive"]["public_key_pem"])
      result = Moxml::Signature.verify(context: ctx, document: document, key: key)
      expect(result.valid?).to be(true), fixture["file"]
    end
  end

  it "rejects a tampered payload and a wrong key" do
    vector = vectors.find { |v| v["file"] == "xml/04-ecdsa-sha256.xml" }
    document = ctx.parse(File.read(File.join(fixtures_dir, vector["file"])))
    key = OpenSSL::PKey.read(vector["public_key_pem"])
    payload = document.at_xpath("//p:Payload", "p" => "urn:xmlsec:test")
    payload.text = "#{payload.text}-tampered"
    expect(Moxml::Signature.verify(context: ctx, document: document, key: key).valid?).to be(false)

    other_doc = ctx.parse(File.read(File.join(fixtures_dir, vector["file"])))
    wrong_key = OpenSSL::PKey::EC.generate("prime256v1")
    expect(Moxml::Signature.verify(context: ctx, document: other_doc, key: wrong_key).valid?).to be(false)
  end

  it "refuses ambiguous IDs (signature-wrapping mitigation)" do
    doc = ctx.parse(
      '<doc><Payload Id="payload">signed</Payload>' \
      '<Payload Id="payload">decoy</Payload></doc>',
    )
    resolver = Moxml::Signature::ReferenceResolver.new(context: ctx, document: doc)
    expect { resolver.resolve("#payload") }
      .to raise_error(Moxml::Signature::MalformedSignatureError, /ambiguous/)
  end

  it "refuses a duplicate ID introduced into a signed document" do
    vector = vectors.find { |v| v["file"] == "xml/01-rsa-sha256.xml" }
    document = ctx.parse(File.read(File.join(fixtures_dir, vector["file"])))
    decoy = document.create_element("Payload")
    decoy["Id"] = "payload"
    decoy.add_child(document.create_text("decoy"))
    document.root.add_child(decoy)
    key = OpenSSL::PKey.read(vector["public_key_pem"])
    expect do
      Moxml::Signature.verify(context: ctx, document: document, key: key)
    end.to raise_error(Moxml::Signature::MalformedSignatureError, /ambiguous/)
  end
end
