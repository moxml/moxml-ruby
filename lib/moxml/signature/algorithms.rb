# frozen_string_literal: true

module Moxml
  module Signature
    # Open-closed registry of W3C XML Signature algorithms keyed by URI.
    #
    # Adding a new algorithm:
    #   1. Subclass the relevant base (DigestBase, SignatureMethodBase, etc.)
    #   2. Declare `identifier "http://..."` on the subclass.
    #   3. Add an autoload entry below and a reference in `load_builtins!`.
    #
    # No edits to existing classes are required to add a new algorithm.
    module Algorithms
      CATEGORIES = %i[digest signature_method canonicalization transform].freeze

      BUILTINS = {
        digest: %w[SHA1 SHA224 SHA256 SHA384 SHA512
                   SHA3_224 SHA3_256 SHA3_384 SHA3_512].freeze,
        signature_method: %i[RsaPkcs1Sha RsaPss HmacSha EcdsaSha DsaSha
                             Eddsa MlDsa SlhDsa].freeze,
        canonicalization: %i[ExcC14n10 InclusiveC14n10 InclusiveC14n11].freeze,
        transform: %i[Base64Transform EnvelopedSignatureTransform].freeze,
      }.freeze

      REGISTRY_KEY = :__moxml_signature_algorithm_registry__
      BUILTINS_KEY = :__moxml_signature_algorithms_builtins__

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

        # Forces autoload of every built-in algorithm class so that
        # self-registration runs, and seeds the current Ractor's
        # registry from the loaded classes. Pure autoload — no `require`
        # calls.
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

      # Base classes — interfaces only.
      autoload :DigestBase, "moxml/signature/algorithms/digest_base"
      autoload :SignatureMethodBase,
               "moxml/signature/algorithms/signature_method_base"
      autoload :CanonicalizationBase,
               "moxml/signature/algorithms/canonicalization_base"
      autoload :TransformBase, "moxml/signature/algorithms/transform_base"

      # Digests
      autoload :SHA1, "moxml/signature/algorithms/sha1"
      autoload :SHA224, "moxml/signature/algorithms/sha224"
      autoload :SHA256, "moxml/signature/algorithms/sha256"
      autoload :SHA384, "moxml/signature/algorithms/sha384"
      autoload :SHA512, "moxml/signature/algorithms/sha512"
      # rubocop:disable Naming/VariableNumber -- SHA-3 names are standard
      autoload :SHA3_224, "moxml/signature/algorithms/sha3_224"
      autoload :SHA3_256, "moxml/signature/algorithms/sha3_256"
      autoload :SHA3_384, "moxml/signature/algorithms/sha3_384"
      autoload :SHA3_512, "moxml/signature/algorithms/sha3_512"
      # rubocop:enable Naming/VariableNumber

      # Signature methods
      autoload :RsaPkcs1Sha, "moxml/signature/algorithms/rsa_pkcs1_sha"
      autoload :RsaPss, "moxml/signature/algorithms/rsa_pss"
      autoload :HmacSha, "moxml/signature/algorithms/hmac_sha"
      autoload :EcdsaSha, "moxml/signature/algorithms/ecdsa_sha"
      autoload :DsaSha, "moxml/signature/algorithms/dsa_sha"
      autoload :Eddsa, "moxml/signature/algorithms/eddsa"
      autoload :PqSignatureBase,
               "moxml/signature/algorithms/pq_signature_base"
      autoload :MlDsa, "moxml/signature/algorithms/ml_dsa"
      autoload :SlhDsa, "moxml/signature/algorithms/slh_dsa"

      # Canonicalization (delegates to Moxml::C14n engine)
      autoload :ExcC14n10, "moxml/signature/algorithms/exc_c14n_10"
      autoload :InclusiveC14n10, "moxml/signature/algorithms/inclusive_c14n_10"
      autoload :InclusiveC14n11, "moxml/signature/algorithms/inclusive_c14n_11"

      # Transforms
      autoload :Base64Transform, "moxml/signature/algorithms/base64_transform"
      autoload :EnvelopedSignatureTransform,
               "moxml/signature/algorithms/enveloped_signature_transform"
    end
  end
end
