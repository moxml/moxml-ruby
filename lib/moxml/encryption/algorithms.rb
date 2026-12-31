# frozen_string_literal: true

module Moxml
  module Encryption
    # Open-closed registry of XML Encryption 1.1 algorithms keyed by URI.
    #
    # Adding a new algorithm:
    #   1. Subclass the relevant base (ContentCipherBase, KeyTransportBase,
    #      KeyAgreementBase, KeyWrapBase, KeyDerivationBase).
    #   2. Declare `identifier "http://..."` on the subclass.
    #   3. Add an autoload entry below and a reference in `BUILTINS`.
    module Algorithms
      CATEGORIES = %i[content_cipher key_transport key_agreement
                      key_wrap key_derivation].freeze

      BUILTINS = {
        content_cipher: %w[AesGcm AesCbc].freeze,
        key_transport: %w[RsaOaep RsaPkcs1 MlKem].freeze,
        key_agreement: %w[EcdhEs].freeze,
        key_wrap: %w[AesKeyWrap].freeze,
        key_derivation: %w[ConcatKdf].freeze,
      }.freeze

      REGISTRY_KEY = :__moxml_encryption_algorithm_registry__
      BUILTINS_KEY = :__moxml_encryption_algorithms_builtins__

      class << self
        def registry
          if RactorLocal.available?
            RactorLocal.fetch(REGISTRY_KEY) do
              CATEGORIES.to_h { |c| [c, {}] }
            end
          else
            @registry ||= CATEGORIES.to_h { |c| [c, {}] }
          end
        end

        def register(category, uri, klass)
          validate_category!(category)
          registry[category][uri] = klass
          klass
        end

        def lookup(category, uri)
          load_builtins!
          registry[category][uri] ||
            raise(UnknownAlgorithm.new(category, uri))
        end

        def registered?(category, uri)
          load_builtins!
          registry[category].key?(uri)
        end

        def [](category)
          validate_category!(category)
          registry[category]
        end

        def load_builtins!
          return if builtins_loaded?

          BUILTINS.each do |category, class_names|
            class_names.each do |class_name|
              klass = const_get(class_name)
              klass.identifier_uris.each do |uri|
                register(category, uri, klass)
              end
            end
          end

          mark_builtins_loaded!
        end

        def builtins_loaded?
          if RactorLocal.available?
            RactorLocal.get(BUILTINS_KEY) == true
          else
            @builtins_loaded == true
          end
        end

        def mark_builtins_loaded!
          if RactorLocal.available?
            RactorLocal.store(BUILTINS_KEY, true)
          else
            @builtins_loaded = true
          end
        end

        private

        def validate_category!(category)
          return if CATEGORIES.include?(category)

          raise ArgumentError,
                "unknown algorithm category #{category.inspect}; " \
                "expected one of #{CATEGORIES.inspect}"
        end
      end

      autoload :ContentCipherBase,
               "moxml/encryption/algorithms/content_cipher_base"
      autoload :KeyTransportBase,
               "moxml/encryption/algorithms/key_transport_base"
      autoload :KeyAgreementBase,
               "moxml/encryption/algorithms/key_agreement_base"
      autoload :KeyWrapBase, "moxml/encryption/algorithms/key_wrap_base"
      autoload :KeyDerivationBase,
               "moxml/encryption/algorithms/key_derivation_base"

      # Content encryption
      autoload :AesGcm, "moxml/encryption/algorithms/aes_gcm"
      autoload :AesCbc, "moxml/encryption/algorithms/aes_cbc"

      # Key transport
      autoload :RsaOaep, "moxml/encryption/algorithms/rsa_oaep"
      autoload :RsaPkcs1, "moxml/encryption/algorithms/rsa_pkcs1"
      autoload :MlKem, "moxml/encryption/algorithms/ml_kem"

      # Key agreement + derivation
      autoload :EcdhEs, "moxml/encryption/algorithms/ecdh_es"
      autoload :ConcatKdf, "moxml/encryption/algorithms/concat_kdf"

      # Key wrap
      autoload :AesKeyWrap, "moxml/encryption/algorithms/aes_key_wrap"
    end
  end
end
