# frozen_string_literal: true

require "openssl"

module Moxml
  module Encryption
    module Algorithms
      # AES Key Wrap per RFC 3394 (XML Encryption 1.1 §5.7.2).
      class AesKeyWrap < KeyWrapBase
        KEY_BYTES = {
          KW_AES128_URI => 16,
          KW_AES192_URI => 24,
          KW_AES256_URI => 32,
        }.freeze

        CIPHERS = {
          KW_AES128_URI => "aes-128-wrap",
          KW_AES192_URI => "aes-192-wrap",
          KW_AES256_URI => "aes-256-wrap",
        }.freeze

        KEY_BYTES.each_key { |uri| identifier uri }

        def wrap(key, kek)
          key_bytes = key.to_s.b
          unless key_bytes.bytesize >= 16 && (key_bytes.bytesize % 8).zero?
            raise EncryptionKeyError,
                  "AES KeyWrap input must be a multiple of 8 bytes, " \
                  "at least 16 bytes, got #{key_bytes.bytesize}"
          end

          cipher = build_cipher(:encrypt, kek)
          out = cipher.update(key_bytes)
          out << cipher.final
          out
        rescue OpenSSL::Cipher::CipherError => e
          raise EncryptionKeyError, "AES KeyWrap failed: #{e.message}"
        end

        def unwrap(wrapped, kek)
          data = wrapped.to_s.b
          unless data.bytesize >= 24 && (data.bytesize % 8).zero?
            raise DecryptionError, "AES KeyWrap input has invalid length"
          end

          cipher = build_cipher(:decrypt, kek)
          out = cipher.update(data)
          out << cipher.final
          out
        rescue OpenSSL::Cipher::CipherError => e
          raise DecryptionError, "AES KeyWrap integrity check failed: #{e.message}"
        end

        private

        def build_cipher(mode, kek)
          cipher = OpenSSL::Cipher.new(
            CIPHERS.fetch(@identifier_uri) do
              raise UnknownAlgorithm.new(:key_wrap, @identifier_uri)
            end,
          )
          cipher.public_send(mode)
          cipher.key = coerce_kek(kek)
          cipher
        end

        def coerce_kek(kek)
          unless kek.is_a?(String)
            raise EncryptionKeyError,
                  "AES KeyWrap KEK must be a raw byte String, got #{kek.class}"
          end

          raw = kek.b
          return raw if raw.bytesize == key_bytes

          raise EncryptionKeyError,
                "#{@identifier_uri} requires a #{key_bytes}-byte KEK, " \
                "got #{raw.bytesize}"
        end
      end
    end
  end
end
