# frozen_string_literal: true

module Moxml
  module XSLT2
    # The XSLT 2.0/3.0 result tree: lightweight, adapter-independent
    # nodes produced by sequence constructors. Serialization happens
    # in {Serializer}; temporary trees handed to the XPath engine are
    # converted to Moxml documents at the boundary.
    module Result
      RESERVED_PREFIXES = %w[xml xmlns].freeze

      class Node
        attr_accessor :parent

        def children
          []
        end

        def deep_copy
          raise NotImplementedError
        end
      end

      class DocumentNode < Node
        attr_reader :children
        attr_accessor :base_uri

        def initialize(children = [], base_uri: nil)
          super()
          @children = []
          @base_uri = base_uri
          children.each { |child| add_child(child) }
        end

        def add_child(node)
          node.parent = self
          @children << node
          node
        end

        def add_text(text)
          text = text.to_s
          return if text.empty?

          last = @children.last
          if last.is_a?(TextNode)
            last.value = "#{last.value}#{text}"
          else
            add_child(TextNode.new(text))
          end
        end

        def deep_copy
          DocumentNode.new(@children.map(&:deep_copy), base_uri: @base_uri)
        end

        def string_value
          @children.sum do |child|
            if child.is_a?(CommentNode) ||
                child.is_a?(ProcessingInstructionNode)
              ""
            else
              child.string_value
            end
          end
        end
      end

      class ElementNode < Node
        attr_reader :name, :prefix, :namespace_uri, :attributes, :namespace_declarations, :children

        def initialize(name, prefix: nil, namespace_uri: nil,
                       namespace_declarations: {})
          super()
          @name = name
          @prefix = normalize_prefix(prefix)
          @namespace_uri = normalize_uri(namespace_uri)
          @namespace_declarations = namespace_declarations || {}
          @attributes = []
          @children = []
        end

        def add_child(node)
          node.parent = self
          @children << node
          node
        end

        def add_text(text)
          text = text.to_s
          return if text.empty?

          last = @children.last
          if last.is_a?(TextNode)
            last.value = "#{last.value}#{text}"
          else
            add_child(TextNode.new(text))
          end
        end

        def add_attribute(attribute)
          attributes.reject! do |existing|
            existing.expanded_name == attribute.expanded_name
          end
          attribute.parent = self
          @attributes << attribute
          attribute
        end

        def add_namespace_declaration(prefix, uri)
          @namespace_declarations[normalize_prefix(prefix).to_s] = uri.to_s
        end

        def expanded_name
          [@namespace_uri.to_s, @name]
        end

        def qualified_name
          @prefix ? "#{@prefix}:#{@name}" : @name
        end

        def string_value
          @children.sum do |child|
            if child.is_a?(CommentNode) ||
                child.is_a?(ProcessingInstructionNode)
              ""
            else
              child.string_value
            end
          end
        end

        def deep_copy
          copy = ElementNode.new(@name, prefix: @prefix,
                                        namespace_uri: @namespace_uri,
                                        namespace_declarations:
                                          @namespace_declarations.dup)
          @attributes.each { |attribute| copy.add_attribute(attribute.deep_copy) }
          @children.each { |child| copy.add_child(child.deep_copy) }
          copy
        end

        private

        def normalize_prefix(prefix)
          prefix.nil? || prefix.to_s.empty? ? nil : prefix.to_s
        end

        def normalize_uri(uri)
          uri.nil? || uri.to_s.empty? ? nil : uri.to_s
        end
      end

      class AttributeNode < Node
        attr_reader :name, :prefix, :namespace_uri
        attr_accessor :value

        def initialize(name, value, prefix: nil, namespace_uri: nil)
          super()
          @name = name
          @value = value.to_s
          @prefix = prefix.nil? || prefix.to_s.empty? ? nil : prefix.to_s
          @namespace_uri =
            namespace_uri.nil? || namespace_uri.to_s.empty? ? nil : namespace_uri.to_s
        end

        def expanded_name
          [@namespace_uri.to_s, @name]
        end

        def qualified_name
          @prefix ? "#{@prefix}:#{@name}" : @name
        end

        def deep_copy
          AttributeNode.new(@name, @value, prefix: @prefix,
                                           namespace_uri: @namespace_uri)
        end
      end

      class NamespaceNode < Node
        attr_reader :prefix, :uri

        def initialize(prefix, uri)
          super()
          @prefix = prefix.to_s
          @uri = uri.to_s
        end

        def deep_copy
          NamespaceNode.new(@prefix, @uri)
        end
      end

      class TextNode < Node
        attr_accessor :value

        def initialize(value)
          super()
          @value = value.to_s
        end

        def string_value
          @value
        end

        def deep_copy
          TextNode.new(@value)
        end
      end

      class CommentNode < Node
        attr_accessor :value

        def initialize(value)
          super()
          @value = value.to_s
        end

        def string_value
          @value
        end

        def deep_copy
          CommentNode.new(@value)
        end
      end

      class ProcessingInstructionNode < Node
        attr_accessor :target, :content

        def initialize(target, content = "")
          super()
          @target = target.to_s
          @content = content.to_s
        end

        def string_value
          @content
        end

        def deep_copy
          ProcessingInstructionNode.new(@target, @content)
        end
      end

      module_function

      # Deep-copy a Moxml node into the result tree.
      def from_moxml(node)
        case node
        when Moxml::Document
          document = DocumentNode.new
          node.children.each do |child|
            copy = from_moxml(child)
            document.add_child(copy) if copy
          end
          document
        when Moxml::Element
          if temporary_tree_wrapper?(node)
            document = DocumentNode.new
            node.children.each do |child|
              copy = from_moxml(child)
              document.add_child(copy) if copy
            end
            return document
          end

          element = ElementNode.new(
            node.name, prefix: element_prefix(node),
                       namespace_uri: node.namespace_uri,
                       namespace_declarations: namespace_declarations(node)
          )
          copy_attributes(node, element)
          node.children.each do |child|
            copy = from_moxml(child)
            next unless copy

            if copy.is_a?(TextNode)
              element.add_text(copy.value)
            else
              element.add_child(copy)
            end
          end
          element
        when Moxml::Attribute
          AttributeNode.new(node.name, node.value,
                            prefix: attribute_prefix(node),
                            namespace_uri: attribute_uri(node))
        when Moxml::Text, Moxml::Cdata
          TextNode.new(node.content.to_s)
        when Moxml::Comment
          CommentNode.new(node.content.to_s)
        when Moxml::ProcessingInstruction
          ProcessingInstructionNode.new(node.target.to_s, node.content.to_s)
        when Moxml::Namespace
          NamespaceNode.new(node.prefix.to_s, node.uri.to_s)
        end
      end

      def temporary_tree_wrapper?(node)
        node.is_a?(Moxml::Element) &&
          node.name == TEMP_TREE_ELEMENT &&
          node.namespace_uri == TEMP_TREE_NAMESPACE
      end

      def copy_attributes(element, target)
        element.attributes.each do |attribute|
          target.add_attribute(
            AttributeNode.new(
              attribute.name, attribute.value,
              prefix: attribute_prefix(attribute),
              namespace_uri: attribute_uri(attribute)
            ),
          )
        end
      end

      def attribute_prefix(attribute)
        attribute.namespace&.prefix
      end

      def attribute_uri(attribute)
        attribute.namespace&.uri
      end

      def element_prefix(element)
        element.namespace_prefix
      end

      # Local namespace declarations on +element+ (bindings differing
      # from its parent element's in-scope map).
      def namespace_declarations(element)
        own = namespaces_map(element)
        parent = element.parent
        inherited = parent.is_a?(Moxml::Element) ? namespaces_map(parent) : {}
        own.each_with_object({}) do |(prefix, uri), out|
          next if RESERVED_PREFIXES.include?(prefix)

          out[prefix] = uri if inherited[prefix] != uri
        end
      end

      def namespaces_map(element)
        element.namespaces.each_with_object({}) do |namespace, out|
          prefix = namespace.prefix.to_s
          uri = namespace.uri.to_s
          next if RESERVED_PREFIXES.include?(prefix)

          out[prefix] = uri if !prefix.empty? || !uri.empty?
        end
      end

      # String value of a sequence item (result node, Moxml node or
      # atomic value).
      def string_value(item)
        case item
        when Node then item.string_value
        when Moxml::Node then Moxml::XPath2::Values.node_string_value(item)
        else
          item.respond_to?(:to_s) ? item.to_s : ""
        end
      end
    end
  end
end
