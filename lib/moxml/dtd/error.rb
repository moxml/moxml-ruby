# frozen_string_literal: true

module Moxml
  module DTD
    # A single DTD validation finding. Every finding carries a declared
    # Precono diagnostic code (syntax vs validity), a message, and — where
    # the source position is known — a 1-based line/column and the
    # element path. ValidationError instances are returned in arrays by
    # Document#dtd_errors / Moxml::DTD.validate and aggregated by
    # Document#validate_dtd!.
    class ValidationError < Moxml::ValidationError
      SYNTAX_CODE = "MOXML_DTD_SYNTAX_ERROR"
      VALIDITY_CODE = "MOXML_DTD_VALIDITY_ERROR"

      attr_reader :code, :line, :column, :path, :element, :file, :findings

      def initialize(message: nil, code: VALIDITY_CODE, line: nil, column: nil,
                     path: nil, element: nil, file: nil, findings: nil) # rubocop:disable Metrics/ParameterLists
        @findings = findings ? findings.dup.freeze : [self]
        if findings && !findings.empty?
          first = @findings.first
          @code = first.code
          @line = first.line
          @column = first.column
          @path = first.path
          @element = first.element
          @file = first.file
          text = findings_message(first, findings.size)
        else
          @code = code
          @line = line
          @column = column
          @path = path
          @element = element
          @file = file
          text = message.to_s
        end
        super(text)
        @plain_message = text
      end

      def message
        @plain_message
      end

      def to_s
        prefix = if file && line
                   "#{file}:#{line}:#{column || 1}"
                 elsif line
                   "#{line}:#{column || 1}"
                 elsif file
                   file.to_s
                 end
        prefix ? "#{prefix}: #{@plain_message}" : @plain_message
      end

      def ==(other)
        other.is_a?(ValidationError) && message == other.message &&
          code == other.code && line == other.line &&
          column == other.column && path == other.path
      end

      # Build the declared Precono diagnostic for this finding. Nothing is
      # emitted; hosts route it through Moxml::Diagnostics.
      def to_diagnostic(adapter: nil)
        Moxml::Diagnostics.error_diagnostic(self, adapter: adapter)
      end

      private

      def findings_message(first, count)
        return first.message if count == 1

        "#{first.message} (and #{count - 1} more DTD " \
          "validation error#{'s' if count > 2})"
      end
    end
  end
end
