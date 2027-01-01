# frozen_string_literal: true

module Moxml
  module XSLT
    # A compiled stylesheet bound to one adapter context. Apply to
    # documents parsed by the same adapter; cross-adapter documents
    # take the serialized path (to_xml -> engine -> parse).
    #
    # The same class wraps both lanes: native engine handles
    # (nokogiri/libxslt, leptris) and compiled pure-Ruby stylesheets
    # ({Moxml::XSLT2::CompiledStylesheet}).
    class Stylesheet
      # @api adapter — the engine's compiled stylesheet handle (or the
      #   compiled Ruby-lane stylesheet)
      attr_reader :native

      def initialize(native_sheet, context = nil, functions: nil)
        @native = native_sheet
        @context = context
        @adapter = context&.config&.adapter
        @functions = Moxml::XSLT.normalize_functions(functions)
        @compiled = if native_sheet.is_a?(Moxml::XSLT2::CompiledStylesheet)
                      native_sheet
                    end
      end

      # The context bound to this stylesheet (nil for module-level
      # compiled sheets).
      def context
        @context
      end

      # Whether this stylesheet runs on the pure-Ruby XSLT 2.0/3.0 lane.
      def ruby_lane?
        !@compiled.nil?
      end

      # Bounded-memory record-window streaming transform. See
      # {Moxml::XSLT::RecordStreamer} and {Moxml::XSLT.stream_records}.
      def stream_records(source, sink:, record:, params: {}, functions: nil,
                         prolog: nil, epilog: nil, separator: nil,
                         max_record_bytes: nil, omit_xml_declaration: true) # rubocop:disable Metrics/ParameterLists -- the record-streaming option surface
        context = @context || Moxml.new
        RecordStreamer.new(
          stylesheet: self,
          context: context,
          record: record,
          sink: sink,
          params: params,
          functions: functions,
          prolog: prolog,
          epilog: epilog,
          separator: separator,
          max_record_bytes: max_record_bytes,
          omit_xml_declaration: omit_xml_declaration,
        ).run(source)
      end

      # Transform +document+ and return the result as a
      # Moxml::Document of this stylesheet's adapter.
      #
      # Stylesheets whose output method is not XML raise
      # Moxml::XsltError — the serialized form is available through
      # apply_to_string.
      #
      # @param params [Hash] top-level stylesheet parameters
      #   (name => string value); engines without a params face
      #   raise Moxml::XsltError when non-empty
      # @param functions [Hash, Array, nil] extension functions for this
      #   transform (pure-Ruby XSLT 2.0/3.0 lane); the native XSLT 1.0
      #   lane raises Moxml::XsltError when non-empty
      def apply_to(document, params: {}, functions: nil)
        extra = @functions.merge(Moxml::XSLT.normalize_functions(functions))
        return apply_ruby_to(document, params, extra) if @compiled

        ensure_native_functions_supported!(extra)
        quoted = quote_params(params)
        return apply_cross_adapter(document, quoted) unless same_adapter?(document)

        result = @adapter.xslt_apply_document(@native, document.native, quoted)
        return parse_serialized(document, quoted) if result.nil?

        wrapped = Wrappers::Document.new(result, @context)
        # Engines differ on non-XML output: leptris returns nil, nokogiri
        # wraps the text into a rootless document. Normalize to a typed
        # error — apply_to_string carries non-XML output.
        raise XsltError, non_xml_message if wrapped.root.nil?

        wrapped
      end

      # Alias of #apply_to — the public apply face of a compiled
      # stylesheet (`Moxml::XSLT.compile(sheet).apply(doc)`).
      def apply(document, params: {}, functions: nil)
        apply_to(document, params: params, functions: functions)
      end

      # Transform +document+ and return the engine-serialized output.
      # Preserves result fragments and text output that the document
      # face cannot represent.
      #
      # @param documents [Hash, nil] on the Ruby lane, a hash receiving
      #   secondary results produced by xsl:result-document
      #   (href => serialized string)
      # @param functions [Hash, Array, nil] extension functions for this
      #   transform (pure-Ruby XSLT 2.0/3.0 lane)
      def apply_to_string(document, params: {}, documents: nil, functions: nil)
        extra = @functions.merge(Moxml::XSLT.normalize_functions(functions))
        return apply_ruby_string(document, params, documents, extra) if @compiled

        ensure_native_functions_supported!(extra)
        quoted = quote_params(params)
        return apply_cross_adapter_string(document, quoted) unless same_adapter?(document)

        @adapter.xslt_apply_string(@native, document.native, quoted)
      end

      private

      def apply_ruby_to(document, params, functions)
        context = @context || document.context
        result = @compiled.transform(
          document, params: params, context: context, functions: functions
        )
        raise XsltError, non_xml_message if %w[text json].include?(result.output_method)

        context.parse(result.output)
      rescue Moxml::ParseError
        raise XsltError,
              "transform output is not an XML document; use apply_to_string"
      end

      def apply_ruby_string(document, params, documents, functions)
        context = @context || document.context
        @compiled.transform(
          document, params: params, context: context, documents: documents,
                    functions: functions
        ).output
      end

      def ensure_native_functions_supported!(functions)
        return if functions.nil? || functions.empty?

        names = functions.keys.join(", ")
        raise XsltError,
              "extension functions are not supported on the native XSLT 1.0 " \
              "lane (#{names}); use Moxml::XSLT.compile (the pure-Ruby XSLT " \
              "2.0/3.0 lane) or wait for transform-scoped native registration " \
              "(leptris/leptris#2693)"
      end

      def same_adapter?(document)
        document.context.config.adapter.equal?(@adapter)
      end

      # Cross-adapter documents serialize through their own adapter
      # and re-parse into the stylesheet's engine — the engine cannot
      # share its tree across adapters.
      def apply_cross_adapter(document, quoted)
        engine_doc = @context.parse(document.to_xml)
        result = @adapter.xslt_apply_document(@native, engine_doc.native, quoted)
        return parse_serialized(engine_doc, quoted) if result.nil?

        Wrappers::Document.new(result, @context)
      end

      def apply_cross_adapter_string(document, quoted)
        engine_doc = @context.parse(document.to_xml)
        @adapter.xslt_apply_string(@native, engine_doc.native, quoted)
      end

      def parse_serialized(document, quoted)
        @context.parse(@adapter.xslt_apply_string(@native, document.native, quoted))
      rescue Moxml::ParseError
        raise XsltError, non_xml_message
      end

      def non_xml_message
        "transform output is not XML (output method text?); use apply_to_string"
      end

      def quote_params(params)
        return [] if params.nil? || params.empty?

        XSLT.quote_params(params)
      end
    end
  end
end
