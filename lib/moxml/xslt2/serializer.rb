# frozen_string_literal: true

module Moxml
  module XSLT2
    # Output properties gathered from xsl:output / xsl:result-document.
    class OutputProperties
      DEFAULTS = {
        method: nil,
        version: "1.0",
        encoding: "UTF-8",
        omit_xml_declaration: nil,
        standalone: nil,
        indent: false,
        media_type: nil,
        doctype_public: nil,
        doctype_system: nil,
        cdata_section_elements: [].freeze,
        use_character_maps: [].freeze,
        item_separator: "",
      }.freeze

      attr_reader :settings

      def initialize(settings = {})
        @settings = DEFAULTS.merge(settings.compact)
      end

      def [](key)
        @settings[key]
      end

      def method
        @settings[:method] || "xml"
      end

      def merge(overrides)
        OutputProperties.new(@settings.merge(overrides.compact))
      end

      def to_h
        @settings
      end
    end

    # Serializes a {Result::DocumentNode} according to the output
    # properties: XML, HTML and text methods, declaration control,
    # indentation, CDATA sections, encoding and character maps.
    class Serializer
      HTML_VOID_ELEMENTS = %w[
        area base br col embed hr img input link meta param source track wbr
      ].freeze

      HTML_RAW_TEXT_ELEMENTS = %w[script style].freeze

      attr_reader :properties

      def initialize(properties = OutputProperties.new, character_maps: {})
        @properties = properties
        @character_maps = character_maps || {}
        @use_character_maps = !%w[html text].include?(properties.method)
        @character_map = @use_character_maps ? build_character_map : {}
        @encoding = properties[:encoding].to_s
        @encoding_object = resolve_encoding(@encoding)
      end

      def serialize(document)
        case properties.method
        when "text" then serialize_text(document)
        when "html" then serialize_html(document)
        else serialize_xml(document)
        end
      end

      def serialize_xml(document)
        body = +""
        scope = {}
        document.children.each do |child|
          write_node(child, 0, scope, body, indent: properties[:indent])
        end
        prefix = xml_declaration
        result = prefix.empty? ? body : "#{prefix}\n#{body}"
        transcode(result)
      end

      def serialize_html(document)
        body = +""
        scope = {}
        document.children.each do |child|
          write_node(child, 0, scope, body, indent: properties[:indent],
                                            html: true)
        end
        doctype = html_doctype
        declaration = properties[:omit_xml_declaration] == false ? xml_declaration : ""
        prefix = [declaration, doctype].reject(&:empty?).join("\n")
        result = prefix.empty? ? body : "#{prefix}\n#{body}"
        transcode(result)
      end

      def serialize_text(document)
        separator = properties[:item_separator].to_s
        if separator.empty?
          document.children.map(&:string_value).join
        else
          document.children.map(&:string_value).join(separator)
        end
      end

      private

      def build_character_map
        map = {}
        properties[:use_character_maps].each do |name|
          entries = @character_maps[name]
          next unless entries

          entries.each { |char, replacement| map[char] = replacement }
        end
        map
      end

      def resolve_encoding(name)
        return nil if name.empty?
        return nil if %w[utf-8 utf8 utf-16 utf-16le utf-16be].include?(name.downcase)

        ::Encoding.find(name)
      rescue ArgumentError
        nil
      end

      def transcode(text)
        return text if @encoding_object.nil?

        text.encode(@encoding_object)
      rescue ::EncodingError
        text
      end

      def xml_declaration
        omit = properties[:omit_xml_declaration]
        omit = false if omit.nil?
        return "" if omit

        version = properties[:version] || "1.0"
        declaration = %(<?xml version="#{version}")
        declaration += %( encoding="#{@encoding}") unless @encoding.empty?
        standalone = properties[:standalone]
        declaration += %( standalone="#{standalone}") if %w[yes no].include?(standalone)
        "#{declaration}?>"
      end

      def html_doctype
        public_id = properties[:doctype_public]
        system_id = properties[:doctype_system]
        return "" if public_id.nil? && system_id.nil?

        if public_id && system_id
          %(<!DOCTYPE html PUBLIC "#{public_id}" "#{system_id}">)
        elsif system_id
          %(<!DOCTYPE html SYSTEM "#{system_id}">)
        else
          %(<!DOCTYPE html PUBLIC "#{public_id}">)
        end
      end

      def write_node(node, depth, scope, out, indent: false, html: false)
        case node
        when Result::ElementNode
          write_element(node, depth, scope, out, indent: indent, html: html)
        when Result::TextNode
          out << escape_text(node.value)
        when Result::CommentNode
          out << "<!--#{node.value}-->"
        when Result::ProcessingInstructionNode
          content = node.content.empty? ? "" : " #{node.content}"
          out << "<?#{node.target}#{content}?>"
        when Result::DocumentNode
          node.children.each do |child|
            write_node(child, depth, scope, out, indent: indent, html: html)
          end
        end
      end

      def write_element(element, depth, scope, out, indent:, html:)
        tag = element.qualified_name
        declarations, new_scope = namespace_declarations(element, scope)
        out << "<" << tag
        declarations.each do |prefix, uri|
          out << if prefix.empty?
                   %( xmlns="#{escape_attribute(uri)}")
                 else
                   %( xmlns:#{prefix}="#{escape_attribute(uri)}")
                 end
        end
        element.attributes.each do |attribute|
          out << " #{attribute.qualified_name}=\"#{escape_attribute(attribute.value)}\""
        end
        if element.children.empty?
          out << (if html && !HTML_VOID_ELEMENTS.include?(element.name)
                    "></#{tag}>"
                  else
                    (html ? ">" : "/>")
                  end)
          return
        end
        out << ">"
        block = indent && element.children.none?(Result::TextNode)
        raw_children = html && HTML_RAW_TEXT_ELEMENTS.include?(element.name)
        if block
          out << "\n"
          element.children.each do |child|
            out << ("  " * (depth + 1))
            write_node(child, depth + 1, new_scope, out, indent: false, html: html)
            out << "\n"
          end
          out << ("  " * depth)
        else
          element.children.each do |child|
            if child.is_a?(Result::TextNode) && cdata_element?(element)
              write_cdata(child.value, out)
            elsif child.is_a?(Result::TextNode) && raw_children
              out << child.value
            else
              write_node(child, depth + 1, new_scope, out, indent: false, html: html)
            end
          end
        end
        out << "</#{tag}>"
      end

      def namespace_declarations(element, scope)
        new_scope = scope.dup
        declarations = {}
        element.namespace_declarations.each do |prefix, uri|
          next if new_scope[prefix.to_s] == uri.to_s

          declarations[prefix.to_s] = uri.to_s
          new_scope[prefix.to_s] = uri.to_s
        end

        desired_prefix = element.prefix.to_s
        desired_uri = element.namespace_uri.to_s
        if desired_prefix != "xml" &&
            current_binding(new_scope, desired_prefix) != desired_uri
          declarations[desired_prefix] = desired_uri
          new_scope[desired_prefix] = desired_uri
        end

        element.attributes.each do |attribute|
          next if attribute.prefix.nil? || attribute.prefix == "xml"

          desired = attribute.namespace_uri.to_s
          next if new_scope[attribute.prefix] == desired

          declarations[attribute.prefix] = desired
          new_scope[attribute.prefix] = desired
        end
        [declarations, new_scope]
      end

      def current_binding(scope, prefix)
        binding = scope[prefix]
        binding.nil? ? "" : binding
      end

      def cdata_element?(element)
        properties[:cdata_section_elements].include?(element.expanded_name)
      end

      def write_cdata(value, out)
        out << "<![CDATA[#{value.gsub(']]>', ']]]]><![CDATA[>')}]]>"
      end

      def escape_text(value)
        escape(value, quote: false)
      end

      def escape_attribute(value)
        escape(value, quote: true)
      end

      def escape(value, quote:)
        out = +""
        value.to_s.each_char do |char|
          mapped = @character_map[char]
          out << if mapped
                   mapped
                 elsif char == "&"
                   "&amp;"
                 elsif char == "<"
                   "&lt;"
                 elsif char == ">"
                   "&gt;"
                 elsif quote && char == '"'
                   "&quot;"
                 elsif quote && char == "\t"
                   "&#9;"
                 elsif quote && char == "\n"
                   "&#10;"
                 elsif quote && char == "\r"
                   "&#13;"
                 elsif !encodable?(char)
                   "&#x#{char.ord.to_s(16).upcase};"
                 else
                   char
                 end
        end
        out
      end

      def encodable?(char)
        return true if @encoding_object.nil?

        char.encode(@encoding_object)
        true
      rescue ::EncodingError
        false
      end
    end
  end
end
