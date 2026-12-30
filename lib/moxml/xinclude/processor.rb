# frozen_string_literal: true

module Moxml
  module XInclude
    # XInclude 1.0 processor (moxml#918). Works purely against the
    # Moxml facade so every adapter gets identical inclusion semantics.
    #
    # Processing:
    # * xi:include with href (default: the containing document) and
    #   parse="xml" (default) or parse="text"
    # * xi:fallback used on resource errors (missing/unreadable
    #   resources, parse errors, XPointer evaluation failures)
    # * xml:base fixup: top-level included elements carry an xml:base
    #   equivalent to their acquired base URI when it differs from the
    #   include parent's base URI
    # * namespace fixup: in-scope namespace bindings travel with the
    #   included elements
    # * inclusion-loop detection over (include location, xpointer)
    #   pairs in the inclusion chain (fatal error)
    # * xpointer: element(), xpointer()/xpath() subsets and full
    #   XPointer xmlns() parts
    # * accept / accept-language are ignored (content negotiation hints)
    #
    # Catalog resolution: when a Moxml::Catalog::Resolver is supplied,
    # xi:include hrefs are mapped through resolve_uri and resources are
    # read through the resolver's local-file / no_network policy.
    class Processor
      XI_NS = "http://www.w3.org/2001/XInclude"
      XML_NS = "http://www.w3.org/XML/1998/namespace"
      SOURCE_KEY = "@moxml:xinclude:source"
      MAX_INCLUDE_DEPTH = 128

      # Internal resource failure: catches fallback behavior.
      class ResourceFailure < StandardError; end
      private_constant :SOURCE_KEY, :ResourceFailure

      def initialize(resolver: nil, base_uri: nil, no_network: true,
                     context: nil)
        @resolver = resolver
        @declared_base = base_uri
        @no_network = no_network
        @context = context
        @chain = []
        @include_depth = 0
      end

      def process(document)
        @document = document
        @context ||= document.context
        @base_uri = URIUtils.normalize_location(@declared_base || document.base_uri)
        @io_resolver = @resolver || Catalog::Resolver.new(
          catalogs: [],
          no_network: @no_network,
          allow_local_files: true,
          env: false,
        )
        prepare_source_snapshot
        process_children(document)
        document
      end

      private

      def prepare_source_snapshot
        return unless source_reference_needed?

        @source_text = @document.to_xml
        @source_snapshot = @context.parse(@source_text,
                                          base_uri: @base_uri)
      rescue StandardError
        @source_text = nil
        @source_snapshot = nil
      end

      def source_reference_needed?
        stack = [@document]
        until stack.empty?
          node = stack.pop
          next unless node.respond_to?(:children)

          node.children.each do |child|
            next unless child.is_a?(Moxml::Element)

            if xi_element?(child, "include")
              href = child["href"]
              return true if href.nil? || href.to_s.empty?
            end
            stack << child
          end
        end
        false
      end

      def source_key
        @base_uri ? URIUtils.canonical_location(@base_uri) : SOURCE_KEY
      end

      def source_snapshot
        @source_snapshot ||= begin
          @source_text ||= @document.to_xml
          @context.parse(@source_text, base_uri: @base_uri)
        end
      end

      def source_text
        @source_text ||= begin
          @source_snapshot ||= source_snapshot
          @document.to_xml
        end
      end

      def process_children(parent)
        parent.children.to_a.each do |node|
          next unless node.is_a?(Moxml::Element)

          if xi_element?(node, "include")
            process_include(node, parent)
          elsif xi_element?(node, "fallback")
            raise XIncludeError.new(
              "xi:fallback is not a child of xi:include",
              reason: :malformed_include,
            )
          else
            process_children(node)
          end
        end
      end

      def process_include(node, parent)
        @include_depth += 1
        if @include_depth > MAX_INCLUDE_DEPTH
          raise XIncludeError.new(
            "XInclude nesting limit exceeded (depth #{MAX_INCLUDE_DEPTH})",
            reason: :fatal_error, href: node["href"],
          )
        end

        fallback = fallback_child(node)
        href = node["href"]
        parse_mode = parse_mode_of(node)
        xpointer = node["xpointer"]
        validate_include!(parse_mode, xpointer, href, node)

        include_base = URIUtils.base_uri_for(node, @base_uri)

        key, location = include_identity(href, parse_mode, xpointer,
                                         include_base)
        if key && @chain.include?(key)
          detail = xpointer ? " (#{xpointer})" : ""
          raise XIncludeError.new(
            "inclusion loop detected for #{href.inspect}#{detail}",
            reason: :inclusion_loop, href: href,
          )
        end

        @chain.push(key) if key
        begin
          items = begin
            acquire_items(node, parent, href, parse_mode, xpointer,
                          location)
          rescue ResourceFailure => e
            @chain.pop if key
            key = nil
            if fallback.nil?
              raise XIncludeError.new(
                "XInclude failed for #{href.inspect}: #{e.message}",
                reason: :resource_error, href: href,
              )
            end
            fallback.children.to_a
          end

          insert_and_process(node, parent, items)
        ensure
          @chain.pop if key
        end
      ensure
        @include_depth -= 1
      end

      def include_identity(href, parse_mode, xpointer, include_base)
        return [nil, nil] if parse_mode == "text"

        if href.nil? || href.to_s.empty?
          [[source_key, xpointer.to_s], nil]
        else
          location = resolve_location(href, include_base)
          [[URIUtils.canonical_location(location), xpointer.to_s], location]
        end
      end

      def acquire_items(node, parent, href, parse_mode, xpointer, location)
        include_base = URIUtils.base_uri_for(node, @base_uri)
        if parse_mode == "text"
          text = acquire_text(node, href, include_base)
          return [@document.create_text(text)]
        end

        host_parent = parent.is_a?(Moxml::Element) ? parent : nil
        parent_base = parent_base_uri(parent)

        if href.nil? || href.to_s.empty?
          if xpointer.nil? || xpointer.empty?
            raise ResourceFailure,
                  "xi:include without href or xpointer has no content"
          end
          return select_items(source_snapshot, xpointer, @base_uri,
                              parent_base, host_parent)
        end

        location ||= resolve_location(href, include_base)
        content = read_resource(location)
        acquired = parse_acquired(content, location)
        process_children(acquired)
        select_items(acquired, xpointer, location, parent_base, host_parent)
      end

      def acquire_text(node, href, include_base)
        raw = if href.nil? || href.to_s.empty?
                source_text
              else
                location = resolve_location(href, include_base)
                read_resource(location)
              end
        decode_text(raw, node["encoding"])
      end

      def decode_text(raw, encoding_attr)
        str = raw.to_s
        if encoding_attr && !encoding_attr.empty?
          encoding = begin
            Encoding.find(encoding_attr)
          rescue ArgumentError
            raise XIncludeError.new(
              "unknown encoding #{encoding_attr.inspect} on xi:include",
              reason: :fatal_error,
            )
          end
          bytes = str.dup.force_encoding(encoding)
          unless bytes.valid_encoding?
            raise XIncludeError.new(
              "text resource is not valid #{encoding_attr}",
              reason: :fatal_error,
            )
          end
          str = bytes.encode(Encoding::UTF_8)
        else
          bytes = str.dup.force_encoding(Encoding::UTF_8)
          unless bytes.valid_encoding?
            raise XIncludeError.new(
              "text resource is not valid UTF-8; declare encoding on " \
              "xi:include",
              reason: :fatal_error,
            )
          end
          str = bytes
        end
        str.delete_prefix("\uFEFF")
      end

      def select_items(acquired, xpointer, acquired_base, parent_base,
                       host_parent)
        nodes = if xpointer.nil? || xpointer.empty?
                  acquired.children.to_a
                else
                  evaluate_xpointer(acquired, xpointer)
                end
        if !xpointer.nil? && !xpointer.empty? && nodes.empty?
          raise ResourceFailure,
                "XPointer #{xpointer.inspect} matched nothing"
        end

        nodes.map do |selected|
          if selected.is_a?(Moxml::Attribute) ||
              selected.is_a?(Moxml::Namespace)
            raise XIncludeError.new(
              "XPointer selected an attribute or namespace node",
              reason: :fatal_error,
            )
          end
          effective_base = if selected.is_a?(Moxml::Element)
                             URIUtils.base_uri_for(selected, acquired_base)
                           end
          prepare_item(selected, effective_base, parent_base, host_parent)
        end
      end

      def evaluate_xpointer(acquired, xpointer)
        XPointer.new(acquired).evaluate(xpointer)
      rescue XPointer::Error => e
        raise ResourceFailure, e.message
      end

      def prepare_item(selected, effective_base, parent_base, host_parent)
        case selected
        when Moxml::Element
          copy = NamespaceFixup.copy(selected, @context, parent: host_parent)
          apply_base_fixup(copy, effective_base, parent_base)
          copy
        when Moxml::Text, Moxml::Cdata
          @document.create_text(selected.text.to_s)
        when Moxml::Comment
          @document.create_comment(selected.text.to_s)
        when Moxml::ProcessingInstruction
          @document.create_processing_instruction(
            selected.target.to_s, selected.content.to_s
          )
        else
          raise XIncludeError.new(
            "cannot include node of type #{selected.node_type}",
            reason: :fatal_error,
          )
        end
      end

      def apply_base_fixup(copy, effective_base, parent_base)
        return unless effective_base

        if parent_base.nil?
          copy["xml:base"] = effective_base
          return
        end

        if URIUtils.same_location?(effective_base, parent_base)
          copy.remove_attribute("xml:base") if copy["xml:base"]
          return
        end

        target = URIUtils.normalize_location(effective_base)
        parent = URIUtils.normalize_location(parent_base)
        copy["xml:base"] = URIUtils.relative_reference(target, parent)
      end

      def insert_and_process(node, parent, items)
        inserted = insert_items(node, parent, items)
        process_inserted(inserted, parent)
        inserted
      end

      def insert_items(node, parent, items)
        items = items.compact
        if parent.is_a?(Moxml::Document)
          elements = items.grep(Moxml::Element)
          if elements.size != 1 ||
              items.any? { |item| item.is_a?(Moxml::Text) || item.is_a?(Moxml::Cdata) }
            raise XIncludeError.new(
              "document-level xi:include must produce exactly one element",
              reason: :fatal_error,
            )
          end
          replacement = elements.first
          extras = items.reject { |item| item.equal?(replacement) }
          replacement.remove if replacement.parent
          parent.root = replacement
          extras.each { |item| parent.add_child(item) }
        else
          items.each { |item| node.add_previous_sibling(item) }
          node.remove
        end
        items
      end

      def process_inserted(items, parent)
        items.each do |item|
          next unless item.is_a?(Moxml::Element)

          if xi_element?(item, "include")
            process_include(item, parent)
          elsif xi_element?(item, "fallback")
            raise XIncludeError.new(
              "xi:fallback is not a child of xi:include",
              reason: :malformed_include,
            )
          else
            process_children(item)
          end
        end
      end

      def fallback_child(node)
        fallbacks = node.children.select do |child|
          child.is_a?(Moxml::Element) && xi_element?(child, "fallback")
        end
        if fallbacks.size > 1
          raise XIncludeError.new(
            "xi:include must not contain more than one xi:fallback",
            reason: :malformed_include, href: node["href"],
          )
        end
        fallbacks.first
      end

      def parse_mode_of(node)
        raw = node["parse"]
        raw.nil? ? "xml" : raw.to_s
      end

      def validate_include!(parse_mode, xpointer, _href, node)
        unless %w[xml text].include?(parse_mode)
          raise XIncludeError.new(
            "invalid parse attribute #{parse_mode.inspect} on xi:include",
            reason: :malformed_include, href: node["href"],
          )
        end
        return unless parse_mode == "text" && xpointer

        raise XIncludeError.new(
          "xpointer must not be present when parse=\"text\"",
          reason: :malformed_include, href: node["href"],
        )
      end

      def xi_element?(node, local = nil)
        return false unless node.is_a?(Moxml::Element)
        return false unless node.namespace_uri == XI_NS

        local.nil? || node.name == local
      end

      def parent_base_uri(parent)
        if parent.is_a?(Moxml::Element)
          URIUtils.base_uri_for(parent, @base_uri)
        else
          @base_uri
        end
      end

      def resolve_location(href, base)
        ref = href.to_s
        absolute = URIUtils.resolve(ref, base)
        location = if @resolver
                     @resolver.resolve_uri(ref, base_uri: base) ||
                       (@resolver.resolve_uri(absolute) if absolute) ||
                       absolute
                   else
                     absolute
                   end.to_s
        return location if URIUtils.has_scheme?(location)

        URIUtils.path_to_file_uri(File.expand_path(location))
      end

      def read_resource(location)
        reader = @resolver || @io_resolver
        reader.read(location)
      rescue Moxml::CatalogError => e
        raise ResourceFailure, e.message
      end

      def parse_acquired(content, location)
        @context.parse(content, base_uri: location)
      rescue StandardError => e
        raise ResourceFailure,
              "cannot parse included resource #{location}: #{e.message}"
      end
    end
  end
end
