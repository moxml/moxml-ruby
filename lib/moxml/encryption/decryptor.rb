# frozen_string_literal: true

require "openssl"

module Moxml
  module Encryption
    # Decrypts EncryptedData / EncryptedKey structures. Verification-like
    # safety: never performs network access for CipherReference; the
    # caller supplies a resolver (Hash of URI → bytes or a Proc/Method).
    class Decryptor
      attr_reader :context, :cipher_reference_resolver

      def initialize(context: nil, cipher_reference_resolver: nil)
        @context = context || ::Moxml.new
        @cipher_reference_resolver = cipher_reference_resolver
      end

      # Returns the decrypted plaintext bytes (binary String).
      def decrypt(source, **options)
        ctx = context_for(source, options)
        parser = Parser.new(context: ctx)
        model = parser.parse(source)
        decrypt_encrypted_data(model, options.merge(context: ctx))
      end

      # Returns the content encryption key (CEK) wrapped by an
      # EncryptedKey.
      def decrypt_key(source, key: nil, key_map: {}, context: nil)
        ctx = context || @context
        model = Parser.new(context: ctx).parse_encrypted_key(source)
        key ||= resolve_key_from_map(model, key_map)
        unless key
          raise EncryptionKeyError,
                "no key supplied to decrypt EncryptedKey"
        end

        decrypt_encrypted_key(model, key)
      end

      # Decrypt an EncryptedData element in place. Returns the replacement
      # element (Type=Element / default) or the plaintext String
      # (Type=Content).
      def decrypt_element(source, **options)
        ctx = context_for(source, options)
        parser = Parser.new(context: ctx)
        element = parser.locate(source, "EncryptedData")
        unless element
          raise EncryptionError,
                "no xenc:EncryptedData element found in document"
        end

        model = parser.parse(element)
        plaintext = decrypt_encrypted_data(model, options.merge(context: ctx))
        replace_encrypted_element(element, model, plaintext, ctx)
      end

      private

      def context_for(source, options)
        return options[:context] if options[:context]

        if source.is_a?(::Moxml::Element) || source.is_a?(::Moxml::Document)
          source.context
        else
          @context
        end
      end

      def decrypt_encrypted_data(model, options)
        cek = resolve_cek(model, options)
        ciphertext = ciphertext_for(model, options)
        content_cipher_for(model).decrypt(ciphertext, cek)
      end

      def resolve_cek(model, options)
        return coerce_bytes(options[:content_key]) if options[:content_key]

        key = options[:key]
        return coerce_bytes(key) if key.is_a?(String)
        return resolve_cek_from_encrypted_keys(model, [key]) if key

        key_map = options[:key_map] || {}
        resolve_cek_from_key_map(model, key_map)
      end

      def coerce_bytes(value)
        unless value.is_a?(String)
          raise EncryptionKeyError,
                "content key must be a raw byte String, got #{value.class}"
        end

        value.b
      end

      def resolve_cek_from_key_map(model, key_map)
        key_name = model.key_info&.key_name
        if key_name && key_map.key?(key_name)
          return resolve_cek(model, key: key_map[key_name])
        end

        keys = model.key_info&.encrypted_keys || []
        raise DecryptionError, "no key supplied for decryption" if key_map.empty?

        keys.each do |encrypted_key|
          mapped = resolve_key_from_map(encrypted_key, key_map)
          next unless mapped

          begin
            return decrypt_encrypted_key(encrypted_key, mapped)
          rescue EncryptionError
            next
          end
        end
        raise DecryptionError, "no key_map entry could decrypt the data"
      end

      def resolve_cek_from_encrypted_keys(model, keys)
        encrypted_keys = model.key_info&.encrypted_keys || []
        if encrypted_keys.empty?
          raise DecryptionError,
                "EncryptedData carries no EncryptedKey for the supplied key"
        end

        errors = []
        keys.each do |key|
          encrypted_keys.each do |encrypted_key|
            return decrypt_encrypted_key(encrypted_key, key)
          rescue EncryptionError => e
            errors << e
          end
        end
        raise DecryptionError,
              "could not decrypt any EncryptedKey: " \
              "#{errors.map(&:message).join('; ')}"
      end

      def decrypt_encrypted_key(encrypted_key, key)
        agreement = agreement_for(encrypted_key)
        if agreement
          decrypt_ecdh_key(encrypted_key, agreement, key)
        else
          decrypt_transport_key(encrypted_key, key)
        end
      end

      def agreement_for(encrypted_key)
        agreements = encrypted_key.key_info&.agreement_methods || []
        agreements.find do |agreement|
          agreement.algorithm == Moxml::Encryption::ECDH_ES_URI
        end
      end

      def decrypt_transport_key(encrypted_key, key)
        method = encrypted_key.encryption_method
        unless method
          raise DecryptionError, "EncryptedKey has no EncryptionMethod"
        end

        uri = method.algorithm
        klass = Algorithms.lookup(:key_transport, uri)
        klass.new(identifier_uri: uri, method: method)
          .decrypt_key(encrypted_key.cipher_value, key)
      end

      def decrypt_ecdh_key(encrypted_key, agreement, key)
        unless key.is_a?(OpenSSL::PKey::EC)
          raise EncryptionKeyError,
                "ECDH-ES EncryptedKey requires an OpenSSL::PKey::EC " \
                "private key, got #{key.class}"
        end

        wrap_uri = encrypted_key.encryption_method&.algorithm
        unless wrap_uri
          raise DecryptionError,
                "ECDH-ES EncryptedKey has no key wrap EncryptionMethod"
        end

        wrap_algo = Algorithms.lookup(:key_wrap, wrap_uri)
          .new(identifier_uri: wrap_uri)
        derivation = agreement.key_derivation_method
        kdf_uri = derivation&.algorithm || Moxml::Encryption::CONCAT_KDF_URI
        originator = extract_key(agreement.originator_key_info)
        unless originator
          raise DecryptionError,
                "ECDH-ES AgreementMethod has no OriginatorKeyInfo"
        end

        ecdh = Algorithms.lookup(:key_agreement, agreement.algorithm)
          .new(identifier_uri: agreement.algorithm)
        kek = ecdh.derive_as_recipient(
          private_key: key,
          originator_key: originator,
          key_length: wrap_algo.key_bytes,
          params: derivation&.concat_kdf_params,
          kdf_uri: kdf_uri,
        )
        wrap_algo.unwrap(encrypted_key.cipher_value, kek)
      end

      def extract_key(key_info)
        return nil if key_info.nil? || key_info.empty?

        ::Moxml::Signature::KeyExtractor.new.extract(key_info)
      end

      def ciphertext_for(model, options)
        if model.cipher_reference
          return referenced_ciphertext(model.cipher_reference, options)
        end

        unless model.cipher_value
          raise DecryptionError,
                "EncryptedData has neither CipherValue nor CipherReference"
        end

        model.cipher_value
      end

      def referenced_ciphertext(reference, options)
        resolver = options[:cipher_reference_resolver] ||
          @cipher_reference_resolver
        raw = resolve_reference(resolver, reference.uri)
        apply_transforms(raw, reference.transforms, options[:context])
      end

      def resolve_reference(resolver, uri)
        if resolver.nil?
          raise CipherReferenceError,
                "CipherReference #{uri.inspect} requires a " \
                "cipher_reference_resolver (no network access is performed)"
        end

        value = case resolver
                when Hash
                  resolver.fetch(uri) do
                    raise CipherReferenceError,
                          "cipher_reference_resolver has no entry for " \
                          "#{uri.inspect}"
                  end
                when Proc, Method
                  resolver.call(uri)
                else
                  raise ArgumentError,
                        "cipher_reference_resolver must be a Hash, Proc " \
                        "or Method"
                end
        if value.nil?
          raise CipherReferenceError,
                "cipher_reference_resolver returned nil for #{uri.inspect}"
        end

        value.to_s.b
      end

      def apply_transforms(bytes, transforms, ctx)
        return bytes if transforms.nil? || transforms.empty?

        models = transforms.map do |transform|
          ::Moxml::Signature::Model::Transform.new(
            algorithm: transform.is_a?(String) ? transform : transform.algorithm,
          )
        end
        pipeline = ::Moxml::Signature::TransformPipeline.new(
          context: ctx || @context,
        )
        out = pipeline.apply(
          bytes,
          ::Moxml::Signature::Model::Transforms.new(transforms: models),
        )
        out.is_a?(String) ? out : pipeline.to_octets(out)
      end

      def content_cipher_for(model)
        method = model.encryption_method
        unless method
          raise DecryptionError, "EncryptedData has no EncryptionMethod"
        end

        uri = method.algorithm
        cipher = Algorithms.lookup(:content_cipher, uri)
          .new(identifier_uri: uri)
        if method.key_size &&
            method.key_size.to_i != cipher.key_bytes * 8
          raise DecryptionError,
                "KeySize #{method.key_size} is inconsistent with #{uri}"
        end
        cipher
      end

      def resolve_key_from_map(encrypted_key, key_map)
        return nil if key_map.nil? || key_map.empty?

        names = candidate_key_names(encrypted_key)
        names.each do |name|
          return key_map[name] if key_map.key?(name)
        end
        key_map.values.first if key_map.size == 1
      end

      def candidate_key_names(encrypted_key)
        names = []
        agreement = agreement_for(encrypted_key)
        if agreement&.recipient_key_info&.key_name
          names << agreement.recipient_key_info.key_name
        end
        names << encrypted_key.key_info&.key_name
        names << encrypted_key.recipient
        names << encrypted_key.carried_key_name
        names.compact
      end

      def replace_encrypted_element(element, model, plaintext, ctx)
        if model.type == Moxml::Encryption::ENC_CONTENT_TYPE
          replace_with_content(element, plaintext)
        else
          replace_with_element(element, plaintext, ctx)
        end
      end

      def replace_with_content(element, plaintext)
        doc = element.document
        if doc.root.equal?(element)
          raise EncryptionError,
                "cannot replace the document root with encrypted content"
        end

        text = doc.create_text(plaintext)
        element.add_previous_sibling(text)
        element.remove
        plaintext
      end

      def replace_with_element(element, plaintext, ctx)
        doc = element.document
        if doc.root.equal?(element)
          parsed = ctx.parse(plaintext)
          doc.root = parsed.root
          return doc.root
        end

        inserted = element.add_previous_sibling(plaintext)
        element.remove
        inserted.is_a?(::Moxml::NodeSet) ? inserted.first : inserted
      end
    end
  end
end
