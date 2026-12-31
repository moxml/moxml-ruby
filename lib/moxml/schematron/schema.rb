# frozen_string_literal: true

module Moxml
  module Schematron
    # A compiled Schematron schema. Validate any number of documents with
    # the same compiled patterns.
    class Schema
      attr_reader :context, :compiled, :base_uri

      def initialize(document, context:, base_uri: nil, resolver: nil, phase: nil)
        @context = context
        @base_uri = base_uri
        @phase = phase
        @compiled = Compiler.new(
          context: context,
          base_uri: base_uri,
          resolver: resolver,
        ).compile(document)
        @evaluator = Evaluator.new(@compiled, context: context, resolver: resolver)
      end

      # Every finding (failed asserts and successful reports). Accepts a
      # Moxml::Document or XML string.
      def validate(document, phase: nil)
        @evaluator.validate(coerce_document(document), phase: phase || @phase)
      end

      # Failed-assert findings only.
      def errors(document, phase: nil)
        @evaluator.errors(coerce_document(document), phase: phase || @phase)
      end

      # True when no assert fails. Reports are informational and do not
      # affect validity.
      def valid?(document, phase: nil)
        errors(document, phase: phase).empty?
      end

      def query_binding
        compiled.query_binding
      end

      private

      def coerce_document(document)
        return document if document.is_a?(Moxml::Document)
        return document.document if document.is_a?(Moxml::Node)

        context.parse(document.to_s)
      end
    end
  end
end
