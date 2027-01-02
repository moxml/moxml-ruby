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
      attr_reader :native, :functions, :typed_functions

      def initialize(native_sheet, context = nil, functions: nil,
                     typed_functions: nil)
        @native = native_sheet
        @context = context
        @adapter = context&.config&.adapter
        string_functions, typed = Moxml::XSLT.split_functions(functions)
        @functions = string_functions
        @typed_functions = typed.merge(
          Moxml::XSLT.normalize_typed_functions(typed_functions),
        )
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
                         typed_functions: nil,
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
          typed_functions: typed_functions,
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
      def apply_to(document, params: {}, functions: nil, typed_functions: nil)
        string_fns, typed_fns = resolve_functions(functions, typed_functions)
        if @compiled
          raise_typed_ruby_lane!(typed_fns) unless typed_fns.empty?
          return apply_ruby_to(document, params, string_fns)
        end

        options = native_apply_options(string_fns, typed_fns)
        quoted = quote_params(params)
        unless same_adapter?(document)
          return apply_cross_adapter(document, quoted, options)
        end

        result = @adapter.xslt_apply_document(@native, document.native, quoted,
                                              **options)
        return parse_serialized(document, quoted, options) if result.nil?

        wrapped = Wrappers::Document.new(result, @context)
        # Engines differ on non-XML output: leptris returns nil, nokogiri
        # wraps the text into a rootless document. Normalize to a typed
        # error — apply_to_string carries non-XML output.
        raise XsltError, non_xml_message if wrapped.root.nil?

        wrapped
      end

      # Alias of #apply_to — the public apply face of a compiled
      # stylesheet (`Moxml::XSLT.compile(sheet).apply(doc)`).
      def apply(document, params: {}, functions: nil, typed_functions: nil)
        apply_to(document, params: params, functions: functions,
                           typed_functions: typed_functions)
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
      def apply_to_string(document, params: {}, documents: nil, functions: nil,
                          typed_functions: nil)
        string_fns, typed_fns = resolve_functions(functions, typed_functions)
        if @compiled
          raise_typed_ruby_lane!(typed_fns) unless typed_fns.empty?
          return apply_ruby_string(document, params, documents, string_fns)
        end

        options = native_apply_options(string_fns, typed_fns)
        quoted = quote_params(params)
        unless same_adapter?(document)
          return apply_cross_adapter_string(document, quoted, documents, options)
        end

        call_options = options.dup
        if documents && @adapter.xslt_result_documents_supported?
          call_options[:documents] = documents
        end
        @adapter.xslt_apply_string(@native, document.native, quoted,
                                   **call_options)
      end

      # Whether this stylesheet was compiled schema-aware.
      def schema_aware?
        return false unless @compiled.nil?

        @adapter ? @adapter.xslt_schema_aware?(@native) : false
      end

      # Validate +document+ against the schema(s) imported by a
      # schema-aware stylesheet. Returns true; raises Moxml::XsltError on
      # invalid input (or when the stylesheet is not schema-aware).
      #
      # @param mode [Symbol] :strict (default) or :lax
      def validate_source(document, mode: :strict)
        unless @compiled.nil? || !@adapter ||
            !@adapter.xslt_schema_aware_supported?
          raise XsltError,
                "source validation requires a schema-aware stylesheet"
        end

        target = if same_adapter?(document)
                   document.native
                 else
                   @context.parse(document.to_xml).native
                 end
        @adapter.xslt_validate_source(@native, target, mode)
      end

      # XSLT 3.0 streaming-mode transform (xsl:mode streamable="yes")
      # returning the serialized output. Accepts a parsed document of
      # this stylesheet's adapter or an XML source string.
      #
      # @param require_streamable [Boolean] fail unless the stylesheet
      #   declares a streamable mode (XTSE3430)
      # @param output_chunk [Integer, nil] sink flush threshold in bytes
      # @param capture_limit [Integer, nil] grounded-expression capture
      #   limit in bytes
      def apply_stream(source, require_streamable: false, output_chunk: nil,
                       capture_limit: nil)
        unless @compiled.nil? || !@adapter ||
            !@adapter.xslt_streaming_supported?
          raise XsltError,
                "XSLT 3.0 streaming mode is not supported by this adapter"
        end

        input = if source.is_a?(String)
                  source
                elsif same_adapter?(source)
                  source.native
                else
                  source.to_xml
                end
        @adapter.xslt_apply_stream(
          @native, input,
          require_streamable: require_streamable,
          output_chunk: output_chunk,
          capture_limit: capture_limit
        )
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

      def resolve_functions(functions, typed_functions)
        string_fns, typed_from_functions = Moxml::XSLT.split_functions(functions)
        typed = @typed_functions.merge(typed_from_functions)
        typed = typed.merge(Moxml::XSLT.normalize_typed_functions(typed_functions))
        [@functions.merge(string_fns), typed]
      end

      def native_apply_options(functions, typed_functions)
        options = {}
        unless functions.empty?
          unless @adapter&.xslt_extension_functions_supported?
            raise_native_functions_unsupported!(functions.keys,
                                                "extension functions")
          end
          options[:functions] = functions
        end
        unless typed_functions.empty?
          unless @adapter&.xslt_typed_extension_functions_supported?
            raise_native_functions_unsupported!(typed_functions.keys,
                                                "typed extension functions")
          end
          options[:typed_functions] = typed_functions
        end
        options
      end

      def raise_native_functions_unsupported!(names, kind)
        raise XsltError,
              "#{kind} are not supported on the native XSLT 1.0 " \
              "lane (#{names.join(', ')}); use Moxml::XSLT.compile (the " \
              "pure-Ruby XSLT 2.0/3.0 lane) or wait for transform-scoped " \
              "native registration (leptris/leptris#2693)"
      end

      def raise_typed_ruby_lane!(typed_functions)
        raise XsltError,
              "typed extension functions are not supported on the pure-Ruby " \
              "XSLT 2.0/3.0 lane (#{typed_functions.keys.join(', ')}); they " \
              "require the native XSLT engine"
      end

      def same_adapter?(document)
        document.context.config.adapter.equal?(@adapter)
      end

      # Cross-adapter documents serialize through their own adapter
      # and re-parse into the stylesheet's engine — the engine cannot
      # share its tree across adapters.
      def apply_cross_adapter(document, quoted, options = {})
        engine_doc = @context.parse(document.to_xml)
        result = @adapter.xslt_apply_document(@native, engine_doc.native,
                                              quoted, **options)
        return parse_serialized(engine_doc, quoted, options) if result.nil?

        Wrappers::Document.new(result, @context)
      end

      def apply_cross_adapter_string(document, quoted, documents = nil,
                                     options = {})
        engine_doc = @context.parse(document.to_xml)
        call_options = options.dup
        if documents && @adapter.xslt_result_documents_supported?
          call_options[:documents] = documents
        end
        @adapter.xslt_apply_string(@native, engine_doc.native, quoted,
                                   **call_options)
      end

      def parse_serialized(document, quoted, options = {})
        @context.parse(
          @adapter.xslt_apply_string(@native, document.native, quoted,
                                     **options),
        )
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
