# frozen_string_literal: true

module Moxml
  module Signature
    module XAdES
      # Converts moxml-rs native XAdES results (moxml-rs 0.1.31
      # signature::xades) into the facade Moxml::Signature::XAdES
      # SigningResult / VerificationResult / Model objects. The native
      # Rust engine does all cryptography, canonicalization, digesting
      # and timestamp token verification; this bridge only shapes the
      # returned models and results.
      module NativeBridge
        module_function

        def native?(context)
          adapter = context&.config&.adapter
          adapter.respond_to?(:xades_supported?) && adapter.xades_supported?
        end

        def native_document(context, document)
          doc = document.is_a?(String) ? context.parse(document) : document
          return doc if doc.context.config.adapter.equal?(context.config.adapter)

          context.parse(doc.to_xml)
        end

        def sign(context, document, key, profile, options)
          doc = native_document(context, document)
          result = context.config.adapter.xades_sign(
            doc.native, key, profile: profile, **options
          )
          sig_el = ::Moxml::Node.wrap(result[:signature_element], doc.context)
          signature = ::Moxml::Signature::Parser.new(context: doc.context)
            .parse(sig_el)
          SigningResult.new(
            signature_element: sig_el,
            signature: signature,
            profile: result[:profile],
            signing_time: result[:signing_time],
            qualifying_properties: qualifying_properties_from_hash(
              result[:qualifying_properties],
            ),
            document: doc,
            signature_value: result[:signature_value].to_s.b,
          )
        end

        def verify(context, document, key, profile, options)
          doc = native_document(context, document)
          call_options = options.except(:key, :profile)
          call_options[:profile] = profile unless profile.nil?
          result = context.config.adapter.xades_verify(
            doc.native, key, **call_options
          )
          VerificationResult.new(
            requested_profile: result[:requested_profile],
            detected_profile: result[:detected_profile],
            valid: result[:valid] == true,
            core_result: core_result_from_hash(result[:core_result]),
            qualifying_properties: qualifying_properties_from_hash(
              result[:qualifying_properties],
            ),
            timestamp_results: Array(result[:timestamp_results]).map do |entry|
              timestamp_verification_from_hash(entry)
            end,
            archive_timestamp_results:
              Array(result[:archive_timestamp_results]).map do |entry|
                timestamp_verification_from_hash(entry)
              end,
            errors: Array(result[:errors]).map(&:to_s),
            signature_id: result[:signature_id],
            checks: result[:checks] || {},
          )
        end

        def renew_digests(context, document, options)
          doc = native_document(context, document)
          result = context.config.adapter.xades_renew_digests(
            doc.native, **options
          )
          renewed_digests_from_hash(result)
        end

        def verify_renewed_digests(context, document, options)
          doc = native_document(context, document)
          result = context.config.adapter.xades_verify_renewed_digests(
            doc.native, **options
          )
          entries = Array(result[:entries]).map do |entry|
            Renewal::EntryResult.new(
              uri: entry[:uri],
              original_ref_digest: entry[:original_ref_digest],
              new_sd_digest_value: entry[:new_sd_digest_value],
              reference_matched: entry[:reference_matched] == true,
              digest_matched: entry[:digest_matched] == true,
            )
          end
          Renewal::VerificationResult.new(
            valid: result[:valid] == true,
            entries: entries,
            errors: Array(result[:errors]).map(&:to_s),
          )
        end

        # ---- result/model hash conversion ---------------------------------

        def qualifying_properties_from_hash(hash)
          return nil if hash.nil?

          Model::QualifyingProperties.new(
            target: hash[:target],
            id: hash[:id],
            signed_properties: signed_properties_from_hash(
              hash[:signed_properties],
            ),
            unsigned_properties: unsigned_properties_from_hash(
              hash[:unsigned_properties],
            ),
          )
        end

        def signed_properties_from_hash(hash)
          return nil if hash.nil?

          Model::SignedProperties.new(
            id: hash[:id],
            signed_signature_properties: signed_signature_properties_from_hash(
              hash[:signed_signature_properties],
            ),
          )
        end

        def signed_signature_properties_from_hash(hash)
          return nil if hash.nil?

          Model::SignedSignatureProperties.new(
            id: hash[:id],
            signing_time: hash[:signing_time],
            signing_certificate_v2: signing_certificate_v2_from_hash(
              hash[:signing_certificate_v2],
            ),
          )
        end

        def signing_certificate_v2_from_hash(hash)
          return nil if hash.nil?

          certs = Array(hash[:certs]).map do |cert|
            digest = cert[:cert_digest]
            Model::Cert.new(
              cert_digest: digest && Model::CertDigest.new(
                digest_method: digest[:digest_method],
                digest_value: digest[:digest_value],
              ),
              issuer_serial_v2: cert[:issuer_serial_v2],
              uri: cert[:uri],
            )
          end
          Model::SigningCertificateV2.new(certs: certs)
        end

        def unsigned_properties_from_hash(hash)
          return nil if hash.nil?

          Model::UnsignedProperties.new(
            id: hash[:id],
            unsigned_signature_properties:
              unsigned_signature_properties_from_hash(
                hash[:unsigned_signature_properties],
              ),
          )
        end

        def unsigned_signature_properties_from_hash(hash)
          return nil if hash.nil?

          Model::UnsignedSignatureProperties.new(
            id: hash[:id],
            signature_time_stamps: timestamp_models_from_hash(
              hash[:signature_time_stamps], Model::SignatureTimeStamp
            ),
            sig_and_refs_time_stamps: timestamp_models_from_hash(
              hash[:sig_and_refs_time_stamps], Model::SigAndRefsTimeStamp
            ),
            refs_only_time_stamps: timestamp_models_from_hash(
              hash[:refs_only_time_stamps], Model::RefsOnlyTimeStamp
            ),
            certificate_values: certificate_values_from_hash(
              hash[:certificate_values],
            ),
            revocation_values: revocation_values_from_hash(
              hash[:revocation_values],
            ),
            archive_time_stamps: timestamp_models_from_hash(
              hash[:archive_time_stamps], Model::ArchiveTimeStamp
            ),
            renewed_digests_v2: Array(hash[:renewed_digests_v2]).map do |entry|
              renewed_digests_from_hash(entry)
            end,
          )
        end

        def timestamp_models_from_hash(entries, klass)
          Array(entries).map do |entry|
            klass.new(
              id: entry[:id],
              canonicalization_method: entry[:canonicalization_method],
              encapsulated_time_stamp:
                entry[:encapsulated_time_stamp]&.to_s&.b,
              namespace: entry[:namespace],
            )
          end
        end

        def certificate_values_from_hash(hash)
          return nil if hash.nil?

          Model::CertificateValues.new(
            id: hash[:id],
            certificates: Array(hash[:certificates]).map { |c| c.to_s.b },
          )
        end

        def revocation_values_from_hash(hash)
          return nil if hash.nil?

          Model::RevocationValues.new(
            id: hash[:id],
            crl_values: Array(hash[:crl_values]).map { |c| c.to_s.b },
            ocsp_values: Array(hash[:ocsp_values]).map { |c| c.to_s.b },
          )
        end

        def renewed_digests_from_hash(hash)
          Model::RenewedDigestsV2.new(
            id: hash[:id],
            canonicalization_method: hash[:canonicalization_method],
            digest_method: hash[:digest_method],
            values: Array(hash[:values]).map do |value|
              Model::RecomputedDigestValue.new(
                new_sd_digest_value: value[:new_sd_digest_value],
                original_ref_digest: value[:original_ref_digest],
              )
            end,
          )
        end

        def core_result_from_hash(hash)
          return nil if hash.nil?

          references = Array(hash[:references]).map do |reference|
            ::Moxml::Signature::ReferenceResult.new(
              uri: reference[:uri],
              digest_method: reference[:digest_method],
              expected: reference[:expected],
              computed: reference[:computed],
            )
          end
          ::Moxml::Signature::SingleVerificationResult.new(
            signature_id: hash[:signature_id],
            signature_valid: hash[:signature_valid] == true,
            references: references,
            error: hash[:error],
          )
        end

        def timestamp_verification_from_hash(hash)
          TimestampVerification.new(
            kind: hash[:kind],
            id: hash[:id],
            token: timestamp_token_from_hash(hash[:token]),
            imprint_valid: hash[:imprint_valid] == true,
            signature_valid: hash[:signature_valid],
            error: hash[:error],
          )
        end

        def timestamp_token_from_hash(token)
          return nil if token.nil?
          return token if token.is_a?(TimestampToken)

          der = token.respond_to?(:der) ? token.der : token.to_s
          TimestampToken.parse(der.to_s.b)
        rescue TimestampError
          nil
        end
      end
    end
  end
end
