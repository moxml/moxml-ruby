# frozen_string_literal: true

module Moxml
  module Signature
    module XAdES
      # Outcome of XAdES.sign.
      class SigningResult
        attr_reader :signature_element, :signature, :profile, :signing_time,
                    :qualifying_properties, :document, :signature_value

        def initialize(signature_element:, signature:, profile:, signing_time:,
                       qualifying_properties:, document:, signature_value:)
          @signature_element = signature_element
          @signature = signature
          @profile = profile
          @signing_time = signing_time
          @qualifying_properties = qualifying_properties
          @document = document
          @signature_value = signature_value
        end

        def profile_label
          Profile.label(profile)
        end
      end
    end
  end
end
