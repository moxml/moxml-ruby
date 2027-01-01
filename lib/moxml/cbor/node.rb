# frozen_string_literal: true

module Moxml
  module CBOR
    # One node of the CBOR document model (moxml#1003): the engine's
    # decoded DOM walked as the model's value-preserving shape.
    #
    # CBOR's RFC 8949 data model is the JSON data model plus byte
    # strings, simple values, undefined and semantic tag chains. The
    # engine renders byte strings, undefined and unassigned simple
    # values as text (its documented JSON-data-model ledger) and keeps
    # the semantic tag chain on the node — {#tag} and {#tags} expose
    # it.
    #
    # A node borrows the {Document} that produced it.
    class Node
      def initialize(native, document)
        @native = native
        @document = document
      end

      # :mapping, :sequence or :scalar.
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

      # The engine's scalar kind tag (:str, :int, :float, :bool,
      # :null), or nil for collections.
      def tag_id
        @native.tag_id
      end

      # The semantic tag chain as the engine renders it: decimal tag
      # numbers, outermost first, space-separated ("0", "55799 0"),
      # or nil when the item carries no tag.
      def tag
        @native.tag
      end

      # The semantic tag chain as Integers, outermost first ([] when
      # untagged).
      def tags
        chain = tag
        chain ? chain.split.map(&:to_i) : []
      end

      # The scalar's text form (numbers as the engine's shortest
      # decimal text, strings as decoded text), or nil for
      # collections.
      def text
        scalar? ? @native.value : nil
      end

      # The Ruby value of a scalar: null/bool/int/float/string
      # converted by its resolved tag; nil for collections.
      def value
        return nil unless scalar?

        case tag_id
        when :null then nil
        when :bool then @native.to_bool
        when :int then @native.to_i
        when :float then @native.to_f
        else @native.value
        end
      end

      # Mapping members as [key_node, value_node] pairs in encoded
      # order; [] for other kinds.
      def pairs
        return [] unless mapping?

        @native.each_pair.map { |key, item| [wrap(key), wrap(item)] }
      end

      # Sequence items as nodes in encoded order; [] for other kinds.
      def items
        return [] unless sequence?

        @native.each.map { |item| wrap(item) }
      end

      # The plain Ruby value of the subtree: mappings to Hash,
      # sequences to Array, scalars by {#value}.
      def to_ruby
        case kind
        when :mapping
          pairs.each_with_object({}) do |(key, item), hash|
            hash[key.to_ruby] = item.to_ruby
          end
        when :sequence
          items.map(&:to_ruby)
        else
          value
        end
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
