# frozen_string_literal: true

module Moxml
  module XSLT
    # Schema-aware XSLT (XSLT 2.0/3.0 with schema-validated typing).
    #
    # An adapter whose XSLT engine publishes schema-aware compilation
    # (currently the :native adapter over moxml-rs) compiles the
    # stylesheet and returns a {Moxml::XSLT::Stylesheet} over the engine
    # handle: it serves the same transform operations plus
    # {Moxml::XSLT::Stylesheet#validate_source}. Adapters without a
    # schema-aware engine raise Moxml::XsltError naming the unsupported
    # capability instead of simulating a transform.
    class SchemaAwareStylesheet
      # Compile a schema-aware stylesheet from an XSD schema and a
      # stylesheet source.
      #
      # @param schema [String] XSD schema source
      # @param stylesheet [String] stylesheet XML source
      # @param context [Moxml::Context, nil] context selecting the
      #   adapter engine
      # @param adapter [Symbol, String, nil] adapter when no context is
      #   given
      # @return [Moxml::XSLT::Stylesheet]
      def self.compile(schema, stylesheet, context: nil, adapter: nil, # rubocop:disable Metrics/ParameterLists -- public compile option surface
                       base_uri: nil, xsd11: false, resolver: nil,
                       catalog: nil)
        ctx = context
        ctx ||= Moxml.new(adapter) if adapter
        adapter_class = ctx&.config&.adapter
        if adapter_class&.xslt_schema_aware_supported?
          handle = adapter_class.xslt_compile_schema_aware(
            schema, stylesheet,
            base_uri: base_uri, xsd11: xsd11, resolver: resolver,
            catalog: catalog
          )
          return Moxml::XSLT::Stylesheet.new(handle, ctx)
        end

        raise Moxml::XsltError,
              "schema-aware XSLT is not supported by the current Ruby XSLT " \
              "lanes (Moxml::XSLT.capabilities[:schema_aware] is false)"
      end
    end
  end
end
