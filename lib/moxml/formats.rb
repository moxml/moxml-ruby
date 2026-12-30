# frozen_string_literal: true

module Moxml
  # The multi-format faces (moxml#941, moxml#942): YAML 1.2 and JSON
  # over the yeptris engine, TOML 1.1 over the teptris engine. Each
  # face returns plain Ruby values and raises the model's error
  # taxonomy; the engine gems are declared dependencies but are
  # required on the first face call, never by `require "moxml"`
  # (moxml-ruby#783: a process that parses only XML must not load an
  # optional engine's native library).
  module Formats
    # The format-face capability report: one boolean per face. The
    # format faces are adapter-independent (no XML adapter owns them),
    # so they live in this dedicated report alongside the adapter
    # capability surface (`Moxml::Adapter::Leptris.capabilities`).
    # Frozen and Ractor-shareable.
    CAPABILITIES = Moxml::RactorLocal.shareable(
      { yaml: true, json: true, toml: true }.freeze,
    )

    module_function

    # The format faces this package serves, under the model's format
    # names (`yaml`, `json`, `toml`), one boolean per face. The engines
    # ship as declared dependencies, so every face answers true.
    def capabilities
      CAPABILITIES
    end

    # Loads the YAML/JSON engine on first use. The gem is a declared
    # dependency; the require sits behind the first face call so a
    # process that never touches a data format never loads its native
    # library.
    def yeptris
      require "yeptris"
      ::Yeptris
    end

    # Loads the TOML engine on first use (the same lazy contract as
    # #yeptris).
    def teptris
      require "teptris"
      ::Teptris
    end

    # Coerces format input to the text the engines consume: a String
    # passes through, an IO is read to completion; anything else is an
    # ArgumentError (the faces take text, never a path).
    def read_source(input)
      case input
      when String then input
      when IO then input.read
      else
        raise ArgumentError,
              "expected a String or IO, got #{input.class}"
      end
    end

    # 1-based [line, column] of the 0-based byte +offset+ in +source+,
    # to the same contract as the XML parse-error positions: lines
    # split on \n and columns count Unicode scalar values from the
    # start of the line.
    def line_column(source, offset)
      bytes = source.b
      offset = 0 if offset.negative?
      offset = bytes.bytesize if offset > bytes.bytesize
      prefix = bytes.byteslice(0, offset)
      line = prefix.count("\n") + 1
      line_start = prefix.rindex("\n")
      line_start = line_start ? line_start + 1 : 0
      column = bytes.byteslice(line_start, offset - line_start)
      column = column.force_encoding(Encoding::UTF_8)
      column = column.scrub unless column.valid_encoding?
      [line, column.length + 1]
    end

    # Translates a yeptris YAML parse error. The engine reports most
    # failures as "at line N, column M"; the encoding gate reports
    # "at byte N", whose line/column are derived from the offset.
    def yaml_parse_error(error, source)
      message = error.message
      if (match = RactorLocal.regexp(/at line (\d+), column (\d+)/).match(message))
        FormatParseError.new(
          message,
          format: :yaml,
          line: match[1].to_i,
          column: match[2].to_i,
        )
      elsif (match = RactorLocal.regexp(/at byte (\d+)/).match(message))
        offset = match[1].to_i
        line, column = line_column(source, offset)
        FormatParseError.new(
          message,
          format: :yaml,
          line: line,
          column: column,
          offset: offset,
        )
      else
        FormatParseError.new(message, format: :yaml)
      end
    end

    # yeptris's fused YAML drain pre-checks ill-formed UTF-8 with a
    # Ruby Regexp and raises ArgumentError; the engine's own document
    # parse reports the same input as ParseError carrying the byte
    # offset, so the fallback re-parses for that position.
    def yaml_drain_error(source, error)
      document = ::Yeptris::Document.parse(source)
      document&.free
      FormatParseError.new(error.message, format: :yaml)
    rescue ::Yeptris::ParseError => e
      yaml_parse_error(e, source)
    end

    # Translates a yeptris JSON parse error. The engine reports the
    # byte offset of strict-grammar failures ("at byte N"); the
    # line/column are derived from it. Non-positional failures (a
    # duplicate key) keep nil positions.
    def json_parse_error(error, source)
      match = RactorLocal.regexp(/at byte (\d+)/).match(error.message)
      return FormatParseError.new(error.message, format: :json) unless match

      offset = match[1].to_i
      line, column = line_column(source, offset)
      FormatParseError.new(
        error.message,
        format: :json,
        line: line,
        column: column,
        offset: offset,
      )
    end

    # Translates a teptris TOML parse error: 1-based line/column and the
    # byte-offset span's start (the engine reports 0 when it has no
    # position).
    def toml_parse_error(error)
      line = error.line
      column = error.column
      line = nil if line.zero?
      column = nil if column.zero?
      span = error.span
      offset = span.is_a?(Array) && !span.empty? ? span.first : nil
      FormatParseError.new(
        error.message,
        format: :toml,
        line: line,
        column: column,
        offset: offset,
      )
    end

    # Wraps an engine dump refusal in the model's serialization error.
    def serialization_error(format, error)
      FormatSerializationError.new(error.message, format: format)
    end
  end
end
