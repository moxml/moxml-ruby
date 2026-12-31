# frozen_string_literal: true

module Moxml
  # The TOML 1.1 format face (moxml#942) over the teptris engine.
  # Mirrors moxml-rs `moxml::toml` (parse, serialize, serialize_json,
  # document) and moxml-ts (parseToml, serializeToml).
  module TOML
    module_function

    # Parses a TOML document to a Hash with String keys. Datetimes
    # materialize per the engine's contract: offset and local
    # datetimes as Time, local dates as Date, local times as the
    # "HH:MM:SS" String.
    #
    # +strict: :toml_1_0+ selects the strict TOML 1.0 grammar (the
    # toml-test TOML 1.0 corpus mode, the conformance runners' call);
    # nil (the default) is the TOML 1.1 grammar, matching moxml-rs and
    # moxml-ts `toml::parse`.
    def parse(input, strict: nil)
      source = Formats.read_source(input)
      engine = Formats.teptris
      begin
        engine::TOML.load(source, strict: strict)
      rescue ::Teptris::ParseError => e
        raise Formats.toml_parse_error(e)
      end
    end

    # Serializes a Hash to canonical TOML.
    def serialize(value)
      engine = Formats.teptris
      begin
        engine::TOML.dump(value)
      rescue ::Teptris::Error, ArgumentError => e
        raise Formats.serialization_error(:toml, e)
      end
    end

    # Serializes a Hash to natural JSON: real numbers, booleans,
    # RFC 3339 datetime strings (non-finite floats become null — the
    # engine's documented lossy mapping). Mirrors moxml-rs
    # `toml::serialize_json`.
    def serialize_json(value)
      engine = Formats.teptris
      begin
        engine::TOML.dump_json_natural(value)
      rescue ::Teptris::Error, ArgumentError => e
        raise Formats.serialization_error(:toml, e)
      end
    end

    # Parses a TOML document into a retained Document handle. Mirrors
    # moxml-rs `toml::document`; +strict:+ is the grammar mode of
    # #parse.
    def document(input, strict: nil)
      source = Formats.read_source(input)
      engine = Formats.teptris
      native = begin
        engine::TOML.load_doc(source, strict: strict)
      rescue ::Teptris::ParseError => e
        raise Formats.toml_parse_error(e)
      end
      Document.new(source, native, strict)
    end

    # A parsed TOML document (moxml-rs `toml::Document`): the retained
    # engine document, its Ruby value materialized on demand, and the
    # engine's canonical TOML / natural JSON emits.
    class Document
      def self.parse(input, strict: nil)
        Moxml::TOML.document(input, strict: strict)
      end

      def initialize(source, native, strict = nil)
        @source = source
        @native = native
        @strict = strict
      end

      # The Ruby value tree (Hash with String keys; datetimes per the
      # engine's contract), materialized once under the document's
      # grammar mode.
      def value
        return @value if defined?(@value)

        engine = Formats.teptris
        begin
          @value = engine::TOML.load(@source, strict: @strict)
        rescue ::Teptris::ParseError => e
          raise Formats.toml_parse_error(e)
        end
      end

      # Canonical TOML emitted by the retained engine document.
      def dump
        engine = Formats.teptris
        begin
          engine::TOML.dump_doc(@native)
        rescue ::Teptris::Error => e
          raise Formats.serialization_error(:toml, e)
        end
      end

      # Natural JSON of the materialized value.
      def dump_json
        engine = Formats.teptris
        begin
          engine::TOML.dump_json_natural(value)
        rescue ::Teptris::Error => e
          raise Formats.serialization_error(:toml, e)
        end
      end
    end
  end
end
