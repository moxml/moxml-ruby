# frozen_string_literal: true

module Moxml
  # The JSON format face (moxml#941) over the yeptris engine, the
  # sibling of YAML (JSON is a YAML 1.2 subset). Mirrors moxml-rs
  # `moxml::json` (parse, serialize, serialize_with) and moxml-ts
  # (parseJson, serializeJson).
  module JSON
    module_function

    # Parses strict RFC 8259 JSON to plain Ruby values. Raises
    # Moxml::FormatParseError on invalid JSON, carrying the engine's
    # byte offset and the line/column derived from it. Ill-formed UTF-8
    # is rejected before the engine sees it (the conformance runners'
    # gate; RFC 8259 JSON is UTF-8).
    def parse(input)
      source = Formats.read_source(input)
      Formats.ensure_utf8!(source, :json)
      engine = Formats.yeptris
      begin
        engine::JSON.load(source)
      rescue ::Yeptris::JSON::ParseError, ::Yeptris::ParseError => e
        raise Formats.json_parse_error(e, source)
      end
    end

    # Serializes a Ruby value to compact JSON.
    def serialize(value)
      engine = Formats.yeptris
      begin
        engine::JSON.dump(value)
      rescue ::Yeptris::Error, ArgumentError, ::EncodingError => e
        raise Formats.serialization_error(:json, e)
      end
    end

    # Serializes a Ruby value with the engine's options (mirrors
    # moxml-rs `json::serialize_with`): +pretty: true+ emits indented
    # JSON with +indent+ per level.
    def serialize_with(value, pretty: false, indent: "  ")
      engine = Formats.yeptris
      begin
        engine::JSON.dump(value, pretty: pretty, indent: indent)
      rescue ::Yeptris::Error, ArgumentError, ::EncodingError => e
        raise Formats.serialization_error(:json, e)
      end
    end
  end
end
