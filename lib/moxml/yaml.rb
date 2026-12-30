# frozen_string_literal: true

module Moxml
  # The YAML 1.2 format face (moxml#941) over the yeptris engine.
  # Mirrors moxml-rs `moxml::yaml` (parse, parse_stream, serialize,
  # document) and moxml-ts (parseYaml, parseYamlAll, serializeYaml).
  # Values materialize under the YAML 1.2 core schema: mappings are
  # Hash with String keys, sequences Array, scalars String / Integer /
  # Float / true / false / nil; anchors and aliases resolve to the
  # aliased value.
  module YAML
    module_function

    # Parses the first document of a YAML stream to plain Ruby values.
    # Raises Moxml::FormatParseError on invalid YAML.
    def parse(input)
      source = Formats.read_source(input)
      engine = Formats.yeptris
      begin
        # rubocop:disable Naming/VariableNumber -- the engine's schema name
        engine::YAML.load(source, schema: :core_12)
        # rubocop:enable Naming/VariableNumber
      rescue ::Yeptris::ParseError => e
        raise Formats.yaml_parse_error(e, source)
      rescue ArgumentError => e
        raise Formats.yaml_drain_error(source, e)
      end
    end

    # Every document of a multi-document stream, in order: [] for an
    # empty stream, nil for an explicit empty document. Mirrors
    # moxml-rs `yaml::parse_stream` and moxml-ts `parseYamlAll`.
    def parse_stream(input)
      source = Formats.read_source(input)
      engine = Formats.yeptris
      begin
        # rubocop:disable Naming/VariableNumber -- the engine's schema name
        engine::YAML.load_stream(source, schema: :core_12)
        # rubocop:enable Naming/VariableNumber
      rescue ::Yeptris::ParseError => e
        raise Formats.yaml_parse_error(e, source)
      rescue ArgumentError => e
        raise Formats.yaml_drain_error(source, e)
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
      engine = Formats.yeptris
      native = begin
        engine::Document.parse(source)
      rescue ::Yeptris::ParseError => e
        raise Formats.yaml_parse_error(e, source)
      end
      native.nil? ? nil : Document.new(native)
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
        @native.to_ruby(index)
      end

      # Every document's Ruby value, in stream order.
      def documents
        Array.new(document_count) { |index| @native.to_ruby(index) }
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
