# frozen_string_literal: true

require "spec_helper"
require "moxml/signature"
require "openssl"
require "base64"

RSpec.describe "XAdES RenewedDigestsV2 archive digest renewal" do
  let(:ctx) { Moxml.new(:nokogiri) }
  let(:private_key) { OpenSSL::PKey::RSA.generate(2048) }
  let(:certificate) do
    cert = OpenSSL::X509::Certificate.new
    name = OpenSSL::X509::Name.parse("/CN=moxml renewal test")
    cert.version = 2
    cert.serial = 1
    cert.subject = name
    cert.issuer = name
    cert.public_key = private_key.public_key
    cert.not_before = Time.now - 60
    cert.not_after = Time.now + 3600
    cert.sign(private_key, OpenSSL::Digest.new("SHA256"))
    cert
  end
  let(:detached_uri) { "urn:moxml:detached:invoice-1" }
  let(:detached_bytes) { "<Invoice>detached payload</Invoice>".b }
  let(:resolver) do
    ->(uri) { uri == detached_uri ? detached_bytes : nil }
  end

  def signed_manifest_document
    digest = Base64.strict_encode64(OpenSSL::Digest::SHA256.digest(detached_bytes))
    xml = "<doc><data>Hello</data>" \
          '<ds:Manifest xmlns:ds="http://www.w3.org/2000/09/xmldsig#" Id="manifest">' \
          "<ds:Reference URI=\"#{detached_uri}\">" \
          '<ds:DigestMethod Algorithm="http://www.w3.org/2001/04/xmlenc#sha256"/>' \
          "<ds:DigestValue>#{digest}</ds:DigestValue></ds:Reference></ds:Manifest></doc>"
    doc = ctx.parse(xml)
    Moxml::Signature::XAdES.sign(
      context: ctx, document: doc, key: private_key,
      certificate: certificate, profile: :xades_b_b
    )
    doc
  end

  it "adds RenewedDigestsV2 without invalidating the original signature and verifies it" do
    doc = signed_manifest_document
    expect(Moxml::Signature::XAdES.verify(context: ctx, document: doc).valid?).to be(true)

    model = Moxml::Signature::XAdES.renew_digests(
      context: ctx, document: doc,
      digest_method: "http://www.w3.org/2007/05/xmldsig-more#sha3-256",
      resolver: resolver
    )
    expect(model.values.size).to eq(1)
    expect(model.digest_method).to eq("http://www.w3.org/2007/05/xmldsig-more#sha3-256")
    expect(Moxml::Signature::XAdES.verify(context: ctx, document: doc).valid?).to be(true)

    verification = Moxml::Signature::XAdES.verify_renewed_digests(
      context: ctx, document: doc, resolver: resolver,
    )
    expect(verification.valid?).to be(true)
    expect(verification.entries.size).to eq(1)
    expect(verification.entries.first.uri).to eq(detached_uri)
    expect(verification.entries.first.reference_matched).to be(true)
    expect(verification.entries.first.digest_matched).to be(true)
  end

  it "survives compact XML serialization round-trip and uses the XAdES 1.4.1 namespace" do
    doc = signed_manifest_document
    Moxml::Signature::XAdES.renew_digests(
      context: ctx, document: doc,
      digest_method: "http://www.w3.org/2007/05/xmldsig-more#sha3-256",
      resolver: resolver
    )
    xml = doc.to_xml(indent: 0)
    expect(xml).to include("http://uri.etsi.org/01903/v1.4.1#")
    expect(xml).to include("RenewedDigestsV2")
    expect(xml).to include("NewSDODigestValue")
    expect(xml).to include("OriginalRefDigest")

    reparsed = ctx.parse(xml)
    verification = Moxml::Signature::XAdES.verify_renewed_digests(
      context: ctx, document: reparsed, resolver: resolver,
    )
    expect(verification.valid?).to be(true)
  end

  it "detects changed detached bytes and changed canonical Reference bytes" do
    doc = signed_manifest_document
    Moxml::Signature::XAdES.renew_digests(
      context: ctx, document: doc,
      digest_method: "http://www.w3.org/2007/05/xmldsig-more#sha3-256",
      resolver: resolver
    )
    tampered = Moxml::Signature::XAdES.verify_renewed_digests(
      context: ctx, document: doc,
      resolver: ->(_uri) { "<Invoice>tampered</Invoice>".b }
    )
    expect(tampered.valid?).to be(false)
    expect(tampered.errors.join).to include("NewSDODigestValue mismatch")

    reference = doc.xpath(
      "//ds:Manifest/ds:Reference",
      "ds" => Moxml::Signature::DSIG_NS,
    ).first
    reference["URI"] = "urn:moxml:detached:changed"
    changed = Moxml::Signature::XAdES.verify_renewed_digests(
      context: ctx, document: doc, resolver: resolver,
    )
    expect(changed.valid?).to be(false)
  end

  it "rejects a detached reference without a resolver" do
    doc = signed_manifest_document
    expect do
      Moxml::Signature::XAdES.renew_digests(
        context: ctx, document: doc,
        digest_method: "http://www.w3.org/2001/04/xmlenc#sha512"
      )
    end.to raise_error(Moxml::Signature::MalformedSignatureError, /resolver/)
  end
end
