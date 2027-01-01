# frozen_string_literal: true

module Moxml
  # JSON Schema 2020-12 validation face (moxml#1004) over the
  # engine-family validators: JSON and YAML instances validate through
  # yeptris, TOML instances through teptris (the TOML↔JSON Schema
  # mapping of processing model § Schema faces).
  #
  #     schema = Moxml::JSONSchema.compile(<<~JSON)
  #       {"type": "object", "required": ["port"],
  #        "properties": {"port": {"type": "integer", "minimum": 1}}}
  #     JSON
  #     schema.valid?('{"port": 8080}')               # => true
  #     schema.validate('{"port": 0}')                # => [Finding(...)]
  #     schema.validate("port = 0\n", format: :toml)  # => [Finding(...)]
  #
  # Compile refusals raise Moxml::SchemaError; an instance that does not
  # parse raises Moxml::FormatParseError for the instance's format;
  # findings are Moxml::JSONSchema::Finding values ([] means valid).
  # References resolve only inside the schema's own identifier space —
  # an external `$ref` reports a finding, never a network fetch.
  module JSONSchema
    DIALECT = "https://json-schema.org/draft/2020-12/schema"
    FORMATS = %i[json yaml toml].freeze

    # One validation finding. +path+ is a JSON Pointer into the
    # instance ("" is the root, "/server/port" a nested member).
    # +keyword+ names the violated JSON Schema keyword where the engine
    # reports it (nil where the TOML validator reports only a message
    # and schema path); +schema_path+ is a JSON Pointer into the schema
    # when the engine reports one. Positions are 1-based; `offset` is
    # the byte offset; a datum the engine does not report stays nil.
    Finding = Struct.new(
      :format, :path, :keyword, :message, :line, :column, :offset,
      :schema_path, keyword_init: true
    ) do
      def to_s
        location = path.nil? || path.empty? ? "$" : "$#{path}"
        if keyword
          "#{location} #{keyword}: #{message}"
        else
          "#{location}: #{message}"
        end
      end
    end

    module_function

    # Whether the installed yeptris build carries the JSON Schema
    # validator.
    def available?
      engine::Validation.const_defined?(:Schema)
    rescue LoadError
      false
    end

    # Compiles +source+ (a JSON or YAML schema String/IO, or a Ruby
    # Hash) to a retained schema. Raises Moxml::SchemaError when the
    # schema does not compile.
    def compile(source)
      source_text, json_text, value = schema_sources(source)
      compiled = begin
        engine::Validation::Schema.compile(source_text)
      rescue ::Yeptris::ParseError => e
        raise schema_compile_error(e)
      rescue ::Yeptris::Error => e
        raise SchemaError.new(e.message, format: :json)
      end
      Schema.new(compiled, value, json_text)
    end

    # One-shot validation: compile +source+ and validate +input+.
    def validate(source, input, format: :json)
      compile(source).validate(input, format: format)
    end

    # One-shot validity check.
    def valid?(source, input, format: :json)
      compile(source).valid?(input, format: format)
    end

    # The engine face (lazy: `require "moxml"` never loads it).
    def engine
      Formats.yeptris
    end

    # Resolves the schema source into [compile_text, json_text,
    # value]. A Ruby Hash is serialized to JSON; a YAML schema String
    # compiles through the engine's YAML front end and converts to JSON
    # lazily for the TOML validator.
    def schema_sources(source)
      case source
      when Hash
        json = Moxml::JSON.serialize(source)
        [json, json, source]
      when String, IO
        text = source.is_a?(String) ? source : source.read
        [text, nil, schema_value(text)]
      else
        raise ArgumentError,
              "expected a schema String, IO or Hash, got #{source.class}"
      end
    end

    # The parsed schema value (metadata, JSON text for the TOML
    # engine); nil when the text does not parse as YAML/JSON (the
    # engine compile reports the syntax error).
    def schema_value(text)
      Moxml::YAML.parse(text)
    rescue Moxml::FormatParseError
      nil
    end

    # Maps a schema compile failure to the model's SchemaError,
    # lifting the engine's "at line N, column M" position.
    def schema_compile_error(error)
      message = error.message
      match = RactorLocal.regexp(/at line (\d+), column (\d+)/).match(message)
      SchemaError.new(
        message,
        format: :json,
        line: match && match[1].to_i,
        column: match && match[2].to_i,
        reason: :syntax,
      )
    end

    # A compiled JSON Schema 2020-12 schema (yeptris handle for JSON /
    # YAML instances; teptris handle compiled lazily for TOML
    # instances).
    class Schema
      attr_reader :value

      # @api private — minted by {Moxml::JSONSchema.compile}
      def initialize(compiled, value, json_text)
        @compiled = compiled
        @value = value
        @json_source = json_text
        @toml_compiled = nil
      end

      # The schema's declared dialect (`$schema`, or the 2020-12
      # default).
      def dialect
        (value.is_a?(Hash) && value["$schema"]) || JSONSchema::DIALECT
      end

      # The schema's `$id`, or nil.
      def id
        value["$id"] if value.is_a?(Hash)
      end

      # The schema's `title`, or nil.
      def title
        value["title"] if value.is_a?(Hash)
      end

      # The schema's `description`, or nil.
      def description
        value["description"] if value.is_a?(Hash)
      end

      # Validates +input+ (the instance text as String or IO) in
      # +format+ (:json, :yaml or :toml). Returns an Array of
      # {Finding} ([] means valid). Raises Moxml::FormatParseError
      # when the instance does not parse and Moxml::SchemaError when
      # the TOML-mapped schema cannot compile.
      def validate(input, format: :json)
        target = normalize_format(format)
        text = Formats.read_source(input)
        case target
        when :toml then validate_toml(text)
        else validate_structured(text, target)
        end
      end

      # True when {.validate} answers no findings.
      def valid?(input, format: :json)
        validate(input, format: format).empty?
      end

      # Releases the retained engine schema now (GC finalizes it
      # otherwise).
      def free
        @compiled.free
      end

      def freed?
        @compiled.freed?
      end

      private

      def normalize_format(format)
        target = format.to_sym
        return target if JSONSchema::FORMATS.include?(target)

        raise ArgumentError,
              "format must be one of #{JSONSchema::FORMATS.join(', ')} " \
              "(got #{format.inspect})"
      end

      # JSON and YAML instances: the engine's 2020-12 validator parses
      # the YAML→JSON data model. `format: :json` additionally holds
      # the instance to strict RFC 8259 syntax, so a YAML-only document
      # is not silently accepted as JSON.
      def validate_structured(text, format)
        Moxml::JSON.parse(text) if format == :json
        diagnostics = @compiled.validate(text)
        diagnostics.map { |diagnostic| structured_finding(diagnostic, format) }
      rescue ::Yeptris::ParseError => e
        raise instance_parse_error(e, format)
      end

      def structured_finding(diagnostic, format)
        Finding.new(
          format: format,
          path: diagnostic.path,
          keyword: diagnostic.keyword,
          message: diagnostic.message,
          line: positive(diagnostic.line),
          column: positive(diagnostic.col),
          offset: diagnostic.offset&.positive? ? diagnostic.offset : nil,
          schema_path: nil,
        )
      end

      # TOML instances: teptris validates TOML against the JSON Schema
      # (the engine's TOML↔JSON Schema mapping); the schema compiles
      # through teptris lazily so platforms without the TOML engine can
      # still use the JSON/YAML face.
      def validate_toml(text)
        toml_compiled.validate(text).map { |violation| toml_finding(violation) }
      rescue ::Teptris::ParseError => e
        raise Formats.toml_parse_error(e)
      end

      def toml_compiled
        @toml_compiled ||= begin
          engine = Formats.teptris
          engine::Schema.compile(json_source)
        rescue ::Teptris::Error => e
          raise SchemaError.new(e.message, format: :toml, reason: :syntax)
        end
      end

      # The schema as JSON text for the TOML validator. A YAML schema
      # source is converted from its parsed value once.
      def json_source
        @json_source ||= begin
          raise SchemaError.new("schema source did not parse", format: :toml) unless value

          Moxml::JSON.serialize(value)
        end
      end

      def toml_finding(violation)
        Finding.new(
          format: :toml,
          path: toml_pointer(violation.path),
          keyword: nil,
          message: violation.message,
          schema_path: toml_schema_pointer(violation.schema_path),
        )
      end

      # The engine's TOML path text ("server.port", "items.0.name")
      # as a JSON Pointer ("/server/port", "/items/0/name").
      def toml_pointer(path)
        return "" if path.nil? || path.empty?

        "/#{path.split('.').map { |part| pointer_escape(part) }.join('/')}"
      end

      # The engine's TOML schema path ("#/properties.server/
      # properties.port") as a JSON Pointer
      # ("/properties/server/properties/port").
      def toml_schema_pointer(schema_path)
        return nil if schema_path.nil? || schema_path.empty?

        parts = schema_path.delete_prefix("#").split("/")
        parts = parts.reject(&:empty?).flat_map { |part| part.split(".") }
        "/#{parts.map { |part| pointer_escape(part) }.join('/')}"
      end

      def pointer_escape(part)
        part.gsub("~", "~0").gsub("/", "~1")
      end

      def positive(value)
        value.is_a?(Integer) && value.positive? ? value : nil
      end

      # Maps the engine's instance parse error (its message carries
      # "at line N, column M") to FormatParseError for the instance
      # format.
      def instance_parse_error(error, format)
        message = error.message
        match = RactorLocal.regexp(/at line (\d+), column (\d+)/).match(message)
        FormatParseError.new(
          message,
          format: format,
          line: match && match[1].to_i,
          column: match && match[2].to_i,
        )
      end
    end
  end
end
