# frozen_string_literal: true

module Moxml
  module Signature
    # Translates a Reference URI to a node (subtree) or octet string ready
    # for the transform pipeline.
    #
    # Only same-document references and bare-octet inputs are handled in
    # this tier. External URI dereferencing is documented in
    # TODO.complete/11.
    class ReferenceResolver
      attr_reader :context, :document

      def initialize(context:, document:)
        @context = context
        @document = document
      end

      # Returns:
      #   - Moxml::Node for same-document references (subtree apex)
      #   - String (octets) for octet inputs
      def resolve(uri)
        case uri.to_s
        when ""
          document.root
        when Moxml::RactorLocal.regexp(/\A#/)
          resolve_fragment(uri[1..])
        else
          uri.to_s
        end
      end

      private

      def resolve_fragment(fragment)
        case fragment
        when Moxml::RactorLocal.regexp(/\Axpointer\(\/\)\z/)
          document.root
        when Moxml::RactorLocal.regexp(/\Axpointer\(id\(['"]([^'"]+)['"]\)\)\z/)
          find_by_id(::Regexp.last_match(1))
        else
          find_by_id(fragment)
        end
      end

      # XML Signature wrapping mitigation: an ID must resolve to exactly
      # one element. Accepting the first of several matches lets an
      # attacker add a decoy with the same ID before the signed element.
      def find_by_id(id)
        matches = xml_id_matches(id) + attribute_id_matches(id)
        if matches.empty?
          raise MalformedSignatureError.new(
            "Reference URI ##{id.inspect} does not resolve to any element",
          )
        end
        if matches.length > 1
          raise MalformedSignatureError.new(
            "Reference URI ##{id.inspect} is ambiguous " \
            "(#{matches.length} elements carry this Id)",
          )
        end

        matches.first
      end

      def xml_id_matches(id)
        document.xpath("//*[@xml:id='#{xpath_escape(id)}']")
          .grep(::Moxml::Element)
      end

      def attribute_id_matches(id)
        document
          .xpath("//*[@Id='#{xpath_escape(id)}'] | " \
                 "//*[@ID='#{xpath_escape(id)}']")
          .grep(::Moxml::Element)
      end

      def xpath_escape(value)
        value.to_s.gsub("'", "''")
      end
    end
  end
end
