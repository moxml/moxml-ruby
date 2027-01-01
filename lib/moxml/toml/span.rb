# frozen_string_literal: true

module Moxml
  module TOML
    # One TOML statement span from a retained document's source map
    # (moxml#1002; the teptris Doc#sourcemap face). Offsets are
    # half-open UTF-8 byte ranges into the document source: +offset+
    # and +length+ cover the statement, +key_offset+ / +key_length+
    # the key text and +value_offset+ / +value_length+ the value
    # bytes (zero for statements without a value, e.g. a table
    # header). +line+ and +column+ are 1-based at the statement's
    # first byte; +kind+ names the statement kind (:keyvalue, :table,
    # :table_array, :comment) and +key+ is the dotted key text as
    # written (nil for a comment).
    # rubocop:disable-next Lint/StructNewOverride -- byte length is the model name
    Span = Struct.new(
      :kind, :offset, :length, :line, :column, :key,
      :key_offset, :key_length, :value_offset, :value_length,
      keyword_init: true
    ) do
      # Translates an engine span object (teptris Teptris::Span).
      def self.from_engine(span)
        new(
          kind: span.kind,
          offset: span.start,
          length: span.end - span.start,
          line: span.line,
          column: span.column,
          key: span.key,
          key_offset: span.key_start,
          key_length: span.key_end - span.key_start,
          value_offset: span.value_start,
          value_length: span.value_end - span.value_start,
        ).freeze
      end

      # Half-open end byte offset of the statement.
      def end_offset
        offset + length
      end

      # Whether this is a `key = value` statement.
      def keyvalue?
        kind == :keyvalue
      end
    end
  end
end
