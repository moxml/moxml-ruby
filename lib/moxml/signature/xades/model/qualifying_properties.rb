# frozen_string_literal: true

module Moxml
  module Signature
    module XAdES
      module Model
        # xades:QualifyingProperties (ETSI EN 319 132-1 / XAdES 1.3.2).
        class QualifyingProperties
          attr_accessor :target, :id, :signed_properties,
                        :unsigned_properties

          def initialize(target: nil, id: nil, signed_properties: nil,
                         unsigned_properties: nil)
            @target = target
            @id = id
            @signed_properties = signed_properties
            @unsigned_properties = unsigned_properties
          end
        end

        # xades:SignedProperties — covered by the signature through a
        # Reference with Type http://uri.etsi.org/01903#SignedProperties.
        class SignedProperties
          attr_accessor :id, :signed_signature_properties

          def initialize(id: nil, signed_signature_properties: nil)
            @id = id
            @signed_signature_properties = signed_signature_properties
          end
        end

        # xades:SignedSignatureProperties.
        class SignedSignatureProperties
          attr_accessor :id, :signing_time, :signing_certificate_v2

          def initialize(id: nil, signing_time: nil,
                         signing_certificate_v2: nil)
            @id = id
            @signing_time = signing_time
            @signing_certificate_v2 = signing_certificate_v2
          end
        end

        # xades:UnsignedProperties.
        class UnsignedProperties
          attr_accessor :id, :unsigned_signature_properties

          def initialize(id: nil, unsigned_signature_properties: nil)
            @id = id
            @unsigned_signature_properties = unsigned_signature_properties
          end
        end

        # xades:UnsignedSignatureProperties — container for timestamps
        # and validation data.
        class UnsignedSignatureProperties
          attr_accessor :id, :signature_time_stamps, :sig_and_refs_time_stamps,
                        :refs_only_time_stamps, :certificate_values,
                        :revocation_values, :archive_time_stamps,
                        :renewed_digests_v2

          def initialize(id: nil, signature_time_stamps: [],
                         sig_and_refs_time_stamps: [],
                         refs_only_time_stamps: [],
                         certificate_values: nil, revocation_values: nil,
                         archive_time_stamps: [], renewed_digests_v2: []) # rubocop:disable Metrics/ParameterLists -- the XAdES property bundle
            @id = id
            @signature_time_stamps = Array(signature_time_stamps)
            @sig_and_refs_time_stamps = Array(sig_and_refs_time_stamps)
            @refs_only_time_stamps = Array(refs_only_time_stamps)
            @certificate_values = certificate_values
            @revocation_values = revocation_values
            @archive_time_stamps = Array(archive_time_stamps)
            @renewed_digests_v2 = Array(renewed_digests_v2)
          end

          def empty?
            signature_time_stamps.empty? &&
              sig_and_refs_time_stamps.empty? &&
              refs_only_time_stamps.empty? &&
              certificate_values.nil? &&
              revocation_values.nil? &&
              archive_time_stamps.empty? &&
              renewed_digests_v2.empty?
          end
        end
      end
    end
  end
end
