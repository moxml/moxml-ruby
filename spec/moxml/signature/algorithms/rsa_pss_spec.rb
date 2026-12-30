# frozen_string_literal: true

require "spec_helper"
require "moxml/signature"
require "openssl"

RSpec.describe Moxml::Signature::Algorithms::RsaPss do
  let(:key) { OpenSSL::PKey::RSA.generate(2048) }
  let(:data) { "the quick brown fox jumps over the lazy dog" }

  describe "fixed digest URIs" do
    {
      "http://www.w3.org/2007/05/xmldsig-more#sha1-rsa-MGF1" => 160,
      "http://www.w3.org/2007/05/xmldsig-more#sha224-rsa-MGF1" => 224,
      "http://www.w3.org/2007/05/xmldsig-more#sha256-rsa-MGF1" => 256,
      "http://www.w3.org/2007/05/xmldsig-more#sha384-rsa-MGF1" => 384,
      "http://www.w3.org/2007/05/xmldsig-more#sha512-rsa-MGF1" => 512,
    }.each do |uri, bits|
      it "#{uri} signs and verifies" do
        algo = described_class.new(identifier_uri: uri)
        signature = algo.sign(data, key)
        expect(signature.bytesize).to eq(256)
        expect(algo.verify(data, key, signature)).to be true
        expect(algo.resolved_parameters[:salt_length]).to eq(bits / 8)
      end
    end
  end

  describe "generic rsa-pss URI" do
    let(:uri) { "http://www.w3.org/2007/05/xmldsig-more#rsa-pss" }

    it "defaults to SHA-256 / MGF1-SHA-256 / salt 32" do
      algo = described_class.new(identifier_uri: uri)
      params = algo.resolved_parameters
      expect(params[:digest]).to eq("SHA256")
      expect(params[:mgf_digest]).to eq("SHA256")
      expect(params[:salt_length]).to eq(32)
      expect(algo.verify(data, key, algo.sign(data, key))).to be true
    end

    it "honours explicit RSAPSSParams" do
      algo = described_class.new(
        identifier_uri: uri,
        parameters: {
          rsapss: {
            digest_method: "http://www.w3.org/2001/04/xmldsig-more#sha384",
            mgf_algorithm: "http://www.w3.org/2007/05/xmldsig-more#MGF1",
            mgf_digest_method: "http://www.w3.org/2001/04/xmldsig-more#sha384",
            salt_length: 48,
            trailer_field: 1,
          },
        },
      )
      params = algo.resolved_parameters
      expect(params[:digest]).to eq("SHA384")
      expect(params[:mgf_digest]).to eq("SHA384")
      expect(params[:salt_length]).to eq(48)
      expect(algo.verify(data, key, algo.sign(data, key))).to be true
    end

    it "supports xmlenc11 MGF1 digest URIs" do
      algo = described_class.new(
        identifier_uri: uri,
        parameters: {
          rsapss: {
            digest_method: "http://www.w3.org/2001/04/xmlenc#sha512",
            mgf_algorithm: "http://www.w3.org/2009/xmlenc11#mgf1sha512",
            salt_length: 64,
          },
        },
      )
      expect(algo.resolved_parameters[:mgf_digest]).to eq("SHA512")
      expect(algo.verify(data, key, algo.sign(data, key))).to be true
    end

    it "rejects TrailerField other than 1" do
      algo = described_class.new(
        identifier_uri: uri,
        parameters: { rsapss: { trailer_field: 0 } },
      )
      expect { algo.resolved_parameters }
        .to raise_error(Moxml::Signature::SignatureError)
    end
  end

  it "rejects a tampered payload" do
    algo = described_class.new(
      identifier_uri: "http://www.w3.org/2007/05/xmldsig-more#sha256-rsa-MGF1",
    )
    sig = algo.sign(data, key)
    expect(algo.verify("#{data}!", key, sig)).to be false
  end

  it "rejects a signature made with different PSS parameters" do
    sha256 = described_class.new(
      identifier_uri: "http://www.w3.org/2007/05/xmldsig-more#sha256-rsa-MGF1",
    )
    sha512 = described_class.new(
      identifier_uri: "http://www.w3.org/2007/05/xmldsig-more#sha512-rsa-MGF1",
    )
    sig = sha256.sign(data, key)
    expect(sha512.verify(data, key, sig)).to be false
  end

  it "rejects non-RSA keys" do
    algo = described_class.new(
      identifier_uri: "http://www.w3.org/2007/05/xmldsig-more#sha256-rsa-MGF1",
    )
    expect { algo.sign(data, OpenSSL::PKey::EC.generate("prime256v1")) }
      .to raise_error(Moxml::Signature::SignatureKeyError)
  end
end
