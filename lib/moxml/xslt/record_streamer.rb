# frozen_string_literal: true

require "stringio"

module Moxml
  module XSLT
    # Bounded-memory record-window streaming for XSLT transformations.
    #
    # Large XML feeds are usually sequences of records under one envelope
    # (`<feed><record>...</record>...</feed>`). This streamer uses the
    # adapter's SAX IO lane to capture one record element at a time as a
    # standalone XML fragment, runs the compiled stylesheet on that record
    # with the normal XSLT engine, and writes the serialized result to the
    # sink. Memory is bounded by the largest record (plus output staging),
    # not by the input document size.
    #
    # This is record-window streaming, not the XSLT 3.0 `xsl:stream`
    # language feature: transforms must be decomposable per record
    # (template rules matching the record or its descendants, with no
    # whole-document lookahead such as `//` paths returning nodes outside
    # the record). Stylesheets using XSLT 3.0 streaming declarations are
    # not interpreted specially; see docs/_pages/xslt.adoc for the
    # supported-construct matrix.
    class RecordStreamer
      DEFAULT_MAX_RECORD_BYTES = 32 * 1024 * 1024
      XML_PREFIXES = %w[xml xmlns].freeze
      XML_DECLARATION = /\A<\?xml\b[^?>]*\?>\r?\n?/

      Result = Struct.new(
        :records, :bytes_written, :largest_record_bytes, :input_source,
        keyword_init: true
      )

      # SAX handler that rebuilds each matching record element as a
      # standalone XML fragment and yields it on close. Ancestor namespace
      # bindings are injected onto the record root so the fragment parses
      # on its own.
      class RecordHandler < Moxml::SAX::Handler
        def initialize(record:, max_record_bytes:, &on_record)
          super()
          @record = record
          @max_record_bytes = max_record_bytes
          @on_record = on_record
          @scopes = [{}]
          @capturing = false
          @depth = 0
          @buffer = nil
          @max_seen = 0
        end

        attr_reader :max_seen

        def on_start_element(name, attributes = {}, namespaces = {})
          attributes ||= {}
          parent_scope = @scopes.last
          declarations = normalize_namespaces(namespaces)
          scope = parent_scope.merge(declarations)
          @scopes.push(scope)

          if @capturing
            @depth += 1
            append(start_tag(name, attributes, changed_declarations(parent_scope, scope, declarations)))
          elsif record_match?(name)
            @capturing = true
            @depth = 1
            @buffer = +""
            # A record fragment is parsed without its ancestor elements;
            # inject every in-scope binding so prefixes and default
            # namespaces resolve identically.
            append(start_tag(name, attributes, scope))
          end
        end

        def on_end_element(name)
          @scopes.pop
          return unless @capturing

          append("</#{name}>")
          @depth -= 1
          return unless @depth.zero?

          fragment = @buffer
          @capturing = false
          @buffer = nil
          @max_seen = fragment.bytesize if fragment.bytesize > @max_seen
          @on_record.call(fragment)
        end

        def on_characters(text)
          append(escape_text(text.to_s)) if @capturing && !text.to_s.empty?
        end

        def on_cdata(text)
          return unless @capturing

          data = text.to_s
          append("<![CDATA[#{data.gsub(']]>', ']]]]><![CDATA[>')}]]>")
        end

        def on_comment(text)
          return unless @capturing

          append("<!--#{text}-->")
        end

        def on_processing_instruction(target, data)
          return unless @capturing

          content = data.to_s
          append(content.empty? ? "<?#{target}?>" : "<?#{target} #{content}?>")
        end

        private

        def record_match?(name)
          case @record
          when Regexp
            @record.match?(name)
          when Proc, Method
            @record.call(name)
          else
            expected = @record.to_s
            name == expected || name.split(":").last == expected
          end
        end

        def append(text)
          @buffer << text
          return unless @max_record_bytes && @buffer.bytesize > @max_record_bytes

          raise Moxml::XsltError,
                "record exceeds max_record_bytes (#{@max_record_bytes} bytes); " \
                "increase the limit or pre-split the input"
        end

        def start_tag(name, attributes, namespace_declarations)
          pieces = ["<#{name}"]
          namespace_declarations.each do |prefix, uri|
            key = prefix.to_s
            next if XML_PREFIXES.include?(key)

            pieces << if key.empty?
                        %( xmlns="#{escape_attribute(uri)}")
                      else
                        %( xmlns:#{key}="#{escape_attribute(uri)}")
                      end
          end
          attributes.each do |attr_name, value|
            key = attr_name.to_s
            next if key == "xmlns" || key.start_with?("xmlns:")

            pieces << %( #{key}="#{escape_attribute(value)}")
          end
          pieces << ">"
          pieces.join
        end

        def normalize_namespaces(namespaces)
          return {} if namespaces.nil?

          namespaces.each_with_object({}) do |(prefix, uri), out|
            next if uri.nil?

            key = prefix.to_s
            next if key == "xml"

            out[key] = uri.to_s
          end
        end

        # Emit declarations for nested elements only when they change the
        # parent binding; adapters that report in-scope declarations on
        # every element therefore do not produce duplicate xmlns
        # attributes.
        def changed_declarations(parent_scope, _scope, declarations)
          declarations.reject do |prefix, uri|
            parent_scope[prefix] == uri
          end
        end

        def escape_text(text)
          text.gsub("&", "&amp;")
            .gsub("<", "&lt;")
            .gsub(">", "&gt;")
        end

        def escape_attribute(value)
          value.to_s.gsub("&", "&amp;")
            .gsub("<", "&lt;")
            .gsub(">", "&gt;")
            .gsub('"', "&quot;")
            .gsub("\t", "&#9;")
            .gsub("\n", "&#10;")
            .gsub("\r", "&#13;")
        end
      end

      attr_reader :stylesheet, :context, :record, :sink, :params,
                  :functions, :typed_functions, :prolog, :epilog, :separator,
                  :max_record_bytes

      def initialize(stylesheet:, context:, record:, sink:, params: {},
                     functions: nil, typed_functions: nil, prolog: nil,
                     epilog: nil, separator: nil,
                     max_record_bytes: nil, omit_xml_declaration: true) # rubocop:disable Metrics/ParameterLists -- the streamer option surface
        @stylesheet = stylesheet
        @context = context
        @record = record
        @sink = sink
        @params = params || {}
        @functions, @typed_from_functions = Moxml::XSLT.split_functions(functions)
        @typed_functions = @typed_from_functions.merge(
          Moxml::XSLT.normalize_typed_functions(typed_functions),
        )
        @prolog = prolog
        @epilog = epilog
        @separator = separator
        @max_record_bytes = max_record_bytes || DEFAULT_MAX_RECORD_BYTES
        @omit_xml_declaration = omit_xml_declaration
        raise ArgumentError, "record selector is required" if record.nil?
        unless sink.is_a?(IO) || sink.is_a?(StringIO)
          raise ArgumentError,
                "sink must be an IO-like object (File, StringIO, pipe)"
        end

        @bytes_written = 0
        @record_count = 0
      end

      # Run the streaming transform. +source+ may be a String of XML, an
      # IO/StringIO (parsed through the adapter's chunked SAX IO lane), or
      # a lazy Enumerator of XML String chunks.
      def run(source)
        write(prolog) unless prolog.nil?
        handler = RecordHandler.new(
          record: @record,
          max_record_bytes: @max_record_bytes,
        ) { |fragment| emit_record(fragment) }
        parse_source(source, handler)
        write(epilog) unless epilog.nil?
        Result.new(
          records: @record_count,
          bytes_written: @bytes_written,
          largest_record_bytes: handler.max_seen,
          input_source: source_label(source),
        )
      end

      private

      def emit_record(fragment)
        document = @context.parse(fragment)
        output = @stylesheet.apply_to_string(
          document, params: @params, functions: @functions,
                    typed_functions: @typed_functions
        )
        if @omit_xml_declaration
          output = output.sub(Moxml::RactorLocal.regexp(XML_DECLARATION), "")
        end
        write(@separator) if @record_count.positive? && !@separator.nil?
        write(output)
        @record_count += 1
      end

      def write(text)
        return if text.nil?

        chunk = text.to_s
        return if chunk.empty?

        @sink.write(chunk)
        @bytes_written += chunk.bytesize
      end

      def parse_source(source, handler)
        case source
        when String
          @context.sax_parse(source, handler)
        when Enumerator
          @context.sax_parse_io(
            Moxml::Streaming::ChunkReader.new(source), handler
          )
        when IO, StringIO
          @context.sax_parse_io(source, handler)
        else
          raise ArgumentError,
                "source must be a String, IO/StringIO or lazy Enumerator " \
                "of XML chunks (got #{source.class})"
        end
      end

      def source_label(source)
        case source
        when String then :string
        when Enumerator then :enumerator
        when IO, StringIO then :io
        else source.class.name
        end
      end
    end
  end
end
