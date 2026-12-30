# frozen_string_literal: true

module Moxml
  module Encryption
    module Algorithms
      # Base class for content encryption algorithms (AES-CBC / AES-GCM).
      #
      # Subclasses declare one or more `identifier` URIs and map each URI
      # to its key size in bytes via `KEY_BYTES`.
      class ContentCipherBase
        class << self
          def identifier(uri)
            @identifier_uris = ((@identifier_uris || []) + [uri]).freeze
            Algorithms.register(:content_cipher, uri, self)
          end

          def identifier_uris
            @identifier_uris || [].freeze
          end
        end

        attr_reader :identifier_uri

        def initialize(identifier_uri:)
          @identifier_uri = identifier_uri
        end

        # Key size in bytes implied by the algorithm URI.
        def key_bytes
          self.class::KEY_BYTES.fetch(@identifier_uri) do
            raise UnknownAlgorithm.new(:content_cipher, @identifier_uri)
          end
        end

        def encrypt(_plaintext, _key)
          raise NotImplementedError,
                "#{self.class} must implement #encrypt"
        end

        def decrypt(_ciphertext, _key)
          raise NotImplementedError,
                "#{self.class} must implement #decrypt"
        end

        private

        def coerce_key(key)
          unless key.is_a?(String)
            raise EncryptionKeyError,
                  "content cipher key must be a raw byte String, " \
                  "got #{key.class}"
          end

          raw = key.b
          return raw if raw.bytesize == key_bytes

          raise EncryptionKeyError,
                "#{@identifier_uri} requires a #{key_bytes}-byte key, " \
                "got #{raw.bytesize}"
        end

        def cipher_name
          self.class::CIPHERS.fetch(@identifier_uri) do
            raise UnknownAlgorithm.new(:content_cipher, @identifier_uri)
          end
        end
      end
    end
  end
end
