# frozen_string_literal: true

module Moxml
  module XPath2
    # An XPath 3.1 map: an immutable collection of (atomic key =>
    # sequence) entries. Keys follow XPath same-key semantics (numeric
    # promotion, string/anyURI equivalence, NaN equals NaN); lookup is
    # linear, which is fine for the expression-sized maps XPath builds.
    class Map
      include Enumerable

      def initialize(entries = [])
        @entries = entries.dup.freeze
        freeze
      end

      def size
        @entries.size
      end

      def empty?
        @entries.empty?
      end

      # Exported keys, in insertion order.
      def keys
        @entries.map { |key, _value| XPath2.export_item(key) }
      end

      # Exported values, in insertion order.
      def values
        @entries.map { |_key, value| XPath2.export(value) }
      end

      # Exported value for a Ruby key (nil when absent or when the
      # mapped sequence is empty).
      def get(key)
        atomic = map_key(key)
        value = raw_lookup(atomic)
        value.nil? ? nil : XPath2.export(value)
      end
      alias [] get

      def contains?(key)
        atomic = map_key(key)
        return false if atomic.nil?

        !raw_lookup(atomic).nil?
      end
      alias key? contains?

      def each(&block)
        return to_enum(:each) unless block

        @entries.each do |key, value|
          yield XPath2.export_item(key), XPath2.export(value)
        end
      end

      def to_h
        each_with_object({}) { |(key, value), out| out[key] = value }
      end

      def ==(other)
        other.is_a?(Map) && size == other.size &&
          Values.deep_equal_maps(self, other)
      end
      alias eql? ==

      def hash
        @entries.hash
      end

      # --- Internal sequence-level API --------------------------------

      # Raw [Atomic key, Array value sequence] pairs.
      def raw_entries
        @entries
      end

      # Raw value sequence for an atomic key, or nil.
      def raw_lookup(atomic_key)
        entry = @entries.find { |key, _value| Atomic.same_value?(key, atomic_key) }
        entry&.last
      end

      # New map with the entry added or replaced.
      def raw_put(atomic_key, sequence)
        replaced = false
        updated = @entries.map do |key, value|
          if Atomic.same_value?(key, atomic_key)
            replaced = true
            [key, sequence]
          else
            [key, value]
          end
        end
        updated << [atomic_key, sequence] unless replaced
        Map.new(updated)
      end

      # New map without the given atomic keys.
      def raw_remove(atomic_keys)
        remaining = @entries.reject do |key, _value|
          atomic_keys.any? { |other| Atomic.same_value?(key, other) }
        end
        Map.new(remaining)
      end

      private

      def map_key(key)
        return key if key.is_a?(Atomic)

        XPath2.to_item(key)
      rescue Moxml::XPath::Error, ArgumentError
        nil
      end
    end

    # An XPath 3.1 array: an immutable sequence of members, each member
    # itself a sequence. Positions are 1-based.
    class ArrayValue
      include Enumerable

      def initialize(members = [])
        @members = members.map(&:freeze).freeze
        freeze
      end

      def size
        @members.size
      end

      def empty?
        @members.empty?
      end

      # Exported member at a 1-based position (nil when out of range or
      # when the member is the empty sequence).
      def get(position)
        sequence = raw_member(position)
        return nil if sequence.nil?

        XPath2.export(sequence)
      end
      alias [] get

      # Exported members.
      def to_a
        @members.map { |member| XPath2.export(member) }
      end

      def each(&block)
        return to_enum(:each) unless block

        @members.each { |member| yield XPath2.export(member) }
      end

      def ==(other)
        other.is_a?(ArrayValue) && Values.deep_equal_arrays(self, other)
      end
      alias eql? ==

      def hash
        @members.hash
      end

      # --- Internal sequence-level API --------------------------------

      # Raw member sequences.
      def raw_members
        @members
      end

      # Raw member sequence at a 1-based position, or nil.
      def raw_member(position)
        return nil unless position.is_a?(Integer) && position >= 1 &&
          position <= @members.size

        @members[position - 1]
      end

      # New array with a member appended (sequence).
      def raw_append(sequence)
        ArrayValue.new(@members + [sequence])
      end

      # New array with a member replaced at a 1-based position.
      def raw_put(position, sequence)
        members = @members.dup
        members[position - 1] = sequence
        ArrayValue.new(members)
      end
    end

    # An XPath 3.0 inline function item: parameters, body AST, captured
    # variable environment, and the interpreter that evaluates it.
    class Function
      attr_reader :name, :params, :parameter_types, :return_type

      def initialize(name: nil, params: [], body: nil, closure: nil,
                     engine: nil, return_type: nil, parameter_types: [])
        @name = name
        @params = params
        @parameter_types = parameter_types
        @body = body
        @closure = closure
        @engine = engine
        @return_type = return_type
        freeze
      end

      def arity
        @params.size
      end

      # Runtime state; internal API.
      def raw_body
        @body
      end

      def raw_closure
        @closure
      end

      def raw_engine
        @engine
      end

      def to_s
        "function(#{@params.join(', ')})"
      end
    end
  end
end
