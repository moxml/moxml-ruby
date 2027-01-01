# frozen_string_literal: true

module Moxml
  module CBOR
    # A decoded CBOR data item retained as the engine DOM (moxml#1003).
    # The node model exposes what the value face folds away — the
    # semantic tag chain (`root.tag` / `root.tags`) and the item
    # structure — while {#value} answers the Ruby value.
    #
    # The document retains its source bytes for its lifetime: decoded
    # string views point into them.
    class Document
      # Decodes +input+ (String or IO) into a retained document.
      # Raises Moxml::FormatParseError.
      def self.parse(input, strict: false)
        Moxml::CBOR.document(input, strict: strict)
      end

      # @api private — minted by {Moxml::CBOR.document}
      def initialize(source, native)
        @source = source
        @native = native
      end

      # The root node (a {Moxml::CBOR::Node}), or nil when the item has
      # no root node.
      def root
        node = @native.root
        node && Node.new(node, self)
      end

      # The item's plain Ruby value — the same JSON data model
      # {Moxml::CBOR.parse} materializes.
      def value
        root&.to_ruby
      end

      # Releases the engine document now. Nodes read after this raise
      # the engine's FreedError; without this call the GC finalizer
      # releases the document (main Ractor only).
      def free
        @native.free
      end

      def freed?
        @native.freed?
      end

      # @api private — the retained source bytes (the DOM borrows them)
      def __source__
        @source
      end
    end
  end
end
