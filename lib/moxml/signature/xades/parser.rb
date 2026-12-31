# frozen_string_literal: true

module Moxml
  module Signature
    module XAdES
      # Translates XAdES XML structures back into XAdES models.
      class Parser
        attr_reader :context

        def initialize(context:)
          @context = context
        end

        # Find the xades:QualifyingProperties inside a ds:Signature
        # element (direct child of a ds:Object).
        def find_qualifying_properties(signature_element)
          return nil unless signature_element

          signature_element.children.each do |child|
            next unless element?(child) && child.name == "Object" &&
              child.namespace_uri == DSIG_NS

            found = child.children.find do |grandchild|
              element?(grandchild) && grandchild.name == "QualifyingProperties" &&
                xades_namespace?(grandchild.namespace_uri)
            end
            return found if found
          end
          nil
        end

        def parse_qualifying_properties(elem)
          return nil unless elem

          Model::QualifyingProperties.new(
            target: elem["Target"],
            id: elem["Id"],
            signed_properties: parse_signed_properties(
              child(elem, "SignedProperties", XADES_NS),
            ),
            unsigned_properties: parse_unsigned_properties(
              child(elem, "UnsignedProperties", XADES_NS),
            ),
          )
        end

        private

        def xades_namespace?(uri)
          [XADES_NS, XADES141_NS].include?(uri)
        end

        def element?(node)
          node.is_a?(::Moxml::Element)
        end

        def parse_signed_properties(elem)
          return nil unless elem

          Model::SignedProperties.new(
            id: elem["Id"],
            signed_signature_properties: parse_signed_signature_properties(
              child(elem, "SignedSignatureProperties", XADES_NS),
            ),
          )
        end

        def parse_signed_signature_properties(elem)
          return nil unless elem

          Model::SignedSignatureProperties.new(
            id: elem["Id"],
            signing_time: child(elem, "SigningTime", XADES_NS)&.text,
            signing_certificate_v2: parse_signing_certificate_v2(
              child(elem, "SigningCertificateV2", XADES_NS),
            ),
          )
        end

        def parse_signing_certificate_v2(elem)
          return nil unless elem

          Model::SigningCertificateV2.new(
            certs: children(elem, "Cert", XADES_NS).map do |cert_el|
              parse_cert(cert_el)
            end,
          )
        end

        def parse_cert(elem)
          Model::Cert.new(
            cert_digest: parse_cert_digest(
              child(elem, "CertDigest", XADES_NS),
            ),
            issuer_serial_v2: child(elem, "IssuerSerialV2",
                                    XADES_NS)&.text&.strip,
            uri: elem["URI"],
          )
        end

        def parse_cert_digest(elem)
          return nil unless elem

          dm = child(elem, "DigestMethod", DSIG_NS)
          dv = child(elem, "DigestValue", DSIG_NS)
          Model::CertDigest.new(
            digest_method: dm&.[]("Algorithm"),
            digest_value: dv&.text&.strip,
          )
        end

        def parse_unsigned_properties(elem)
          return nil unless elem

          Model::UnsignedProperties.new(
            id: elem["Id"],
            unsigned_signature_properties:
              parse_unsigned_signature_properties(
                child(elem, "UnsignedSignatureProperties", XADES_NS),
              ),
          )
        end

        def parse_unsigned_signature_properties(elem)
          return nil unless elem

          usp = Model::UnsignedSignatureProperties.new(id: elem["Id"])
          elem.children.each do |node|
            next unless element?(node)

            parse_unsigned_property(usp, node)
          end
          usp
        end

        def parse_unsigned_property(usp, node)
          return unless xades_namespace?(node.namespace_uri)

          case node.name
          when "SignatureTimeStamp"
            usp.signature_time_stamps << parse_time_stamp(node,
                                                          Model::SignatureTimeStamp)
          when "SigAndRefsTimeStamp"
            usp.sig_and_refs_time_stamps << parse_time_stamp(
              node, Model::SigAndRefsTimeStamp
            )
          when "RefsOnlyTimeStamp"
            usp.refs_only_time_stamps << parse_time_stamp(
              node, Model::RefsOnlyTimeStamp
            )
          when "ArchiveTimeStamp"
            usp.archive_time_stamps << parse_time_stamp(
              node, Model::ArchiveTimeStamp, namespace: node.namespace_uri
            )
          when "CertificateValues"
            usp.certificate_values ||= parse_certificate_values(node)
          when "RevocationValues"
            usp.revocation_values ||= parse_revocation_values(node)
          when "RenewedDigestsV2"
            if node.namespace_uri == XADES141_NS
              usp.renewed_digests_v2 << parse_renewed_digests_v2(node)
            end
          end
        end

        def parse_renewed_digests_v2(node)
          c14n = child(node, "CanonicalizationMethod", DSIG_NS) ||
            child(node, "canonicalizationMethod", DSIG_NS)
          digest = child(node, "DigestMethod", DSIG_NS)
          values = children(node, "RecomputedDigestValue", XADES141_NS).map do |el|
            new_digest = child(el, "NewSDODigestValue", XADES141_NS) ||
              child(el, "NewSDDigestValue", XADES141_NS)
            original = child(el, "OriginalRefDigest", XADES141_NS)
            Model::RecomputedDigestValue.new(
              new_sd_digest_value: new_digest&.text&.strip,
              original_ref_digest: original&.text&.strip,
            )
          end
          Model::RenewedDigestsV2.new(
            id: node["Id"],
            canonicalization_method: c14n&.[]("Algorithm"),
            digest_method: digest&.[]("Algorithm"),
            values: values,
          )
        end

        def parse_time_stamp(node, klass, namespace: nil)
          c14n = child(node, "CanonicalizationMethod", DSIG_NS)
          token = child(node, "EncapsulatedTimeStamp", XADES_NS)
          klass.new(
            id: node["Id"],
            canonicalization_method: c14n&.[]("Algorithm"),
            encapsulated_time_stamp: decode_base64(token&.text),
            namespace: namespace,
          )
        end

        def parse_certificate_values(node)
          cert_els = children(node, "EncapsulatedX509Certificate", XADES_NS)
          Model::CertificateValues.new(
            id: node["Id"],
            certificates: cert_els.map { |cert_el| decode_base64(cert_el.text) },
          )
        end

        def parse_revocation_values(node)
          crls = []
          ocsps = []
          if (crl_values = child(node, "CRLValues", XADES_NS))
            crls = children(crl_values, "EncapsulatedCRLValue", XADES_NS)
              .map { |el| decode_base64(el.text) }
          end
          if (ocsp_values = child(node, "OCSPValues", XADES_NS))
            ocsps = children(ocsp_values, "EncapsulatedOCSPValue", XADES_NS)
              .map { |el| decode_base64(el.text) }
          end
          Model::RevocationValues.new(id: node["Id"], crl_values: crls,
                                      ocsp_values: ocsps)
        end

        def decode_base64(text)
          return nil if text.nil?

          stripped = text.to_s.gsub(Moxml::RactorLocal.regexp(/\s+/), "")
          return nil if stripped.empty?

          ::Moxml::Signature.decode64(stripped)
        rescue ArgumentError => e
          raise MalformedSignatureError,
                "invalid base64 in XAdES structure: #{e.message}"
        end

        def child(parent, local_name, namespace_uri)
          return nil unless parent

          parent.children.find do |node|
            element?(node) && node.name == local_name &&
              node.namespace_uri == namespace_uri
          end
        end

        def children(parent, local_name, namespace_uri)
          return [] unless parent

          parent.children.select do |node|
            element?(node) && node.name == local_name &&
              node.namespace_uri == namespace_uri
          end
        end
      end
    end
  end
end
