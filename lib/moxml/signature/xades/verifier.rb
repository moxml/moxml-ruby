# frozen_string_literal: true

require "openssl"

module Moxml
  module Signature
    module XAdES
      # Verifies an XAdES baseline signature and reports the detected
      # profile level (B-B, B-T, B-LT, B-LTA).
      #
      # No network access is performed. TSA certificates for optional
      # TimeStampToken signature verification are supplied by the caller
      # via `tsa_certificates:`; candidate certificates for the
      # SigningCertificateV2 digest check can be supplied via
      # `certificates:`.
      class Verifier
        DEFAULT_C14N = "http://www.w3.org/2001/10/xml-exc-c14n#"
        PROFILES = [Profile::B_B, Profile::B_T, Profile::B_LT,
                    Profile::B_LTA].freeze

        attr_reader :context, :document, :key, :key_map, :profile,
                    :tsa_certificates, :certificates, :signature_id

        def initialize(context:, document:, **options)
          @context = context
          @document = document.is_a?(String) ? context.parse(document) : document
          @key = options[:key]
          @key_map = options[:key_map] || {}
          profile = options[:profile]
          @profile = profile.nil? ? nil : Profile.normalize(profile)
          @tsa_certificates = Array(options[:tsa_certificates])
          @certificates = Array(options[:certificates])
          @signature_id = options[:signature_id]
          @errors = []
          @checks = {}
          @parser = Parser.new(context: @context)
        end

        def verify
          Algorithms.load_builtins!
          sig_elems = find_signatures
          return empty_result("no ds:Signature element found") if sig_elems.empty?

          target_index = select_target_index(sig_elems)
          if target_index.nil?
            return empty_result(
              "no ds:Signature with Id #{signature_id.inspect}",
            )
          end

          load_signature_state(sig_elems, target_index)
          evaluate
          build_result
        rescue SignatureError, MalformedSignatureError, ArgumentError => e
          empty_result(e.message)
        end

        private

        def empty_result(message)
          @errors << message
          @checks = default_checks
          VerificationResult.new(
            requested_profile: profile,
            detected_profile: nil,
            valid: false,
            errors: @errors,
            checks: @checks,
          )
        end

        def find_signatures
          document.xpath("//ds:Signature", "ds" => DSIG_NS)
            .grep(::Moxml::Element)
        end

        def select_target_index(sig_elems)
          if signature_id
            return sig_elems.index { |el| el["Id"] == signature_id }
          end

          sig_elems.index { |el| @parser.find_qualifying_properties(el) } || 0
        end

        def load_signature_state(sig_elems, target_index)
          @sig_el = sig_elems[target_index]
          @sig_model = Signature::Parser.new(context: context).parse(@sig_el)
          core = Signature::Verifier.new(
            context: context, document: document, key: key,
            key_map: key_map
          ).verify
          @core_result = core.results[target_index] || core.results.first
          @qp_el = @parser.find_qualifying_properties(@sig_el)
          @qp = @qp_el ? @parser.parse_qualifying_properties(@qp_el) : nil
          @signed_props_el = find_child(@qp_el, "SignedProperties", XADES_NS)
          @usp = @qp&.unsigned_properties&.unsigned_signature_properties
          @usp_el = find_usp_el
          @emitted_certs = collect_embedded_certs
          @default_c14n = @sig_model.signed_info&.canonicalization_method&.algorithm ||
            DEFAULT_C14N
        end

        def evaluate
          evaluate_signed_properties
          evaluate_signing_certificate
          evaluate_validation_data
          evaluate_signature_time_stamps
          evaluate_archive_time_stamps
        end

        def evaluate_signed_properties
          signature_valid = @core_result&.signature_valid? == true
          references_valid = @core_result &&
            !@core_result.references.empty? &&
            @core_result.references.all?(&:valid?)
          target_ok, target_error = check_target
          @errors << target_error if target_error
          sp_ref_ok, sp_error = check_signed_properties_reference
          @errors << sp_error if sp_error
          signing_time_ok, time_error = check_signing_time
          @errors << time_error if time_error

          @checks[:signature_valid] = signature_valid
          @checks[:references_valid] = references_valid
          @checks[:signed_properties_valid] =
            !@qp.nil? && !@signed_props_el.nil? && target_ok &&
            sp_ref_ok && signing_time_ok
        end

        def check_target
          return [true, nil] unless @qp

          sig_id = @sig_el["Id"]
          target = @qp.target
          return [true, nil] if target.nil? && sig_id.nil?

          if sig_id && target == "##{sig_id}"
            [true, nil]
          else
            [false,
             "QualifyingProperties Target #{target.inspect} does not " \
             "match Signature Id #{sig_id.inspect}"]
          end
        end

        def check_signing_time
          ssp = signed_signature_properties
          if ssp&.signing_time && !ssp.signing_time.to_s.strip.empty?
            [true, nil]
          else
            [false, "SignedSignatureProperties has no SigningTime"]
          end
        end

        def check_signed_properties_reference
          return [false, "signature has no QualifyingProperties"] unless @qp
          return [false, "QualifyingProperties has no SignedProperties"] unless @signed_props_el

          sp_id = @signed_props_el["Id"]
          return [false, "SignedProperties has no Id"] if sp_id.nil?

          index = signed_properties_reference_index(sp_id)
          unless index
            return [false,
                    "SignedInfo has no Reference to SignedProperties"]
          end
          reference = @sig_model.signed_info.references[index]
          unless reference.uri == "##{sp_id}"
            return [false,
                    "SignedProperties Reference URI #{reference.uri.inspect} " \
                    "does not match ##{sp_id}"]
          end
          ref_result = @core_result&.references&.[](index)
          unless ref_result&.valid?
            return [false, "SignedProperties reference digest does not verify"]
          end

          binding_ok, binding_error = check_signed_properties_binding(reference)
          [binding_ok, binding_error]
        end

        def signed_properties_reference_index(sp_id)
          references = @sig_model.signed_info&.references || []
          references.index do |reference|
            reference.type == SIGNED_PROPERTIES_TYPE ||
              reference.uri == "##{sp_id}"
          end
        end

        def check_signed_properties_binding(reference)
          resolved = ReferenceResolver.new(
            context: context, document: document,
          ).resolve(reference.uri)
          unless resolved.is_a?(::Moxml::Element)
            return [false, "SignedProperties Reference does not resolve"]
          end
          unless same_element?(resolved, @signed_props_el)
            return [false,
                    "SignedProperties Reference resolves to a different node"]
          end

          [true, nil]
        rescue MalformedSignatureError => e
          [false, e.message]
        end

        def same_element?(left, right)
          ::Moxml::C14n.canonicalize(left, algorithm: :inclusive10) ==
            ::Moxml::C14n.canonicalize(right, algorithm: :inclusive10)
        end

        def signed_signature_properties
          @qp&.signed_properties&.signed_signature_properties
        end

        def evaluate_signing_certificate
          sc2 = signed_signature_properties&.signing_certificate_v2
          if sc2.nil? || sc2.certs.empty?
            @checks[:signing_certificate_valid] = false
            @errors << "SignedSignatureProperties has no SigningCertificateV2"
            return
          end

          valid = true
          sc2.certs.each do |cert_entry|
            entry_ok, error = verify_signing_cert_entry(cert_entry)
            next if entry_ok

            valid = false
            @errors << error
          end
          @checks[:signing_certificate_valid] = valid
        end

        def verify_signing_cert_entry(entry)
          digest = entry.cert_digest
          if digest.nil? || digest.digest_method.nil? ||
              digest.digest_value.nil?
            return [false, "SigningCertificateV2 Cert has no CertDigest"]
          end

          matched = match_certificate(digest)
          unless matched
            return [false,
                    "SigningCertificateV2 CertDigest does not match any " \
                    "embedded or supplied certificate"]
          end

          serial_ok, serial_error = check_issuer_serial(entry, matched)
          [serial_ok, serial_error]
        end

        def match_certificate(digest)
          expected = digest.digest_value.to_s.strip
          @emitted_certs.find do |der|
            computed = digest_algorithm(digest.digest_method)
              .digest_base64(der)
            computed == expected
          rescue UnknownAlgorithm
            false
          end
        end

        def check_issuer_serial(entry, cert_der)
          return [true, nil] unless entry.issuer_serial_v2

          der = Signature.decode64(
            entry.issuer_serial_v2.gsub(Moxml::RactorLocal.regexp(/\s+/), ""),
          )
          asn1 = OpenSSL::ASN1.decode(der)
          serial = asn1.value[1].value.to_i
          cert = OpenSSL::X509::Certificate.new(cert_der)
          if serial == cert.serial
            [true, nil]
          else
            [false, "IssuerSerialV2 serial does not match the certificate"]
          end
        rescue OpenSSL::ASN1::ASN1Error, OpenSSL::X509::CertificateError,
               ArgumentError => e
          [false, "IssuerSerialV2 is malformed: #{e.message}"]
        end

        def digest_algorithm(uri)
          Algorithms.lookup(:digest, uri).new
        end

        def collect_embedded_certs
          ders = []
          x509_data = @sig_model.key_info&.x509_data
          x509_certs = x509_data ? x509_data.certificates : []
          x509_certs.each do |b64|
            der = decode_cert_base64(b64)
            ders << der if der
          end
          if @usp&.certificate_values
            ders.concat(@usp.certificate_values.certificates)
          end
          certificates.each do |cert|
            ders << certificate_der(cert)
          end
          ders.uniq
        end

        def decode_cert_base64(b64)
          Signature.decode64(b64.to_s.gsub(Moxml::RactorLocal.regexp(/\s+/), ""))
        rescue ArgumentError
          nil
        end

        def certificate_der(certificate)
          if certificate.is_a?(OpenSSL::X509::Certificate)
            certificate.to_der
          else
            OpenSSL::X509::Certificate.new(certificate).to_der
          end
        end

        def evaluate_validation_data
          cert_values = @usp&.certificate_values
          rev_values = @usp&.revocation_values
          cert_ok, cert_errors = validate_certificate_values(cert_values)
          rev_ok, rev_errors = validate_revocation_values(rev_values)
          @errors.concat(cert_errors)
          @errors.concat(rev_errors)
          @checks[:validation_data_valid] = cert_ok && rev_ok
          @checks[:certificate_values_valid] = cert_ok
          @checks[:revocation_values_valid] = rev_ok
        end

        def validate_certificate_values(values)
          return [false, []] if values.nil? || values.certificates.empty?

          errors = []
          values.certificates.each_with_index do |der, index|
            OpenSSL::X509::Certificate.new(der)
          rescue OpenSSL::X509::CertificateError => e
            errors << "CertificateValues entry #{index} is not an " \
                      "X.509 certificate: #{e.message}"
          end
          [errors.empty?, errors]
        end

        def validate_revocation_values(values)
          return [false, []] if values.nil?
          if values.crl_values.empty? && values.ocsp_values.empty?
            return [false, []]
          end

          errors = []
          values.crl_values.each_with_index do |der, index|
            OpenSSL::X509::CRL.new(der)
          rescue OpenSSL::X509::CRLError => e
            errors << "RevocationValues CRL #{index} is malformed: #{e.message}"
          end
          values.ocsp_values.each_with_index do |der, index|
            OpenSSL::OCSP::Response.new(der)
          rescue OpenSSL::OCSP::OCSPError => e
            errors << "RevocationValues OCSP #{index} is malformed: " \
                      "#{e.message}"
          end
          [errors.empty?, errors]
        end

        def evaluate_signature_time_stamps
          stamps = @usp&.signature_time_stamps || []
          @sig_ts_results = stamps.map do |stamp|
            verify_timestamp("SignatureTimeStamp", stamp,
                             signature_value_input(stamp))
          end
          return unless stamps.empty?

          @checks[:signature_timestamp_valid] = false
        end

        def evaluate_archive_time_stamps
          stamps = @usp&.archive_time_stamps || []
          @archive_ts_results = []
          return if stamps.empty?

          input = archive_base_input
          element_index = 0
          stamps.each do |stamp|
            @archive_ts_results << verify_timestamp(
              "ArchiveTimeStamp", stamp, input
            )
            element = archive_timestamp_elements[element_index]
            element_index += 1
            next unless element

            input += canonicalize_element(
              element, stamp.canonicalization_method || @default_c14n
            ).b
          end
        end

        def signature_value_input(stamp)
          sv_el = find_child(@sig_el, "SignatureValue", DSIG_NS)
          unless sv_el
            raise MalformedSignatureError, "Signature has no SignatureValue"
          end

          canonicalize_element(sv_el,
                               stamp.canonicalization_method || @default_c14n)
        end

        def archive_base_input
          input = +"".b
          sv_el = find_child(@sig_el, "SignatureValue", DSIG_NS)
          if sv_el
            input << canonicalize_element(
              sv_el, @default_c14n
            ).b
          end
          signature_time_stamp_elements.each_with_index do |el, index|
            stamp = @usp.signature_time_stamps[index]
            c14n_uri = stamp&.canonicalization_method || @default_c14n
            input << canonicalize_element(el, c14n_uri).b
          end
          input
        end

        def signature_time_stamp_elements
          return [] unless @usp_el

          find_children(@usp_el, "SignatureTimeStamp", XADES_NS)
        end

        def archive_timestamp_elements
          return [] unless @usp_el

          @usp_el.children.select do |node|
            node.is_a?(::Moxml::Element) &&
              node.name == "ArchiveTimeStamp" &&
              [XADES_NS, XADES141_NS].include?(node.namespace_uri)
          end
        end

        def verify_timestamp(kind, stamp, input)
          begin
            token = TimestampToken.parse(stamp.encapsulated_time_stamp)
          rescue TimestampError => e
            return TimestampVerification.new(
              kind: kind, id: stamp.id, error: e.message,
            )
          end
          imprint_valid = token.message_imprint_valid?(input)
          signature_valid = if tsa_certificates.empty?
                              nil
                            else
                              token.signature_valid?(tsa_certificates)
                            end
          error = nil
          unless imprint_valid
            error = "#{kind} message imprint does not match"
          end
          TimestampVerification.new(
            kind: kind, id: stamp.id, token: token,
            imprint_valid: imprint_valid, signature_valid: signature_valid,
            error: error
          )
        end

        def evaluate_timestamp_checks
          @checks[:signature_timestamp_valid] =
            (@sig_ts_results || []).any? &&
            @sig_ts_results.all?(&:valid?)
          @checks[:archive_timestamp_valid] =
            (@archive_ts_results || []).any? &&
            @archive_ts_results.all?(&:valid?)
          (@sig_ts_results || []).each do |result|
            @errors << result.error if result.error
          end
          (@archive_ts_results || []).each do |result|
            @errors << result.error if result.error
          end
        end

        def build_result
          evaluate_timestamp_checks
          satisfied = profile_satisfaction
          detected = Profile.detect(satisfied)
          required = profile
          error_messages = @errors.dup
          if required && !(detected && Profile.at_least?(detected, required))
            error_messages <<
              "#{Profile.label(required)} not satisfied " \
              "(detected #{detected ? Profile.label(detected) : 'none'})"
          end
          valid = !detected.nil? && error_messages == @errors &&
            (required.nil? ||
              Profile.at_least?(detected, required))
          VerificationResult.new(
            requested_profile: required,
            detected_profile: detected,
            valid: valid,
            core_result: @core_result,
            qualifying_properties: @qp,
            timestamp_results: @sig_ts_results || [],
            archive_timestamp_results: @archive_ts_results || [],
            errors: error_messages,
            signature_id: @sig_el["Id"],
            checks: @checks,
          )
        end

        def profile_satisfaction
          b_b = @checks[:signature_valid] == true &&
            @checks[:references_valid] == true &&
            @checks[:signed_properties_valid] == true &&
            @checks[:signing_certificate_valid] == true
          b_t = b_b && @checks[:signature_timestamp_valid] == true
          b_lt = b_t && @checks[:validation_data_valid] == true
          b_lta = b_lt && @checks[:archive_timestamp_valid] == true
          {
            Profile::B_B => b_b,
            Profile::B_T => b_t,
            Profile::B_LT => b_lt,
            Profile::B_LTA => b_lta,
          }
        end

        def find_usp_el
          unsigned = find_child(@qp_el, "UnsignedProperties", XADES_NS)
          find_child(unsigned, "UnsignedSignatureProperties", XADES_NS)
        end

        def canonicalize_element(element, c14n_uri)
          Algorithms.lookup(:canonicalization, c14n_uri)
            .new(identifier_uri: c14n_uri)
            .canonicalize(element)
        end

        def find_child(parent, local_name, namespace_uri)
          return nil unless parent

          parent.children.find do |node|
            node.is_a?(::Moxml::Element) &&
              node.name == local_name &&
              node.namespace_uri == namespace_uri
          end
        end

        def find_children(parent, local_name, namespace_uri)
          return [] unless parent

          parent.children.select do |node|
            node.is_a?(::Moxml::Element) &&
              node.name == local_name &&
              node.namespace_uri == namespace_uri
          end
        end

        def default_checks
          {
            signature_valid: false,
            references_valid: false,
            signed_properties_valid: false,
            signing_certificate_valid: false,
            signature_timestamp_valid: false,
            validation_data_valid: false,
            archive_timestamp_valid: false,
          }
        end
      end
    end
  end
end
