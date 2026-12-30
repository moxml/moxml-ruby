# frozen_string_literal: true

module Moxml
  module Encryption
    # Translates a Moxml::Document/Element containing xenc:EncryptedData or
    # xenc:EncryptedKey into the Encryption models. Robust against prefix
    # variations (enc:, xenc:, default namespace) by matching namespace
    # URIs.
    class Parser
      attr_reader :context

      def initialize(context:)
        @context = context
        @signature_parser = nil
      end

      # Parse an EncryptedData from a model (passthrough), an element, a
      # document, or an XML String.
      def parse(source)
        resolve(source, "EncryptedData", Model::EncryptedData) do |elem|
          parse_encrypted_data_element(elem)
        end
      end

      # Parse an EncryptedKey from a model (passthrough), element,
      # document, or XML String.
      def parse_encrypted_key(source)
        resolve(source, "EncryptedKey", Model::EncryptedKey) do |elem|
          parse_encrypted_key_element(elem)
        end
      end

      def parse_encrypted_data_element(elem)
        Model::EncryptedData.new(**common_fields(elem))
      end

      def parse_encrypted_key_element(elem)
        Model::EncryptedKey.new(
          recipient: elem["Recipient"],
          reference_list: parse_reference_list(
            child(elem, "ReferenceList", XMLENC_NS),
          ),
          carried_key_name: element_text(
            child(elem, "CarriedKeyName", XMLENC_NS),
          ),
          **common_fields(elem),
        )
      end

      # Locate the xenc:<local_name> element inside a source without
      # converting it to a model (used by decrypt_element).
      def locate(source, local_name = "EncryptedData")
        find_element(source, local_name)
      end

      private

      def resolve(source, local_name, model_class)
        return source if source.is_a?(model_class)

        elem = find_element(source, local_name)
        unless elem
          raise EncryptionError,
                "no xenc:#{local_name} element found in document"
        end

        yield elem
      end

      def find_element(source, local_name)
        case source
        when String
          find_element(parse_xml(source), local_name)
        when ::Moxml::Document
          result = source.xpath("//enc:#{local_name}", "enc" => XMLENC_NS)
            .find { |node| node.is_a?(::Moxml::Element) }
          result || find_in_descendants(source.root, local_name)
        when ::Moxml::Element
          if matches?(source, local_name)
            source
          elsif (found = source.at_xpath(".//enc:#{local_name}",
                                         "enc" => XMLENC_NS)) &&
              found.is_a?(::Moxml::Element)
            found
          else
            find_in_descendants(source, local_name)
          end
        else
          raise ArgumentError,
                "cannot parse #{source.class} as XML Encryption"
        end
      end

      # Manual depth-first search fallback: some adapters restrict XPath
      # on detached subtrees.
      def find_in_descendants(node, local_name)
        return nil unless node.is_a?(::Moxml::Element)

        node.children.each do |child_node|
          next unless child_node.is_a?(::Moxml::Element)

          return child_node if matches?(child_node, local_name)

          found = find_in_descendants(child_node, local_name)
          return found if found
        end
        nil
      end

      def matches?(elem, local_name)
        elem.name == local_name && elem.namespace_uri == XMLENC_NS
      end

      def parse_xml(xml)
        context.parse(xml)
      end

      def common_fields(elem)
        fields = {
          id: elem["Id"],
          type: elem["Type"],
          mime_type: elem["MimeType"],
          encoding: elem["Encoding"],
          encryption_method: parse_encryption_method(
            child(elem, "EncryptionMethod", XMLENC_NS),
          ),
          key_info: parse_key_info(child(elem, "KeyInfo", DSIG_NS)),
        }
        fields.merge!(parse_cipher_data(child(elem, "CipherData", XMLENC_NS)))
        fields
      end

      def parse_cipher_data(elem)
        return {} unless elem

        if (cv = child(elem, "CipherValue", XMLENC_NS))
          { cipher_value: decode_base64(element_text(cv)) }
        elsif (cr = child(elem, "CipherReference", XMLENC_NS))
          { cipher_reference: parse_cipher_reference(cr) }
        else
          {}
        end
      end

      def parse_cipher_reference(elem)
        transforms = []
        ts = child(elem, "Transforms", XMLENC_NS)
        if ts
          transforms = children(ts, "Transform", DSIG_NS).map do |tr|
            tr["Algorithm"]
          end
        end
        Model::CipherReference.new(uri: elem["URI"], transforms: transforms)
      end

      def parse_encryption_method(elem)
        return nil unless elem

        Model::EncryptionMethod.new(
          algorithm: elem["Algorithm"],
          key_size: integer_text(child(elem, "KeySize", XMLENC_NS)),
          oaep_params: decode_optional_base64(
            child(elem, "OAEPparams", XMLENC_NS),
          ),
          digest_method: algorithm_attr(
            child(elem, "DigestMethod", DSIG_NS),
          ),
          mgf_algorithm: algorithm_attr(
            child(elem, "MGF", XMLENC11_NS),
          ),
        )
      end

      def parse_key_info(elem)
        return nil unless elem

        base = signature_parser.parse_key_info(elem)
        encrypted_keys = children(elem, "EncryptedKey", XMLENC_NS).map do |e|
          parse_encrypted_key_element(e)
        end
        agreements = children(elem, "AgreementMethod", XMLENC_NS).map do |e|
          parse_agreement_method(e)
        end
        raw = base.raw_elements.reject do |node|
          node.namespace_uri == XMLENC_NS &&
            ENC_KEY_INFO_CHILDREN.include?(node.name)
        end

        Model::KeyInfo.new(
          id: base.id,
          key_name: base.key_name,
          key_value: base.key_value,
          x509_data: base.x509_data,
          encrypted_keys: encrypted_keys,
          agreement_methods: agreements,
          raw_elements: raw,
        )
      end

      def parse_agreement_method(elem)
        derivation_el = child(elem, "KeyDerivationMethod", XMLENC11_NS)
        derivation = if derivation_el
                       Model::KeyDerivationMethod.new(
                         algorithm: derivation_el["Algorithm"],
                         concat_kdf_params: parse_concat_kdf_params(
                           child(derivation_el, "ConcatKDFParams",
                                 XMLENC11_NS),
                         ),
                       )
                     end
        originator = child(elem, "OriginatorKeyInfo", XMLENC_NS)
        recipient = child(elem, "RecipientKeyInfo", XMLENC_NS)

        Model::AgreementMethod.new(
          algorithm: elem["Algorithm"],
          ka_nonce: decode_optional_base64(
            child(elem, "KA-Nonce", XMLENC_NS),
          ),
          key_derivation_method: derivation,
          originator_key_info: originator ? parse_key_info(originator) : nil,
          recipient_key_info: recipient ? parse_key_info(recipient) : nil,
        )
      end

      def parse_concat_kdf_params(elem)
        return nil unless elem

        Model::ConcatKDFParams.new(
          algorithm_id: elem["AlgorithmID"],
          party_u_info: elem["PartyUInfo"],
          party_v_info: elem["PartyVInfo"],
          supp_pub_info: elem["SuppPubInfo"],
          supp_priv_info: elem["SuppPrivInfo"],
          digest_method: algorithm_attr(
            child(elem, "DigestMethod", DSIG_NS),
          ),
        )
      end

      def parse_reference_list(elem)
        return nil unless elem

        Model::ReferenceList.new(
          data_references: children(elem, "DataReference", XMLENC_NS)
            .map { |e| e["URI"] },
          key_references: children(elem, "KeyReference", XMLENC_NS)
            .map { |e| e["URI"] },
        )
      end

      def child(parent, local_name, namespace_uri)
        return nil unless parent

        parent.children.find do |node|
          node.is_a?(::Moxml::Element) &&
            node.name == local_name &&
            node.namespace_uri == namespace_uri
        end
      end

      def children(parent, local_name, namespace_uri)
        return [] unless parent

        parent.children.select do |node|
          node.is_a?(::Moxml::Element) &&
            node.name == local_name &&
            node.namespace_uri == namespace_uri
        end
      end

      def element_text(elem)
        return nil unless elem

        elem.text&.to_s
      end

      def algorithm_attr(elem)
        elem&.[]("Algorithm")
      end

      def integer_text(elem)
        return nil unless elem

        text = elem.text.to_s.strip
        text.empty? ? nil : Integer(text, 10)
      rescue ArgumentError
        nil
      end

      def decode_base64(text)
        ::Moxml::Signature.decode64(strip_whitespace(text.to_s))
      rescue ArgumentError => e
        raise EncryptionError, "invalid base64 in cipher data: #{e.message}"
      end

      def decode_optional_base64(elem)
        return nil unless elem

        decode_base64(element_text(elem))
      end

      def strip_whitespace(text)
        text.gsub(Moxml::RactorLocal.regexp(/\s+/), "")
      end

      def signature_parser
        @signature_parser ||= ::Moxml::Signature::Parser.new(
          context: context,
        )
      end

      ENC_KEY_INFO_CHILDREN = %w[EncryptedKey AgreementMethod].freeze
      private_constant :ENC_KEY_INFO_CHILDREN
    end
  end
end
