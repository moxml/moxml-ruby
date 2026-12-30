# frozen_string_literal: true

require "spec_helper"
require "moxml/signature"
require "openssl"

# XML Signature 1.1 algorithm round trips through the high-level
# `.sign` / `.verify` API: ECDSA (P-256/P-384/P-521), EdDSA (Ed25519),
# RSA-PSS (fixed and generic RSAPSSParams), SHA-3 digests, and
# dsig11:ECKeyValue / DEREncodedKeyValue key extraction.
RSpec.describe "XML Signature 1.1 algorithms end to end" do
  let(:ctx) { Moxml.new(:nokogiri) }
  let(:document_xml) { "<doc><greeting>Hello, World!</greeting></doc>" }

  let(:base_options) do
    {
      context: ctx,
      canonicalization_method: "http://www.w3.org/2001/10/xml-exc-c14n#",
      digest_method: "http://www.w3.org/2001/04/xmlenc#sha256",
      reference_uri: "",
      transforms: ["http://www.w3.org/2000/09/xmldsig#enveloped-signature"],
    }
  end

  def sign_and_attach(key, **opts)
    doc = ctx.parse(document_xml)
    signature = Moxml::Signature.sign(
      document: doc, key: key, **base_options.merge(opts),
    )
    serialized = Moxml::Signature::Serializer.new(context: ctx)
      .serialize(signature)
    doc.root.add_child(serialized.root)
    doc
  end

  describe "ECDSA" do
    {
      "prime256v1" => "http://www.w3.org/2001/04/xmldsig-more#ecdsa-sha256",
      "secp384r1" => "http://www.w3.org/2001/04/xmldsig-more#ecdsa-sha384",
      "secp521r1" => "http://www.w3.org/2001/04/xmldsig-more#ecdsa-sha512",
    }.each do |curve, uri|
      it "round-trips on #{curve}" do
        key = OpenSSL::PKey::EC.generate(curve)
        doc = sign_and_attach(key, signature_method: uri)
        result = Moxml::Signature.verify(context: ctx, document: doc, key: key)
        expect(result.valid?).to be true
      end

      it "auto-extracts the ECKeyValue public key for #{curve}" do
        key = OpenSSL::PKey::EC.generate(curve)
        key_info = Moxml::Signature::KeyInfoBuilder.new
          .from_key(key)
        doc = sign_and_attach(key, signature_method: uri, key_info: key_info)
        result = Moxml::Signature.verify(context: ctx, document: doc)
        expect(result.valid?).to be true
      end
    end
  end

  describe "EdDSA" do
    let(:uri) { "http://www.w3.org/2021/04/xmldsig-more#eddsa-ed25519" }

    it "round-trips Ed25519 with an explicit key" do
      key = OpenSSL::PKey.generate_key("ED25519")
      doc = sign_and_attach(key, signature_method: uri)
      result = Moxml::Signature.verify(context: ctx, document: doc, key: key)
      expect(result.valid?).to be true
    end

    it "auto-extracts the Ed25519 public key from DEREncodedKeyValue" do
      key = OpenSSL::PKey.generate_key("ED25519")
      key_info = Moxml::Signature::KeyInfoBuilder.new.from_key(key)
      doc = sign_and_attach(key, signature_method: uri, key_info: key_info)
      result = Moxml::Signature.verify(context: ctx, document: doc)
      expect(result.valid?).to be true
    end
  end

  describe "RSA-PSS" do
    let(:key) { OpenSSL::PKey::RSA.generate(2048) }

    it "round-trips the fixed sha256-rsa-MGF1 URI" do
      uri = "http://www.w3.org/2007/05/xmldsig-more#sha256-rsa-MGF1"
      doc = sign_and_attach(key, signature_method: uri)
      result = Moxml::Signature.verify(context: ctx, document: doc, key: key)
      expect(result.valid?).to be true
    end

    it "round-trips the generic rsa-pss URI with RSAPSSParams" do
      uri = "http://www.w3.org/2007/05/xmldsig-more#rsa-pss"
      parameters = {
        rsapss: {
          digest_method: "http://www.w3.org/2001/04/xmldsig-more#sha384",
          mgf_algorithm: "http://www.w3.org/2007/05/xmldsig-more#MGF1",
          mgf_digest_method: "http://www.w3.org/2001/04/xmldsig-more#sha384",
          salt_length: 48,
          trailer_field: 1,
        },
      }
      doc = sign_and_attach(
        key,
        signature_method: uri,
        signature_method_parameters: parameters,
      )
      xml = doc.to_xml(indent: 0)
      expect(xml).to include("RSAPSSParams")
      result = Moxml::Signature.verify(context: ctx, document: doc, key: key)
      expect(result.valid?).to be true
    end
  end

  describe "SHA-3 digests" do
    it "round-trips with sha3-256" do
      key = OpenSSL::PKey::RSA.generate(2048)
      doc = sign_and_attach(
        key,
        signature_method: "http://www.w3.org/2001/04/xmldsig-more#rsa-sha256",
        digest_method: "http://www.w3.org/2007/05/xmldsig-more#sha3-256",
      )
      result = Moxml::Signature.verify(context: ctx, document: doc, key: key)
      expect(result.valid?).to be true
    end
  end
end
