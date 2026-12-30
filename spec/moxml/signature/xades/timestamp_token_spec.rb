# frozen_string_literal: true

require "spec_helper"
require "moxml/signature"
require "openssl"

# rubocop:disable-next RSpec/SpecFilePathFormat -- XAdES is the standards spelling
RSpec.describe Moxml::Signature::XAdES::TimestampToken do
  let(:tsa_key) { OpenSSL::PKey::RSA.generate(2048) }
  let(:tsa_cert) { TimestampTestHelpers.tsa_certificate(key: tsa_key) }
  let(:data) { "data being timestamped" }
  let(:der) do
    TimestampTestHelpers.token_for(
      data: data, tsa_key: tsa_key, tsa_cert: tsa_cert,
      policy: "1.2.3.4.5", serial: 99,
      gen_time: Time.utc(2026, 12, 30, 12, 0, 0)
    )
  end

  it "parses the TSTInfo fields from a real CMS token" do
    token = described_class.parse(der)
    expect(token.policy).to eq("1.2.3.4.5")
    expect(token.digest_name).to eq("SHA256")
    expect(token.hashed_message).to eq(OpenSSL::Digest.digest("SHA256", data))
    expect(token.serial_number).to eq(99)
    expect(token.gen_time).to eq(Time.utc(2026, 12, 30, 12, 0, 0))
  end

  it "verifies the message imprint" do
    token = described_class.parse(der)
    expect(token.message_imprint_valid?(data)).to be true
    expect(token.message_imprint_valid?("#{data}!")).to be false
  end

  it "verifies the CMS signature against the TSA certificate" do
    token = described_class.parse(der)
    expect(token.signature_valid?([tsa_cert])).to be true
  end

  it "rejects the CMS signature against an unrelated certificate" do
    other_key = OpenSSL::PKey::RSA.generate(2048)
    other_cert = TimestampTestHelpers.tsa_certificate(key: other_key)
    token = described_class.parse(der)
    expect(token.signature_valid?([other_cert])).to be false
  end

  it "detects a corrupted CMS signature" do
    bad = TimestampTestHelpers.token_for(
      data: data, tsa_key: tsa_key, tsa_cert: tsa_cert,
      corrupt_signature: true
    )
    token = described_class.parse(bad)
    expect(token.message_imprint_valid?(data)).to be true
    expect(token.signature_valid?([tsa_cert])).to be false
  end

  it "supports SHA-384 message imprints" do
    sha384 = TimestampTestHelpers.token_for(
      data: data, tsa_key: tsa_key, tsa_cert: tsa_cert, digest: "SHA384",
    )
    token = described_class.parse(sha384)
    expect(token.digest_name).to eq("SHA384")
    expect(token.message_imprint_valid?(data)).to be true
  end

  it "raises TimestampError on garbage input" do
    expect { described_class.parse("not a timestamp token") }
      .to raise_error(Moxml::Signature::XAdES::TimestampError)
  end
end
