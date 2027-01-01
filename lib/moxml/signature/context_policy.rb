# frozen_string_literal: true

module Moxml
  module Signature
    # Draft-eastlake-rfc9231bis-xmlsec-uris-12 SignatureContext handling.
    #
    # SignatureContext is an optional child of ds:SignatureMethod in the
    # provisional namespace http://www.w3.org/2026/08/xmldsig-more#. It
    # carries up to 255 octets of binary context bound into the signature.
    #
    # This module owns the wire-level extraction and the policy rules
    # (draft section 3.3.17) so parser, signer, verifier and callers all
    # apply the same rules. The namespace is provisional; algorithms that
    # accept a context are explicitly enumerated rather than inferred.
    module ContextPolicy
      DSIG_MORE_2026_NS = "http://www.w3.org/2026/08/xmldsig-more#"
      MAX_CONTEXT_BYTES = 255
      XML_WHITESPACE_CHARS = " \t\r\n"
      ML_DSA_SIZES = %w[44 65 87].freeze
      SLH_DSA_LEVELS = %w[128 192 256].freeze
      SLH_DSA_VARIANTS = %w[s f].freeze

      # Algorithms for which the draft permits SignatureContext.
      CONTEXT_ALGORITHMS = (
        %w[
          http://www.w3.org/2021/04/xmldsig-more#eddsa-ed25519ctx
          http://www.w3.org/2021/04/xmldsig-more#eddsa-ed25519ph
          http://www.w3.org/2021/04/xmldsig-more#eddsa-ed448
          http://www.w3.org/2021/04/xmldsig-more#eddsa-ed448ph
        ] + ML_DSA_SIZES.map { |n| "#{DSIG_MORE_2026_NS}ml-dsa-#{n}" } +
        %w[sha2 shake].flat_map do |hash|
          SLH_DSA_LEVELS.flat_map do |level|
            SLH_DSA_VARIANTS.map do |variant|
              "#{DSIG_MORE_2026_NS}slh-dsa-#{hash}-#{level}#{variant}"
            end
          end
        end
      ).map(&:freeze).freeze

      ED25519CTX_URI =
        "http://www.w3.org/2021/04/xmldsig-more#eddsa-ed25519ctx"

      Extraction = Struct.new(:present, :bytes, :error, keyword_init: true)

      module_function

      # Extracts the SignatureContext child(ren) of a
      # ds:SignatureMethod element without resolving algorithm policy.
      # Returns an Extraction with present/bytes/error. Any structural or
      # base64 error is reported in #error; callers turn it into an
      # invalid verification result or a signing error.
      def parse_method_element(elem)
        return Extraction.new(present: false, bytes: nil, error: nil) unless elem

        nodes = elem.children.select do |child|
          child.is_a?(::Moxml::Element) &&
            child.name == "SignatureContext" &&
            child.namespace_uri == DSIG_MORE_2026_NS
        end
        return Extraction.new(present: false, bytes: nil, error: nil) if nodes.empty?

        if nodes.length > 1
          return Extraction.new(present: true, bytes: nil,
                                error: "duplicate SignatureContext")
        end

        node = nodes.first
        if node.children.any?(::Moxml::Element)
          return Extraction.new(present: true, bytes: nil,
                                error: "SignatureContext must be simple content")
        end

        raw = node.text.to_s
        # XML Schema base64Binary permits only XML whitespace.
        encoded = +""
        raw.each_char do |char|
          if XML_WHITESPACE_CHARS.include?(char)
            next
          elsif char.match?(Moxml::RactorLocal.regexp(/[[:space:]]/))
            return Extraction.new(present: true, bytes: nil,
                                  error: "SignatureContext contains non-XML whitespace")
          else
            encoded << char
          end
        end
        begin
          bytes = ::Moxml::Signature.decode64(encoded).b
        rescue ArgumentError
          return Extraction.new(present: true, bytes: nil,
                                error: "invalid base64 in SignatureContext")
        end

        unless ::Moxml::Signature.encode64(bytes) == encoded
          return Extraction.new(present: true, bytes: nil,
                                error: "noncanonical base64 in SignatureContext")
        end

        if bytes.bytesize > MAX_CONTEXT_BYTES
          return Extraction.new(present: true, bytes: nil,
                                error: "SignatureContext exceeds 255 octets")
        end

        Extraction.new(present: true, bytes: bytes, error: nil)
      end

      # Applies the draft parameter policy. `application_context` is nil
      # when the application imposes no expected context; a String
      # (including "") requires an exact match with the embedded context.
      # Returns [context_bytes, nil] or [nil, error_message].
      def resolve(algorithm:, present:, bytes:, error: nil,
                  application_context: nil)
        return [nil, error] if error

        if present && !CONTEXT_ALGORITHMS.include?(algorithm.to_s)
          return [nil, "SignatureContext is forbidden for algorithm #{algorithm}"]
        end

        context = present ? bytes.to_s.b : +"".b
        if context.bytesize > MAX_CONTEXT_BYTES
          return [nil, "SignatureContext exceeds 255 octets"]
        end

        if algorithm.to_s == ED25519CTX_URI && context.empty?
          return [nil, "ed25519ctx requires nonempty SignatureContext"]
        end

        unless application_context.nil?
          expected = application_context.to_s.b
          if context != expected
            return [nil, "SignatureContext does not match application context"]
          end
        end

        [context, nil]
      end

      # Convenience wrapper for a SignatureMethod element plus algorithm
      # policy. Returns [context_bytes, nil] or [nil, error_message].
      def resolve_element(elem, algorithm: nil, application_context: nil)
        extraction = parse_method_element(elem)
        algorithm ||= elem["Algorithm"]
        resolve(algorithm: algorithm,
                present: extraction.present,
                bytes: extraction.bytes,
                error: extraction.error,
                application_context: application_context)
      end
    end
  end
end
