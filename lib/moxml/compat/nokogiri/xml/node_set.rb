# frozen_string_literal: true

module Moxml
  module Compat
    module Nokogiri
      module XML
        # Nokogiri-shaped NodeSet over either an Moxml::NodeSet (lazy,
        # adapter-backed) or an Array of Moxml/compat nodes (merged
        # query results).
        class NodeSet
          include Enumerable

          def initialize(source, document)
            @source = source
            @document = document
          end

          def each(&block)
            return to_enum(:each) unless block

            @source.each { |node| yield @document.wrap(node) }
            self
          end

          def to_a
            each_with_object([]) { |node, result| result << node }
          end
          alias to_ary to_a

          def size
            @source.size
          end
          alias length size

          def empty?
            size.zero?
          end

          def [](index)
            case index
            when Range
              NodeSet.new(@source[index], @document)
            when String
              return nil if @source.is_a?(Array)

              @document.wrap(@source[index])
            else
              @document.wrap(@source[index])
            end
          end

          def first(count = nil)
            return self[0] if count.nil?

            to_a.first(count)
          end

          def last(count = nil)
            return to_a.last if count.nil?

            to_a.last(count)
          end

          def text
            to_a.map(&:text).join
          end
          alias inner_text text

          def css(*selectors)
            nodes = []
            each { |node| nodes.concat(node.css(*selectors).to_a) }
            NodeSet.new(nodes, @document)
          end

          def at_css(*selectors)
            css(*selectors).first
          end

          def xpath(expression, namespaces = nil)
            nodes = []
            each do |node|
              result = node.xpath(expression, namespaces)
              unless result.is_a?(NodeSet)
                raise ArgumentError,
                      "NodeSet#xpath expects a node-set expression, " \
                      "got #{result.class}"
              end
              nodes.concat(result.to_a)
            end
            NodeSet.new(nodes, @document)
          end
          alias search xpath

          def at_xpath(expression, namespaces = nil)
            xpath(expression, namespaces).first
          end

          def at(expression, namespaces = nil)
            if namespaces.nil? && expression.is_a?(Integer)
              return self[expression]
            end

            search(expression, namespaces).first
          end

          def children
            nodes = []
            each { |node| nodes.concat(node.children.to_a) }
            NodeSet.new(nodes, @document)
          end

          def remove
            each(&:remove)
            self
          end

          def document
            first&.document
          end

          def to_xml(options = {})
            to_a.map { |node| node.to_xml(options) }.join
          end

          def to_s
            to_xml
          end

          def <<(node)
            value = node.is_a?(Node) ? node.to_moxml : node
            @source << (@source.is_a?(Array) ? node : value)
            self
          end
          alias push <<

          # Underlying Moxml NodeSet (converted when built from an Array).
          def to_moxml
            return @source if @source.is_a?(Moxml::NodeSet)

            context = @document.to_moxml.context
            natives = to_a.map { |node| node.to_moxml.native }
            Moxml::NodeSet.new(natives, context)
          end
        end
      end
    end
  end
end
