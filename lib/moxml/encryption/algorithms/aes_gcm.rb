# frozen_string_literal: true

require "openssl"

module Moxml
  module Encryption
    module Algorithms
      # AES-GCM per XML Encryption 1.1 §5.2.4.
      #
      # Wire format: 96-bit IV || ciphertext || 128-bit authentication tag.
      # No padding.
      class AesGcm < ContentCipherBase
        KEY_BYTES = {
          AES128_GCM_URI => 16,
          AES192_GCM_URI => 24,
          AES256_GCM_URI => 32,
        }.freeze

        CIPHERS = {
          AES128_GCM_URI => "aes-128-gcm",
          AES192_GCM_URI => "aes-192-gcm",
          AES256_GCM_URI => "aes-256-gcm",
        }.freeze

        IV_BYTES = 12
        TAG_BYTES = 16

        KEY_BYTES.each_key { |uri| identifier uri }

        def encrypt(plaintext, key)
          cipher = build_cipher(:encrypt, key)
          iv = OpenSSL::Random.random_bytes(IV_BYTES)
          cipher.iv = iv
          cipher.auth_data = ""
          body = update_text(cipher, plaintext.to_s.b)
          body << cipher.final
          iv + body + cipher.auth_tag(TAG_BYTES)
        rescue OpenSSL::Cipher::CipherError => e
          raise EncryptionError, "AES-GCM encryption failed: #{e.message}"
        end

        def decrypt(ciphertext, key)
          data = ciphertext.to_s.b
          if data.bytesize < IV_BYTES + TAG_BYTES
            raise DecryptionError, "AES-GCM ciphertext is too short"
          end

          iv = data.byteslice(0, IV_BYTES)
          tag = data.byteslice(data.bytesize - TAG_BYTES, TAG_BYTES)
          body = data.byteslice(IV_BYTES, data.bytesize - IV_BYTES - TAG_BYTES)

          cipher = build_cipher(:decrypt, key)
          cipher.iv = iv
          cipher.auth_tag = tag
          cipher.auth_data = ""
          out = update_text(cipher, body)
          out << cipher.final
          out
        rescue OpenSSL::Cipher::CipherError => e
          raise DecryptionError, "AES-GCM authentication failed: #{e.message}"
        end

        private

        def build_cipher(mode, key)
          cipher = OpenSSL::Cipher.new(cipher_name)
          cipher.public_send(mode)
          cipher.key = coerce_key(key)
          cipher
        end

        def update_text(cipher, data)
          (cipher.update(data) || +"").b
        end
      end
    end
  end
end
