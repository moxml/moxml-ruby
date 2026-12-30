# frozen_string_literal: true

require "openssl"

module Moxml
  module Signature
    # Builds Model::KeyInfo structures from real OpenSSL keys and
    # certificates. Companion to KeyExtractor (which goes XML → key).
    #
    # Key type dispatch:
    #   - OpenSSL::PKey::RSA         → ds:RSAKeyValue
    #   - OpenSSL::PKey::EC          → dsig11:ECKeyValue (uncompressed point)
    #   - Ed25519 / Ed448 / other    → dsig11:DEREncodedKeyValue (SPKI DER)
    #
    # Certificates produce ds:X509Data carrying base64 DER.
    class KeyInfoBuilder
      CURVE_URI = {
        "prime256v1" => "urn:oid:1.2.840.10045.3.1.7",
        "secp256r1" => "urn:oid:1.2.840.10045.3.1.7",
        "secp384r1" => "urn:oid:1.3.132.0.34",
        "secp521r1" => "urn:oid:1.3.132.0.35",
      }.freeze

      def from_key(key, key_name: nil)
        Model::KeyInfo.new(
          key_name: key_name,
          key_value: key_value_for(key),
        )
      end

      def from_certificate(certificate, chain: [], key_name: nil,
                           include_key_value: false)
        x509 = Model::Key::X509Data.new(
          certificates: [certificate, *chain].map { |c| cert_to_base64(c) },
        )
        Model::KeyInfo.new(
          key_name: key_name,
          x509_data: x509,
          key_value: include_key_value ? key_value_for(public_key_of(certificate)) : nil,
        )
      end

      def key_value_for(key)
        case key
        when OpenSSL::PKey::RSA then rsa_key_value(key)
        when OpenSSL::PKey::EC then ec_key_value(key)
        else der_encoded_key_value(key)
        end
      end

      def rsa_key_value(key)
        Model::KeyValue.new(
          rsa_key_value: Model::Key::RSAKeyValue.new(
            modulus: base64_bn(key.n),
            exponent: base64_bn(key.e),
          ),
        )
      end

      def ec_key_value(key)
        uri = CURVE_URI.fetch(key.group.curve_name) do
          raise SignatureKeyError,
                "unsupported EC curve #{key.group.curve_name.inspect} " \
                "for ECKeyValue"
        end
        Model::KeyValue.new(
          ec_key_value: Model::Key::ECKeyValue.new(
            named_curve_uri: uri,
            public_key: Signature.encode64(
              key.public_key.to_octet_string(:uncompressed),
            ),
          ),
        )
      end

      def der_encoded_key_value(key)
        Model::KeyValue.new(
          der_encoded_key_value: Model::Key::DEREncodedKeyValue.from_key(key),
        )
      end

      def x509_data_for(certificate, chain: [])
        Model::Key::X509Data.new(
          certificates: [certificate, *chain].map { |c| cert_to_base64(c) },
        )
      end

      private

      def base64_bn(number)
        Signature.encode64(number.to_s(2))
      end

      def cert_to_base64(certificate)
        cert = if certificate.is_a?(OpenSSL::X509::Certificate)
                 certificate
               else
                 OpenSSL::X509::Certificate.new(certificate)
               end
        Signature.encode64(cert.to_der)
      end

      def public_key_of(certificate)
        cert = if certificate.is_a?(OpenSSL::X509::Certificate)
                 certificate
               else
                 OpenSSL::X509::Certificate.new(certificate)
               end
        cert.public_key
      end
    end
  end
end
