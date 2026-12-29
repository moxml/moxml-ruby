# frozen_string_literal: true

module Moxml
  module Compat
    module Nokogiri
      module XML
        # Nokogiri-shaped facade over an Moxml node. Every wrapper holds
        # the underlying Moxml node (available via #to_moxml) and the
        # Document wrapper that owns it, which also owns the wrapper
        # identity cache.
        class Node
          include Enumerable

          # Nokogiri::XML::Node::SaveOptions-compatible bit flags.
          module SaveOptions
            FORMAT = 1
            NO_DECLARATION = 2
            NO_EMPTY_TAGS = 4
            NO_XHTML = 8
            AS_XHTML = 16
            AS_XML = 32
            AS_HTML = 64
            DEFAULT_XML = 33
            DEFAULT_HTML = 71
            DEFAULT_XHTML = 19
          end

          # Nokogiri's Node#search heuristic (Searchable::LOOKS_LIKE_XPATH).
          LOOKS_LIKE_XPATH = %r{\A(\./|/|\.\.|\.\z)}

          attr_reader :document

          # Internal construction takes the Moxml node; the public
          # Nokogiri form Node.new(name, document) mints an element in
          # that document.
          def initialize(node_or_name, document = nil)
            @moxml =
              if node_or_name.is_a?(String)
                unless document
                  raise UnsupportedError,
                        "Node.new(name, document) requires a " \
                        "Moxml::Compat::Nokogiri::XML::Document"
                end
                document.to_moxml.create_element(node_or_name)
              else
                node_or_name
              end
            @document = document
          end

          # The wrapped Moxml node — the escape hatch back to native
          # Moxml APIs.
          def to_moxml
            @moxml
          end

          def name
            @moxml.name
          end

          def name=(value)
            if @moxml.element?
              @moxml.name = value
            elsif @moxml.processing_instruction?
              @moxml.target = value
            else
              raise UnsupportedError,
                    "cannot rename a #{node_type_name} node"
            end
            value
          end

          def node_type
            @moxml.node_type
          end

          def element?
            @moxml.element?
          end

          def text?
            @moxml.text?
          end

          def cdata?
            @moxml.cdata?
          end

          def comment?
            @moxml.comment?
          end

          def processing_instruction?
            @moxml.processing_instruction?
          end

          def document?
            @moxml.document?
          end

          # Element text is the concatenated descendant text (Nokogiri's
          # Node#text); text/comment/cdata nodes answer their content.
          def text
            case @moxml
            when Moxml::Element, Moxml::Document
              @moxml.text
            when Moxml::Attribute
              @moxml.value
            else
              @moxml.content
            end
          end
          alias inner_text text
          alias content text

          def content=(value)
            case @moxml
            when Moxml::Attribute
              @moxml.value = value.to_s
            when Moxml::Element, Moxml::Text, Moxml::Comment, Moxml::Cdata,
                 Moxml::ProcessingInstruction
              @moxml.content = value.to_s
            else
              raise UnsupportedError,
                    "content= is not supported for #{node_type_name} nodes"
            end
            value
          end
          alias text= content=

          def [](name)
            return nil unless @moxml.element?

            @moxml[name.to_s]
          end

          def []=(name, value)
            unless @moxml.element?
              raise UnsupportedError,
                    "attribute assignment is only supported on element nodes"
            end

            @moxml[name.to_s] = value
          end

          def attr(name)
            return nil unless @moxml.element?

            @moxml.attr(name.to_s)
          end
          alias get_attribute attr

          def set_attribute(name, value)
            self[name] = value
          end

          # Nokogiri returns a Hash keyed by attribute name. Local names
          # are the keys, matching Nokogiri; prefixed attributes are also
          # reachable through #attribute_nodes / #attribute_with_ns.
          def attributes
            return {} unless @moxml.element?

            @moxml.attributes.each_with_object({}) do |attribute, result|
              wrapped = @document.wrap(attribute)
              result[wrapped.name] = wrapped
            end
          end

          def attribute_nodes
            return [] unless @moxml.element?

            @moxml.attribute_nodes.map { |attribute| @document.wrap(attribute) }
          end

          def attribute_with_ns(name, namespace_uri)
            return nil unless @moxml.element?

            wrapped = @moxml.attribute_with_ns(name, namespace_uri)
            wrapped && @document.wrap(wrapped)
          end

          def keys
            attributes.keys
          end

          def values
            attributes.values.map(&:value)
          end

          def remove_attribute(name)
            return nil unless @moxml.element?

            @moxml.remove_attribute(name.to_s)
            nil
          end

          def children
            NodeSet.new(@moxml.children, @document)
          end

          def element_children
            NodeSet.new(@moxml.children.select(&:element?), @document)
          end
          alias elements element_children

          def first_element_child
            element_children.first
          end

          def last_element_child
            element_children.last
          end

          def parent
            wrapped = @moxml.parent
            wrapped && @document.wrap(wrapped)
          end

          def next_sibling
            wrapped = @moxml.next_sibling
            wrapped && @document.wrap(wrapped)
          end

          def previous_sibling
            wrapped = @moxml.previous_sibling
            wrapped && @document.wrap(wrapped)
          end

          def each(&block)
            return to_enum(:each) unless block

            children.each(&block)
            self
          end

          def blank?
            @moxml.blank?
          end

          def xpath(expression, namespaces = nil)
            wrap_query_result(
              @moxml.xpath(expression.to_s, namespaces || {}),
            )
          end

          def at_xpath(expression, namespaces = nil)
            wrap_query_result(
              @moxml.at_xpath(expression.to_s, namespaces || {}),
            )
          end

          # CSS through the shim's Nokogiri-semantics translator
          # (local-name type matching, namespace prefixes refused).
          def css(*selectors)
            expression = Selector.css_to_xpath(
              selectors.join(", "),
              absolute: @moxml.document?,
            )
            wrap_query_result(@moxml.xpath(expression, {}))
          end

          def at_css(*selectors)
            css(*selectors).first
          end

          # Nokogiri's search: paths starting with "/", "./", "..", or
          # "." are XPath; everything else is CSS.
          def search(expression, namespaces = nil)
            path = expression.to_s
            if Moxml::RactorLocal.regexp(LOOKS_LIKE_XPATH).match?(path)
              xpath(path, namespaces)
            else
              css(path)
            end
          end

          def at(expression, namespaces = nil)
            search(expression, namespaces).first
          end

          def to_xml(options = {})
            @moxml.to_xml(serialization_options(options))
          end
          alias serialize to_xml

          def to_s
            to_xml
          end

          def to_str
            text
          end

          def to_html(_options = {})
            raise UnsupportedError,
                  "node-level HTML serialization is not supported; call " \
                  "Document#to_html instead"
          end

          def add_child(node)
            case node
            when Node
              @moxml.add_child(node.to_moxml)
              node
            when NodeSet
              node.each { |child| @moxml.add_child(child.to_moxml) }
              node
            when Moxml::Node
              @moxml.add_child(node)
              @document.wrap(node)
            when String
              wrap_query_result(@moxml.add_child(node)) || self
            else
              raise UnsupportedError,
                    "add_child expects a Node, NodeSet, String, or " \
                    "Moxml::Node (got #{node.class})"
            end
          end

          def remove
            @moxml.remove
            self
          end
          alias unlink remove

          def ==(other)
            other.is_a?(Node) && @moxml == other.to_moxml
          end

          def inspect
            "<#{self.class.name} #{name.inspect}>"
          end

          private

          def node_type_name
            node_type.to_s.tr("_", " ")
          end

          def wrap_query_result(result)
            case result
            when Moxml::NodeSet, Array
              NodeSet.new(result, @document)
            when Moxml::Node
              @document.wrap(result)
            else
              result
            end
          end

          def serialization_options(options)
            translated = options.dup
            # Nokogiri/libxml2 serializes empty elements as <a/> while
            # Moxml's default expands them to <a></a>.
            translated[:expand_empty] = false unless translated.key?(:expand_empty)
            return translated unless translated.key?(:save_with)

            flags = translated[:save_with]
            unless flags.is_a?(Integer)
              raise UnsupportedError,
                    "save_with must be an Integer SaveOptions flag set " \
                    "(got #{flags.class})"
            end

            if flags.anybits?(SaveOptions::AS_HTML) &&
                flags.nobits?(SaveOptions::AS_XML)
              raise UnsupportedError,
                    "AS_HTML save_with is not supported by #to_xml; call " \
                    "Document#to_html instead"
            end

            translated = translated.except(:save_with)
            translated[:declaration] =
              flags.nobits?(SaveOptions::NO_DECLARATION)
            translated
          end
        end
      end
    end
  end
end
