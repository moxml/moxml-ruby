# frozen_string_literal: true

require "openssl"

module Moxml
  module Encryption
    module Algorithms
      # RSAES-PKCS1-v1_5 key transport (XML Encryption 1.1 §5.5.1).
      #
      # Retained for compatibility only; XML Encryption documents note
      # Bleichenbacher-style attacks against PKCS#1 v1.5.
      class RsaPkcs1 < KeyTransportBase
        identifier RSA_PKCS1_URI

        def encrypt_key(content_key, key)
          rsa = coerce_rsa(key)
          rsa.encrypt(content_key.to_s.b, { "rsa_padding_mode" => "pkcs1" })
        rescue OpenSSL::PKey::PKeyError => e
          raise EncryptionError, "RSA-PKCS1 encryption failed: #{e.message}"
        end

        def decrypt_key(ciphertext, key)
          rsa = coerce_rsa(key)
          unless rsa.private?
            raise EncryptionKeyError,
                  "RSA-PKCS1 decryption requires the private key"
          end

          rsa.decrypt(ciphertext.to_s.b, { "rsa_padding_mode" => "pkcs1" })
        rescue OpenSSL::PKey::PKeyError => e
          raise DecryptionError, "RSA-PKCS1 decryption failed: #{e.message}"
        end

        private

        def coerce_rsa(key)
          return key if key.is_a?(OpenSSL::PKey::RSA)

          raise EncryptionKeyError,
                "RSA-PKCS1 requires OpenSSL::PKey::RSA, got #{key.class}"
        end
      end
    end
  end
end
