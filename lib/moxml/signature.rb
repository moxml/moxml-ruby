# frozen_string_literal: true

require "openssl"

module Moxml
  # W3C XML Signature (xmldsig-core-1.1) processing for any moxml adapter.
  #
  # All XML operations flow through Moxml::Document / Moxml::Element; the
  # signature module never touches the underlying adapter (Nokogiri,
  # REXML, LibXML) directly.
  module Signature
    DSIG_NS = "http://www.w3.org/2000/09/xmldsig#"
    DSIG11_NS = "http://www.w3.org/2009/xmldsig11#"
    DSIG_MORE_NS = "http://www.w3.org/2001/04/xmldsig-more#"
    # Provisional namespace from draft-eastlake-rfc9231bis-xmlsec-uris-12
    # for PQ algorithms, SignatureContext and related identifiers.
    DSIG_MORE_2026_NS = "http://www.w3.org/2026/08/xmldsig-more#"

    autoload :Error, "moxml/signature/errors"
    autoload :SignatureError, "moxml/signature/errors"
    autoload :UnknownAlgorithm, "moxml/signature/errors"
    autoload :DuplicateAlgorithm, "moxml/signature/errors"
    autoload :SigningError, "moxml/signature/errors"
    autoload :VerificationError, "moxml/signature/errors"
    autoload :ReferenceDigestMismatch, "moxml/signature/errors"
    autoload :SignatureValueMismatch, "moxml/signature/errors"
    autoload :TransformError, "moxml/signature/errors"
    autoload :CanonicalizationError, "moxml/signature/errors"
    autoload :MalformedSignatureError, "moxml/signature/errors"
    autoload :SignatureKeyError, "moxml/signature/errors"

    autoload :Algorithms, "moxml/signature/algorithms"
    autoload :ContextPolicy, "moxml/signature/context_policy"
    autoload :Model, "moxml/signature/model"
    autoload :Serializer, "moxml/signature/serializer"
    autoload :Parser, "moxml/signature/parser"
    autoload :ReferenceResolver, "moxml/signature/reference_resolver"
    autoload :Signer, "moxml/signature/signer"
    autoload :Verifier, "moxml/signature/verifier"
    autoload :KeyExtractor, "moxml/signature/key_extractor"
    autoload :KeyInfoBuilder, "moxml/signature/key_info_builder"
    autoload :TransformPipeline, "moxml/signature/transform_pipeline"
    autoload :VerificationResult, "moxml/signature/verification_result"
    autoload :SingleVerificationResult,
             "moxml/signature/single_verification_result"
    autoload :ReferenceResult, "moxml/signature/reference_result"
    autoload :XAdES, "moxml/signature/xades"

    class << self
      def sign(context:, document:, key:, **options)
        signature = build_signature(context: context, document: document, **options)
        Signer.new(
          context: context,
          signature: signature,
          document: document,
          key: key,
        ).sign
        signature
      end

      def verify(context:, document:, key: nil, **options)
        Verifier.new(context: context, document: document, key: key, **options).verify
      end

      # Strict base64 (RFC 4648) without the base64 gem: base64 is a
      # bundled gem on Ruby 3.4+ and is not part of every consumer
      # bundle (#802). Both raise ArgumentError on malformed input, as
      # Base64.strict_decode64 does.
      def decode64(string)
        string.unpack1("m0")
      end

      def encode64(bytes)
        [bytes].pack("m0")
      end

      private

      def signature_method_parameters(opts)
        params = (opts[:signature_method_parameters] || {}).dup
        if opts.key?(:signature_context) && !opts[:signature_context].nil?
          params[:signature_context] = opts[:signature_context].to_s.b
        end
        params
      end

      def build_signature(**opts)
        _context = opts[:context]
        _document = opts[:document]
        signed_info = Model::SignedInfo.new(
          canonicalization_method: Model::AlgorithmMethod.new(
            algorithm: opts[:canonicalization_method],
          ),
          signature_method: Model::AlgorithmMethod.new(
            algorithm: opts[:signature_method],
            parameters: signature_method_parameters(opts),
          ),
          references: [
            Model::Reference.new(
              uri: opts[:reference_uri],
              transforms: Model::Transforms.new(
                transforms: opts[:transforms].map do |transform|
                  Model::Transform.new(algorithm: transform)
                end,
              ),
              digest_method: Model::DigestMethod.new(algorithm: opts[:digest_method]),
            ),
          ],
        )

        Model::Signature.new(
          id: opts[:signature_id],
          signed_info: signed_info,
          key_info: opts[:key_info],
        )
      end
    end
  end
end
