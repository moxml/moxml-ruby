# frozen_string_literal: true

module Moxml
  # The multi-format faces (moxml#941, moxml#942): YAML 1.2 and JSON
  # over the yeptris engine, TOML 1.1 over the teptris engine. Each
  # face returns plain Ruby values and raises the model's error
  # taxonomy; the engine gems are required on the first face call,
  # never by `require "moxml"` (moxml-ruby#783: a process that parses
  # only XML must not load an optional engine's native library).
  # yeptris is a declared dependency; teptris is optional because its
  # native extension has no JRuby or Windows mswin build, so consumers
  # that use the TOML face add teptris to their own bundle.
  module Formats
    # The format-face capability report: one boolean per face. The
    # format faces are adapter-independent (no XML adapter owns them),
    # so they live in this dedicated report alongside the adapter
    # capability surface (`Moxml::Adapter::Leptris.capabilities`).
    # Frozen and Ractor-shareable.
    #
    # `json_lines` is false by design (moxml#1002): the JSON Lines
    # multi-document reader requires the engine's line-delimited
    # parser with line numbers, spans and hazard limits
    # (leptris/yeptris#2032); Moxml::JSON.parse_lines raises the named
    # error until that engine face ships.
    #
    # `jsonld` and `rdf` are false by design (moxml#1003): the JSON-LD
    # 1.1/1.2 processor and the RDF dataset parsers are engine
    # deliverables (leptris/reptirs#1, #2); Moxml::JSONLD and
    # Moxml::RDF raise the model's named error until they ship.
    CAPABILITIES = Moxml::RactorLocal.shareable(
      { yaml: true, json: true, toml: true, json_lines: false,
        cbor: true, jsonld: false, rdf: false }.freeze,
    )

    module_function

    # The format faces this package serves, under the model's format
    # names (`yaml`, `json`, `toml`), one boolean per face. The faces
    # are part of this package and their engines load lazily on first
    # use, so every face answers true.
    def capabilities
      CAPABILITIES
    end

    # Loads the YAML/JSON engine on first use. The gem is a declared
    # dependency; the require sits behind the first face call so a
    # process that never touches a data format never loads its native
    # library.
    def yeptris
      require "yeptris" unless defined?(::Yeptris)
      ::Yeptris
    end

    # Loads the TOML engine on first use (the same lazy contract as
    # #yeptris). teptris is an optional engine — it has no JRuby or
    # Windows mswin native extension — so a missing gem becomes a
    # clear Moxml::NotImplementedError rather than a LoadError.
    def teptris
      require "teptris" unless defined?(::Teptris)
      ::Teptris
    rescue LoadError => e
      raise Moxml::NotImplementedError.new(
        "the TOML face requires the optional teptris engine, which " \
        "could not be loaded (#{e.message}); add `teptris` to your " \
        "bundle to use Moxml::TOML / Moxml.parse_toml",
        feature: :toml,
      )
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
    # +reason+ classifies depth-limit and UTF-8 refusals (moxml#1002).
    def yaml_parse_error(error, source)
      message = error.message
      reason = if message.include?("depth")
                 :depth_limit
               elsif message.include?("UTF-8")
                 :invalid_utf8
               else
                 :syntax
               end
      if (match = RactorLocal.regexp(/at line (\d+), column (\d+)/).match(message))
        FormatParseError.new(
          message,
          format: :yaml,
          line: match[1].to_i,
          column: match[2].to_i,
          reason: reason,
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
          reason: reason,
        )
      else
        FormatParseError.new(message, format: :yaml, reason: reason)
      end
    end

    # The byte offset of the first ill-formed UTF-8 sequence in
    # +source+, or nil when the bytes are valid UTF-8. A text String
    # already tagged UTF-8 is checked in place (no copy); other
    # encodings are reinterpreted as UTF-8 bytes without transcoding,
    # because the formats require UTF-8 input rather than accepting
    # transcoded text. Mirrors the conformance runners' UTF-8 gate.
    def invalid_utf8_offset(source)
      text = source.encoding == Encoding::UTF_8 ? source : utf8_view(source)
      return nil if text.valid_encoding?

      offset = 0
      text.each_char do |char|
        return offset unless char.valid_encoding?

        offset += char.bytesize
      end
      offset
    end

    # Raises the model's FormatParseError at the first ill-formed UTF-8
    # byte of +source+ (the conformance runners reject such input before
    # the engine sees it).
    def ensure_utf8!(source, format)
      offset = invalid_utf8_offset(source)
      return if offset.nil?

      line, column = line_column(source, offset)
      raise FormatParseError.new(
        "invalid UTF-8 byte sequence at byte #{offset}",
        format: format,
        line: line,
        column: column,
        offset: offset,
        reason: :invalid_utf8,
      )
    end

    # A fresh UTF-8-tagged view of non-UTF-8 bytes (never mutates the
    # caller's String).
    def utf8_view(source)
      source.dup.force_encoding(Encoding::UTF_8)
    end

    # Translates a yeptris JSON parse error. The engine reports the
    # byte offset of strict-grammar failures ("at byte N"); the
    # line/column are derived from it. Non-positional failures (a
    # duplicate key) keep nil positions and answer reason
    # :duplicate_key; the duplicate's key spans remain an engine
    # deliverable (leptris/yeptris#2032, moxml#1002).
    def json_parse_error(error, source)
      message = error.message
      reason = message.include?("duplicate key") ? :duplicate_key : :syntax
      match = RactorLocal.regexp(/at byte (\d+)/).match(message)
      unless match
        return FormatParseError.new(message, format: :json,
                                             reason: reason)
      end

      offset = match[1].to_i
      line, column = line_column(source, offset)
      FormatParseError.new(
        message,
        format: :json,
        line: line,
        column: column,
        offset: offset,
        reason: reason,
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
        reason: :syntax,
      )
    end

    # Translates a CBOR decode failure (moxml#1003). CBOR is binary:
    # no line or column, and the engine reports a byte offset ("at
    # byte N") where it has one. +reason+ classifies the failure
    # (:depth_limit, :invalid_utf8 or :syntax).
    def cbor_parse_error(message, reason: :syntax)
      match = RactorLocal.regexp(/at byte (\d+)/).match(message)
      offset = match ? match[1].to_i : nil
      FormatParseError.new(
        message,
        format: :cbor,
        offset: offset,
        reason: reason,
      )
    end

    # Wraps an engine dump refusal in the model's serialization error.
    def serialization_error(format, error)
      FormatSerializationError.new(error.message, format: format)
    end
  end
end
