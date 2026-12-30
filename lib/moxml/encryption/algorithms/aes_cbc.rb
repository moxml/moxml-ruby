# frozen_string_literal: true

require "openssl"

module Moxml
  module Encryption
    module Algorithms
      # AES-CBC per XML Encryption 1.1 §5.2.3 with the §5.2.1 padding.
      #
      # Wire format: 128-bit IV || ciphertext. Padding is N-1 arbitrary
      # octets followed by the octet N (1..16); decryption reads the last
      # octet and strips that many octets.
      class AesCbc < ContentCipherBase
        KEY_BYTES = {
          AES128_CBC_URI => 16,
          AES192_CBC_URI => 24,
          AES256_CBC_URI => 32,
        }.freeze

        CIPHERS = {
          AES128_CBC_URI => "aes-128-cbc",
          AES192_CBC_URI => "aes-192-cbc",
          AES256_CBC_URI => "aes-256-cbc",
        }.freeze

        BLOCK_BYTES = 16

        KEY_BYTES.each_key { |uri| identifier uri }

        def encrypt(plaintext, key)
          body = plaintext.to_s.b
          padded = body + padding_for(body.bytesize)
          cipher = build_cipher(:encrypt, key)
          iv = OpenSSL::Random.random_bytes(BLOCK_BYTES)
          cipher.iv = iv
          out = update_text(cipher, padded)
          out << cipher.final
          iv + out
        rescue OpenSSL::Cipher::CipherError => e
          raise EncryptionError, "AES-CBC encryption failed: #{e.message}"
        end

        def decrypt(ciphertext, key)
          data = ciphertext.to_s.b
          unless data.bytesize > BLOCK_BYTES &&
              ((data.bytesize - BLOCK_BYTES) % BLOCK_BYTES).zero?
            raise DecryptionError, "AES-CBC ciphertext has invalid length"
          end

          iv = data.byteslice(0, BLOCK_BYTES)
          body = data.byteslice(BLOCK_BYTES, data.bytesize - BLOCK_BYTES)
          cipher = build_cipher(:decrypt, key)
          cipher.iv = iv
          out = update_text(cipher, body)
          out << cipher.final
          strip_padding(out)
        rescue OpenSSL::Cipher::CipherError => e
          raise DecryptionError, "AES-CBC decryption failed: #{e.message}"
        end

        private

        def padding_for(length)
          count = BLOCK_BYTES - (length % BLOCK_BYTES)
          count = BLOCK_BYTES if count.zero?
          OpenSSL::Random.random_bytes(count - 1) + [count].pack("C")
        end

        def strip_padding(data)
          raise DecryptionError, "AES-CBC plaintext is empty" if data.empty?

          count = data.getbyte(data.bytesize - 1)
          if count.zero? || count > BLOCK_BYTES || count > data.bytesize
            raise DecryptionError, "AES-CBC padding is invalid"
          end

          data.byteslice(0, data.bytesize - count)
        end

        def build_cipher(mode, key)
          cipher = OpenSSL::Cipher.new(cipher_name)
          cipher.public_send(mode)
          cipher.padding = 0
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
