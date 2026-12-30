# frozen_string_literal: true

module Moxml
  module Signature
    module XAdES
      module Model
        # xades:SigningCertificateV2 and its xades:Cert children.
        class SigningCertificateV2
          attr_accessor :certs

          def initialize(certs: [])
            @certs = Array(certs)
          end
        end

        # xades:Cert (CertIDTypeV2): CertDigest + optional IssuerSerialV2.
        # `issuer_serial_v2` is the base64 wire form of the DER
        # IssuerAndSerialNumber (RFC 5035).
        class Cert
          attr_accessor :cert_digest, :issuer_serial_v2, :uri

          def initialize(cert_digest:, issuer_serial_v2: nil, uri: nil)
            @cert_digest = cert_digest
            @issuer_serial_v2 = issuer_serial_v2
            @uri = uri
          end
        end

        # xades:CertDigest — ds:DigestMethod + ds:DigestValue (base64).
        class CertDigest
          attr_accessor :digest_method, :digest_value

          def initialize(digest_method:, digest_value:)
            @digest_method = digest_method
            @digest_value = digest_value
          end
        end
      end
    end
  end
end
