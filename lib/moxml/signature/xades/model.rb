# frozen_string_literal: true

module Moxml
  module Signature
    module XAdES
      module Model
        autoload :QualifyingProperties,
                 "moxml/signature/xades/model/qualifying_properties"
        autoload :SignedProperties,
                 "moxml/signature/xades/model/qualifying_properties"
        autoload :SignedSignatureProperties,
                 "moxml/signature/xades/model/qualifying_properties"
        autoload :UnsignedProperties,
                 "moxml/signature/xades/model/qualifying_properties"
        autoload :UnsignedSignatureProperties,
                 "moxml/signature/xades/model/qualifying_properties"
        autoload :SigningCertificateV2,
                 "moxml/signature/xades/model/signing_certificate"
        autoload :Cert, "moxml/signature/xades/model/signing_certificate"
        autoload :CertDigest,
                 "moxml/signature/xades/model/signing_certificate"
        autoload :TimeStamp, "moxml/signature/xades/model/time_stamps"
        autoload :SignatureTimeStamp,
                 "moxml/signature/xades/model/time_stamps"
        autoload :SigAndRefsTimeStamp,
                 "moxml/signature/xades/model/time_stamps"
        autoload :RefsOnlyTimeStamp,
                 "moxml/signature/xades/model/time_stamps"
        autoload :ArchiveTimeStamp,
                 "moxml/signature/xades/model/time_stamps"
        autoload :CertificateValues,
                 "moxml/signature/xades/model/validation_data"
        autoload :RevocationValues,
                 "moxml/signature/xades/model/validation_data"
        autoload :RenewedDigestsV2,
                 "moxml/signature/xades/model/renewed_digests"
        autoload :RecomputedDigestValue,
                 "moxml/signature/xades/model/renewed_digests"
      end
    end
  end
end
