# frozen_string_literal: true

require "openssl"

module Moxml
  module Signature
    module Algorithms
      # EdDSA (RFC 8032) XML Signature 1.1 methods.
      #
      # URIs (W3C XML Security Algorithm Cross-Reference, 2021):
      #   - http://www.w3.org/2021/04/xmldsig-more#eddsa-ed25519
      #   - http://www.w3.org/2021/04/xmldsig-more#eddsa-ed448
      #
      # EdDSA is a pure signature algorithm: OpenSSL's #sign and #verify
      # take a nil digest name. Ruby wraps Ed25519/Ed448 keys as a generic
      # OpenSSL::PKey::PKey whose #oid identifies the curve.

      class Eddsa < SignatureMethodBase
        PAIRINGS = {
          "http://www.w3.org/2021/04/xmldsig-more#eddsa-ed25519" => "ED25519",
          "http://www.w3.org/2021/04/xmldsig-more#eddsa-ed448" => "ED448",
        }.freeze

        PAIRINGS.each_key { |uri| identifier uri }

        def initialize(identifier_uri:, parameters: nil)
          super(nil)
          @identifier_uri = identifier_uri
          @parameters = parameters
        end

        def compute_signature(data, key)
          eddsa_key = coerce_key(key)
          eddsa_key.sign(nil, data)
        end

        def verify_signature(data, key, signature)
          eddsa_key = coerce_key(key)
          eddsa_key.verify(nil, signature, data)
        rescue OpenSSL::PKey::PKeyError, ArgumentError
          false
        end

        private

        def coerce_key(key)
          unless key.is_a?(OpenSSL::PKey::PKey)
            raise SignatureKeyError,
                  "EdDSA signature method requires an OpenSSL::PKey::PKey " \
                  "(Ed25519/Ed448), got #{key.class}"
          end

          expected = PAIRINGS.fetch(@identifier_uri)
          unless key.oid == expected
            raise SignatureKeyError,
                  "#{@identifier_uri} requires a #{expected} key, " \
                  "got #{key.oid}"
          end

          key
        end
      end
    end
  end
end
