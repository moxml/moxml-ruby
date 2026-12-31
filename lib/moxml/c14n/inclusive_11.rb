# frozen_string_literal: true

module Moxml
  module C14n
    # Canonical XML 1.1 (https://www.w3.org/TR/xml-c14n11/).
    #
    # In this implementation, Inclusive11 is a thin alias of Inclusive10.
    # Both delegate to the canon-derived Processor. The W3C 1.1 additions
    # (notations, entity references in DTD internal subset, XML 1.1 line
    # ending) are rarely encountered in modern XML signature practice.
    class Inclusive11
      # rubocop:disable Lint/UnusedMethodArgument -- signature must match Exclusive
      def canonicalize(node_or_xml, with_comments: false, inclusive_namespaces: [])
        # rubocop:enable Lint/UnusedMethodArgument
        root = coerce_to_data_model(node_or_xml)
        Processor.new(
          with_comments: with_comments,
          emit_empty_default_namespace: true,
          c14n11: true,
        ).process(root)
      end

      private

      def coerce_to_data_model(node_or_xml)
        return node_or_xml if node_or_xml.is_a?(Nodes::RootNode)

        case node_or_xml
        when ::Moxml::Document, ::Moxml::Node
          DataModel.from_node(node_or_xml)
        when String
          DataModel.from_xml(node_or_xml)
        else
          raise ArgumentError,
                "Inclusive11#canonicalize expects a Moxml::Node, " \
                "Moxml::Document, or XML String; got #{node_or_xml.class}"
        end
      end
    end
  end
end
