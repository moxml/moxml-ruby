# frozen_string_literal: true

module Moxml
  module XSLT
    # Typed placeholder for schema-aware XSLT (XSLT 2.0/3.0 with
    # schema-validated typing).
    #
    # Neither the pure-Ruby XSLT lane nor the native adapter engines
    # expose a schema-aware processor; every constructor raises
    # Moxml::XsltError naming the unsupported capability instead of
    # simulating a transform. Tracked by leptris/leptris#2692 and
    # moxml/moxml-ruby#1006.
    #
    # Contract once the engine lands schema-aware XSLT: #compile takes
    # an XSD schema plus a stylesheet and returns a handle serving the
    # same operations as Moxml::XSLT::Stylesheet (apply to document /
    # string, params, extension functions, record-window streaming),
    # with typed validation errors; Moxml::XSLT.capabilities[:schema_aware]
    # flips to true only when that API is present and tested.
    class SchemaAwareStylesheet
      def self.compile(_schema, _stylesheet)
        raise Moxml::XsltError,
              "schema-aware XSLT is not supported by the current Ruby XSLT " \
              "lanes (Moxml::XSLT.capabilities[:schema_aware] is false)"
      end
    end
  end
end
