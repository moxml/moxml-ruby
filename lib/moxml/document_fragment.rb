# frozen_string_literal: true

module Moxml
  # An XML fragment (#715): the parsed top-level nodes of a fragment
  # behind the Nokogiri::XML::DocumentFragment surface consumers
  # migrated off Nokogiri use — children, xpath, css, traverse,
  # to_xml, to_str, text. DocumentFragment.parse(xml[, context])
  # parses +xml+ inside a synthetic wrapper element and delegates to
  # its wrapper root, so mutations (add_child, replace) land in the
  # fragment's own tree.
  class DocumentFragment
    include Enumerable

    # Synthetic wrapper tag — the same shape the adapters'
    # parse_fragment uses (issue #188).
    WRAPPER_TAG = "moxml-fragment"

    attr_reader :context

    # Parses +xml+ as a fragment. +context+ may be a Moxml::Context,
    # an adapter name (Symbol), or nil (the configured default).
    def self.parse(xml, context = nil)
      context = Moxml.new(context) if context.is_a?(Symbol)
      context ||= Moxml.new
      root = context.parse("<#{WRAPPER_TAG}>#{xml}</#{WRAPPER_TAG}>").root
      new(root, context)
    end

    def initialize(root, context)
      @root = root
      @context = context
    end

    # Nokogiri's DocumentFragment#name.
    def name
      "#document-fragment"
    end

    def children
      @root.children
    end

    def each(&block)
      children.each(&block)
    end

    def size
      children.size
    end
    alias length size

    def empty?
      children.empty?
    end

    def [](index)
      children[index]
    end

    def xpath(expression, namespaces = {})
      @root.xpath(expression, namespaces)
    end

    def at(expression, namespaces = {})
      @root.at(expression, namespaces)
    end

    def search(expression, namespaces = {})
      @root.search(expression, namespaces)
    end

    def css(*selectors)
      @root.css(*selectors)
    end

    def at_css(*selectors)
      @root.at_css(*selectors)
    end

    # Nokogiri's DocumentFragment#traverse yields the fragment itself
    # then every node beneath it.
    def traverse(&block)
      return to_enum(:traverse) unless block

      yield self
      children.each { |child| child.traverse(&block) }
      self
    end

    def to_xml(options = {})
      children.map { |child| child.to_xml(options) }.join
    end
    alias to_s to_xml
    alias serialize to_xml

    # Nokogiri's DocumentFragment#to_str (and #text): the fragment's
    # text content.
    def to_str
      text
    end

    def text
      @root.text
    end
    alias content text

    def to_html
      children.map(&:to_html).join
    end

    # Writes land in the fragment's own tree.
    def add_child(node)
      @root.add_child(node)
    end

    def inspect
      "#<#{self.class.name} #{to_xml.inspect}>"
    end
  end
end
