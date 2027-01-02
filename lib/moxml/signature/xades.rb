# frozen_string_literal: true

module Moxml
  module Signature
    # XAdES baseline profiles (ETSI EN 319 132-1): B-B, B-T, B-LT, B-LTA.
    #
    #   result = Moxml::Signature::XAdES.sign(
    #     context: ctx, document: doc, key: key, certificate: cert,
    #     profile: :xades_b_lt,
    #     timestamp_provider: ->(data) { tsa.timestamp(data) },
    #     crls: [crl],
    #   )
    #   v = Moxml::Signature::XAdES.verify(
    #     context: ctx, document: doc, profile: :xades_b_lt,
    #     tsa_certificates: [tsa_cert],
    #   )
    #   v.valid?         # => true
    #   v.detected_profile # => :xades_b_lt
    module XAdES
      XADES_NS = "http://uri.etsi.org/01903/v1.3.2#"
      XADES141_NS = "http://uri.etsi.org/01903/v1.4.1#"
      SIGNED_PROPERTIES_TYPE = "http://uri.etsi.org/01903#SignedProperties"

      autoload :Error, "moxml/signature/xades/errors"
      autoload :TimestampError, "moxml/signature/xades/errors"
      autoload :ProfileError, "moxml/signature/xades/errors"
      autoload :Profile, "moxml/signature/xades/profile"
      autoload :Model, "moxml/signature/xades/model"
      autoload :TimestampToken, "moxml/signature/xades/timestamp_token"
      autoload :Serializer, "moxml/signature/xades/serializer"
      autoload :Parser, "moxml/signature/xades/parser"
      autoload :Signer, "moxml/signature/xades/signer"
      autoload :Verifier, "moxml/signature/xades/verifier"
      autoload :Renewal, "moxml/signature/xades/renewal"
      autoload :SigningResult, "moxml/signature/xades/signing_result"
      autoload :VerificationResult, "moxml/signature/xades/verification_result"
      autoload :TimestampVerification,
               "moxml/signature/xades/verification_result"
      autoload :NativeBridge, "moxml/signature/xades/native_bridge"

      class << self
        # Sign `document` with an XAdES baseline profile. The ds:Signature
        # (with ds:Object/xades:QualifyingProperties) is appended to the
        # document root. Returns a SigningResult.
        def sign(context:, document:, key:, profile: :xades_b_b, **options)
          profile = Profile.normalize(profile)
          if NativeBridge.native?(context)
            return NativeBridge.sign(context, document, key, profile, options)
          end

          Signer.new(
            context: context, document: document, key: key,
            profile: profile, **options
          ).sign
        end

        # Verify the XAdES signature in `document` and report the
        # detected profile level. Returns a VerificationResult; no
        # network access is performed.
        def verify(context:, document:, key: nil, profile: nil, **options)
          profile = Profile.normalize(profile) unless profile.nil?
          if NativeBridge.native?(context) && options[:key_map].nil?
            return NativeBridge.verify(context, document, key, profile, options)
          end

          Verifier.new(
            context: context, document: document, key: key,
            profile: profile, **options
          ).verify
        end

        # Add xades:RenewedDigestsV2 (XAdES 1.4.1 unsigned property) to a
        # signed archive signature, migrating detached Manifest objects to
        # a newer digest algorithm without invalidating the signature.
        def renew_digests(context:, document:, **options)
          if NativeBridge.native?(context)
            return NativeBridge.renew_digests(context, document, options)
          end

          Renewal.add_renewed_digests_v2(
            context: context, document: document, **options,
          )
        end

        # Verify RenewedDigestsV2 unsigned properties (structure, original
        # Reference matching and, when resolver: is supplied, recomputed
        # detached-object digests). No network access is performed.
        def verify_renewed_digests(context:, document:, **options)
          if NativeBridge.native?(context)
            return NativeBridge.verify_renewed_digests(context, document, options)
          end

          Renewal.verify(context: context, document: document, **options)
        end
      end
    end
  end
end
