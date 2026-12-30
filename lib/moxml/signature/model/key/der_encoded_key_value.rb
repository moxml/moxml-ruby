# frozen_string_literal: true

require "openssl"

module Moxml
  module Signature
    module Model
      module Key
        # dsig11:DEREncodedKeyValue — base64-encoded SubjectPublicKeyInfo
        # DER (RFC 5280) per XML Signature 1.1 §4.5.2.2. Carries the whole
        # key so any algorithm OpenSSL understands (RSA, EC, Ed25519, …)
        # can be reconstructed without algorithm-specific XML fields.
        class DEREncodedKeyValue
          attr_accessor :value

          def initialize(value:)
            @value = value
          end

          # Build from an OpenSSL key's SubjectPublicKeyInfo DER bytes.
          def self.from_der(der)
            new(value: ::Moxml::Signature.encode64(der))
          end

          # Build from an OpenSSL key (public or private; the public
          # SubjectPublicKeyInfo is extracted).
          def self.from_key(key)
            new(value: ::Moxml::Signature.encode64(key.public_to_der))
          end

          # Base64 wire value → raw SubjectPublicKeyInfo DER octets.
          def der
            ::Moxml::Signature.decode64(value.to_s.gsub(Moxml::RactorLocal.regexp(/\s+/), ""))
          end

          # Parse back into an OpenSSL key (public part).
          def to_key
            OpenSSL::PKey.read(der)
          rescue OpenSSL::PKey::PKeyError, ArgumentError
            nil
          end
        end
      end
    end
  end
end
