# frozen_string_literal: true

module Moxml
  module Signature
    module XAdES
      # Verification of one XAdES time-stamp container.
      class TimestampVerification
        attr_reader :kind, :id, :token, :imprint_valid, :signature_valid,
                    :error

        def initialize(kind:, id: nil, token: nil, imprint_valid: false,
                       signature_valid: nil, error: nil)
          @kind = kind
          @id = id
          @token = token
          @imprint_valid = imprint_valid
          @signature_valid = signature_valid
          @error = error
        end

        def imprint_valid?
          @imprint_valid == true
        end

        # nil when no TSA certificates were supplied (signature not
        # checked); true/false otherwise.
        def signature_valid?
          @signature_valid
        end

        def signature_checked?
          !@signature_valid.nil?
        end

        def valid?
          error.nil? && imprint_valid? && signature_valid? != false
        end
      end

      # Verification outcome for an XAdES signature, reporting the
      # detected baseline profile level and per-feature checks.
      class VerificationResult
        attr_reader :requested_profile, :detected_profile, :core_result,
                    :qualifying_properties, :timestamp_results,
                    :archive_timestamp_results, :errors, :signature_id,
                    :checks

        def initialize(**options)
          @requested_profile = options[:requested_profile]
          @detected_profile = options[:detected_profile]
          @valid = options[:valid]
          @core_result = options[:core_result]
          @qualifying_properties = options[:qualifying_properties]
          @timestamp_results = options[:timestamp_results] || []
          @archive_timestamp_results =
            options[:archive_timestamp_results] || []
          @errors = options[:errors] || []
          @signature_id = options[:signature_id]
          @checks = options[:checks] || {}
        end

        def valid?
          @valid
        end

        # The highest baseline profile detected in the signature.
        def profile
          detected_profile
        end

        def profile_label
          detected_profile ? Profile.label(detected_profile) : nil
        end

        def requested_profile_label
          requested_profile ? Profile.label(requested_profile) : nil
        end

        def signature_valid?
          checks[:signature_valid] == true
        end

        def references_valid?
          checks[:references_valid] == true
        end

        def signed_properties_valid?
          checks[:signed_properties_valid] == true
        end

        def signing_certificate_valid?
          checks[:signing_certificate_valid] == true
        end

        def signature_timestamp_valid?
          checks[:signature_timestamp_valid] == true
        end

        def validation_data_valid?
          checks[:validation_data_valid] == true
        end

        def archive_timestamp_valid?
          checks[:archive_timestamp_valid] == true
        end

        def profile_satisfied?(level)
          return false unless detected_profile

          Profile.at_least?(detected_profile, Profile.normalize(level))
        end

        def summary
          {
            valid: valid?,
            signature_id: signature_id,
            requested_profile: requested_profile_label,
            detected_profile: profile_label,
            signature_valid: signature_valid?,
            references_valid: references_valid?,
            signed_properties_valid: signed_properties_valid?,
            signing_certificate_valid: signing_certificate_valid?,
            signature_timestamp_valid: signature_timestamp_valid?,
            validation_data_valid: validation_data_valid?,
            archive_timestamp_valid: archive_timestamp_valid?,
            errors: errors.map(&:to_s),
          }
        end
      end
    end
  end
end
