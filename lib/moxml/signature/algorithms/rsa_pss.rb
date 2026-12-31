# frozen_string_literal: true

require "openssl"

module Moxml
  module Signature
    module Algorithms
      # RSASSA-PSS (RFC 4056 / RFC 6931) bound to a digest and MGF1.
      #
      # Two forms are registered:
      #
      # * Fixed URIs such as `...xmldsig-more#sha256-rsa-MGF1`, where the
      #   digest, MGF1 digest and salt length (equal to the digest length)
      #   are implied by the URI.
      # * The generic `...xmldsig-more#rsa-pss` URI, whose `dsig11:RSAPSSParams`
      #   child is carried in `parameters[:rsapss]`:
      #
      #     { digest_method: uri, mgf_algorithm: uri,
      #       mgf_digest_method: uri, salt_length: Integer,
      #       trailer_field: Integer }
      #
      # OpenSSL's `sign_pss` / `verify_pss` take the digest name directly.
      class RsaPss < SignatureMethodBase
        GENERIC_URI = "http://www.w3.org/2007/05/xmldsig-more#rsa-pss"

        DIGEST_URIS = {
          "http://www.w3.org/2007/05/xmldsig-more#sha1-rsa-MGF1" => "SHA1",
          "http://www.w3.org/2007/05/xmldsig-more#sha224-rsa-MGF1" => "SHA224",
          "http://www.w3.org/2007/05/xmldsig-more#sha256-rsa-MGF1" => "SHA256",
          "http://www.w3.org/2007/05/xmldsig-more#sha384-rsa-MGF1" => "SHA384",
          "http://www.w3.org/2007/05/xmldsig-more#sha512-rsa-MGF1" => "SHA512",
          "http://www.w3.org/2007/05/xmldsig-more#sha3-224-rsa-MGF1" => "SHA3-224",
          "http://www.w3.org/2007/05/xmldsig-more#sha3-256-rsa-MGF1" => "SHA3-256",
          "http://www.w3.org/2007/05/xmldsig-more#sha3-384-rsa-MGF1" => "SHA3-384",
          "http://www.w3.org/2007/05/xmldsig-more#sha3-512-rsa-MGF1" => "SHA3-512",
        }.freeze

        # XML Signature digest URI → OpenSSL digest name, used to resolve
        # the DigestMethod inside RSAPSSParams.
        DIGEST_URI_TO_NAME = {
          "http://www.w3.org/2000/09/xmldsig#sha1" => "SHA1",
          "http://www.w3.org/2001/04/xmldsig-more#sha224" => "SHA224",
          "http://www.w3.org/2001/04/xmlenc#sha256" => "SHA256",
          "http://www.w3.org/2001/04/xmldsig-more#sha384" => "SHA384",
          "http://www.w3.org/2001/04/xmlenc#sha512" => "SHA512",
          "http://www.w3.org/2007/05/xmldsig-more#sha3-224" => "SHA3-224",
          "http://www.w3.org/2007/05/xmldsig-more#sha3-256" => "SHA3-256",
          "http://www.w3.org/2007/05/xmldsig-more#sha3-384" => "SHA3-384",
          "http://www.w3.org/2007/05/xmldsig-more#sha3-512" => "SHA3-512",
        }.freeze

        # MaskGenerationFunction URIs (RFC 6931 + XML Encryption 1.1).
        # A nil digest means the digest is carried in a child DigestMethod.
        MGF_URIS = {
          "http://www.w3.org/2007/05/xmldsig-more#MGF1" => nil,
          "http://www.w3.org/2009/xmlenc11#mgf1sha1" => "SHA1",
          "http://www.w3.org/2009/xmlenc11#mgf1sha224" => "SHA224",
          "http://www.w3.org/2009/xmlenc11#mgf1sha256" => "SHA256",
          "http://www.w3.org/2009/xmlenc11#mgf1sha384" => "SHA384",
          "http://www.w3.org/2009/xmlenc11#mgf1sha512" => "SHA512",
        }.freeze

        DEFAULT_DIGEST_URI = "http://www.w3.org/2001/04/xmlenc#sha256"
        DEFAULT_MGF_URI = "http://www.w3.org/2007/05/xmldsig-more#MGF1"
        DEFAULT_TRAILER_FIELD = 1

        DIGEST_URIS.each_key { |uri| identifier uri }
        identifier GENERIC_URI

        def initialize(identifier_uri:, parameters: nil)
          super(parameters)
          @identifier_uri = identifier_uri
          @parameters = parameters || {}
        end

        def compute_signature(data, key)
          rsa_key = coerce_key(key)
          rsa_key.sign_pss(
            digest_name, data,
            salt_length: salt_length,
            mgf1_hash: mgf1_digest_name
          )
        end

        def verify_signature(data, key, signature)
          rsa_key = coerce_key(key)
          rsa_key.verify_pss(
            digest_name, signature, data,
            salt_length: salt_length,
            mgf1_hash: mgf1_digest_name
          )
        rescue OpenSSL::PKey::PKeyError, ArgumentError
          false
        end

        # Effective RSA-PSS parameters (defaults resolved).
        def resolved_parameters
          fixed = DIGEST_URIS[@identifier_uri]
          return fixed_parameters(fixed) if fixed

          params = @parameters[:rsapss] || @parameters
          digest_uri = params[:digest_method] || DEFAULT_DIGEST_URI
          mgf_uri = params[:mgf_algorithm] || DEFAULT_MGF_URI
          digest = DIGEST_URI_TO_NAME.fetch(digest_uri) do
            raise UnknownAlgorithm.new(:digest, digest_uri)
          end
          mgf_digest = resolve_mgf_digest(mgf_uri, params[:mgf_digest_method], digest)
          trailer = params[:trailer_field] || DEFAULT_TRAILER_FIELD
          unless trailer.to_i == DEFAULT_TRAILER_FIELD
            raise SignatureError,
                  "RSA-PSS TrailerField #{trailer} is not supported (only 1)"
          end

          {
            digest: digest,
            mgf_algorithm: mgf_uri,
            mgf_digest: mgf_digest,
            salt_length: params[:salt_length] || digest_length(digest),
            trailer_field: trailer.to_i,
          }
        end

        private

        def fixed_parameters(digest)
          {
            digest: digest,
            mgf_algorithm: DEFAULT_MGF_URI,
            mgf_digest: digest,
            salt_length: digest_length(digest),
            trailer_field: DEFAULT_TRAILER_FIELD,
          }
        end

        def resolve_mgf_digest(mgf_uri, explicit_uri, default)
          unless MGF_URIS.key?(mgf_uri)
            raise UnknownAlgorithm.new(:signature_method, mgf_uri)
          end

          implied = MGF_URIS[mgf_uri]
          return implied if implied
          return default unless explicit_uri

          DIGEST_URI_TO_NAME.fetch(explicit_uri) do
            raise UnknownAlgorithm.new(:digest, explicit_uri)
          end
        end

        def digest_name
          resolved_parameters.fetch(:digest)
        end

        def mgf1_digest_name
          resolved_parameters.fetch(:mgf_digest)
        end

        def salt_length
          resolved_parameters.fetch(:salt_length)
        end

        def digest_length(digest)
          OpenSSL::Digest.new(digest).digest_length
        end

        def coerce_key(key)
          return key if key.is_a?(OpenSSL::PKey::RSA)

          raise SignatureKeyError,
                "RSA-PSS signature method requires OpenSSL::PKey::RSA, " \
                "got #{key.class}"
        end
      end
    end
  end
end
