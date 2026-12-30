# frozen_string_literal: true

module Moxml
  module Encryption
    # Translates an XML Encryption model (EncryptedData, EncryptedKey) into
    # a Moxml::Document/Element. All XML construction goes through moxml
    # primitives — no string templates.
    class Serializer
      ENC_PREFIX = "enc"
      XENC11_PREFIX = "xenc11"
      DS_PREFIX = "ds"
      DSIG11_PREFIX = "dsig11"

      attr_reader :context

      def initialize(context:)
        @context = context
        @signature_serializer = nil
      end

      # Serialize a model into a new Document (or into `document` when
      # given, returning the built root element through #build_element).
      def serialize(model, document: nil)
        doc = document || context.create_document
        el = build_element(model, doc)
        doc.root = el unless document
        doc
      end

      # Build the root element for `model` inside an existing document.
      def build_element(model, doc)
        if model.is_a?(Model::EncryptedData)
          build_encrypted_data(model, doc)
        elsif model.is_a?(Model::EncryptedKey)
          build_encrypted_key(model, doc)
        else
          raise ArgumentError,
                "cannot serialize #{model.class} as XML Encryption"
        end
      end

      private

      def build_encrypted_data(model, doc)
        el = namespaced("EncryptedData", doc, ENC_PREFIX, XMLENC_NS)
        populate_encrypted_type(el, model, doc)
        el
      end

      def build_encrypted_key(model, doc)
        el = namespaced("EncryptedKey", doc, ENC_PREFIX, XMLENC_NS)
        el["Recipient"] = model.recipient if model.recipient
        populate_encrypted_type(el, model, doc)
        if model.reference_list
          el.add_child(build_reference_list(model.reference_list, doc))
        end
        if model.carried_key_name
          el.add_child(text_element("CarriedKeyName", model.carried_key_name,
                                    doc, ENC_PREFIX, XMLENC_NS))
        end
        el
      end

      def populate_encrypted_type(element, model, doc)
        element["Id"] = model.id if model.id
        element["Type"] = model.type if model.type
        element["MimeType"] = model.mime_type if model.mime_type
        element["Encoding"] = model.encoding if model.encoding

        if model.encryption_method
          element.add_child(build_encryption_method(model.encryption_method,
                                                    doc))
        end
        if model.key_info && !model.key_info.empty?
          element.add_child(build_key_info(model.key_info, doc))
        end
        element.add_child(build_cipher_data(model, doc))
      end

      def build_encryption_method(method, doc)
        el = namespaced("EncryptionMethod", doc, ENC_PREFIX, XMLENC_NS)
        el["Algorithm"] = method.algorithm
        if method.key_size
          el.add_child(text_element("KeySize", method.key_size.to_s, doc,
                                    ENC_PREFIX, XMLENC_NS))
        end
        if method.oaep_params
          el.add_child(text_element("OAEPparams",
                                    encode64(method.oaep_params), doc,
                                    ENC_PREFIX, XMLENC_NS))
        end
        if method.digest_method
          dm = namespaced("DigestMethod", doc, DS_PREFIX, DSIG_NS)
          dm["Algorithm"] = method.digest_method
          el.add_child(dm)
        end
        if method.mgf_algorithm
          mgf = namespaced("MGF", doc, XENC11_PREFIX, XMLENC11_NS)
          mgf["Algorithm"] = method.mgf_algorithm
          el.add_child(mgf)
        end
        el
      end

      def build_key_info(key_info, doc)
        el = namespaced("KeyInfo", doc, DS_PREFIX, DSIG_NS)
        el["Id"] = key_info.id if key_info.id
        append_key_info_children(el, key_info, doc)
        el
      end

      # Append the children of a ds:KeyInfoType — used both for
      # ds:KeyInfo and for xenc:OriginatorKeyInfo / RecipientKeyInfo.
      def append_key_info_children(parent, key_info, doc)
        if key_info.key_name
          parent.add_child(text_element("KeyName", key_info.key_name, doc,
                                        DS_PREFIX, DSIG_NS))
        end
        if key_info.key_value && !key_info.key_value.empty?
          parent.add_child(
            signature_serializer.build_key_value(key_info.key_value, doc),
          )
        end
        if key_info.x509_data
          parent.add_child(
            signature_serializer.build_x509_data(key_info.x509_data, doc),
          )
        end
        key_info.agreement_methods.each do |agreement|
          parent.add_child(build_agreement_method(agreement, doc))
        end
        key_info.encrypted_keys.each do |encrypted_key|
          parent.add_child(build_encrypted_key(encrypted_key, doc))
        end
        key_info.raw_elements.each { |raw| parent.add_child(raw.dup) }
      end

      def build_cipher_data(model, doc)
        el = namespaced("CipherData", doc, ENC_PREFIX, XMLENC_NS)
        if model.cipher_reference
          el.add_child(build_cipher_reference(model.cipher_reference, doc))
        else
          el.add_child(text_element("CipherValue",
                                    encode64(model.cipher_value || ""), doc,
                                    ENC_PREFIX, XMLENC_NS))
        end
        el
      end

      def build_cipher_reference(ref, doc)
        el = namespaced("CipherReference", doc, ENC_PREFIX, XMLENC_NS)
        el["URI"] = ref.uri
        unless ref.transforms.empty?
          transforms = namespaced("Transforms", doc, ENC_PREFIX, XMLENC_NS)
          ref.transforms.each do |transform|
            tr = namespaced("Transform", doc, DS_PREFIX, DSIG_NS)
            tr["Algorithm"] = transform_algorithm(transform)
            transforms.add_child(tr)
          end
          el.add_child(transforms)
        end
        el
      end

      def transform_algorithm(transform)
        transform.is_a?(String) ? transform : transform.algorithm
      end

      def build_agreement_method(agreement, doc)
        el = namespaced("AgreementMethod", doc, ENC_PREFIX, XMLENC_NS)
        el["Algorithm"] = agreement.algorithm
        if agreement.ka_nonce
          el.add_child(text_element("KA-Nonce",
                                    encode64(agreement.ka_nonce), doc,
                                    ENC_PREFIX, XMLENC_NS))
        end
        if agreement.key_derivation_method
          el.add_child(
            build_key_derivation_method(agreement.key_derivation_method, doc),
          )
        end
        if agreement.originator_key_info
          el.add_child(
            build_key_info_container(agreement.originator_key_info,
                                     "OriginatorKeyInfo", doc),
          )
        end
        if agreement.recipient_key_info
          el.add_child(
            build_key_info_container(agreement.recipient_key_info,
                                     "RecipientKeyInfo", doc),
          )
        end
        el
      end

      def build_key_info_container(key_info, element_name, doc)
        el = namespaced(element_name, doc, ENC_PREFIX, XMLENC_NS)
        append_key_info_children(el, key_info, doc)
        el
      end

      def build_key_derivation_method(derivation, doc)
        el = namespaced("KeyDerivationMethod", doc, XENC11_PREFIX,
                        XMLENC11_NS)
        el["Algorithm"] = derivation.algorithm
        if derivation.concat_kdf_params
          el.add_child(
            build_concat_kdf_params(derivation.concat_kdf_params, doc),
          )
        end
        el
      end

      def build_concat_kdf_params(params, doc)
        el = namespaced("ConcatKDFParams", doc, XENC11_PREFIX, XMLENC11_NS)
        el["AlgorithmID"] = params.algorithm_id if params.algorithm_id
        el["PartyUInfo"] = params.party_u_info if params.party_u_info
        el["PartyVInfo"] = params.party_v_info if params.party_v_info
        el["SuppPubInfo"] = params.supp_pub_info if params.supp_pub_info
        el["SuppPrivInfo"] = params.supp_priv_info if params.supp_priv_info
        if params.digest_method
          dm = namespaced("DigestMethod", doc, DS_PREFIX, DSIG_NS)
          dm["Algorithm"] = params.digest_method
          el.add_child(dm)
        end
        el
      end

      def build_reference_list(list, doc)
        el = namespaced("ReferenceList", doc, ENC_PREFIX, XMLENC_NS)
        list.data_references.each do |uri|
          ref = namespaced("DataReference", doc, ENC_PREFIX, XMLENC_NS)
          ref["URI"] = uri
          el.add_child(ref)
        end
        list.key_references.each do |uri|
          ref = namespaced("KeyReference", doc, ENC_PREFIX, XMLENC_NS)
          ref["URI"] = uri
          el.add_child(ref)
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

      def signature_serializer
        @signature_serializer ||= ::Moxml::Signature::Serializer.new(
          context: context,
        )
      end

      def encode64(bytes)
        ::Moxml::Signature.encode64(bytes)
      end
    end
  end
end
