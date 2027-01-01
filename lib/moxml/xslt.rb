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

    SUPPORTED_ADAPTERS = %i[nokogiri leptris].freeze

    class << self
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
      # @return [Stylesheet]
      def compile(stylesheet, context: nil, base_uri: nil, resolver: nil)
        compiled = XSLT2::Compiler.new(
          context: context, base_uri: base_uri, resolver: resolver,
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
      # @param prolog [String, nil] output written before the first record
      # @param epilog [String, nil] output written after the last record
      # @param separator [String, nil] output written between records
      # @param max_record_bytes [Integer, nil] per-record memory bound
      # @param omit_xml_declaration [Boolean] strip each record's XML
      #   declaration so concatenated output stays well-formed (default true)
      # @return [Moxml::XSLT::RecordStreamer::Result]
      def stream_records(stylesheet, source, sink:, record:, context: nil,
                         adapter: nil, params: {}, prolog: nil, epilog: nil,
                         separator: nil, max_record_bytes: nil,
                         omit_xml_declaration: true) # rubocop:disable Metrics/ParameterLists -- the record-streaming option surface
        ctx = context
        sheet = if stylesheet.is_a?(Stylesheet)
                  stylesheet
                else
                  compile(stylesheet, context: ctx)
                end
        ctx ||= sheet.context
        ctx ||= Moxml.new(adapter)
        RecordStreamer.new(
          stylesheet: sheet,
          context: ctx,
          record: record,
          sink: sink,
          params: params,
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
