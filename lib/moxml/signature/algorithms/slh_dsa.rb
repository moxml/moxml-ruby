# frozen_string_literal: true

module Moxml
  module Signature
    module Algorithms
      # SLH-DSA (FIPS 205) signature methods per
      # draft-eastlake-rfc9231bis-xmlsec-uris-12 section 3.3.16.
      class SlhDsa < PqSignatureBase
        NS = "http://www.w3.org/2026/08/xmldsig-more#"

        {
          "sha2-128s" => 20, "sha2-128f" => 21,
          "sha2-192s" => 22, "sha2-192f" => 23,
          "sha2-256s" => 24, "sha2-256f" => 25,
          "shake-128s" => 26, "shake-128f" => 27,
          "shake-192s" => 28, "shake-192f" => 29,
          "shake-256s" => 30, "shake-256f" => 31,
        }.each do |slug, oid_suffix|
          openssl = slug.split("-").map do |part|
            part.end_with?("s", "f") && part.length > 1 ? part : part.upcase
          end.join("-")
          openssl = "SLH-DSA-#{openssl}"
          pair "#{NS}slh-dsa-#{slug}",
               openssl: openssl,
               oid: "2.16.840.1.101.3.4.3.#{oid_suffix}",
               family: :slh_dsa
        end
      end
    end
  end
end
