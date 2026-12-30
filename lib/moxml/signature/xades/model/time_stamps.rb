# frozen_string_literal: true

module Moxml
  module Signature
    module XAdES
      module Model
        # Base class for XAdES time-stamp containers.
        #
        # `encapsulated_time_stamp` is the raw DER bytes of the RFC 3161
        # TimeStampToken (base64 on the wire).
        class TimeStamp
          attr_accessor :id, :canonicalization_method,
                        :encapsulated_time_stamp, :namespace

          def initialize(id: nil, canonicalization_method: nil,
                         encapsulated_time_stamp: nil, namespace: nil)
            @id = id
            @canonicalization_method = canonicalization_method
            @encapsulated_time_stamp = encapsulated_time_stamp
            @namespace = namespace
          end
        end

        # xades:SignatureTimeStamp — covers ds:SignatureValue.
        class SignatureTimeStamp < TimeStamp; end

        # xades:SigAndRefsTimeStamp — XAdES-X; covers SignatureValue,
        # SignatureTimeStamp, CompleteCertificateRefs and
        # CompleteRevocationRefs.
        class SigAndRefsTimeStamp < TimeStamp; end

        # xades:RefsOnlyTimeStamp — XAdES-X; covers CompleteCertificateRefs
        # and CompleteRevocationRefs.
        class RefsOnlyTimeStamp < TimeStamp; end

        # xades:ArchiveTimeStamp — XAdES-A / XAdES-LTA. Emitted in the
        # EN 319 132-1 XAdES 1.3.2 namespace; parsed in both 1.3.2 and
        # 1.4.1 namespaces.
        class ArchiveTimeStamp < TimeStamp; end
      end
    end
  end
end
