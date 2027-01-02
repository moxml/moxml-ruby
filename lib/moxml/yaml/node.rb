# frozen_string_literal: true

module Moxml
  module YAML
    # One node of the YAML 1.2 document model (moxml#1002): the
    # engine node tree walked as the model's value-preserving shape.
    # Tags, anchors, alias targets, scalar styles and the
    # mapping/sequence structure stay observable; the plain Ruby value
    # of the same tree is what {Moxml::YAML.parse} materializes
    # ({#to_ruby}).
    #
    # A node borrows the {Document} that produced it: keep the
    # document alive while reading nodes.
    class Node
      def initialize(native, document)
        @native = native
        @document = document
      end

      # :mapping, :sequence, :scalar or :alias.
      def kind
        @native.kind
      end

      def mapping?
        kind == :mapping
      end

      def sequence?
        kind == :sequence
      end

      def scalar?
        kind == :scalar
      end

      def alias?
        kind == :alias
      end

      # The resolved YAML 1.2 core-schema tag (:str, :int, :float,
      # :bool, :null, :seq, :map, ...), or nil.
      def tag_id
        @native.tag_id
      end

      # The explicit tag: its resolved tag URI for a standard tag
      # (`tag:yaml.org,2002:timestamp`) or the local tag text as
      # written (`!custom`), or nil when the node carries no explicit
      # tag.
      def tag
        @native.tag
      end

      # The anchor name without `&` for an anchored node, or nil.
      def anchor
        @native.anchor
      end

      # The scalar presentation style (:plain, :single_quoted,
      # :double_quoted, :literal, :folded), or nil for collections
      # and aliases.
      def style
        @native.style
      end

      # The parsed scalar text before core-schema conversion, or nil
      # for collections and aliases.
      def text
        scalar? ? @native.value : nil
      end

      # The converted scalar value (nil for collections and aliases):
      # the same conversion {Moxml::YAML.parse} applies for the
      # document's schema (core 1.2 scalars, or Psych-schema dates,
      # times, symbols and booleans).
      def value
        scalar? ? @document.convert_scalar(@native) : nil
      end

      # Mapping members as [key_node, value_node] pairs in document
      # order; [] for other kinds.
      def pairs
        return [] unless mapping?

        @native.each_pair.map { |key, item| [wrap(key), wrap(item)] }
      end

      # Sequence items as nodes in document order; [] for other kinds.
      def items
        return [] unless sequence?

        @native.each.map { |item| wrap(item) }
      end

      # For an alias node, the anchored node it refers to; nil for
      # every other kind.
      def alias_target
        return nil unless alias?

        target = @native.alias_target
        target && wrap(target)
      end

      # The plain Ruby value of this subtree: the conversion
      # {Moxml::YAML.parse} applies for the document's schema
      # (core-schema scalars, or the native Psych semantics under
      # schema: :psych; aliases resolve to the shared target object,
      # cyclic aliases terminate).
      def to_ruby
        @document.convert_node(@native)
      end

      def inspect
        "#<#{self.class.name} kind=#{kind.inspect}>"
      end

      private

      def wrap(native)
        self.class.new(native, @document)
      end
    end
  end
end
