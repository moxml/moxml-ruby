# frozen_string_literal: true

module Moxml
  module Signature
    module XAdES
      # Translates XAdES models into Moxml elements (xades namespace).
      class Serializer
        XADES_PREFIX = "xades"
        XADES141_PREFIX = "xades141"
        DS_PREFIX = "ds"

        attr_reader :context

        def initialize(context:)
          @context = context
        end

        # Build xades:QualifyingProperties for `model` inside `doc`.
        def build_qualifying_properties(model, doc)
          el = namespaced("QualifyingProperties", doc, XADES_PREFIX,
                          XADES_NS)
          el["Target"] = model.target if model.target
          el["Id"] = model.id if model.id
          if model.signed_properties
            el.add_child(build_signed_properties(model.signed_properties, doc))
          end
          if model.unsigned_properties &&
              !model.unsigned_properties.unsigned_signature_properties&.empty?
            el.add_child(build_unsigned_properties(model.unsigned_properties,
                                                   doc))
          end
          el
        end

        # Append an empty xades:UnsignedProperties /
        # xades:UnsignedSignatureProperties pair to a QualifyingProperties
        # element and return the UnsignedSignatureProperties element.
        def append_unsigned_signature_properties(qualifying_el, doc, id: nil)
          unsigned = namespaced("UnsignedProperties", doc, XADES_PREFIX,
                                XADES_NS)
          unsigned["Id"] = id if id
          usp = namespaced("UnsignedSignatureProperties", doc, XADES_PREFIX,
                           XADES_NS)
          unsigned.add_child(usp)
          qualifying_el.add_child(unsigned)
          usp
        end

        # Build any unsigned-signature-property child element.
        def build_unsigned_signature_property(model, doc)
          case model
          when Model::SignatureTimeStamp, Model::SigAndRefsTimeStamp,
               Model::RefsOnlyTimeStamp, Model::ArchiveTimeStamp
            build_time_stamp(model, doc)
          when Model::CertificateValues
            build_certificate_values(model, doc)
          when Model::RevocationValues
            build_revocation_values(model, doc)
          when Model::RenewedDigestsV2
            build_renewed_digests_v2(model, doc)
          else
            raise ArgumentError,
                  "cannot serialize #{model.class} as an XAdES " \
                  "unsigned signature property"
          end
        end

        private

        def build_signed_properties(signed, doc)
          el = namespaced("SignedProperties", doc, XADES_PREFIX, XADES_NS)
          el["Id"] = signed.id if signed.id
          if signed.signed_signature_properties
            el.add_child(
              build_signed_signature_properties(
                signed.signed_signature_properties, doc
              ),
            )
          end
          el
        end

        def build_signed_signature_properties(props, doc)
          el = namespaced("SignedSignatureProperties", doc, XADES_PREFIX,
                          XADES_NS)
          el["Id"] = props.id if props.id
          if props.signing_time
            el.add_child(text_element("SigningTime", props.signing_time, doc,
                                      XADES_PREFIX, XADES_NS))
          end
          if props.signing_certificate_v2
            el.add_child(
              build_signing_certificate_v2(props.signing_certificate_v2, doc),
            )
          end
          el
        end

        def build_signing_certificate_v2(cert_list, doc)
          el = namespaced("SigningCertificateV2", doc, XADES_PREFIX, XADES_NS)
          cert_list.certs.each do |cert|
            el.add_child(build_cert(cert, doc))
          end
          el
        end

        def build_cert(cert, doc)
          el = namespaced("Cert", doc, XADES_PREFIX, XADES_NS)
          el["URI"] = cert.uri if cert.uri
          el.add_child(build_cert_digest(cert.cert_digest, doc))
          if cert.issuer_serial_v2
            el.add_child(text_element("IssuerSerialV2", cert.issuer_serial_v2,
                                      doc, XADES_PREFIX, XADES_NS))
          end
          el
        end

        def build_cert_digest(digest, doc)
          el = namespaced("CertDigest", doc, XADES_PREFIX, XADES_NS)
          dm = namespaced("DigestMethod", doc, DS_PREFIX, DSIG_NS)
          dm["Algorithm"] = digest.digest_method
          el.add_child(dm)
          el.add_child(text_element("DigestValue", digest.digest_value, doc,
                                    DS_PREFIX, DSIG_NS))
          el
        end

        def build_unsigned_properties(unsigned, doc)
          el = namespaced("UnsignedProperties", doc, XADES_PREFIX, XADES_NS)
          el["Id"] = unsigned.id if unsigned.id
          usp_model = unsigned.unsigned_signature_properties
          if usp_model
            el.add_child(build_unsigned_signature_properties(usp_model, doc))
          end
          el
        end

        def build_unsigned_signature_properties(usp, doc)
          el = namespaced("UnsignedSignatureProperties", doc, XADES_PREFIX,
                          XADES_NS)
          el["Id"] = usp.id if usp.id
          usp.signature_time_stamps.each do |ts|
            el.add_child(build_time_stamp(ts, doc))
          end
          usp.refs_only_time_stamps.each do |ts|
            el.add_child(build_time_stamp(ts, doc))
          end
          usp.sig_and_refs_time_stamps.each do |ts|
            el.add_child(build_time_stamp(ts, doc))
          end
          if usp.certificate_values
            el.add_child(build_certificate_values(usp.certificate_values, doc))
          end
          if usp.revocation_values
            el.add_child(build_revocation_values(usp.revocation_values, doc))
          end
          usp.archive_time_stamps.each do |ts|
            el.add_child(build_time_stamp(ts, doc))
          end
          usp.renewed_digests_v2.each do |renewed|
            el.add_child(build_renewed_digests_v2(renewed, doc))
          end
          el
        end

        def build_renewed_digests_v2(model, doc)
          el = namespaced("RenewedDigestsV2", doc, XADES141_PREFIX,
                          XADES141_NS)
          el["Id"] = model.id if model.id
          c14n = namespaced("CanonicalizationMethod", doc, DS_PREFIX,
                            DSIG_NS)
          c14n["Algorithm"] = model.canonicalization_method
          el.add_child(c14n)
          dm = namespaced("DigestMethod", doc, DS_PREFIX, DSIG_NS)
          dm["Algorithm"] = model.digest_method
          el.add_child(dm)
          model.values.each do |value| # rubocop:disable Style/HashEachMethods -- RenewedDigestsV2#values, not a Hash
            item = namespaced("RecomputedDigestValue", doc, XADES141_PREFIX,
                              XADES141_NS)
            item.add_child(
              text_element("NewSDODigestValue",
                           value.new_sd_digest_value, doc,
                           XADES141_PREFIX, XADES141_NS),
            )
            item.add_child(
              text_element("OriginalRefDigest",
                           value.original_ref_digest, doc,
                           XADES141_PREFIX, XADES141_NS),
            )
            el.add_child(item)
          end
          el
        end

        def build_time_stamp(timestamp, doc)
          uri, prefix = timestamp_namespace(timestamp)
          el = namespaced(time_stamp_name(timestamp), doc, prefix, uri)
          el["Id"] = timestamp.id if timestamp.id
          if timestamp.canonicalization_method
            c14n = namespaced("CanonicalizationMethod", doc, DS_PREFIX,
                              DSIG_NS)
            c14n["Algorithm"] = timestamp.canonicalization_method
            el.add_child(c14n)
          end
          if timestamp.encapsulated_time_stamp
            el.add_child(
              text_element("EncapsulatedTimeStamp",
                           ::Moxml::Signature.encode64(
                             timestamp.encapsulated_time_stamp,
                           ), doc, XADES_PREFIX, XADES_NS),
            )
          end
          el
        end

        def timestamp_namespace(timestamp)
          uri = timestamp.namespace || XADES_NS
          if uri == XADES141_NS
            [XADES141_NS, XADES141_PREFIX]
          else
            [XADES_NS, XADES_PREFIX]
          end
        end

        def time_stamp_name(timestamp)
          case timestamp
          when Model::SignatureTimeStamp then "SignatureTimeStamp"
          when Model::SigAndRefsTimeStamp then "SigAndRefsTimeStamp"
          when Model::RefsOnlyTimeStamp then "RefsOnlyTimeStamp"
          when Model::ArchiveTimeStamp then "ArchiveTimeStamp"
          else
            raise ArgumentError,
                  "unknown time-stamp model #{timestamp.class}"
          end
        end

        def build_certificate_values(values, doc)
          el = namespaced("CertificateValues", doc, XADES_PREFIX, XADES_NS)
          el["Id"] = values.id if values.id
          values.certificates.each do |cert_der|
            el.add_child(
              text_element("EncapsulatedX509Certificate",
                           ::Moxml::Signature.encode64(cert_der), doc,
                           XADES_PREFIX, XADES_NS),
            )
          end
          el
        end

        def build_revocation_values(values, doc)
          el = namespaced("RevocationValues", doc, XADES_PREFIX, XADES_NS)
          el["Id"] = values.id if values.id
          unless values.crl_values.empty?
            crls = namespaced("CRLValues", doc, XADES_PREFIX, XADES_NS)
            values.crl_values.each do |crl_der|
              crls.add_child(
                text_element("EncapsulatedCRLValue",
                             ::Moxml::Signature.encode64(crl_der), doc,
                             XADES_PREFIX, XADES_NS),
              )
            end
            el.add_child(crls)
          end
          unless values.ocsp_values.empty?
            ocsps = namespaced("OCSPValues", doc, XADES_PREFIX, XADES_NS)
            values.ocsp_values.each do |ocsp_der|
              ocsps.add_child(
                text_element("EncapsulatedOCSPValue",
                             ::Moxml::Signature.encode64(ocsp_der), doc,
                             XADES_PREFIX, XADES_NS),
              )
            end
            el.add_child(ocsps)
          end
          el
        end

        def text_element(local_name, text, doc, prefix, uri)
          el = namespaced(local_name, doc, prefix, uri)
          el.add_child(doc.create_text(text.to_s))
          el
        end

        def namespaced(local_name, doc, prefix, uri)
          el = doc.create_element(local_name)
          el.add_namespace(prefix, uri)
          el.namespace = { prefix => uri }
          el
        end
      end
    end
  end
end
