# frozen_string_literal: true

module Moxml
  # Serializes a node for movement into another document while
  # preserving its in-scope namespace bindings (XInclude 1.0 §4.5.4
  # namespace fixup, and the same need when inlining XSLT stylesheet
  # modules). A subtree's own namespace declarations travel with the
  # serialization; declarations inherited from ancestors in the source
  # document are carried on the subtree's top element so inclusion into
  # a host tree with different bindings keeps every qualified name
  # resolving to the same namespace URI.
  module NamespaceFixup
    RESERVED_PREFIXES = %w[xml xmlns].freeze
    QUOTE_CHARS = ['"', "'"].freeze
    private_constant :RESERVED_PREFIXES, :QUOTE_CHARS

    module_function

    # Serialized markup for +node+ (element, comment or PI) with the
    # namespace declarations its subtree needs. +parent+ is the host
    # element the copy will be placed under, when known: a copy in no
    # default namespace gains an explicit `xmlns=""` when the host
    # parent binds a default namespace.
    def markup(node, parent: nil, all: false)
      serialized = node.to_xml(no_declaration: true)
      return serialized unless node.respond_to?(:element?) && node.element?

      bindings = in_scope_bindings(node)
      selected = all ? bindings.dup : needed_bindings(node, bindings)
      if parent
        host_default = default_binding(parent)
        element_default = bindings[""] || ""
        if element_default == host_default
          selected.delete("")
        else
          selected[""] = element_default
        end
      end
      declared = declared_prefixes(node)
      additions = selected.reject do |prefix, uri|
        next true if declared.include?(prefix)
        next true if RESERVED_PREFIXES.include?(prefix)
        next true if !prefix.empty? && (uri.nil? || uri.empty?)

        false
      end
      return serialized if additions.empty?

      inject_declarations(serialized, additions)
    end

    # Parses a namespace-fixup copy of +node+ into +context+ (a
    # Moxml::Context) and returns the node.
    def copy(node, context, parent: nil, all: false)
      serialized = markup(node, parent: parent, all: all)
      nodes = context.parse_fragment(serialized)
      nodes.find { |candidate| candidate.is_a?(Moxml::Element) } || nodes.first
    end

    # Namespace bindings the subtree actually uses: the default
    # binding when present, plus every prefix carried by an element or
    # attribute QName in the subtree.
    def needed_bindings(node, in_scope)
      selected = {}
      selected[""] = in_scope[""] if in_scope[""] && !in_scope[""].empty?
      stack = [node]
      until stack.empty?
        element = stack.pop
        next unless element.is_a?(Moxml::Element)

        prefix = element.namespace_prefix
        if prefix && !prefix.empty? && element.namespace_uri &&
            in_scope.key?(prefix)
          selected[prefix] = in_scope[prefix]
        end
        element.attributes.each do |attribute|
          namespace = attribute.namespace
          next unless namespace

          attr_prefix = namespace.prefix.to_s
          next if attr_prefix.empty? || attr_prefix == "xml" ||
            attr_prefix == "xmlns"

          if in_scope.key?(attr_prefix)
            selected[attr_prefix] = in_scope[attr_prefix]
          end
        end
        element.children.each do |child|
          stack << child if child.is_a?(Moxml::Element)
        end
      end
      selected
    end

    def in_scope_bindings(element)
      out = {}
      element.in_scope_namespaces.each do |namespace|
        prefix = namespace.prefix.to_s
        next if RESERVED_PREFIXES.include?(prefix)

        out[prefix] = namespace.href.to_s
      end
      out
    end

    def declared_prefixes(element)
      element.declared_namespaces.map { |prefix, _| prefix.to_s }
    end

    def default_binding(element)
      element.in_scope_namespaces.each do |namespace|
        prefix = namespace.prefix.to_s
        return namespace.href.to_s if prefix.empty?
      end
      ""
    end

    def inject_declarations(markup, bindings)
      insert_at = start_tag_end(markup)
      return markup unless insert_at

      declarations = bindings.sort_by { |prefix, _| prefix }
        .map do |prefix, uri|
          escaped = Catalog::URIUtils.escape_attr(uri)
          if prefix.empty?
            %( xmlns="#{escaped}")
          else
            %( xmlns:#{prefix}="#{escaped}")
          end
        end.join
      self_closing = insert_at.positive? && markup[insert_at - 1] == "/"
      position = self_closing ? insert_at - 1 : insert_at
      "#{markup[0...position]}#{declarations}#{markup[position..]}"
    end

    # Index of the closing '>' of the first start tag.
    def start_tag_end(markup)
      index = markup.index("<")
      return nil if index.nil? || markup[index + 1] == "!"

      pos = index + 1
      quote = nil
      length = markup.length
      while pos < length
        char = markup[pos]
        if quote
          quote = nil if char == quote
        elsif QUOTE_CHARS.include?(char)
          quote = char
        elsif char == ">"
          return pos
        end
        pos += 1
      end
      nil
    end
  end
end
