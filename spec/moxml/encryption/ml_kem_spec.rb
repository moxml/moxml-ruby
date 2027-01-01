# frozen_string_literal: true

require "spec_helper"
require "openssl"
require "json"
require "base64"

RSpec.describe "ML-KEM XML Encryption (direct key transport profile)" do
  let(:fixtures_dir) { File.expand_path("../../fixtures/or13_rfc9231bis", __dir__) }
  let(:ctx) { Moxml.new(:nokogiri) }
  let(:primitives) do
    JSON.parse(File.read(File.join(fixtures_dir, "primitives.json")))["vectors"]
      .to_h { |v| [v["id"], v] }
  end

  def kem_private_key(bits)
    OpenSSL::PKey.read(primitives.fetch("ml-kem-#{bits}")["private_key_pem"])
  end

  before do
    skip "OpenSSL >= 3.5 is required for ML-KEM" unless OpenSSL::OPENSSL_VERSION_NUMBER >= 0x30500000
  end

  it "registers the three ML-KEM URIs and short aliases" do
    %w[512 768 1024].each do |bits|
      uri = Moxml::Encryption.algorithm_uri("ml-kem-#{bits}")
      expect(uri).to eq("http://www.w3.org/2026/08/xmldsig-more#ml-kem-#{bits}")
      expect(Moxml::Encryption::Algorithms.registered?(:key_transport, uri)).to be true
    end
  end

  it "decrypts all six OR13 native ML-KEM XML Encryption fixtures" do
    failures = []
    kem_sizes = [512, 768, 1024]
    producers = %w[rust libxmlsec]
    kem_sizes.each do |bits|
      key = kem_private_key(bits)
      producers.each do |producer|
        path = File.join(fixtures_dir, "encryption", "ml-kem-#{bits}-#{producer}.xml")
        plaintext = Moxml::Encryption.decrypt(File.read(path), context: ctx, key: key)
        expected = "<Interop>PUBLIC native ML-KEM-#{bits} exchange</Interop>".b
        failures << [bits, producer, plaintext] unless plaintext.b == expected
      end
    end
    expect(failures).to eq([])
  end

  it "encrypts and decrypts with a freshly generated ML-KEM-768 key" do
    private_key = OpenSSL::PKey.generate_key("ML-KEM-768")
    public_key = OpenSSL::PKey.read(private_key.public_to_pem)
    model = Moxml::Encryption.encrypt(
      "hello post-quantum XML", context: ctx, encryption_key: public_key
    )
    xml = Moxml::Encryption.to_xml(model, context: ctx)
    expect(xml).to include("http://www.w3.org/2026/08/xmldsig-more#ml-kem-768")
    expect(xml).to include("http://www.w3.org/2009/xmlenc11#aes256-gcm")
    plaintext = Moxml::Encryption.decrypt(xml, context: ctx, key: private_key)
    expect(plaintext).to eq("hello post-quantum XML")
  end

  it "rejects an ML-KEM key from a different parameter set" do
    wrong_key = OpenSSL::PKey.generate_key("ML-KEM-768")
    public_key = OpenSSL::PKey.read(wrong_key.public_to_pem)
    expect do
      Moxml::Encryption.encrypt(
        "data", context: ctx, encryption_key: public_key,
                key_algorithm: "ml-kem-512"
      )
    end.to raise_error(Moxml::Encryption::EncryptionKeyError, /ML-KEM-512/)
  end

  it "rejects explicit content_key because direct ML-KEM derives the CEK" do
    public_key = OpenSSL::PKey.read(OpenSSL::PKey.generate_key("ML-KEM-512").public_to_pem)
    expect do
      Moxml::Encryption.encrypt(
        "data", context: ctx, encryption_key: public_key,
                content_key: OpenSSL::Random.random_bytes(32), key_algorithm: "ml-kem-512"
      )
    end.to raise_error(Moxml::Encryption::EncryptionError, /content_key/)
  end

  it "rejects tampered content ciphertext, tampered encapsulation and a wrong key" do
    private_key = OpenSSL::PKey.generate_key("ML-KEM-768")
    public_key = OpenSSL::PKey.read(private_key.public_to_pem)
    xml = Moxml::Encryption.to_xml(
      Moxml::Encryption.encrypt("secret", context: ctx, encryption_key: public_key),
      context: ctx,
    )

    document = ctx.parse(xml)
    values = document.xpath(
      "//xenc:CipherValue", "xenc" => "http://www.w3.org/2001/04/xmlenc#"
    )
    content = values.last
    raw = Base64.strict_decode64(content.text.gsub(/\s+/, ""))
    raw.setbyte(raw.bytesize - 1, raw.getbyte(raw.bytesize - 1) ^ 0x01)
    content.text = Base64.strict_encode64(raw)
    expect do
      Moxml::Encryption.decrypt(document, context: ctx, key: private_key)
    end.to raise_error(Moxml::Encryption::DecryptionError)

    tampered_kem = ctx.parse(xml)
    kem_value = tampered_kem.xpath(
      "//xenc:CipherValue", "xenc" => "http://www.w3.org/2001/04/xmlenc#"
    ).first
    kem_raw = Base64.strict_decode64(kem_value.text.gsub(/\s+/, ""))
    kem_raw.setbyte(0, kem_raw.getbyte(0) ^ 0x01)
    kem_value.text = Base64.strict_encode64(kem_raw)
    expect do
      Moxml::Encryption.decrypt(tampered_kem, context: ctx, key: private_key)
    end.to raise_error(Moxml::Encryption::DecryptionError)

    wrong = OpenSSL::PKey.generate_key("ML-KEM-768")
    expect do
      Moxml::Encryption.decrypt(xml, context: ctx, key: wrong)
    end.to raise_error(Moxml::Encryption::DecryptionError)
  end
end
