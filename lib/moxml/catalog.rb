# frozen_string_literal: true

module Moxml
  # OASIS XML Catalogs 1.1 resolution (moxml#918): a pure-Ruby catalog
  # resolver shared by external DTD/entity resolution, XInclude, and
  # the XSD/XSLT include/import faces.
  #
  #   catalog = Moxml::Catalog::Resolver.new(
  #     catalogs: ["catalog.xml"],  # nil => XML_CATALOG_FILES
  #     prefer: :public,            # :public (default) or :system
  #     no_network: true,           # default: http(s) refused
  #     allow_local_files: true,    # default: file: URIs readable
  #   )
  #   catalog.resolve_system("http://example.com/doc.dtd")
  #   catalog.resolve_public("-//OASIS//DTD DocBook XML V4.1.2//EN")
  #   catalog.resolve_uri("http://example.com/schema.xsd")
  #   catalog.read("file:///tmp/doc.dtd")
  #
  # The resolver is also accepted as a parse option:
  #
  #   ctx.parse(xml, catalog: catalog)              # external DTD/entities
  #   ctx.parse(xml, xinclude: true, catalog: catalog)
  #   ctx.xsd_file("schema.xsd", catalog: catalog)
  #   ctx.xslt_file("style.xsl", catalog: catalog)
  module Catalog
    autoload :URIUtils, "moxml/catalog/uri_utils"
    autoload :Entry, "moxml/catalog/document"
    autoload :Document, "moxml/catalog/document"
    autoload :Cache, "moxml/catalog/cache"
    autoload :Resolver, "moxml/catalog/resolver"
    autoload :Preprocessor, "moxml/catalog/preprocessor"
    autoload :Composition, "moxml/catalog/composition"

    class << self
      # Builds a resolver. `catalogs` nil reads XML_CATALOG_FILES.
      def resolver(catalogs: nil, **options)
        Resolver.new(catalogs: catalogs, **options)
      end

      # A resolver over the XML_CATALOG_FILES environment variable.
      def from_env(**options)
        Resolver.new(env: true, **options)
      end

      # A resolver over the current XML_CATALOG_FILES environment
      # variable (read fresh on each call).
      def default(**options)
        Resolver.new(env: true, **options)
      end

      # Coerces the `catalog:` option accepted by the facade into a
      # Resolver: a Resolver passes through; a path/URI (or array of
      # them) becomes a catalog list; a Hash is Resolver keyword
      # arguments; nil stays nil.
      def resolve(option)
        case option
        when nil then nil
        when true, :env then Resolver.new(env: true)
        when Resolver then option
        when Hash
          Resolver.new(**option.each_with_object({}) do |(key, value), out|
            out[key.respond_to?(:to_sym) ? key.to_sym : key] = value
          end)
        when Array then Resolver.new(catalogs: option)
        else
          if option.respond_to?(:to_path) || option.respond_to?(:to_str)
            Resolver.new(catalogs: [option])
          else
            raise ArgumentError,
                  "catalog option must be a Moxml::Catalog::Resolver, a " \
                  "path/URI, an Array of them or a Hash (got " \
                  "#{option.class})"
          end
        end
      end
    end
  end
end
