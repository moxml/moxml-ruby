# frozen_string_literal: true

require "spec_helper"
require "moxml/signature"
require "openssl"

RSpec.describe Moxml::Signature::KeyInfoBuilder do
  subject(:builder) { described_class.new }

  describe "#key_value_for" do
    it "builds an RSAKeyValue for an RSA key" do
      key = OpenSSL::PKey::RSA.generate(2048)
      kv = builder.key_value_for(key)
      expect(kv.rsa_key_value.modulus).to eq(
        Moxml::Signature.encode64(key.n.to_s(2)),
      )
      expect(kv.rsa_key_value.exponent).to eq(
        Moxml::Signature.encode64(key.e.to_s(2)),
      )
    end

    it "builds an ECKeyValue for a P-256 EC key" do
      key = OpenSSL::PKey::EC.generate("prime256v1")
      kv = builder.key_value_for(key)
      expect(kv.ec_key_value.named_curve_uri).to eq(
        "urn:oid:1.2.840.10045.3.1.7",
      )
      expect(Moxml::Signature.decode64(kv.ec_key_value.public_key)).to eq(
        key.public_key.to_octet_string(:uncompressed),
      )
    end

    it "builds a DEREncodedKeyValue for an Ed25519 key" do
      key = OpenSSL::PKey.generate_key("ED25519")
      kv = builder.key_value_for(key)
      expect(kv.der_encoded_key_value.der).to eq(key.public_to_der)
    end
  end

  describe "round trip through Signature Serializer / Parser / KeyExtractor" do
    let(:ctx) { Moxml.new(:nokogiri) }

    def round_trip(key_info)
      sig = Moxml::Signature::Model::Signature.new(key_info: key_info)
      doc = Moxml::Signature::Serializer.new(context: ctx).serialize(sig)
      parsed_doc = ctx.parse(doc.to_xml(indent: 0))
      sig_el = parsed_doc.at_xpath("//ds:Signature",
                                   "ds" => Moxml::Signature::DSIG_NS)
      Moxml::Signature::Parser.new(context: ctx).parse(sig_el)
    end

    it "preserves an ECKeyValue and extracts the same public key" do
      key = OpenSSL::PKey::EC.generate("secp384r1")
      parsed = round_trip(builder.from_key(key))
      extracted = Moxml::Signature::KeyExtractor.new.extract(parsed.key_info)
      expect(extracted).to be_a(OpenSSL::PKey::EC)
      expect(extracted.public_key).to eq(key.public_key)
    end

    it "preserves an RSAKeyValue" do
      key = OpenSSL::PKey::RSA.generate(2048)
      parsed = round_trip(builder.from_key(key))
      extracted = Moxml::Signature::KeyExtractor.new.extract(parsed.key_info)
      expect(extracted.n).to eq(key.n)
      expect(extracted.e).to eq(key.e)
    end

    it "preserves a DEREncodedKeyValue for Ed25519" do
      key = OpenSSL::PKey.generate_key("ED25519")
      parsed = round_trip(builder.from_key(key))
      extracted = Moxml::Signature::KeyExtractor.new.extract(parsed.key_info)
      expect(extracted.oid).to eq("ED25519")
      expect(extracted.public_to_der).to eq(key.public_to_der)
    end

    it "preserves X509Data with a certificate chain" do
      leaf_key = OpenSSL::PKey::RSA.generate(2048)
      leaf, root = X509TestHelpers.chain(
        leaf_key: leaf_key, root_key: OpenSSL::PKey::RSA.generate(2048),
      )
      parsed = round_trip(builder.from_certificate(leaf, chain: [root]))
      certs = parsed.key_info.x509_data.certificates
      expect(certs.size).to eq(2)
      extracted = Moxml::Signature::KeyExtractor.new.extract(parsed.key_info)
      expect(extracted.n).to eq(leaf_key.n)
    end
  end
end
