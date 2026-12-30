# frozen_string_literal: true

require "openssl"

module Moxml
  module Signature
    module XAdES
      # Signs a document with an ETSI EN 319 132-1 XAdES baseline profile
      # (B-B, B-T, B-LT, B-LTA).
      #
      # The signature is attached to the document root and carries:
      #   - ds:Object/xades:QualifyingProperties with SignedProperties
      #     (SigningTime, SigningCertificateV2)
      #   - a SignedInfo Reference (Type SignedProperties) to it
      #   - profile-dependent unsigned properties:
      #       B-T:  SignatureTimeStamp (caller-injected token)
      #       B-LT: + CertificateValues, RevocationValues (caller-injected)
      #       B-LTA: + ArchiveTimeStamp (caller-injected token)
      #
      # No network access is performed; timestamp tokens, certificates,
      # CRLs and OCSP responses are supplied by the caller.
      class Signer
        ENVELOPED_SIGNATURE = "http://www.w3.org/2000/09/xmldsig#enveloped-signature"
        DEFAULT_C14N = "http://www.w3.org/2001/10/xml-exc-c14n#"
        DEFAULT_DIGEST = "http://www.w3.org/2001/04/xmlenc#sha256"
        XADES_OBJECT_PREFIX = "ds"

        attr_reader :context, :document, :key, :profile, :options

        def initialize(context:, document:, key:, profile: :xades_b_b,
                       **options)
          @context = context
          @document = document.is_a?(String) ? context.parse(document) : document
          @key = key
          @profile = Profile.normalize(profile)
          @options = options
          @usp_el = nil
          @serializer = Serializer.new(context: @context)
          raise SignatureKeyError, "XAdES signing requires a private key" if key.nil?
        end

        def sign
          Algorithms.load_builtins!
          cert = certificate!
          sig_id = options[:signature_id] || "Signature-#{random_id}"
          sp_id = options[:signed_properties_id] ||
            "SignedProperties-#{random_id}"
          c14n_uri = canonicalization_uri
          sig_method_uri = signature_method_uri
          digest_algo_uri = digest_uri
          signing_time = signing_time_string

          qp_model = build_qualifying_properties_model(cert, sig_id, sp_id,
                                                       signing_time)
          signature = build_signature_model(sig_id, sp_id, c14n_uri,
                                            sig_method_uri, digest_algo_uri,
                                            cert)
          sig_el = attach_signature(signature)
          qp_el = attach_qualifying_properties(sig_el, qp_model)
          compute_reference_digests(sig_el, signature)
          signature_bytes = compute_signature_value(sig_el, c14n_uri,
                                                    sig_method_uri)
          apply_profile(sig_el, qp_el, c14n_uri)

          SigningResult.new(
            signature_element: sig_el,
            signature: signature,
            profile: profile,
            signing_time: signing_time,
            qualifying_properties: qp_model,
            document: document,
            signature_value: signature_bytes,
          )
        end

        private

        def certificate!
          raw = options[:certificate]
          unless raw
            raise ArgumentError,
                  "XAdES signing requires certificate: (signing certificate)"
          end

          if raw.is_a?(OpenSSL::X509::Certificate)
            raw
          else
            OpenSSL::X509::Certificate.new(raw)
          end
        end

        def chain
          Array(options[:chain])
        end

        def build_qualifying_properties_model(cert, sig_id, sp_id,
                                              signing_time)
          signed = Model::SignedProperties.new(
            id: sp_id,
            signed_signature_properties: Model::SignedSignatureProperties.new(
              signing_time: signing_time,
              signing_certificate_v2: build_signing_certificate_v2(cert),
            ),
          )
          Model::QualifyingProperties.new(
            target: "##{sig_id}",
            id: options[:qualifying_properties_id],
            signed_properties: signed,
          )
        end

        def build_signing_certificate_v2(cert)
          digest_uri = certificate_digest_uri
          digest_value = Signature.encode64(
            digest_algorithm(digest_uri).compute_digest(cert.to_der),
          )
          issuer_serial = OpenSSL::ASN1::Sequence.new(
            [
              OpenSSL::ASN1.decode(cert.issuer.to_der),
              OpenSSL::ASN1::Integer.new(cert.serial),
            ],
          ).to_der
          Model::SigningCertificateV2.new(
            certs: [
              Model::Cert.new(
                cert_digest: Model::CertDigest.new(
                  digest_method: digest_uri,
                  digest_value: digest_value,
                ),
                issuer_serial_v2: Signature.encode64(issuer_serial),
                uri: options[:certificate_uri],
              ),
            ],
          )
        end

        def build_signature_model(sig_id, sp_id, c14n_uri, sig_method_uri,
                                  digest_uri, cert)
          key_info = options[:key_info] ||
            KeyInfoBuilder.new.from_certificate(cert, chain: chain)
          signed_info = ::Moxml::Signature::Model::SignedInfo.new(
            canonicalization_method: ::Moxml::Signature::Model::AlgorithmMethod.new(
              algorithm: c14n_uri,
            ),
            signature_method: ::Moxml::Signature::Model::AlgorithmMethod.new(
              algorithm: sig_method_uri,
              parameters: options[:signature_method_parameters] || {},
            ),
            references: [
              document_reference(digest_uri),
              signed_properties_reference(sp_id, c14n_uri, digest_uri),
            ],
          )
          ::Moxml::Signature::Model::Signature.new(
            id: sig_id,
            signed_info: signed_info,
            signature_value: ::Moxml::Signature::Model::SignatureValue.new,
            key_info: key_info,
          )
        end

        def document_reference(digest_uri)
          ::Moxml::Signature::Model::Reference.new(
            uri: reference_uri,
            transforms: ::Moxml::Signature::Model::Transforms.new(
              transforms: transform_models,
            ),
            digest_method: ::Moxml::Signature::Model::DigestMethod.new(algorithm: digest_uri),
          )
        end

        def signed_properties_reference(sp_id, c14n_uri, digest_uri)
          ::Moxml::Signature::Model::Reference.new(
            uri: "##{sp_id}",
            type: SIGNED_PROPERTIES_TYPE,
            transforms: ::Moxml::Signature::Model::Transforms.new(
              transforms: [::Moxml::Signature::Model::Transform.new(algorithm: c14n_uri)],
            ),
            digest_method: ::Moxml::Signature::Model::DigestMethod.new(algorithm: digest_uri),
          )
        end

        def transform_models
          list = options[:transforms]
          list = [ENVELOPED_SIGNATURE] if list.nil?
          Array(list).map do |algorithm|
            if algorithm.is_a?(::Moxml::Signature::Model::Transform)
              algorithm
            else
              ::Moxml::Signature::Model::Transform.new(algorithm: algorithm)
            end
          end
        end

        def attach_signature(signature)
          unless document.root
            raise SignatureError, "document has no root element to sign"
          end

          sig_el = Signature::Serializer.new(context: context)
            .build_element(signature, document)
          document.root.add_child(sig_el)
          sig_el
        end

        def attach_qualifying_properties(sig_el, qp_model)
          obj = create_element("Object", "ds", DSIG_NS)
          qp_el = @serializer.build_qualifying_properties(qp_model, document)
          obj.add_child(qp_el)
          sig_el.add_child(obj)
          qp_el
        end

        def compute_reference_digests(sig_el, signature)
          si_el = find_child(sig_el, "SignedInfo", DSIG_NS)
          ref_els = find_children(si_el, "Reference", DSIG_NS)
          resolver = ReferenceResolver.new(context: context,
                                           document: document)
          pipeline = TransformPipeline.new(context: context,
                                           signature_element: sig_el)
          signature.signed_info.references.each_with_index do |ref, index|
            value = digest_for_reference(resolver, pipeline, ref)
            ref.digest_value = value
            find_child(ref_els[index], "DigestValue", DSIG_NS).text = value
          end
        end

        def digest_for_reference(resolver, pipeline, reference)
          input = resolver.resolve(reference.uri)
          transformed = pipeline.apply(input, reference.transforms)
          canonical = pipeline.to_octets(transformed, reference)
          digest_algorithm(reference.digest_method.algorithm)
            .digest_base64(canonical)
        end

        def compute_signature_value(sig_el, c14n_uri, sig_method_uri)
          si_el = find_child(sig_el, "SignedInfo", DSIG_NS)
          octets = canonicalize_element(si_el, c14n_uri)
          method = Algorithms.lookup(:signature_method, sig_method_uri).new(
            identifier_uri: sig_method_uri,
            parameters: options[:signature_method_parameters] || {},
          )
          bytes = method.sign(octets, key)
          find_child(sig_el, "SignatureValue", DSIG_NS).text =
            Signature.encode64(bytes)
          bytes
        end

        def apply_profile(sig_el, qp_el, c14n_uri)
          case profile
          when Profile::B_B
            nil
          when Profile::B_T
            add_signature_time_stamp(sig_el, qp_el, c14n_uri)
          when Profile::B_LT
            add_signature_time_stamp(sig_el, qp_el, c14n_uri)
            add_validation_data(qp_el)
          when Profile::B_LTA
            add_signature_time_stamp(sig_el, qp_el, c14n_uri)
            add_validation_data(qp_el)
            add_archive_time_stamp(sig_el, qp_el, c14n_uri)
          end
        end

        def add_signature_time_stamp(sig_el, qp_el, c14n_uri)
          provider = options[:timestamp_provider]
          unless provider
            raise ArgumentError,
                  "#{Profile.label(profile)} requires timestamp_provider: " \
                  "(caller-injected RFC 3161 token)"
          end
          sv_el = find_child(sig_el, "SignatureValue", DSIG_NS)
          input = canonicalize_element(sv_el, c14n_uri)
          model = Model::SignatureTimeStamp.new(
            id: next_id("SignatureTimeStamp"),
            canonicalization_method: c14n_uri,
            encapsulated_time_stamp: provider_token(provider, input),
          )
          append_unsigned_property(model, qp_el)
        end

        def add_validation_data(qp_el)
          certificates = validation_certificates
          crls = Array(options[:crls])
          ocsps = Array(options[:ocsp_responses])
          if crls.empty? && ocsps.empty?
            raise ArgumentError,
                  "#{Profile.label(profile)} requires crls: or " \
                  "ocsp_responses: validation data"
          end
          if certificates.empty?
            raise ArgumentError,
                  "#{Profile.label(profile)} requires validation " \
                  "certificates"
          end

          append_unsigned_property(
            Model::CertificateValues.new(
              id: next_id("CertificateValues"),
              certificates: certificates.map { |cert| certificate_der(cert) },
            ),
            qp_el,
          )
          append_unsigned_property(
            Model::RevocationValues.new(
              id: next_id("RevocationValues"),
              crl_values: crls.map { |crl| crl_der(crl) },
              ocsp_values: ocsps.map { |ocsp| ocsp_der(ocsp) },
            ),
            qp_el,
          )
        end

        def add_archive_time_stamp(sig_el, qp_el, c14n_uri)
          provider = options[:archive_timestamp_provider]
          unless provider
            raise ArgumentError,
                  "XAdES-B-LTA requires archive_timestamp_provider: " \
                  "(caller-injected RFC 3161 token)"
          end
          input = archive_timestamp_input(sig_el, qp_el, c14n_uri)
          model = Model::ArchiveTimeStamp.new(
            id: next_id("ArchiveTimeStamp"),
            canonicalization_method: c14n_uri,
            encapsulated_time_stamp: provider_token(provider, input),
          )
          append_unsigned_property(model, qp_el)
        end

        # XAdES-A / LTA: the archive time-stamp input is the
        # concatenation of the canonicalized ds:SignatureValue, all
        # xades:SignatureTimeStamp elements and all pre-existing
        # xades:ArchiveTimeStamp elements.
        def archive_timestamp_input(sig_el, qp_el, c14n_uri)
          parts = [
            canonicalize_element(find_child(sig_el, "SignatureValue", DSIG_NS),
                                 c14n_uri),
          ]
          usp_el = find_usp_el(qp_el)
          if usp_el
            find_children(usp_el, "SignatureTimeStamp", XADES_NS).each do |el|
              parts << canonicalize_element(el, c14n_uri)
            end
            find_archive_timestamp_elements(usp_el).each do |el|
              parts << canonicalize_element(el, c14n_uri)
            end
          end
          parts.join.b
        end

        def append_unsigned_property(model, qp_el)
          usp_el = ensure_usp(qp_el)
          usp_el.add_child(
            @serializer.build_unsigned_signature_property(model, document),
          )
        end

        def ensure_usp(qp_el)
          return @usp_el if @usp_el

          @usp_el = find_usp_el(qp_el) ||
            @serializer.append_unsigned_signature_properties(
              qp_el, document, id: options[:unsigned_properties_id]
            )
        end

        def find_usp_el(qp_el)
          unsigned = find_child(qp_el, "UnsignedProperties", XADES_NS)
          find_child(unsigned, "UnsignedSignatureProperties", XADES_NS)
        end

        def find_archive_timestamp_elements(usp_el)
          usp_el.children.select do |node|
            node.is_a?(::Moxml::Element) &&
              node.name == "ArchiveTimeStamp" &&
              [XADES_NS, XADES141_NS].include?(node.namespace_uri)
          end
        end

        def validation_certificates
          explicit = options[:validation_certificates]
          return Array(explicit) if explicit

          [certificate!, *chain]
        end

        def provider_token(provider, input)
          token = provider.call(input)
          unless token.is_a?(String) && !token.empty?
            raise ArgumentError,
                  "timestamp provider must return the DER bytes of an " \
                  "RFC 3161 TimeStampToken"
          end
          token.b
        end

        def canonicalize_element(element, c14n_uri)
          Algorithms.lookup(:canonicalization, c14n_uri)
            .new(identifier_uri: c14n_uri)
            .canonicalize(element)
        end

        def certificate_der(certificate)
          if certificate.is_a?(OpenSSL::X509::Certificate)
            certificate.to_der
          else
            OpenSSL::X509::Certificate.new(certificate).to_der
          end
        end

        def crl_der(crl)
          if crl.is_a?(OpenSSL::X509::CRL)
            crl.to_der
          else
            OpenSSL::X509::CRL.new(crl).to_der
          end
        end

        def ocsp_der(response)
          if response.is_a?(OpenSSL::OCSP::Response)
            response.to_der
          else
            OpenSSL::OCSP::Response.new(response).to_der
          end
        end

        def digest_algorithm(uri)
          Algorithms.lookup(:digest, uri).new
        end

        def canonicalization_uri
          options[:canonicalization_method] || DEFAULT_C14N
        end

        def digest_uri
          options[:digest_method] || DEFAULT_DIGEST
        end

        def certificate_digest_uri
          options[:certificate_digest_method] || DEFAULT_DIGEST
        end

        def signature_method_uri
          options[:signature_method] || default_signature_method(key)
        end

        def default_signature_method(signing_key)
          case signing_key
          when OpenSSL::PKey::RSA
            "http://www.w3.org/2001/04/xmldsig-more#rsa-sha256"
          when OpenSSL::PKey::EC
            ecdsa_uri_for_curve(signing_key.group.curve_name)
          when OpenSSL::PKey::PKey
            eddsa_uri_for_key(signing_key)
          else
            raise SignatureKeyError,
                  "unsupported XAdES signing key #{signing_key.class}"
          end
        end

        def ecdsa_uri_for_curve(curve_name)
          case curve_name
          when "secp384r1" then "http://www.w3.org/2001/04/xmldsig-more#ecdsa-sha384"
          when "secp521r1" then "http://www.w3.org/2001/04/xmldsig-more#ecdsa-sha512"
          else "http://www.w3.org/2001/04/xmldsig-more#ecdsa-sha256"
          end
        end

        def eddsa_uri_for_key(eddsa_key)
          case eddsa_key.oid
          when "ED25519"
            "http://www.w3.org/2021/04/xmldsig-more#eddsa-ed25519"
          when "ED448"
            "http://www.w3.org/2021/04/xmldsig-more#eddsa-ed448"
          else
            raise SignatureKeyError,
                  "unsupported XAdES signing key type #{eddsa_key.oid}"
          end
        end

        def signing_time_string
          value = options[:signing_time] || Time.now.utc
          return value if value.is_a?(String)

          value.utc.strftime("%Y-%m-%dT%H:%M:%SZ")
        end

        def reference_uri
          options.fetch(:reference_uri, "").to_s
        end

        def random_id
          OpenSSL::Random.random_bytes(8).unpack1("H*")
        end

        def next_id(prefix)
          @id_counter = (@id_counter || 0) + 1
          "#{prefix}-#{@id_counter}"
        end

        def create_element(name, prefix, uri)
          el = document.create_element(name)
          el.add_namespace(prefix, uri)
          el.namespace = { prefix => uri }
          el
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
      end
    end
  end
end
