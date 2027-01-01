# frozen_string_literal: true

require "openssl"

module Moxml
  module Encryption
    # Produces Model::EncryptedData / Model::EncryptedKey structures.
    #
    # Key handling:
    #   - String key / content_key: used directly as the content
    #     encryption key (CEK).
    #   - OpenSSL::PKey::RSA: a fresh CEK is generated and wrapped with
    #     the key transport algorithm (default rsa-oaep-mgf1p).
    #   - OpenSSL::PKey::EC: a fresh CEK is generated and wrapped using
    #     ECDH-ES + ConcatKDF + AES KeyWrap.
    class Encryptor
      ECDH_ES_URI = Moxml::Encryption::ECDH_ES_URI
      DEFAULT_RSA_TRANSPORT = Moxml::Encryption::RSA_OAEP_MGF1P_URI

      attr_reader :context

      def initialize(context: nil)
        @context = context
      end

      def encrypt(data, **options)
        algorithm = content_algorithm(options)
        cek, generated_key_info = resolve_content_key(algorithm, options)
        ciphertext = content_cipher(algorithm).encrypt(data.to_s.b, cek)

        encrypted_data = Model::EncryptedData.new(
          id: options[:id],
          type: options[:type],
          mime_type: options[:mime_type],
          encoding: options[:encoding],
          encryption_method: build_encryption_method(algorithm, options),
          key_info: merge_key_info(generated_key_info, options[:key_info]),
        )
        assign_cipher_payload(encrypted_data, ciphertext, options)
        encrypted_data
      end

      # Encrypt an XML element and replace it with an EncryptedData
      # element in its document. The plaintext is the inclusive C14N 1.0
      # serialization of the element. Returns the EncryptedData model.
      def encrypt_element(element, **options)
        plaintext = ::Moxml::C14n.canonicalize(element, algorithm: :inclusive10)
        opts = options.merge(type: options[:type] ||
          Moxml::Encryption::ENC_ELEMENT_TYPE)
        model = encrypt(plaintext, **opts)
        doc = element.document
        serializer = Serializer.new(context: element.context)
        encrypted_el = serializer.build_element(model, doc)
        if doc.root.equal?(element)
          doc.root = encrypted_el
        else
          element.add_previous_sibling(encrypted_el)
          element.remove
        end
        model
      end

      # Wrap an existing content key as a Model::EncryptedKey.
      def wrap_content_key(content_key, encryption_key:, **options)
        content_key = content_key.to_s.b
        if encryption_key.is_a?(OpenSSL::PKey::EC)
          build_ecdh_encrypted_key(content_key, encryption_key, options)
        elsif encryption_key.is_a?(OpenSSL::PKey::RSA)
          build_rsa_encrypted_key(content_key, encryption_key, options)
        else
          raise EncryptionKeyError,
                "unsupported key encryption key #{encryption_key.class}"
        end
      end

      private

      def content_algorithm(options)
        requested = options[:algorithm] || options[:content_algorithm] ||
          Moxml::Encryption::DEFAULT_CONTENT_ALGORITHM
        uri = Moxml::Encryption.algorithm_uri(requested)
        if options[:key_size] &&
            options[:key_size].to_i != content_cipher(uri).key_bytes * 8
          raise EncryptionError,
                "KeySize #{options[:key_size]} is inconsistent with #{uri}"
        end
        uri
      end

      def content_cipher(uri)
        klass = Algorithms.lookup(:content_cipher, uri)
        klass.new(identifier_uri: uri)
      end

      def resolve_content_key(algorithm, options)
        key_bytes = content_cipher(algorithm).key_bytes
        explicit = options[:content_key]
        encryption_key = options[:encryption_key]

        if explicit
          cek = coerce_content_key(explicit, key_bytes)
          if ml_kem_transport(options, encryption_key)
            raise EncryptionError,
                  "ML-KEM direct key transport derives the CEK from " \
                  "encapsulation; content_key cannot be supplied"
          end
          info = encryption_key && wrap_content_key(
            cek, encryption_key: encryption_key,
                 **transport_options(options)
          )
          return [cek, info && key_info_for(info)]
        end

        key = options[:key]
        case key
        when String
          return [coerce_content_key(key, key_bytes), nil]
        when OpenSSL::PKey::PKey
          encryption_key ||= key
        when nil
          # fall through to encryption_key
        else
          raise EncryptionKeyError,
                "unsupported encryption key #{key.class}"
        end

        unless encryption_key
          raise EncryptionError,
                "no key, content_key or encryption_key supplied"
        end

        if (kem = ml_kem_transport(options, encryption_key))
          uri, klass = kem
          method = Model::EncryptionMethod.new(algorithm: uri)
          ciphertext, cek = klass.new(identifier_uri: uri, method: method)
            .encapsulate(encryption_key)
          encrypted_key = Model::EncryptedKey.new(
            id: options[:encrypted_key_id],
            recipient: options[:recipient],
            carried_key_name: options[:carried_key_name],
            reference_list: build_reference_list(options[:reference_list]),
            encryption_method: method,
            cipher_value: ciphertext,
          )
          return [cek, key_info_for(encrypted_key)]
        end

        cek = OpenSSL::Random.random_bytes(key_bytes)
        encrypted_key = wrap_content_key(
          cek, encryption_key: encryption_key, **transport_options(options)
        )
        [cek, key_info_for(encrypted_key)]
      end

      # Returns [uri, algorithm_class] when the configured transport is
      # an ML-KEM key transport (direct KEM profile), otherwise nil.
      def ml_kem_transport(options, encryption_key)
        requested = options[:key_algorithm]
        uri = if requested
                Moxml::Encryption.algorithm_uri(requested)
              else
                Algorithms::MlKem.uri_for_key(encryption_key)
              end
        return nil unless uri && Algorithms.registered?(:key_transport, uri)

        klass = Algorithms.lookup(:key_transport, uri)
        return nil unless klass <= Algorithms::MlKem

        [uri, klass]
      end

      def key_info_for(encrypted_key)
        Model::KeyInfo.new(encrypted_keys: [encrypted_key])
      end

      def coerce_content_key(key, expected_bytes)
        unless key.is_a?(String)
          raise EncryptionKeyError,
                "content encryption key must be a raw byte String, " \
                "got #{key.class}"
        end

        raw = key.b
        return raw if raw.bytesize == expected_bytes

        raise EncryptionKeyError,
              "content encryption key must be #{expected_bytes} bytes, " \
              "got #{raw.bytesize}"
      end

      def transport_options(options)
        options.slice(
          :key_algorithm, :key_wrap, :digest_method, :mgf_algorithm,
          :oaep_params, :key_derivation, :concat_kdf_params, :algorithm_id,
          :party_u_info, :party_v_info, :supp_pub_info, :supp_priv_info,
          :recipient_key_info, :encrypted_key_id, :recipient,
          :carried_key_name, :reference_list
        )
      end

      def build_encryption_method(algorithm, options)
        Model::EncryptionMethod.new(
          algorithm: algorithm,
          key_size: options[:key_size],
        )
      end

      def build_rsa_encrypted_key(cek, rsa_key, options)
        uri = Moxml::Encryption.algorithm_uri(
          options[:key_algorithm] || DEFAULT_RSA_TRANSPORT,
        )
        method = rsa_encryption_method(uri, options)
        klass = Algorithms.lookup(:key_transport, uri)
        wrapped = klass.new(identifier_uri: uri, method: method)
          .encrypt_key(cek, rsa_key)
        Model::EncryptedKey.new(
          id: options[:encrypted_key_id],
          recipient: options[:recipient],
          carried_key_name: options[:carried_key_name],
          reference_list: build_reference_list(options[:reference_list]),
          encryption_method: method,
          cipher_value: wrapped,
        )
      end

      def rsa_encryption_method(uri, options)
        digest = digest_uri_option(options[:digest_method])
        mgf = digest_uri_option(options[:mgf_algorithm])
        if uri == Moxml::Encryption::RSA_OAEP_MGF1P_URI && mgf
          raise EncryptionError,
                "rsa-oaep-mgf1p fixes MGF1-SHA1 and must not carry MGF"
        end

        Model::EncryptionMethod.new(
          algorithm: uri,
          digest_method: digest,
          mgf_algorithm: mgf,
          oaep_params: options[:oaep_params],
        )
      end

      def digest_uri_option(value)
        value.nil? ? nil : Moxml::Encryption.algorithm_uri(value)
      end

      def build_ecdh_encrypted_key(cek, recipient_key, options)
        wrap_uri = Moxml::Encryption.algorithm_uri(
          options[:key_wrap] || default_key_wrap(cek.bytesize),
        )
        wrap_algo = Algorithms.lookup(:key_wrap, wrap_uri)
          .new(identifier_uri: wrap_uri)
        kek, agreement = build_agreement(recipient_key, wrap_algo.key_bytes,
                                         options)
        wrapped = wrap_algo.wrap(cek, kek)

        Model::EncryptedKey.new(
          id: options[:encrypted_key_id],
          recipient: options[:recipient],
          carried_key_name: options[:carried_key_name],
          reference_list: build_reference_list(options[:reference_list]),
          encryption_method: Model::EncryptionMethod.new(algorithm: wrap_uri),
          key_info: Model::KeyInfo.new(agreement_methods: [agreement]),
          cipher_value: wrapped,
        )
      end

      def build_agreement(recipient_key, wrap_key_bytes, options)
        kdf_uri = Moxml::Encryption.algorithm_uri(
          options[:key_derivation] || Moxml::Encryption::CONCAT_KDF_URI,
        )
        params = concat_kdf_params(options, wrap_key_bytes * 8)
        ecdh = Algorithms.lookup(:key_agreement,
                                 Moxml::Encryption::ECDH_ES_URI)
          .new(identifier_uri: Moxml::Encryption::ECDH_ES_URI)
        kek, ephemeral = ecdh.derive_as_originator(
          recipient_key: recipient_key,
          key_length: wrap_key_bytes,
          params: params,
          kdf_uri: kdf_uri,
        )
        agreement = Model::AgreementMethod.new(
          algorithm: Moxml::Encryption::ECDH_ES_URI,
          key_derivation_method: Model::KeyDerivationMethod.new(
            algorithm: kdf_uri,
            concat_kdf_params: params,
          ),
          originator_key_info: Model::KeyInfo.new(
            key_value: ::Moxml::Signature::KeyInfoBuilder.new
              .key_value_for(ephemeral),
          ),
          recipient_key_info: options[:recipient_key_info],
        )
        [kek, agreement]
      end

      def concat_kdf_params(options, key_bits)
        return options[:concat_kdf_params] if options[:concat_kdf_params]

        digest_uri = if options[:digest_method]
                       Moxml::Encryption.algorithm_uri(options[:digest_method])
                     else
                       Moxml::Encryption::SHA256_URI
                     end
        Model::ConcatKDFParams.new(
          algorithm_id: option_default(options, :algorithm_id, "00"),
          party_u_info: option_default(options, :party_u_info, ""),
          party_v_info: option_default(options, :party_v_info, ""),
          supp_pub_info: option_default(
            options, :supp_pub_info,
            Algorithms::ConcatKdf.encode_attribute([key_bits].pack("N"))
          ),
          supp_priv_info: options[:supp_priv_info],
          digest_method: digest_uri,
        )
      end

      def option_default(options, key, default)
        options.key?(key) ? options[key] : default
      end

      def default_key_wrap(cek_bytes)
        case cek_bytes
        when 16 then Moxml::Encryption::KW_AES128_URI
        when 24 then Moxml::Encryption::KW_AES192_URI
        when 32 then Moxml::Encryption::KW_AES256_URI
        else
          raise EncryptionKeyError,
                "no AES KeyWrap size for a #{cek_bytes}-byte content key"
        end
      end

      def build_reference_list(entries)
        return nil unless entries

        data = []
        keys = []
        entries.each do |entry|
          if entry.is_a?(String)
            data << entry
          elsif entry[:type].to_s == "key"
            keys << entry[:uri]
          else
            data << entry[:uri]
          end
        end
        Model::ReferenceList.new(data_references: data,
                                 key_references: keys)
      end

      def merge_key_info(generated, extra)
        return generated if extra.nil?
        return extra if generated.nil?

        Model::KeyInfo.new(
          id: extra.id || generated.id,
          key_name: extra.key_name || generated.key_name,
          key_value: extra.key_value || generated.key_value,
          x509_data: extra.x509_data || generated.x509_data,
          encrypted_keys: generated.encrypted_keys + extra.encrypted_keys,
          agreement_methods: generated.agreement_methods +
            extra.agreement_methods,
          raw_elements: generated.raw_elements + extra.raw_elements,
        )
      end

      def assign_cipher_payload(encrypted_data, ciphertext, options)
        reference = options[:cipher_reference]
        uri = options[:cipher_reference_uri]
        if reference || uri
          encrypted_data.cipher_reference = build_cipher_reference(
            reference, uri, options
          )
          options[:on_ciphertext]&.call(ciphertext)
        else
          encrypted_data.cipher_value = ciphertext
        end
      end

      def build_cipher_reference(reference, uri, options)
        return reference if reference.is_a?(Model::CipherReference)
        return Model::CipherReference.new(uri: reference) if reference

        Model::CipherReference.new(
          uri: uri,
          transforms: options[:cipher_reference_transforms] || [],
        )
      end
    end
  end
end
