# frozen_string_literal: true

module Moxml
  module Catalog
    # Resolves XSD include/import/redefine/override schemaLocations and
    # XSLT xsl:include/xsl:import hrefs through a catalog resolver
    # (moxml#918). Engines resolve relative to the document path
    # themselves but accept no resolver callback; this composition
    # prepares sources the engines can consume:
    #
    # * XSD: the schema graph is resolved through the catalog and
    #   written to a private temporary directory with schemaLocation
    #   attributes rewritten to sibling file names (engines resolve
    #   relative paths; leptris does not accept absolute/file: paths).
    # * XSLT: included/imported stylesheet modules are fetched through
    #   the catalog and inlined in document order, preserving XSLT
    #   namespace bindings.
    class Composition
      XSD_NS = "http://www.w3.org/2001/XMLSchema"
      XSLT_NS = "http://www.w3.org/1999/XSL/Transform"
      XSD_REF_ELEMENTS = %w[include import redefine override].freeze
      XSLT_MODULE_ELEMENTS = %w[include import].freeze
      XSLT_ROOT_ELEMENTS = %w[stylesheet transform].freeze

      XsdPrepared = Struct.new(:root_paths, :root_sources, :root_locations,
                               keyword_init: true) do
        def root_path
          root_paths.first
        end

        def root_source
          root_sources.first
        end

        def root_location
          root_locations.first
        end
      end

      def initialize(resolver, context:)
        @resolver = resolver
        @context = context
      end

      # Yields an XsdPrepared for +inputs+ (paths or URIs), cleaning up
      # the temporary directory when the block returns.
      def with_prepared_xsd(inputs)
        require "tmpdir"
        require "fileutils"
        tmpdir = Dir.mktmpdir("moxml-catalog")
        begin
          prepared = prepare_xsd_in(tmpdir, Array(inputs))
          yield prepared
        ensure
          FileUtils.remove_entry(tmpdir)
        end
      end

      # Prepares one XSLT stylesheet source with include/import modules
      # resolved through the catalog and inlined. Returns the stylesheet
      # XML string to compile.
      def prepare_xslt(source, base_uri: nil)
        location = base_uri.nil? ? nil : URIUtils.normalize_location(base_uri)
        document = parse_xslt_source(source, location)
        root = document.root
        return source.to_s unless root && xslt_root?(root)

        process_xslt_document(document, location, [])
        document.to_xml(indent: 0)
      end

      private

      XsdNode = Struct.new(:location, :key, :content, :doc, :refs,
                           :filename, keyword_init: true)
      private_constant :XsdNode

      # -- XSD composition ----------------------------------------------

      def prepare_xsd_in(tmpdir, inputs)
        raise ArgumentError, "schema set needs at least one path" if inputs.empty?

        root_locations = inputs.map { |input| resolve_input_location(input) }
        nodes = build_xsd_graph(root_locations)
        assign_xsd_filenames(nodes)
        write_xsd_documents(tmpdir, nodes)

        lookup = nodes.to_h { |node| [node.key, node] }
        roots = root_locations.map do |location|
          lookup[URIUtils.canonical_location(location)]
        end

        XsdPrepared.new(
          root_paths: roots.map { |node| File.join(tmpdir, node.filename) },
          root_sources: roots.map(&:content),
          root_locations: root_locations,
        )
      end

      def resolve_input_location(input)
        str = input.to_s
        if URIUtils.has_scheme?(str)
          return @resolver.resolve_uri(str) || str
        end

        expanded = File.expand_path(str)
        if File.exist?(expanded)
          file_uri = URIUtils.path_to_file_uri(expanded)
          return @resolver.resolve_uri(file_uri) || file_uri
        end

        mapped = @resolver.resolve_uri(str)
        return mapped if mapped

        URIUtils.path_to_file_uri(expanded)
      end

      def build_xsd_graph(root_locations)
        nodes = []
        seen = {}
        queue = root_locations.dup
        until queue.empty?
          location = queue.shift
          key = URIUtils.canonical_location(location)
          next if seen.key?(key)

          seen[key] = true
          content = read_xsd_resource(location)
          doc = parse_xsd_document(content, location)
          node = XsdNode.new(
            location: location,
            key: key,
            content: content,
            doc: doc,
            refs: [],
            filename: nil,
          )
          nodes << node
          queue.concat(collect_xsd_refs(node))
        end
        nodes
      end

      def read_xsd_resource(location)
        @resolver.read(location)
      rescue CatalogError => e
        raise CatalogError.new(
          "cannot read schema #{location}: #{e.message}",
          uri: location, reason: e.reason || :resource_error,
        )
      end

      def parse_xsd_document(content, location)
        @context.parse(content, base_uri: location)
      rescue StandardError => e
        raise CatalogError.new(
          "cannot parse schema #{location}: #{e.message}",
          uri: location, reason: :resource_error,
        )
      end

      def collect_xsd_refs(node)
        root = node.doc.root
        return [] unless root && xsd_root?(root)

        targets = []
        traverse_elements(root) do |element|
          next unless element.namespace_uri == XSD_NS
          next unless XSD_REF_ELEMENTS.include?(element.name)

          raw = element["schemaLocation"]
          next if raw.nil? || raw.strip.empty?

          raw = raw.strip
          base = URIUtils.base_uri_for(element, node.location)
          absolute = URIUtils.resolve(raw, base)
          resolved = @resolver.resolve_uri(raw, base_uri: base) ||
            @resolver.resolve_uri(absolute) ||
            absolute
          resolved = resolved.to_s
          unless URIUtils.has_scheme?(resolved)
            resolved = URIUtils.path_to_file_uri(File.expand_path(resolved))
          end
          node.refs << { element: element, raw: raw, location: resolved }
          targets << resolved
        end
        targets
      end

      def assign_xsd_filenames(nodes)
        nodes.each_with_index do |node, index|
          basename = begin
            URIUtils.file_uri_to_path(node.location) ||
              node.location.to_s
          rescue StandardError
            node.location.to_s
          end
          basename = File.basename(basename.to_s)
          basename = "schema.xsd" if basename.empty?
          safe = basename.gsub(Moxml::RactorLocal.regexp(/[^A-Za-z0-9._-]/), "_")
          node.filename = "#{index}_#{safe}"
        end
        @xsd_filenames = nodes.to_h { |node| [node.key, node.filename] }
      end

      def write_xsd_documents(tmpdir, nodes)
        nodes.each do |node|
          rewritten = if node.refs.empty?
                        node.content
                      else
                        node.refs.each do |ref|
                          target_key =
                            URIUtils.canonical_location(ref[:location])
                          ref[:element]["schemaLocation"] =
                            @xsd_filenames.fetch(target_key)
                        end
                        node.doc.to_xml(indent: 0)
                      end
          File.write(File.join(tmpdir, node.filename), rewritten)
        end
      end

      def xsd_root?(root)
        root.namespace_uri == XSD_NS && root.name == "schema"
      end

      # -- XSLT composition ---------------------------------------------

      def parse_xslt_source(source, location)
        str = source.to_s
        options = location ? { base_uri: location } : {}
        @context.parse(str, options)
      rescue StandardError => e
        raise Moxml::XsltError, "cannot parse stylesheet: #{e.message}"
      end

      def process_xslt_document(document, doc_location, stack)
        root = document.root
        return unless root && xslt_root?(root)

        includes = root.children.select do |child|
          child.is_a?(Moxml::Element) && xslt_module_element?(child)
        end
        includes.each do |include_element|
          process_xslt_module(include_element, doc_location, stack)
        end
      end

      def process_xslt_module(include_element, doc_location, stack)
        href = include_element["href"].to_s
        if href.empty?
          raise Moxml::XsltError, "xsl:include/import without href"
        end

        include_base = URIUtils.base_uri_for(include_element, doc_location)
        absolute = URIUtils.resolve(href, include_base)
        resolved = (@resolver.resolve_uri(href, base_uri: include_base) ||
                    @resolver.resolve_uri(absolute) ||
                    absolute).to_s
        unless URIUtils.has_scheme?(resolved)
          resolved = URIUtils.path_to_file_uri(File.expand_path(resolved))
        end
        key = URIUtils.canonical_location(resolved)
        if stack.include?(key)
          raise Moxml::XsltError, "stylesheet inclusion loop: #{href}"
        end

        content = read_xslt_module(resolved, href)
        included_doc = parse_included_stylesheet(content, resolved)
        process_xslt_document(included_doc, resolved, stack + [key])

        included_root = included_doc.root
        unless included_root && xslt_root?(included_root)
          raise Moxml::XsltError,
                "included stylesheet #{href.inspect} is not an xsl:stylesheet"
        end

        copies = included_root.children.filter_map do |child|
          next unless child.is_a?(Moxml::Element)

          markup = Moxml::NamespaceFixup.markup(child, all: true)
          @context.parse_fragment(markup).first
        end
        copies.each { |copy| include_element.add_previous_sibling(copy) }
        include_element.remove
      end

      def read_xslt_module(location, href)
        @resolver.read(location)
      rescue CatalogError => e
        raise Moxml::XsltError,
              "cannot resolve stylesheet module #{href.inspect}: #{e.message}"
      end

      def parse_included_stylesheet(content, location)
        @context.parse(content, base_uri: location)
      rescue StandardError => e
        raise Moxml::XsltError,
              "cannot parse included stylesheet #{location}: #{e.message}"
      end

      def xslt_root?(root)
        root.namespace_uri == XSLT_NS &&
          XSLT_ROOT_ELEMENTS.include?(root.name)
      end

      def xslt_module_element?(element)
        element.namespace_uri == XSLT_NS &&
          XSLT_MODULE_ELEMENTS.include?(element.name)
      end

      def traverse_elements(node, &block)
        node.children.each do |child|
          next unless child.is_a?(Moxml::Element)

          yield child
          traverse_elements(child, &block)
        end
      end
    end
  end
end
