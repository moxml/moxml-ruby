# frozen_string_literal: true

require "spec_helper"
require "moxml/signature"
require "openssl"

RSpec.describe Moxml::Signature::Algorithms::Eddsa do
  let(:data) { "the quick brown fox jumps over the lazy dog" }

  it "signs and verifies Ed25519" do
    key = OpenSSL::PKey.generate_key("ED25519")
    algo = described_class.new(
      identifier_uri: "http://www.w3.org/2021/04/xmldsig-more#eddsa-ed25519",
    )
    sig = algo.sign(data, key)
    expect(sig.bytesize).to eq(64)
    expect(algo.verify(data, key, sig)).to be true
  end

  it "signs and verifies Ed448" do
    key = OpenSSL::PKey.generate_key("ED448")
    algo = described_class.new(
      identifier_uri: "http://www.w3.org/2021/04/xmldsig-more#eddsa-ed448",
    )
    sig = algo.sign(data, key)
    expect(sig.bytesize).to eq(114)
    expect(algo.verify(data, key, sig)).to be true
  end

  it "verifies with the public key alone" do
    key = OpenSSL::PKey.generate_key("ED25519")
    pub = OpenSSL::PKey.read(key.public_to_pem)
    algo = described_class.new(
      identifier_uri: "http://www.w3.org/2021/04/xmldsig-more#eddsa-ed25519",
    )
    expect(algo.verify(data, pub, algo.sign(data, key))).to be true
  end

  it "rejects tampered payload" do
    key = OpenSSL::PKey.generate_key("ED25519")
    algo = described_class.new(
      identifier_uri: "http://www.w3.org/2021/04/xmldsig-more#eddsa-ed25519",
    )
    expect(algo.verify("#{data}!", key, algo.sign(data, key))).to be false
  end

  it "rejects a key from the wrong curve" do
    key = OpenSSL::PKey.generate_key("ED448")
    algo = described_class.new(
      identifier_uri: "http://www.w3.org/2021/04/xmldsig-more#eddsa-ed25519",
    )
    expect { algo.sign(data, key) }
      .to raise_error(Moxml::Signature::SignatureKeyError)
  end

  it "rejects non-EdDSA keys" do
    algo = described_class.new(
      identifier_uri: "http://www.w3.org/2021/04/xmldsig-more#eddsa-ed25519",
    )
    expect { algo.sign(data, OpenSSL::PKey::RSA.generate(2048)) }
      .to raise_error(Moxml::Signature::SignatureKeyError)
  end
end
