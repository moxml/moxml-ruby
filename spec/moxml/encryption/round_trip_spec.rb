# frozen_string_literal: true

require "spec_helper"
require "openssl"

RSpec.describe "Moxml XML Encryption round trip" do
  let(:ctx) { Moxml.new(:nokogiri) }
  let(:ns) { { "enc" => Moxml::Encryption::XMLENC_NS } }

  def round_trip(model, context: ctx)
    Moxml::Encryption.to_xml(model, context: context)
  end

  describe "symmetric content encryption (direct CEK)" do
    %w[aes128-gcm aes192-gcm aes256-gcm
       aes128-cbc aes192-cbc aes256-cbc].each do |algo_name|
      it "round-trips #{algo_name} through XML" do
        algorithm = Moxml::Encryption.algorithm_uri(algo_name)
        cipher = Moxml::Encryption::Algorithms.lookup(
          :content_cipher, algorithm
        ).new(identifier_uri: algorithm)
        cek = OpenSSL::Random.random_bytes(cipher.key_bytes)

        model = Moxml::Encryption.encrypt(
          "confidential payload for #{algo_name}",
          key: cek, algorithm: algo_name,
        )
        xml = round_trip(model)
        expect(Moxml::Encryption.decrypt(xml, key: cek))
          .to eq("confidential payload for #{algo_name}")
        expect(Moxml::Encryption.decrypt(model, key: cek))
          .to eq("confidential payload for #{algo_name}")
      end
    end

    it "preserves Type, MimeType, Encoding and Id" do
      cek = OpenSSL::Random.random_bytes(32)
      model = Moxml::Encryption.encrypt(
        "<secret/>",
        key: cek, algorithm: "aes256-gcm",
        id: "ENC-1",
        type: Moxml::Encryption::ENC_ELEMENT_TYPE,
        mime_type: "application/xml",
        encoding: "UTF-8"
      )
      parsed = Moxml::Encryption::Parser.new(context: ctx)
        .parse(round_trip(model))
      expect(parsed.id).to eq("ENC-1")
      expect(parsed.type).to eq(Moxml::Encryption::ENC_ELEMENT_TYPE)
      expect(parsed.mime_type).to eq("application/xml")
      expect(parsed.encoding).to eq("UTF-8")
    end

    it "rejects a wrong content key" do
      model = Moxml::Encryption.encrypt("payload",
                                        key: OpenSSL::Random.random_bytes(32))
      expect do
        Moxml::Encryption.decrypt(round_trip(model),
                                  key: OpenSSL::Random.random_bytes(32))
      end.to raise_error(Moxml::Encryption::DecryptionError)
    end

    it "rejects an inconsistent KeySize element" do
      cek = OpenSSL::Random.random_bytes(32)
      model = Moxml::Encryption.encrypt("payload", key: cek,
                                                   type: nil)
      model.encryption_method.key_size = 128
      expect { Moxml::Encryption.decrypt(model, key: cek) }
        .to raise_error(Moxml::Encryption::DecryptionError)
    end

    it "rejects a KeySize inconsistent with the algorithm at encrypt time" do
      expect do
        Moxml::Encryption.encrypt("payload",
                                  key: OpenSSL::Random.random_bytes(32),
                                  algorithm: "aes256-gcm", key_size: 128)
      end.to raise_error(Moxml::Encryption::EncryptionError)
    end
  end

  describe "RSA key transport" do
    let(:rsa_key) { OpenSSL::PKey::RSA.generate(2048) }

    it "wraps a generated CEK with rsa-oaep-mgf1p" do
      model = Moxml::Encryption.encrypt(
        "rsa-secret", key: rsa_key.public_key, algorithm: "aes256-gcm"
      )
      encrypted_key = model.key_info.encrypted_keys.first
      expect(encrypted_key.encryption_method.algorithm)
        .to eq(Moxml::Encryption::RSA_OAEP_MGF1P_URI)

      xml = round_trip(model)
      expect(Moxml::Encryption.decrypt(xml, key: rsa_key)).to eq("rsa-secret")
    end

    it "decrypts with the public key alone producing failure not silence" do
      model = Moxml::Encryption.encrypt(
        "rsa-secret", key: rsa_key.public_key
      )
      xml = round_trip(model)
      expect { Moxml::Encryption.decrypt(xml, key: rsa_key.public_key) }
        .to raise_error(Moxml::Encryption::DecryptionError)
    end

    it "wraps with xmlenc11 rsa-oaep using SHA-256 and MGF1-SHA-256" do
      model = Moxml::Encryption.encrypt(
        "rsa-oaep-1.1", key: rsa_key.public_key,
                        algorithm: "aes128-gcm",
                        key_algorithm: "rsa-oaep",
                        digest_method: "sha256",
                        mgf_algorithm: "mgf1sha256"
      )
      method = model.key_info.encrypted_keys.first.encryption_method
      expect(method.digest_method).to eq(Moxml::Encryption::SHA256_URI)
      expect(method.mgf_algorithm).to eq(Moxml::Encryption::MGF1_SHA256_URI)

      xml = round_trip(model)
      expect(xml).to include("MGF")
      expect(Moxml::Encryption.decrypt(xml, key: rsa_key))
        .to eq("rsa-oaep-1.1")
    end

    it "supports OAEPparams labels" do
      model = Moxml::Encryption.encrypt(
        "labelled", key: rsa_key.public_key,
                    key_algorithm: "rsa-oaep",
                    digest_method: "sha256",
                    mgf_algorithm: "mgf1sha256",
                    oaep_params: "my-label".b
      )
      xml = round_trip(model)
      expect(Moxml::Encryption.decrypt(xml, key: rsa_key)).to eq("labelled")
    end

    it "supports RSA-PKCS1v1.5" do
      model = Moxml::Encryption.encrypt(
        "pkcs1-secret", key: rsa_key.public_key,
                        key_algorithm: "rsa-1_5"
      )
      expect(model.key_info.encrypted_keys.first.encryption_method.algorithm)
        .to eq(Moxml::Encryption::RSA_PKCS1_URI)
      expect(Moxml::Encryption.decrypt(round_trip(model), key: rsa_key))
        .to eq("pkcs1-secret")
    end

    it "preserves EncryptedKey metadata (Recipient, Id, ReferenceList)" do
      model = Moxml::Encryption.encrypt(
        "metadata", key: rsa_key.public_key,
                    id: "data-1",
                    encrypted_key_id: "key-1",
                    recipient: "alice",
                    carried_key_name: "shared-key",
                    reference_list: [{ uri: "#data-1" }, { uri: "#other", type: :key }]
      )
      parsed = Moxml::Encryption::Parser.new(context: ctx)
        .parse(round_trip(model))
      key = parsed.key_info.encrypted_keys.first
      expect(key.id).to eq("key-1")
      expect(key.recipient).to eq("alice")
      expect(key.carried_key_name).to eq("shared-key")
      expect(key.reference_list.data_references).to eq(["#data-1"])
      expect(key.reference_list.key_references).to eq(["#other"])
      expect(Moxml::Encryption.decrypt(parsed, key: rsa_key))
        .to eq("metadata")
    end

    it "rejects decryption with the wrong RSA key" do
      model = Moxml::Encryption.encrypt("payload",
                                        key: rsa_key.public_key)
      other = OpenSSL::PKey::RSA.generate(2048)
      expect { Moxml::Encryption.decrypt(model, key: other) }
        .to raise_error(Moxml::Encryption::DecryptionError)
    end
  end

  describe "ECDH-ES key agreement" do
    %w[prime256v1 secp384r1 secp521r1].each do |curve|
      it "round-trips with #{curve}" do
        ec_key = OpenSSL::PKey::EC.generate(curve)
        model = Moxml::Encryption.encrypt(
          "ecdh-secret-#{curve}", key: ec_key, algorithm: "aes256-gcm"
        )
        encrypted_key = model.key_info.encrypted_keys.first
        agreement = encrypted_key.key_info.agreement_methods.first
        expect(agreement.algorithm).to eq(Moxml::Encryption::ECDH_ES_URI)
        expect(agreement.key_derivation_method.algorithm)
          .to eq(Moxml::Encryption::CONCAT_KDF_URI)
        expect(encrypted_key.encryption_method.algorithm)
          .to eq(Moxml::Encryption::KW_AES256_URI)

        xml = round_trip(model)
        expect(Moxml::Encryption.decrypt(xml, key: ec_key))
          .to eq("ecdh-secret-#{curve}")
        cek = Moxml::Encryption.decrypt_key(
          encrypted_key_element(xml), key: ec_key
        )
        expect(cek.bytesize).to eq(32)
      end
    end

    it "round-trips with explicit KeyWrap and ConcatKDF party info" do
      ec_key = OpenSSL::PKey::EC.generate("prime256v1")
      params = Moxml::Encryption::Model::ConcatKDFParams.new(
        algorithm_id: "0000",
        party_u_info: "03D8",
        party_v_info: "03D0",
        supp_pub_info:
          Moxml::Encryption::Algorithms::ConcatKdf
            .encode_attribute([128].pack("N")),
        digest_method: Moxml::Encryption::SHA256_URI,
      )
      model = Moxml::Encryption.encrypt(
        "custom-kdf", key: ec_key,
                      algorithm: "aes128-gcm",
                      key_wrap: "kw-aes128",
                      concat_kdf_params: params
      )
      xml = round_trip(model)
      expect(xml).to include('PartyUInfo="03D8"')
      expect(Moxml::Encryption.decrypt(xml, key: ec_key))
        .to eq("custom-kdf")
    end

    it "rejects decryption with a different EC key" do
      ec_key = OpenSSL::PKey::EC.generate("prime256v1")
      other = OpenSSL::PKey::EC.generate("prime256v1")
      model = Moxml::Encryption.encrypt("payload", key: ec_key)
      expect { Moxml::Encryption.decrypt(model, key: other) }
        .to raise_error(Moxml::Encryption::DecryptionError)
    end

    def encrypted_key_element(xml)
      doc = ctx.parse(xml)
      doc.xpath("//enc:EncryptedKey", ns)
        .find { |n| n.is_a?(Moxml::Element) }
    end
  end

  describe "CipherReference" do
    let(:cek) { OpenSSL::Random.random_bytes(32) }

    it "encrypts to an external CipherReference and decrypts via resolver" do
      stored = nil
      model = Moxml::Encryption.encrypt(
        "external payload", key: cek, algorithm: "aes256-gcm",
                            cipher_reference_uri: "https://example.com/cipher.bin",
                            on_ciphertext: ->(bytes) { stored = bytes }
      )
      expect(model.cipher_reference?).to be true
      expect(model.cipher_reference.uri).to eq(
        "https://example.com/cipher.bin",
      )
      expect(stored).to be_a(String)

      xml = round_trip(model)
      expect(xml).to include("CipherReference")
      expect(xml).not_to include("CipherValue")

      expect(
        Moxml::Encryption.decrypt(
          xml, key: cek,
               cipher_reference_resolver: { "https://example.com/cipher.bin" => stored }
        ),
      ).to eq("external payload")

      expect(
        Moxml::Encryption.decrypt(
          xml, key: cek,
               cipher_reference_resolver: ->(_uri) { stored }
        ),
      ).to eq("external payload")
    end

    it "applies CipherReference transforms (base64)" do
      stored_b64 = nil
      model = Moxml::Encryption.encrypt(
        "transform payload", key: cek,
                             cipher_reference_uri: "urn:example:cipher",
                             cipher_reference_transforms: ["http://www.w3.org/2000/09/xmldsig#base64"],
                             on_ciphertext: ->(bytes) { stored_b64 = Moxml::Signature.encode64(bytes) }
      )
      xml = round_trip(model)
      expect(xml).to include("Transforms")
      expect(
        Moxml::Encryption.decrypt(
          xml, key: cek,
               cipher_reference_resolver: { "urn:example:cipher" => stored_b64 }
        ),
      ).to eq("transform payload")
    end

    it "refuses to fetch external content without a resolver" do
      model = Moxml::Encryption.encrypt(
        "no network", key: cek,
                      cipher_reference_uri: "https://example.com/cipher.bin",
                      on_ciphertext: ->(_bytes) {}
      )
      expect { Moxml::Encryption.decrypt(round_trip(model), key: cek) }
        .to raise_error(Moxml::Encryption::CipherReferenceError, /resolver/)
    end

    it "raises when the resolver has no entry for the URI" do
      model = Moxml::Encryption.encrypt(
        "missing", key: cek,
                   cipher_reference_uri: "https://example.com/a",
                   on_ciphertext: ->(_bytes) {}
      )
      expect do
        Moxml::Encryption.decrypt(round_trip(model), key: cek,
                                                     cipher_reference_resolver: {})
      end.to raise_error(Moxml::Encryption::CipherReferenceError)
    end
  end

  describe "element encryption" do
    let(:cek) { OpenSSL::Random.random_bytes(32) }

    it "encrypts and replaces an element, then decrypts in place" do
      doc = ctx.parse("<doc><public>ok</public><secret>Hello</secret></doc>")
      secret = doc.at_xpath("//secret")
      model = Moxml::Encryption.encrypt_element(
        secret, key: cek, algorithm: "aes256-gcm"
      )
      expect(model.type).to eq(Moxml::Encryption::ENC_ELEMENT_TYPE)

      xml = doc.to_xml(indent: 0)
      expect(xml).not_to include("Hello")
      expect(xml).to include("EncryptedData")

      encrypted = doc.at_xpath("//enc:EncryptedData", ns)
      decrypted = Moxml::Encryption.decrypt_element(encrypted, key: cek)
      expect(decrypted.name).to eq("secret")
      expect(decrypted.text).to eq("Hello")
      expect(doc.at_xpath("//secret")).not_to be_nil
      expect(doc.at_xpath("//public").text).to eq("ok")
    end

    it "encrypts and decrypts the document root" do
      doc = ctx.parse("<secret>root text</secret>")
      Moxml::Encryption.encrypt_element(doc.root, key: cek)
      expect(doc.root.name).to eq("EncryptedData")
      root = Moxml::Encryption.decrypt_element(doc.root, key: cek)
      expect(root.name).to eq("secret")
      expect(root.text).to eq("root text")
    end

    it "replaces encrypted Content with plaintext text" do
      doc = ctx.parse("<doc><value>old</value></doc>")
      model = Moxml::Encryption.encrypt(
        "new content", key: cek,
                       type: Moxml::Encryption::ENC_CONTENT_TYPE
      )
      encrypted_el = Moxml::Encryption::Serializer.new(context: ctx)
        .build_element(model, doc)
      doc.at_xpath("//value").add_previous_sibling(encrypted_el)
      doc.at_xpath("//value").remove
      result = Moxml::Encryption.decrypt_element(encrypted_el, key: cek)
      expect(result).to eq("new content")
      expect(doc.at_xpath("//doc").text).to eq("new content")
    end
  end

  describe "serialization and parsing details" do
    it "parses namespace-prefix variants (xenc, default namespace)" do
      cek = OpenSSL::Random.random_bytes(32)
      model = Moxml::Encryption.encrypt("prefix-test", key: cek)
      xml = round_trip(model)
        .gsub("enc:", "xenc:")
        .gsub("xmlns:enc=", "xmlns:xenc=")
      expect(Moxml::Encryption.decrypt(xml, key: cek)).to eq("prefix-test")
    end

    it "round-trips an EncryptedKey model on its own" do
      rsa_key = OpenSSL::PKey::RSA.generate(2048)
      model = Moxml::Encryption.encrypt("key-only", key: rsa_key.public_key)
      encrypted_key = model.key_info.encrypted_keys.first
      xml = round_trip(encrypted_key)
      expect(xml).to include("EncryptedKey")
      parsed = Moxml::Encryption::Parser.new(context: ctx)
        .parse_encrypted_key(xml)
      expect(Moxml::Encryption.decrypt_key(parsed, key: rsa_key).bytesize)
        .to eq(32)
    end

    it "round-trips via the REXML adapter" do
      rexml_ctx = Moxml.new(:rexml)
      cek = OpenSSL::Random.random_bytes(32)
      model = Moxml::Encryption.encrypt("rexml payload", key: cek)
      xml = round_trip(model, context: rexml_ctx)
      expect(Moxml::Encryption.decrypt(xml, key: cek, context: rexml_ctx))
        .to eq("rexml payload")
    end
  end
end
