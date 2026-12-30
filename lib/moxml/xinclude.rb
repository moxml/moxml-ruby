# frozen_string_literal: true

module Moxml
  # XInclude 1.0 processing (moxml#918).
  #
  #   doc = ctx.parse(xml, xinclude: true)
  #   doc = ctx.parse(xml, xinclude: true, catalog: catalog_resolver)
  #   Moxml::XInclude.process(doc, resolver: catalog_resolver)
  #
  # xi:include is never processed unless requested: the parse option
  # `xinclude: true`, `Context#xinclude`, or `Moxml::XInclude.process`
  # are the opt-ins. Under the untrusted-document profile
  # (`policy: :untrusted`) XInclude stays inert and an xi:include
  # element remains an element with its href unread.
  #
  # Supported: href, parse="xml"|"text", encoding, xpointer
  # (element(), xpointer()/xpath() and full XPointer xmlns() parts),
  # xi:fallback, xml:base fixup, namespace fixup and inclusion-loop
  # detection. accept / accept-language are content-negotiation hints
  # and are ignored.
  module XInclude
    URIUtils = Catalog::URIUtils
    autoload :Processor, "moxml/xinclude/processor"
    autoload :XPointer, "moxml/xinclude/xpointer"

    # Processes +document+ (a Moxml::Document) in place and returns it.
    #
    # @param document [Moxml::Document]
    # @param resolver [Moxml::Catalog::Resolver, String, Array, Hash, nil]
    #   optional catalog resolver for href resolution and resource reads
    # @param base_uri [String, nil] document base URI; defaults to the
    #   document's own base_uri
    # @param no_network [Boolean] refuse remote hrefs unless false
    #   (default true)
    # @raise [Moxml::XIncludeError] on fatal errors (inclusion loops,
    #   malformed xi:include/xi:fallback, unhandled resource errors)
    def self.process(document, resolver: nil, base_uri: nil,
                     no_network: true, context: nil)
      unless document.is_a?(Moxml::Document)
        raise ArgumentError,
              "XInclude.process expects a Moxml::Document (got " \
              "#{document.class})"
      end
      catalog_resolver = resolver ? Catalog.resolve(resolver) : nil
      Processor.new(
        resolver: catalog_resolver,
        base_uri: base_uri,
        no_network: no_network,
        context: context,
      ).process(document)
    end
  end
end
