# frozen_string_literal: true

module Moxml
  module Signature
    module Algorithms
      # ML-DSA (FIPS 204) signature methods per
      # draft-eastlake-rfc9231bis-xmlsec-uris-12 section 3.3.15.
      class MlDsa < PqSignatureBase
        NS = "http://www.w3.org/2026/08/xmldsig-more#"

        pair "#{NS}ml-dsa-44", openssl: "ML-DSA-44",
                               oid: "2.16.840.1.101.3.4.3.17",
                               family: :ml_dsa
        pair "#{NS}ml-dsa-65", openssl: "ML-DSA-65",
                               oid: "2.16.840.1.101.3.4.3.18",
                               family: :ml_dsa
        pair "#{NS}ml-dsa-87", openssl: "ML-DSA-87",
                               oid: "2.16.840.1.101.3.4.3.19",
                               family: :ml_dsa
      end
    end
  end
end
