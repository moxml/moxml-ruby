# frozen_string_literal: true

require "spec_helper"
require "openssl"

RSpec.describe "Moxml::Encryption algorithms" do
  describe Moxml::Encryption::Algorithms::AesGcm do
    %w[aes128-gcm aes192-gcm aes256-gcm].each do |name|
      it "round-trips #{name}" do
        uri = Moxml::Encryption.algorithm_uri(name)
        algo = described_class.new(identifier_uri: uri)
        key = OpenSSL::Random.random_bytes(algo.key_bytes)
        plaintext = "payload for #{name}".b

        ciphertext = algo.encrypt(plaintext, key)
        # 12-byte IV + ciphertext + 16-byte tag
        expect(ciphertext.bytesize).to eq(plaintext.bytesize + 28)
        expect(algo.decrypt(ciphertext, key)).to eq(plaintext)
      end
    end

    it "rejects tampered ciphertext via the GCM tag" do
      uri = Moxml::Encryption.algorithm_uri("aes256-gcm")
      algo = described_class.new(identifier_uri: uri)
      key = OpenSSL::Random.random_bytes(32)
      ciphertext = algo.encrypt("secret message", key)
      tampered = ciphertext.dup
      tampered.setbyte(15, tampered.getbyte(15) ^ 0xff)
      expect { algo.decrypt(tampered, key) }
        .to raise_error(Moxml::Encryption::DecryptionError)
    end

    it "rejects a wrong key length" do
      uri = Moxml::Encryption.algorithm_uri("aes128-gcm")
      algo = described_class.new(identifier_uri: uri)
      expect { algo.encrypt("x", OpenSSL::Random.random_bytes(32)) }
        .to raise_error(Moxml::Encryption::EncryptionKeyError)
    end
  end

  describe Moxml::Encryption::Algorithms::AesCbc do
    %w[aes128-cbc aes192-cbc aes256-cbc].each do |name|
      it "round-trips #{name} including block-aligned plaintext" do
        uri = Moxml::Encryption.algorithm_uri(name)
        algo = described_class.new(identifier_uri: uri)
        key = OpenSSL::Random.random_bytes(algo.key_bytes)

        plaintexts = ["", "short", "0123456789abcdef"]
        plaintexts.each do |plaintext|
          ciphertext = algo.encrypt(plaintext, key)
          expect((ciphertext.bytesize - 16) % 16).to eq(0)
          expect(algo.decrypt(ciphertext, key)).to eq(plaintext.b)
        end
      end
    end

    it "uses the XML Encryption padding (last octet is the count)" do
      uri = Moxml::Encryption.algorithm_uri("aes128-cbc")
      algo = described_class.new(identifier_uri: uri)
      key = OpenSSL::Random.random_bytes(16)
      ciphertext = algo.encrypt("a", key)
      iv = ciphertext.byteslice(0, 16)
      body = ciphertext.byteslice(16, ciphertext.bytesize - 16)

      cipher = OpenSSL::Cipher.new("aes-128-cbc")
      cipher.decrypt
      cipher.padding = 0
      cipher.key = key
      cipher.iv = iv
      padded = cipher.update(body) + cipher.final
      expect(padded.bytesize).to eq(16)
      expect(padded.getbyte(15)).to eq(15)
    end

    it "rejects invalid padding on decryption" do
      uri = Moxml::Encryption.algorithm_uri("aes128-cbc")
      algo = described_class.new(identifier_uri: uri)
      key = OpenSSL::Random.random_bytes(16)
      iv = OpenSSL::Random.random_bytes(16)
      cipher = OpenSSL::Cipher.new("aes-128-cbc")
      cipher.encrypt
      cipher.padding = 0
      cipher.key = key
      cipher.iv = iv
      bogus = cipher.update("\x00" * 16) + cipher.final
      expect { algo.decrypt(iv + bogus, key) }
        .to raise_error(Moxml::Encryption::DecryptionError)
    end
  end

  describe Moxml::Encryption::Algorithms::AesKeyWrap do
    %w[kw-aes128 kw-aes192 kw-aes256].each do |name|
      it "wraps and unwraps with #{name}" do
        uri = Moxml::Encryption.algorithm_uri(name)
        algo = described_class.new(identifier_uri: uri)
        kek = OpenSSL::Random.random_bytes(algo.key_bytes)
        cek = OpenSSL::Random.random_bytes(32)
        wrapped = algo.wrap(cek, kek)
        expect(wrapped.bytesize).to eq(cek.bytesize + 8)
        expect(algo.unwrap(wrapped, kek)).to eq(cek)
      end
    end

    it "fails the integrity check on a tampered wrapped key" do
      uri = Moxml::Encryption.algorithm_uri("kw-aes256")
      algo = described_class.new(identifier_uri: uri)
      kek = OpenSSL::Random.random_bytes(32)
      wrapped = algo.wrap(OpenSSL::Random.random_bytes(32), kek)
      tampered = wrapped.dup
      tampered.setbyte(0, tampered.getbyte(0) ^ 0xff)
      expect { algo.unwrap(tampered, kek) }
        .to raise_error(Moxml::Encryption::DecryptionError)
    end
  end

  describe Moxml::Encryption::Algorithms::RsaOaep do
    let(:key) { OpenSSL::PKey::RSA.generate(2048) }

    it "round-trips rsa-oaep-mgf1p" do
      uri = Moxml::Encryption::RSA_OAEP_MGF1P_URI
      algo = described_class.new(identifier_uri: uri)
      cek = OpenSSL::Random.random_bytes(32)
      encrypted = algo.encrypt_key(cek, key.public_key)
      expect(algo.decrypt_key(encrypted, key)).to eq(cek)
    end

    it "round-trips rsa-oaep with SHA-256 and a label" do
      method = Moxml::Encryption::Model::EncryptionMethod.new(
        algorithm: Moxml::Encryption::RSA_OAEP_URI,
        digest_method: Moxml::Encryption::SHA256_URI,
        mgf_algorithm: Moxml::Encryption::MGF1_SHA256_URI,
        oaep_params: "label".b,
      )
      algo = described_class.new(
        identifier_uri: Moxml::Encryption::RSA_OAEP_URI,
        method: method,
      )
      cek = OpenSSL::Random.random_bytes(32)
      encrypted = algo.encrypt_key(cek, key.public_key)
      expect(algo.decrypt_key(encrypted, key)).to eq(cek)
    end

    it "rejects decryption with the wrong digest parameters" do
      method = Moxml::Encryption::Model::EncryptionMethod.new(
        algorithm: Moxml::Encryption::RSA_OAEP_URI,
        digest_method: Moxml::Encryption::SHA256_URI,
        mgf_algorithm: Moxml::Encryption::MGF1_SHA256_URI,
      )
      algo = described_class.new(
        identifier_uri: Moxml::Encryption::RSA_OAEP_URI,
        method: method,
      )
      other = described_class.new(
        identifier_uri: Moxml::Encryption::RSA_OAEP_URI,
        method: Moxml::Encryption::Model::EncryptionMethod.new(
          algorithm: Moxml::Encryption::RSA_OAEP_URI,
        ),
      )
      encrypted = algo.encrypt_key(OpenSSL::Random.random_bytes(32),
                                   key.public_key)
      expect { other.decrypt_key(encrypted, key) }
        .to raise_error(Moxml::Encryption::DecryptionError)
    end
  end

  describe Moxml::Encryption::Algorithms::RsaPkcs1 do
    it "round-trips key transport" do
      key = OpenSSL::PKey::RSA.generate(2048)
      algo = described_class.new(
        identifier_uri: Moxml::Encryption::RSA_PKCS1_URI,
      )
      cek = OpenSSL::Random.random_bytes(32)
      expect(algo.decrypt_key(algo.encrypt_key(cek, key.public_key), key))
        .to eq(cek)
    end
  end

  describe Moxml::Encryption::Algorithms::ConcatKdf do
    subject(:kdf) { described_class.new }

    it "reconstructs OtherInfo from the spec's bitstring example" do
      # AlgorithmID="0000" (8 zero bits), PartyUInfo="03D8" (11011),
      # PartyVInfo="03D0" (11010) → padded to 3 octets: 00 DE 80.
      params = Moxml::Encryption::Model::ConcatKDFParams.new(
        algorithm_id: "0000",
        party_u_info: "03D8",
        party_v_info: "03D0",
      )
      expect(kdf.other_info_bytes(params)).to eq("\x00\xDE\x80".b)
    end

    it "derives the requested key length deterministically" do
      params = Moxml::Encryption::Model::ConcatKDFParams.new(
        algorithm_id: "00",
        party_u_info: "",
        party_v_info: "",
        supp_pub_info: described_class.encode_attribute([128].pack("N")),
      )
      shared = OpenSSL::Random.random_bytes(32)
      first = kdf.derive(shared_secret: shared, key_length: 16,
                         params: params)
      second = kdf.derive(shared_secret: shared, key_length: 16,
                          params: params)
      expect(first.bytesize).to eq(16)
      expect(first).to eq(second)
    end

    it "produces different output for different shared secrets" do
      params = Moxml::Encryption::Model::ConcatKDFParams.new(
        algorithm_id: "00", party_u_info: "", party_v_info: "",
      )
      a = kdf.derive(shared_secret: OpenSSL::Random.random_bytes(32),
                     key_length: 32, params: params)
      b = kdf.derive(shared_secret: OpenSSL::Random.random_bytes(32),
                     key_length: 32, params: params)
      expect(a).not_to eq(b)
    end
  end

  describe Moxml::Encryption::Algorithms do
    it "registers the XML Encryption 1.1 algorithm URIs" do
      expect(described_class.registered?(:content_cipher,
                                         Moxml::Encryption::AES256_GCM_URI))
        .to be true
      expect(described_class.registered?(:content_cipher,
                                         Moxml::Encryption::AES256_CBC_URI))
        .to be true
      expect(described_class.registered?(:key_transport,
                                         Moxml::Encryption::RSA_OAEP_URI))
        .to be true
      expect(described_class.registered?(:key_agreement,
                                         Moxml::Encryption::ECDH_ES_URI))
        .to be true
      expect(described_class.registered?(:key_wrap,
                                         Moxml::Encryption::KW_AES256_URI))
        .to be true
    end

    it "raises UnknownAlgorithm for unknown URIs" do
      expect do
        described_class.lookup(:content_cipher, "http://example.com/bogus")
      end.to raise_error(Moxml::Encryption::UnknownAlgorithm)
    end
  end

  describe Moxml::Encryption do
    it "resolves short names and full URIs" do
      expect(described_class.algorithm_uri("aes256-gcm"))
        .to eq(Moxml::Encryption::AES256_GCM_URI)
      expect(described_class.algorithm_uri(:aes_128_cbc))
        .to eq(Moxml::Encryption::AES128_CBC_URI)
      expect(described_class.algorithm_uri("rsa-1_5"))
        .to eq(Moxml::Encryption::RSA_PKCS1_URI)
      expect(described_class.algorithm_uri(Moxml::Encryption::ECDH_ES_URI))
        .to eq(Moxml::Encryption::ECDH_ES_URI)
    end

    it "raises on unknown algorithm names" do
      expect { described_class.algorithm_uri("rot13") }
        .to raise_error(Moxml::Encryption::EncryptionError)
    end
  end
end
