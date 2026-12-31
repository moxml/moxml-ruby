# frozen_string_literal: true

module Moxml
  module Encryption
    module Algorithms
      # Base class for key transport algorithms (RSA-OAEP, RSA-v1.5).
      #
      # The algorithm instance receives the parsed Model::EncryptionMethod
      # so parameterized schemes can read ds:DigestMethod, xenc11:MGF and
      # xenc:OAEPparams.
      class KeyTransportBase
        class << self
          def identifier(uri)
            frozen_uri = uri.to_s.dup.freeze
            @identifier_uris = ((@identifier_uris || []) + [frozen_uri]).freeze
            Algorithms.register(:key_transport, frozen_uri, self)
          end

          def identifier_uris
            @identifier_uris || [].freeze
          end
        end

        attr_reader :identifier_uri, :method

        def initialize(identifier_uri:, method: nil)
          @identifier_uri = identifier_uri
          @method = method
        end

        def encrypt_key(_content_key, _key)
          raise NotImplementedError,
                "#{self.class} must implement #encrypt_key"
        end

        def decrypt_key(_ciphertext, _key)
          raise NotImplementedError,
                "#{self.class} must implement #decrypt_key"
        end
      end
    end
  end
end
