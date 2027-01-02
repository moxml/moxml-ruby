# frozen_string_literal: true

module Moxml
  # XSLT transformation. Two lanes share one public surface:
  #
  # * XSLT 1.0 stylesheets run on the adapter's native engine when it
  #   ships one (nokogiri/libxslt and leptris).
  # * XSLT 2.0/3.0 stylesheets run on the pure-Ruby lane
  #   ({Moxml::XSLT2}) over the {Moxml::XPath2} engine, on every
  #   adapter.
  #
  #     ctx    = Moxml.new(:nokogiri)
  #     sheet  = ctx.xslt(<<~XSL)
  #       <xsl:stylesheet xmlns:xsl="http://www.w3.org/1999/XSL/Transform" version="2.0">
  #         <xsl:template match="/"><out><xsl:value-of select="count(//i)"/></out></xsl:template>
  #       </xsl:stylesheet>
  #     XSL
  #     sheet.apply_to(doc)          # => Moxml::Document (same adapter)
  #     sheet.apply_to_string(doc)   # => String (serialized output;
  #                                  #    fragments and text output preserved)
  #
  # The Ruby lane is also reachable directly, independent of the
  # adapter, through {Moxml::XSLT.compile}:
  #
  #     sheet = Moxml::XSLT.compile(stylesheet_xml)
  #     sheet.apply(doc)             # => Moxml::Document
  #     sheet.apply_to_string(doc)   # => String
  #
  # Adapters without an engine raise Moxml::NotImplementedError at
  # compile for XSLT 1.0 stylesheets; Moxml::XSLT.supported?(context)
  # answers without raising.
  #
  # Stylesheet top-level parameters are part of the contract. On the
  # Ruby lane every value is converted to an XPath item (a String is
  # xs:string); on the native engines passing non-empty params raises
  # Moxml::XsltError where the engine does not thread them (leptris:
  # leptris-ruby#360).
  module XSLT
    XSLT_NAMESPACE = "http://www.w3.org/1999/XSL/Transform"

    autoload :Stylesheet, "moxml/xslt/stylesheet"
    autoload :RecordStreamer, "moxml/xslt/record_streamer"
    autoload :ExtensionFunction, "moxml/xslt/extension_function"
    autoload :ExtensionError, "moxml/xslt/extension_error"
    autoload :TypedExtensionFunction, "moxml/xslt/typed_extension_function"
    autoload :SchemaAwareStylesheet, "moxml/xslt/schema_aware_stylesheet"

    SUPPORTED_ADAPTERS = %i[nokogiri leptris native].freeze

    class << self
      # Capability report for the Ruby XSLT surface, under the same
      # keys every moxml runtime reports (moxml/moxml-ruby#1006).
      #
      # * +transform+ / +params+: served by the pure-Ruby XSLT 2.0/3.0
      #   lane on every adapter (and XSLT 1.0 by the native engines).
      # * +extension_functions+: served on the pure-Ruby lane and on the
      #   :native adapter (transform-scoped Ruby callbacks). The
      #   nokogiri/leptris XSLT 1.0 adapters raise Moxml::XsltError when
      #   functions are passed until their bindings expose
      #   transform-scoped registration (leptris/leptris#2693).
      # * +typed_extension_functions+: false on the pure-Ruby lane; true
      #   on the :native adapter (moxml-rs 0.1.31 typed callbacks with
      #   FunctionCall/FunctionNode, per-transform state and typed
      #   returns).
      # * +result_documents+: true (xsl:result-document secondary
      #   outputs collected into the apply_to_string(documents:) hash;
      #   the native engine lane collects through moxml-rs 0.1.31).
      # * +result_streaming+: false; XSLT 3.0 streaming mode is tracked
      #   by leptris/leptris#2691 (native engine reports its result-tree
      #   streaming capability).
      # * +record_window_streaming+: true ({Moxml::XSLT::RecordStreamer}).
      # * +schema_aware+: false; tracked by leptris/leptris#2692.
      def capabilities(context = nil)
        base = {
          transform: true,
          params: true,
          extension_functions: true,
          typed_extension_functions: false,
          result_documents: true,
          result_streaming: false,
          record_window_streaming: true,
          schema_aware: false,
        }
        return base unless context

        engine = context.config.adapter.xslt_capabilities
        return base unless engine

        base.merge(
          transform: engine.fetch(:transform, base[:transform]),
          params: engine.fetch(:params, base[:params]),
          extension_functions: engine.fetch(:extension_functions,
                                            base[:extension_functions]),
          typed_extension_functions: engine.fetch(
            :typed_extension_functions, base[:typed_extension_functions]
          ),
          result_documents: engine.fetch(:result_documents,
                                         base[:result_documents]),
          result_streaming: engine.fetch(:result_streaming,
                                         base[:result_streaming]),
          record_window_streaming: engine.fetch(:record_window_streaming,
                                                base[:record_window_streaming]),
          schema_aware: engine.fetch(:schema_aware, base[:schema_aware]),
        ).freeze
      end

      # Validates an extension function name: an XML NCName or a
      # prefix:local QName that does not shadow a standard XPath/XSLT
      # function. Returns the name as a String.
      def validate_function_name(name)
        text = name.to_s
        ncname = Moxml::RactorLocal.regexp(/\A[_\p{L}][_\p{L}\p{N}.-]*\z/u)
        valid =
          if text.include?(":")
            parts = text.split(":", -1)
            parts.length == 2 && parts.all? { |part| part.match?(ncname) }
          else
            text.match?(ncname)
          end
        unless valid
          raise ArgumentError,
                "invalid extension function name `#{text}`: must be an XML " \
                "NCName or prefix:local QName"
        end

        if standard_function_name?(text)
          raise ArgumentError,
                "extension function `#{text}` collides with a standard " \
                "XPath/XSLT function"
        end

        text
      end

      # Whether +name+ is a standard XPath or XSLT function that custom
      # extension functions may not shadow.
      def standard_function_name?(name)
        names = Moxml::XSLT::ExtensionFunction::STANDARD_XSLT_FUNCTION_NAMES
        return true if names.include?(name)

        Moxml::XPath2::Functions::BUILTIN_FUNCTION_NAMES.include?(name)
      end

      # Validates and normalizes an arity declaration: nil (0-32), an
      # exact Integer, an inclusive Range, or a [min, max] Array.
      def normalize_arity(name, arity)
        return nil if arity.nil?

        max_arity = Moxml::XSLT::ExtensionFunction::MAX_ARITY
        range =
          case arity
          when Integer
            arity..arity
          when Range
            if arity.exclude_end?
              raise ArgumentError,
                    "extension function `#{name}` arity range must be inclusive"
            end

            arity.begin..arity.end
          when Array
            unless arity.length == 2
              raise ArgumentError,
                    "extension function `#{name}` arity must be an Integer, " \
                    "a Range, or a [min, max] pair"
            end
            arity[0]..arity[1]
          else
            raise ArgumentError,
                  "extension function `#{name}` arity must be an Integer, " \
                  "a Range, a [min, max] pair, or nil"
          end

        min = range.begin
        max = range.end
        unless min.is_a?(Integer) && max.is_a?(Integer) &&
            min >= 0 && min <= max && max <= max_arity
          raise ArgumentError,
                "extension function `#{name}` arity must satisfy " \
                "0 <= min <= max <= #{max_arity}"
        end

        if arity.is_a?(Range) || min != max
          min..max
        else
          min
        end
      end

      # Whether +count+ arguments satisfy +arity+.
      def arity_accepts?(arity, count)
        range =
          case arity
          when nil then 0..Moxml::XSLT::ExtensionFunction::MAX_ARITY
          when Integer then arity..arity
          else arity
          end
        range.cover?(count)
      end

      # Human-readable arity description.
      def describe_arity(arity)
        range =
          case arity
          when nil then 0..Moxml::XSLT::ExtensionFunction::MAX_ARITY
          when Integer then arity..arity
          else arity
          end
        noun = range.begin == 1 ? "argument" : "arguments"
        if range.begin == range.end
          "exactly #{range.begin} #{noun}"
        else
          "#{range.begin} to #{range.end} arguments"
        end
      end

      # Normalizes a functions declaration into a `name => ExtensionFunction`
      # Hash. Accepts nil, a Hash of name => callable/ExtensionFunction,
      # an Array of ExtensionFunction, or a single ExtensionFunction.
      def normalize_functions(functions)
        return {} if functions.nil?

        function_class = Moxml::XSLT::ExtensionFunction
        typed_class = Moxml::XSLT::TypedExtensionFunction
        if functions.is_a?(typed_class) ||
            (functions.is_a?(Hash) && functions.values.any?(typed_class)) ||
            (functions.is_a?(Array) && functions.any?(typed_class))
          raise XsltError,
                "typed extension functions require the native XSLT engine; " \
                "pass them via typed_functions: on a native context or " \
                "Moxml::Native::Stylesheet directly"
        end
        case functions
        when Hash
          functions.each_with_object({}) do |(key, value), out|
            name = key.to_s
            function =
              if value.is_a?(function_class)
                unless value.name == name
                  raise ArgumentError,
                        "functions key `#{name}` does not match " \
                        "ExtensionFunction name `#{value.name}`"
                end
                value
              else
                function_class.new(name, value)
              end
            out[function.name] = function
          end
        when Array
          functions.each_with_object({}) do |value, out|
            unless value.is_a?(function_class)
              raise ArgumentError,
                    "functions entries must be ExtensionFunction instances"
            end
            out[value.name] = value
          end
        when function_class
          { functions.name => functions }
        else
          raise ArgumentError,
                "functions must be a Hash of name => callable/" \
                "ExtensionFunction, an Array of ExtensionFunction, or nil"
        end
      end

      # Normalizes a typed extension-function declaration into a Hash
      # of expanded name (`{namespace}local`) => TypedExtensionFunction.
      # Accepts nil, a TypedExtensionFunction, an Array of declarations,
      # or a Hash:
      #
      # * key => TypedExtensionFunction (the key must match the
      #   declaration's expanded or local name)
      # * key => spec Hash (`local_name`/`namespace_uri`/`callback`/
      #   `arity`/`init`, same vocabulary as the native binding)
      # * key => callable, where key is `{namespace}local` (or a plain
      #   local name for an unqualified function)
      def normalize_typed_functions(functions)
        return {} if functions.nil?

        klass = Moxml::XSLT::TypedExtensionFunction
        case functions
        when Hash
          if single_typed_spec?(functions)
            function = klass.from_spec(functions)
            return { function.qualified_name => function }
          end
          functions.each_with_object({}) do |(key, value), out|
            name = key.to_s
            function =
              case value
              when klass
                unless [value.qualified_name, value.local_name].include?(name)
                  raise ArgumentError,
                        "typed_functions key `#{name}` does not match " \
                        "TypedExtensionFunction `#{value.qualified_name}`"
                end
                value
              when Hash
                klass.from_spec(value, key: name)
              else
                if value.respond_to?(:call)
                  if name.start_with?("{")
                    klass.new(name, value)
                  elsif name.include?(":")
                    raise ArgumentError,
                          "namespaced typed extension function `#{name}` " \
                          "requires a namespace URI (use `{uri}local`, " \
                          "namespace_uri: in a spec Hash, or a " \
                          "TypedExtensionFunction)"
                  else
                    klass.unqualified(name, value)
                  end
                else
                  raise ArgumentError,
                        "typed_functions values must be " \
                        "TypedExtensionFunction instances, spec Hashes, " \
                        "or callables"
                end
              end
            out[function.qualified_name] = function
          end
        when Array
          functions.each_with_object({}) do |value, out|
            function =
              case value
              when klass
                value
              when Hash
                klass.from_spec(value)
              else
                raise ArgumentError,
                      "typed_functions entries must be " \
                      "TypedExtensionFunction instances or spec Hashes"
              end
            out[function.qualified_name] = function
          end
        when klass
          { functions.qualified_name => functions }
        else
          raise ArgumentError,
                "typed_functions must be a Hash, an Array of " \
                "TypedExtensionFunction instances, a TypedExtensionFunction, or nil"
        end
      end

      # Splits a mixed functions declaration into
      # `[string_functions, typed_functions]`. TypedExtensionFunction
      # entries may be passed alongside string-valued functions; the
      # remaining entries go through {normalize_functions}.
      # @api private
      def split_functions(functions)
        return [{}, {}] if functions.nil?

        klass = Moxml::XSLT::TypedExtensionFunction
        typed_entries = []
        remaining =
          case functions
          when Hash
            functions.each_with_object({}) do |(key, value), out|
              if value.is_a?(klass)
                typed_entries << [key.to_s, value]
              else
                out[key] = value
              end
            end
          when Array
            functions.each_with_object([]) do |value, out|
              if value.is_a?(klass)
                typed_entries << [nil, value]
              else
                out << value
              end
            end
          else
            if functions.is_a?(klass)
              typed_entries << [nil, functions]
              nil
            else
              functions
            end
          end
        string_functions = normalize_functions(remaining)
        typed_functions = typed_entries.each_with_object({}) do |(_, fn), out|
          out[fn.qualified_name] = fn
        end
        [string_functions, typed_functions]
      end

      # @api private
      def single_typed_spec?(hash)
        keys = hash.keys.map(&:to_s)
        %w[local_name local namespace namespace_uri namespace_url ns
           callback callable init state_init].any? do |key|
          keys.include?(key)
        end
      end

      # Whether the context's adapter ships an XSLT engine. Answers
      # without raising; compile raises Moxml::NotImplementedError
      # regardless (the capability probe is advisory).
      def supported?(context)
        adapter = context.config.adapter
        adapter.const_defined?(:XSLT_SUPPORTED) &&
          adapter.const_get(:XSLT_SUPPORTED)
      end

      # Compile a stylesheet with the pure-Ruby XSLT 2.0/3.0 lane.
      # Returns a {Stylesheet} whose #apply, #apply_to and
      # #apply_to_string run without any native XSLT processor on any
      # adapter.
      #
      # @param stylesheet [String, Moxml::Document] the stylesheet XML
      # @param context [Moxml::Context, nil] context used to parse the
      #   stylesheet and its modules; defaults to the default adapter
      # @param base_uri [String, nil] base URI resolving xsl:import /
      #   xsl:include hrefs and document() relative references
      # @param resolver [#call, nil] callable `(href, base_uri) -> String`
      #   returning module/document content
      # @param functions [Hash, Array, nil] extension functions
      #   (name => callable/ExtensionFunction, or ExtensionFunction
      #   list) registered for every transform of this stylesheet;
      #   per-transform functions can also be passed to #apply_to /
      #   #apply_to_string
      # @return [Stylesheet]
      def compile(stylesheet, context: nil, base_uri: nil, resolver: nil,
                  functions: nil, typed_functions: nil)
        unless normalize_typed_functions(typed_functions).empty?
          raise XsltError,
                "typed extension functions require the native XSLT engine; " \
                "Moxml::XSLT.compile is the pure-Ruby XSLT 2.0/3.0 lane"
        end
        host_functions = normalize_functions(functions)
        compiled = XSLT2::Compiler.new(
          context: context, base_uri: base_uri, resolver: resolver,
          functions: host_functions
        ).compile(stylesheet)
        Stylesheet.new(compiled, context)
      end

      # Transform a large record-oriented XML source with bounded
      # memory: each matching record element is captured as a standalone
      # fragment, transformed with +stylesheet+, and written to +sink+.
      #
      # Record-window streaming (not XSLT 3.0 xsl:stream): the stylesheet
      # must be decomposable per record. See
      # {Moxml::XSLT::RecordStreamer} and docs/_pages/xslt.adoc.
      #
      # @param stylesheet [Moxml::XSLT::Stylesheet, String, Moxml::Document]
      # @param source [String, IO, StringIO, Enumerator] input XML
      # @param sink [IO, StringIO] output destination
      # @param record [String, Regexp, Proc, Method] record selector
      # @param context [Moxml::Context, nil] parse/transform context
      # @param adapter [Symbol, String, nil] adapter when no context given
      # @param params [Hash] stylesheet parameters
      # @param functions [Hash, Array, nil] extension functions registered
      #   for each record transform (pure-Ruby lane)
      # @param prolog [String, nil] output written before the first record
      # @param epilog [String, nil] output written after the last record
      # @param separator [String, nil] output written between records
      # @param max_record_bytes [Integer, nil] per-record memory bound
      # @param omit_xml_declaration [Boolean] strip each record's XML
      #   declaration so concatenated output stays well-formed (default true)
      # @return [Moxml::XSLT::RecordStreamer::Result]
      def stream_records(stylesheet, source, sink:, record:, context: nil,
                         adapter: nil, params: {}, functions: nil,
                         typed_functions: nil,
                         prolog: nil, epilog: nil,
                         separator: nil, max_record_bytes: nil,
                         omit_xml_declaration: true) # rubocop:disable Metrics/ParameterLists -- the record-streaming option surface
        ctx = context
        ctx ||= Moxml.new(adapter) if adapter
        _, typed_from_functions = split_functions(functions)
        typed_declared = !typed_from_functions.empty? ||
          !normalize_typed_functions(typed_functions).empty?
        sheet = if stylesheet.is_a?(Stylesheet)
                  stylesheet
                elsif ctx && typed_declared
                  ctx.xslt(stylesheet, functions: functions,
                                       typed_functions: typed_functions)
                else
                  compile(stylesheet, context: ctx, functions: functions)
                end
        ctx ||= sheet.context
        ctx ||= Moxml.new(adapter)
        RecordStreamer.new(
          stylesheet: sheet,
          context: ctx,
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

      # Parse +stylesheet+ into an XSLT document for version detection;
      # nil when the source is not parseable XML (the native engine
      # path then reports the error).
      # @api private
      def stylesheet_document(stylesheet, context)
        return stylesheet if stylesheet.is_a?(Moxml::Document)

        context.parse(stylesheet.to_s)
      rescue Moxml::ParseError
        nil
      end

      # Whether the stylesheet document declares XSLT 2.0 or later and
      # therefore belongs to the pure-Ruby lane.
      # @api private
      def ruby_lane?(document)
        root = document.is_a?(Moxml::Document) ? document.root : nil
        return false unless root.is_a?(Moxml::Element)
        return false unless root.namespace_uri == XSLT_NAMESPACE
        return false unless %w[stylesheet transform].include?(root.name)

        version = nil
        root.attributes.each do |attribute|
          ns = attribute.namespace
          next unless attribute.name == "version"
          next unless ns.nil? || ns.uri.to_s.empty?

          version = attribute.value
          break
        end
        return false if version.nil?

        Float(version) >= 2.0
      rescue ArgumentError
        false
      end

      # Quote XSLT top-level string parameters into the flat
      # name/value list libxslt-family engines accept. Values are
      # single-quoted; embedded quotes are escaped.
      def quote_params(params)
        params.flat_map do |name, value|
          quoted = "'#{value.to_s.gsub("'", %q{'\''})}'"
          [name.to_s, quoted]
        end
      end
    end
  end
end
