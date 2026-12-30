# frozen_string_literal: true

module Moxml
  # The YAML 1.2 format face (moxml#941) over the yeptris engine.
  # Mirrors moxml-rs `moxml::yaml` (parse, parse_stream, serialize,
  # document) and moxml-ts (parseYaml, parseYamlAll, serializeYaml).
  #
  # Values materialize from the engine's YAML 1.2 core-schema node
  # model — the same calls the conformance runners drive: mappings are
  # Hash, sequences Array, scalars convert by their resolved tag
  # (:null, :bool, :int, :float; any other tag keeps the scalar text, so
  # timestamps and binary are not coerced into Ruby classes), and
  # aliases resolve through alias_target to the aliased value (the same
  # object in the returned tree).
  module YAML
    module_function

    # Parses the first document of a YAML stream to plain Ruby values.
    # Raises Moxml::FormatParseError on invalid YAML (including
    # ill-formed UTF-8, which the engine's document parser rejects with
    # the byte offset).
    def parse(input)
      source = Formats.read_source(input)
      native = parse_document(source)
      return nil if native.nil?

      begin
        root = native.root(0)
        root.nil? ? nil : core_value(root)
      ensure
        native.free
      end
    end

    # Every document of a multi-document stream, in order: [] for an
    # empty stream, nil for an explicit empty document. Mirrors
    # moxml-rs `yaml::parse_stream` and moxml-ts `parseYamlAll`.
    def parse_stream(input)
      source = Formats.read_source(input)
      native = parse_document(source)
      return [] if native.nil?

      begin
        Array.new(native.document_count) do |index|
          root = native.root(index)
          root.nil? ? nil : core_value(root)
        end
      ensure
        native.free
      end
    end

    # Serializes a Ruby value to YAML text.
    def serialize(value)
      engine = Formats.yeptris
      begin
        engine::YAML.dump(value)
      rescue ::Yeptris::Error, ArgumentError, ::EncodingError => e
        raise Formats.serialization_error(:yaml, e)
      end
    end

    # Parses a YAML stream into a retained Document handle; nil for an
    # empty stream (no documents). Mirrors moxml-rs
    # `yaml::document`.
    def document(input)
      source = Formats.read_source(input)
      native = parse_document(source)
      native.nil? ? nil : Document.new(native)
    end

    # Parses the stream through the engine's document parser (the
    # conformance runners' entry point: it validates UTF-8 and stream
    # structure and reports positions). Raises FormatParseError.
    def parse_document(source)
      engine = Formats.yeptris
      begin
        # rubocop:disable Naming/VariableNumber -- the engine's schema name
        engine::Document.parse(source, schema: :core_12)
        # rubocop:enable Naming/VariableNumber
      rescue ::Yeptris::ParseError => e
        raise Formats.yaml_parse_error(e, source)
      end
    end

    # The YAML 1.2 core data-model conversion over an engine node (the
    # conformance runners' core_value convention). +memo+ is keyed by
    # node identity so aliases resolve to the same Ruby object and
    # cyclic aliases terminate.
    def core_value(node, memo = {}.compare_by_identity)
      node = node.alias_target while node.kind == :alias
      return memo[node] if memo.key?(node)

      case node.kind
      when :mapping
        mapping = {}
        memo[node] = mapping
        node.each_pair do |key_node, value_node|
          mapping[core_value(key_node, memo)] = core_value(value_node, memo)
        end
        mapping
      when :sequence
        sequence = []
        memo[node] = sequence
        node.each { |item| sequence << core_value(item, memo) }
        sequence
      when :scalar
        scalar_value(node)
      else
        raise FormatParseError.new(
          "unsupported YAML node kind #{node.kind.inspect}",
          format: :yaml,
        )
      end
    end

    def scalar_value(node)
      case node.tag_id
      when :null then nil
      when :bool then %w[true True TRUE].include?(node.value)
      when :int
        Integer(node.value.delete("_"), exception: false) || node.value
      when :float then float_value(node.value)
      else node.value
      end
    end

    def float_value(text)
      squeezed = text.delete("_")
      case squeezed
      when ".inf", ".Inf", ".INF", "+.inf", "+.Inf", "+.INF"
        Float::INFINITY
      when "-.inf", "-.Inf", "-.INF"
        -Float::INFINITY
      when ".nan", ".NaN", ".NAN"
        Float::NAN
      else
        Float(squeezed, exception: false) || text
      end
    end

    # A parsed YAML stream (moxml-rs `yaml::Document`): the retained
    # engine document whose document values materialize on demand.
    class Document
      def self.parse(input)
        Moxml::YAML.document(input)
      end

      def initialize(native)
        @native = native
      end

      # Number of documents in the stream.
      def document_count
        @native.document_count
      end

      # The Ruby value of stream document +index+ (0-based; nil when
      # the index is out of range).
      def value(index = 0)
        root = @native.root(index)
        root && Moxml::YAML.core_value(root)
      end

      # Every document's Ruby value, in stream order.
      def documents
        Array.new(document_count) { |index| value(index) }
      end

      # The stream's canonical YAML text (the engine's emitter).
      def dump(canonical: false)
        @native.serialize(canonical: canonical)
      rescue ::Yeptris::Error => e
        raise Formats.serialization_error(:yaml, e)
      end

      # Releases the retained engine document now. Without this the GC
      # finalizer releases it (main Ractor only; a document created in
      # a worker Ractor is caller-owned).
      def free
        @native.free
      end

      def freed?
        @native.freed?
      end
    end
  end
end
