# frozen_string_literal: true

require "spec_helper"
require "moxml/signature"
require "openssl"
require "json"
require "base64"

RSpec.describe "OR13 RFC 9231bis ML-DSA / SLH-DSA XML signature vectors" do
  let(:fixtures_dir) { File.expand_path("../../fixtures/or13_rfc9231bis", __dir__) }
  let(:ctx) { Moxml.new(:nokogiri) }
  let(:primitives) do
    JSON.parse(File.read(File.join(fixtures_dir, "primitives.json")))["vectors"]
      .to_h { |v| [v["id"], v] }
  end
  let(:extended) do
    JSON.parse(File.read(File.join(fixtures_dir, "extended-xml-signatures.json")))["vectors"]
  end
  let(:boundaries) do
    JSON.parse(File.read(File.join(fixtures_dir, "pq-boundaries.json")))
  end

  def application_context(fixture)
    hex = fixture["application_context_hex"]
    hex.nil? ? nil : [hex].pack("H*")
  end

  def verify_fixture(fixture, key: nil, application_context: :default)
    public_key = key || OpenSSL::PKey.read(primitives.fetch(fixture["primitive_id"])["public_key_pem"])
    document = ctx.parse(File.read(File.join(fixtures_dir, fixture["file"])))
    app_context = application_context.equal?(:default) ? application_context(fixture) : application_context
    Moxml::Signature.verify(
      context: ctx, document: document, key: public_key,
      application_context: app_context,
    )
  end

  def pq_available?
    OpenSSL::OPENSSL_VERSION_NUMBER >= 0x30500000
  rescue StandardError
    false
  end

  before do
    skip "OpenSSL >= 3.5 is required for ML-DSA/SLH-DSA" unless pq_available?
  end

  it "registers all 15 ML-DSA and SLH-DSA signature URIs" do
    Moxml::Signature::Algorithms.load_builtins!
    uris = extended.map { |v| v["uri"] }.uniq
    expect(uris.size).to eq(15)
    uris.each do |uri|
      expect(Moxml::Signature::Algorithms.registered?(:signature_method, uri)).to be true
    end
  end

  it "verifies all 30 OR13 extended PQ XML fixtures through the full engine" do
    failures = []
    extended.each do |fixture|
      result = verify_fixture(fixture)
      unless result.valid?
        failures << [fixture["file"], result.results.first&.error&.message]
      end
    end
    expect(failures).to eq([])
    expect(extended.size).to eq(30)
  end

  it "verifies all selected signed PQ boundary fixtures (whitespace-wrapped values, explicit/binary/max context)" do
    expect(boundaries["vectors"].size).to eq(10)
    boundaries["vectors"].each do |fixture|
      result = verify_fixture(fixture)
      expect(result.valid?).to be(true), "#{fixture["file"]}: #{result.results.first&.error&.message}"
    end
  end

  it "rejects every OR13 wrong-prehash negative fixture" do
    expect(boundaries["negative_vectors"].size).to eq(2)
    boundaries["negative_vectors"].each do |fixture|
      result = verify_fixture(fixture)
      expect(result.valid?).to be(false), fixture["file"]
      expect(result.results.first.signature_valid?).to be(false)
    end
  end

  it "rejects wrong keys, context mismatches, truncated/extended signatures and tampered payloads" do
    fixture = extended.find { |v| v["primitive_id"] == "ml-dsa-44-786d6c736563" }
    document = ctx.parse(File.read(File.join(fixtures_dir, fixture["file"])))
    public_key = OpenSSL::PKey.read(primitives.fetch("ml-dsa-65-empty")["public_key_pem"])

    wrong_key = Moxml::Signature.verify(
      context: ctx, document: document, key: public_key,
      application_context: "xmlsec",
    )
    expect(wrong_key.valid?).to be(false)

    wrong_context = Moxml::Signature.verify(
      context: ctx, document: document,
      key: OpenSSL::PKey.read(primitives.fetch(fixture["primitive_id"])["public_key_pem"]),
      application_context: "wrong",
    )
    expect(wrong_context.valid?).to be(false)

    signed_info = document.at_xpath(
      "//ds:SignatureValue", "ds" => Moxml::Signature::DSIG_NS,
    )
    original = signed_info.text.gsub(/\s+/, "")
    raw = Base64.strict_decode64(original)
    tampered = raw + "\x00".b
    signed_info.add_child(document.create_text("")) if signed_info.text.nil?
    signed_info.text = Base64.strict_encode64(tampered)
    extended_result = Moxml::Signature.verify(
      context: ctx, document: document,
      key: OpenSSL::PKey.read(primitives.fetch(fixture["primitive_id"])["public_key_pem"]),
      application_context: "xmlsec",
    )
    expect(extended_result.valid?).to be(false)

    payload_fixture = extended.find { |v| v["primitive_id"] == "ml-dsa-44-empty" }
    tamper_doc = ctx.parse(File.read(File.join(fixtures_dir, payload_fixture["file"])))
    payload = tamper_doc.at_xpath("//Payload")
    payload.text = "#{payload.text}!"
    tampered_payload = Moxml::Signature.verify(
      context: ctx, document: tamper_doc,
      key: OpenSSL::PKey.read(primitives.fetch("ml-dsa-44-empty")["public_key_pem"]),
      application_context: "",
    )
    expect(tampered_payload.results.first.signature_valid?).to be(true)
    expect(tampered_payload.valid?).to be(false)
  end

  it "signs and verifies with ML-DSA and SLH-DSA keys through the engine, binding context" do
    pairs = %w[ml-dsa-44 ml-dsa-65 ml-dsa-87 slh-dsa-sha2-128f]
    pairs.each do |slug|
      primitive = primitives.fetch("#{slug}-786d6c736563")
      private_key = OpenSSL::PKey.read(primitive["private_key_pem"])
      public_key = OpenSSL::PKey.read(primitive["public_key_pem"])
      doc = ctx.parse("<doc><greeting>Hello</greeting></doc>")

      signature = Moxml::Signature.sign(
        context: ctx, document: doc, key: private_key,
        signature_method: primitive["uri"],
        signature_context: "xmlsec",
        canonicalization_method: "http://www.w3.org/2001/10/xml-exc-c14n#",
        digest_method: "http://www.w3.org/2001/04/xmlenc#sha256",
        reference_uri: "",
        transforms: ["http://www.w3.org/2000/09/xmldsig#enveloped-signature"],
      )
      serialized = Moxml::Signature::Serializer.new(context: ctx).serialize(signature)
      doc.root.add_child(serialized.root)

      expect(doc.to_xml).to include("SignatureContext")
      expect(doc.to_xml).to include("eG1sc2Vj")
      valid = Moxml::Signature.verify(
        context: ctx, document: doc, key: public_key,
        application_context: "xmlsec",
      )
      expect(valid.valid?).to be(true), slug
      wrong_context = Moxml::Signature.verify(
        context: ctx, document: doc, key: public_key,
        application_context: "other",
      )
      expect(wrong_context.valid?).to be(false), slug
    end
  end

  it "rejects a key from a different parameter set" do
    primitive = primitives.fetch("ml-dsa-44-empty")
    wrong_key = OpenSSL::PKey.read(primitives.fetch("ml-dsa-65-empty")["private_key_pem"])
    doc = ctx.parse("<doc/>")
    expect do
      Moxml::Signature.sign(
        context: ctx, document: doc, key: wrong_key,
        signature_method: primitive["uri"],
        canonicalization_method: "http://www.w3.org/2001/10/xml-exc-c14n#",
        digest_method: "http://www.w3.org/2001/04/xmlenc#sha256",
        reference_uri: "",
        transforms: ["http://www.w3.org/2000/09/xmldsig#enveloped-signature"],
      )
    end.to raise_error(Moxml::Signature::SignatureKeyError, /ML-DSA-44/)
  end

  it "rejects an explicit SignatureContext on an algorithm that forbids context" do
    key = OpenSSL::PKey::RSA.generate(2048)
    doc = ctx.parse("<doc/>")
    expect do
      Moxml::Signature.sign(
        context: ctx, document: doc, key: key,
        signature_method: "http://www.w3.org/2001/04/xmldsig-more#rsa-sha256",
        signature_context: "",
        canonicalization_method: "http://www.w3.org/2001/10/xml-exc-c14n#",
        digest_method: "http://www.w3.org/2001/04/xmlenc#sha256",
        reference_uri: "",
        transforms: ["http://www.w3.org/2000/09/xmldsig#enveloped-signature"],
      )
    end.to raise_error(Moxml::Signature::SigningError, /forbidden/)
  end
end
