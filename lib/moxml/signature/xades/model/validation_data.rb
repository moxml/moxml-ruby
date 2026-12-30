# frozen_string_literal: true

module Moxml
  module Signature
    module XAdES
      module Model
        # xades:CertificateValues — X.509 certificates (raw DER bytes)
        # needed to validate the signature.
        class CertificateValues
          attr_accessor :id, :certificates

          def initialize(id: nil, certificates: [])
            @id = id
            @certificates = Array(certificates)
          end
        end

        # xades:RevocationValues — CRLs and OCSP responses (raw DER
        # bytes) needed to validate the signature.
        class RevocationValues
          attr_accessor :id, :crl_values, :ocsp_values

          def initialize(id: nil, crl_values: [], ocsp_values: [])
            @id = id
            @crl_values = Array(crl_values)
            @ocsp_values = Array(ocsp_values)
          end
        end
      end
    end
  end
end
