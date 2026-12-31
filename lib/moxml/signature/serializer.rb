# frozen_string_literal: true

module Moxml
  module Signature
    # Translates a Model::Signature into a Moxml::Document.
    #
    # All XML construction goes through moxml primitives
    # (create_element, []=, add_child, create_text). No string templates,
    # no manual attribute escaping — moxml handles entity encoding
    # correctly per the XML spec.
    class Serializer
      DS_PREFIX = "ds"
      DSIG11_PREFIX = "dsig11"

      attr_reader :context

      def initialize(context:)
        @context = context
      end

      def serialize(signature)
        doc = context.create_document
        root = build_element(signature, doc)
        doc.root = root
        doc
      end

      # Build a ds:Signature element for `signature` inside an existing
      # document (used by the XAdES signer to sign in place).
      def build_element(signature, doc)
        root = create_namespaced_element("Signature", doc)
        root["Id"] = signature.id if signature.id

        if signature.signed_info
          root.add_child(build_signed_info(signature.signed_info, doc))
        end
        if signature.signature_value
          root.add_child(build_signature_value(signature.signature_value, doc))
        end
        if signature.key_info
          root.add_child(build_key_info(signature.key_info, doc))
        end
        signature.objects.each do |obj|
          root.add_child(build_object(obj, doc))
        end

        root
      end

      # Produces a standalone ds:SignedInfo document. Used by the Signer
      # when canonicalizing SignedInfo in isolation.
      def serialize_signed_info(signed_info)
        doc = context.create_document
        root = create_namespaced_element("SignedInfo", doc)
        root["Id"] = signed_info.id if signed_info.id
        doc.root = root
        populate_signed_info(root, signed_info, doc)
        doc
      end

      private

      def build_signed_info(signed_info, doc)
        el = create_namespaced_element("SignedInfo", doc)
        el["Id"] = signed_info.id if signed_info.id
        populate_signed_info(el, signed_info, doc)
        el
      end

      def populate_signed_info(root, signed_info, doc)
        if signed_info.canonicalization_method
          root.add_child(
            build_algorithm_method("CanonicalizationMethod",
                                   signed_info.canonicalization_method, doc),
          )
        end
        if signed_info.signature_method
          root.add_child(
            build_algorithm_method("SignatureMethod",
                                   signed_info.signature_method, doc),
          )
        end
        signed_info.references.each do |ref|
          root.add_child(build_reference(ref, doc))
        end
      end

      def build_algorithm_method(name, method, doc)
        el = create_namespaced_element(name, doc)
        el["Algorithm"] = method.algorithm
        params = method.parameters
        if params.is_a?(Hash) && params[:hmac_output_length]
          len = create_namespaced_element("HMACOutputLength", doc)
          len.add_child(doc.create_text(params[:hmac_output_length].to_s))
          el.add_child(len)
        end
        if params.is_a?(Hash) && params[:rsapss]
          el.add_child(build_rsapss_params(params[:rsapss], doc))
        end
        if params.is_a?(Hash) && params.key?(:signature_context)
          el.add_child(build_signature_context(params[:signature_context], doc))
        end
        el
      end

      def build_signature_context(bytes, doc)
        el = create_namespaced_element(
          "SignatureContext", doc,
          prefix: "more26", uri: ContextPolicy::DSIG_MORE_2026_NS
        )
        value = bytes.to_s.b
        el.add_child(doc.create_text(Signature.encode64(value))) unless value.empty?
        el
      end

      def build_rsapss_params(params, doc)
        ps = create_namespaced_element(
          "RSAPSSParams", doc,
          prefix: DSIG11_PREFIX, uri: DSIG11_NS
        )
        if params[:digest_method]
          ps.add_child(build_digest_method(params[:digest_method], doc))
        end
        if params[:mgf_algorithm]
          mgf = create_namespaced_element(
            "MaskGenerationFunction", doc,
            prefix: DSIG11_PREFIX, uri: DSIG11_NS
          )
          mgf["Algorithm"] = params[:mgf_algorithm]
          if params[:mgf_digest_method]
            mgf.add_child(build_digest_method(params[:mgf_digest_method], doc))
          end
          ps.add_child(mgf)
        end
        if params[:salt_length]
          salt = create_namespaced_element(
            "SaltLength", doc, prefix: DSIG11_PREFIX, uri: DSIG11_NS
          )
          salt.add_child(doc.create_text(params[:salt_length].to_s))
          ps.add_child(salt)
        end
        if params[:trailer_field]
          trailer = create_namespaced_element(
            "TrailerField", doc, prefix: DSIG11_PREFIX, uri: DSIG11_NS
          )
          trailer.add_child(doc.create_text(params[:trailer_field].to_s))
          ps.add_child(trailer)
        end
        ps
      end

      def build_digest_method(algorithm, doc)
        dm = create_namespaced_element("DigestMethod", doc)
        dm["Algorithm"] = algorithm
        dm
      end

      def build_reference(reference, doc)
        el = create_namespaced_element("Reference", doc)
        el["Id"] = reference.id if reference.id
        el["URI"] = reference.uri if reference.uri
        el["Type"] = reference.type if reference.type

        if reference.transforms && !reference.transforms.empty?
          tf = create_namespaced_element("Transforms", doc)
          reference.transforms.each do |transform|
            tr = create_namespaced_element("Transform", doc)
            tr["Algorithm"] = transform.algorithm
            tf.add_child(tr)
          end
          el.add_child(tf)
        end

        if reference.digest_method
          dm = create_namespaced_element("DigestMethod", doc)
          dm["Algorithm"] = reference.digest_method.algorithm
          el.add_child(dm)
        end

        dv = create_namespaced_element("DigestValue", doc)
        dv.add_child(doc.create_text(reference.digest_value || ""))
        el.add_child(dv)
        el
      end

      def build_signature_value(signature_value, doc)
        el = create_namespaced_element("SignatureValue", doc)
        el["Id"] = signature_value.id if signature_value.id
        if signature_value.value
          el.add_child(doc.create_text(Signature.encode64(signature_value.value)))
        end
        el
      end

      def build_key_info(key_info, doc)
        el = create_namespaced_element("KeyInfo", doc)
        el["Id"] = key_info.id if key_info.id
        if key_info.key_name
          kn = create_namespaced_element("KeyName", doc)
          kn.add_child(doc.create_text(key_info.key_name))
          el.add_child(kn)
        end
        if key_info.key_value && !key_info.key_value.empty?
          el.add_child(build_key_value(key_info.key_value, doc))
        end
        if key_info.x509_data
          el.add_child(build_x509_data(key_info.x509_data, doc))
        end
        key_info.raw_elements.each { |raw| el.add_child(raw.dup) }
        el
      end

      def build_key_value(key_value, doc)
        el = create_namespaced_element("KeyValue", doc)
        if key_value.rsa_key_value
          el.add_child(build_rsa_key_value(key_value.rsa_key_value, doc))
        end
        if key_value.dsa_key_value
          el.add_child(build_dsa_key_value(key_value.dsa_key_value, doc))
        end
        if key_value.ec_key_value
          el.add_child(build_ec_key_value(key_value.ec_key_value, doc))
        end
        if key_value.der_encoded_key_value
          el.add_child(
            build_sig11_text_element(
              "DEREncodedKeyValue",
              key_value.der_encoded_key_value.value,
              doc,
            ),
          )
        end
        el
      end

      def build_rsa_key_value(rsa_kv, doc)
        el = create_namespaced_element("RSAKeyValue", doc)
        el.add_child(text_element("Modulus", rsa_kv.modulus, doc))
        el.add_child(text_element("Exponent", rsa_kv.exponent, doc))
        el
      end

      def build_dsa_key_value(dsa_kv, doc)
        el = create_namespaced_element("DSAKeyValue", doc)
        el.add_child(text_element("P", dsa_kv.p, doc))
        el.add_child(text_element("Q", dsa_kv.q, doc))
        el.add_child(text_element("G", dsa_kv.g, doc)) if dsa_kv.g
        el.add_child(text_element("Y", dsa_kv.y, doc))
        el.add_child(text_element("J", dsa_kv.j, doc)) if dsa_kv.j
        el.add_child(text_element("Seed", dsa_kv.seed, doc)) if dsa_kv.seed
        if dsa_kv.pgen_counter
          el.add_child(text_element("PgenCounter", dsa_kv.pgen_counter, doc))
        end
        el
      end

      def build_ec_key_value(ec_kv, doc)
        el = create_namespaced_element(
          "ECKeyValue", doc, prefix: DSIG11_PREFIX, uri: DSIG11_NS
        )
        if ec_kv.named_curve_uri
          nc = create_namespaced_element(
            "NamedCurve", doc, prefix: DSIG11_PREFIX, uri: DSIG11_NS
          )
          nc["URI"] = ec_kv.named_curve_uri
          el.add_child(nc)
        end
        if ec_kv.public_key
          pk = create_namespaced_element(
            "PublicKey", doc, prefix: DSIG11_PREFIX, uri: DSIG11_NS
          )
          pk.add_child(doc.create_text(ec_kv.public_key))
          el.add_child(pk)
        end
        el
      end

      def build_x509_data(x509, doc)
        el = create_namespaced_element("X509Data", doc)
        if x509.issuer_serial
          is = create_namespaced_element("X509IssuerSerial", doc)
          is.add_child(text_element("X509IssuerName",
                                    x509.issuer_serial.issuer_name, doc))
          is.add_child(text_element("X509SerialNumber",
                                    x509.issuer_serial.serial_number, doc))
          el.add_child(is)
        end
        if x509.subject_name
          el.add_child(text_element("X509SubjectName", x509.subject_name,
                                    doc))
        end
        if x509.subject_key_id
          el.add_child(text_element("X509SKI", x509.subject_key_id, doc))
        end
        x509.certificates.each do |cert|
          el.add_child(text_element("X509Certificate", cert, doc))
        end
        x509.crls.each do |crl|
          el.add_child(text_element("X509CRL", crl, doc))
        end
        x509.digests.each do |digest|
          d = create_namespaced_element(
            "X509Digest", doc, prefix: DSIG11_PREFIX, uri: DSIG11_NS
          )
          d["Algorithm"] = digest.algorithm
          d.add_child(doc.create_text(digest.digest.to_s))
          el.add_child(d)
        end
        el
      end

      def text_element(name, value, doc)
        el = create_namespaced_element(name, doc)
        el.add_child(doc.create_text(value.to_s))
        el
      end

      def build_sig11_text_element(name, value, doc)
        el = create_namespaced_element(
          name, doc, prefix: DSIG11_PREFIX, uri: DSIG11_NS
        )
        el.add_child(doc.create_text(value.to_s))
        el
      end

      def build_object(obj, doc)
        el = create_namespaced_element("Object", doc)
        el["Id"] = obj.id if obj.id
        el["MimeType"] = obj.mime_type if obj.mime_type
        el["Encoding"] = obj.encoding if obj.encoding
        # Payload content (Manifest, SignatureProperties, XAdES
        # QualifyingProperties) comes in later tiers.
        el
      end

      # Create an element in the xmldsig# namespace with the conventional
      # `ds` prefix. The namespace declaration is added once on the
      # element itself; descendants inherit it.
      def create_namespaced_element(local_name, doc, prefix: DS_PREFIX,
                                    uri: DSIG_NS)
        el = doc.create_element(local_name)
        el.add_namespace(prefix, uri)
        el.namespace = { prefix => uri }
        el
      end

      # Shared with Moxml::Encryption: ds:KeyValue / ds:X509Data are
      # identical across the XML Security standards.
      public :build_key_value, :build_x509_data
    end
  end
end
