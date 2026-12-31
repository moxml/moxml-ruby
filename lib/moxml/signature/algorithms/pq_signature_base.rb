# frozen_string_literal: true

require "openssl"

module Moxml
  module Signature
    module Algorithms
      # Shared implementation for the post-quantum signature methods in
      # draft-eastlake-rfc9231bis-xmlsec-uris-12: ML-DSA (FIPS 204) and
      # SLH-DSA (FIPS 205).
      #
      # Both are pure signatures over the canonicalized SignedInfo
      # octets, optionally bound to a SignatureContext (0..255 octets).
      # Ruby's OpenSSL 3.5+ provider exposes both families; key
      # verification checks the SubjectPublicKeyInfo algorithm OID so a
      # key for a different parameter set can never be accepted.
      class PqSignatureBase < SignatureMethodBase
        class << self
          attr_reader :pairings

          def pair(uri, openssl:, oid:, family:)
            frozen_uri = uri.to_s.dup.freeze
            entry = {
              openssl: openssl.to_s.dup.freeze,
              oid: oid.to_s.dup.freeze,
              family: family,
            }.freeze
            @pairings = (@pairings || {}).merge(frozen_uri => entry).freeze
            identifier frozen_uri
          end

          def pairing_for(uri)
            pairings.fetch(uri)
          end
        end

        def initialize(identifier_uri:, parameters: nil)
          super(parameters)
          @identifier_uri = identifier_uri
          @parameters = parameters.is_a?(Hash) ? parameters : {}
        end

        def compute_signature(data, key)
          pq_key = coerce_key(key)
          pq_key.sign(nil, data, openssl_options)
        rescue OpenSSL::PKey::PKeyError => e
          raise SigningError.new(
            "post-quantum signing failed: #{e.message}",
            algorithm: @identifier_uri,
          )
        end

        def verify_signature(data, key, signature)
          pq_key = coerce_key(key)
          pq_key.verify(nil, signature, data, openssl_options)
        rescue OpenSSL::PKey::PKeyError, ArgumentError, SignatureKeyError
          false
        end

        # The context actually used for this operation. Verifier passes
        # :signature_context_resolved after applying application policy;
        # signer passes :signature_context directly.
        def resolved_context
          return @parameters[:signature_context_resolved] if
            @parameters.key?(:signature_context_resolved)

          context = @parameters[:signature_context]
          context.nil? ? +"".b : context.to_s.b
        end

        private

        def openssl_options
          context = resolved_context
          return {} if context.empty?

          { "hexcontext-string" => context.unpack1("H*") }
        end

        def coerce_key(key)
          unless key.is_a?(OpenSSL::PKey::PKey)
            raise SignatureKeyError,
                  "#{@identifier_uri} requires an OpenSSL::PKey::PKey, " \
                  "got #{key.class}"
          end

          expected = self.class.pairing_for(@identifier_uri)
          actual_oid = spki_oid(key)
          if actual_oid != expected[:oid]
            raise SignatureKeyError,
                  "#{@identifier_uri} requires a #{expected[:openssl]} key " \
                  "(OID #{expected[:oid]}), got OID #{actual_oid.inspect}"
          end

          key
        end

        def spki_oid(key)
          der = key.public_to_der
          asn = OpenSSL::ASN1.decode(der)
          algorithm = asn.value[0]
          oid = algorithm.value.find { |v| v.is_a?(OpenSSL::ASN1::ObjectId) }
          oid&.oid
        rescue OpenSSL::ASN1::ASN1Error, OpenSSL::PKey::PKeyError
          nil
        end
      end
    end
  end
end
