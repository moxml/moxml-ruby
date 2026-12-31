# frozen_string_literal: true

module Moxml
  module Signature
    module XAdES
      module Model
        # xades:RecomputedDigestValue (ETSI EN 319 132-1 clause 5.5.3).
        #
        # NewSDDigestValue is the digest of the detached object after
        # XMLDSIG reference processing; OriginalRefDigest identifies the
        # signed ds:Reference inside a ds:Manifest by digesting its
        # canonicalized element.
        class RecomputedDigestValue
          attr_accessor :new_sd_digest_value, :original_ref_digest

          def initialize(new_sd_digest_value: nil, original_ref_digest: nil)
            @new_sd_digest_value = new_sd_digest_value
            @original_ref_digest = original_ref_digest
          end
        end

        # xades:RenewedDigestsV2 (XAdES 1.4.1 namespace only).
        #
        # Carries a newer digest algorithm for detached objects protected
        # by a signed ds:Manifest so long-lived archives can migrate away
        # from weakening hash algorithms without invalidating history.
        class RenewedDigestsV2
          attr_accessor :id, :canonicalization_method, :digest_method,
                        :values

          def initialize(id: nil, canonicalization_method: nil,
                         digest_method: nil, values: [])
            @id = id
            @canonicalization_method = canonicalization_method
            @digest_method = digest_method
            @values = Array(values)
          end
        end
      end
    end
  end
end
