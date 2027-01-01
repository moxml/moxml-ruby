# frozen_string_literal: true

module Moxml
  module Introspection
    # RELAX NG introspection (moxml#1004): a grammar's start pattern
    # and named defines (or a single pattern) as Schema IR v1 pattern
    # nodes — elements and attributes with their name classes, group /
    # choice / interleave / occurrence patterns, references, data and
    # value patterns.
    module RelaxNGIntrospector
      RNG_NS = "http://relaxng.org/ns/structure/1.0"

      PATTERN_NAMES = %w[
        element attribute group choice interleave optional zeroOrMore
        oneOrMore ref parentRef externalRef data value text empty
        notAllowed mixed list grammar
      ].freeze
      NAME_CLASSES = %w[name nsName anyName choice].freeze

      module_function

      def introspect(source, context: nil)
        document = Introspection.document(source, context)
        root = document.root
        unless root&.element? &&
            (root.name == "grammar" || valid_pattern?(root))
          raise SchemaError.new(
            "RELAX NG source root must be a <grammar> or a pattern element",
            format: :relax_ng,
          )
        end
        schema =
          if root.name == "grammar"
            grammar(root)
          else
            { "start" => pattern(root), "defines" => {} }
          end
        Introspection.envelope("relax_ng", schema: schema, dialect: RNG_NS)
      end

      def valid_pattern?(node)
        PATTERN_NAMES.include?(node.name)
      end

      def grammar(root)
        start = Introspection.element_children(root).find do |child|
          child.name == "start"
        end
        defines = Introspection.element_children(root).select do |child|
          child.name == "define"
        end.to_h do |child|
          [child["name"], container_pattern(child)]
        end
        {
          "start" => start && container_pattern(start),
          "defines" => defines,
        }.compact
      end

      def container_pattern(node)
        child = Introspection.element_children(node).find do |item|
          valid_pattern?(item)
        end
        child && pattern(child)
      end

      def pattern(node)
        return nil unless node&.element?

        case node.name
        when "element", "attribute"
          named_pattern(node)
        when "group", "choice", "interleave"
          {
            "kind" => node.name,
            "patterns" => Introspection.element_children(node)
              .filter_map { |child| pattern(child) },
          }
        when "optional", "zeroOrMore", "oneOrMore", "mixed", "list"
          {
            "kind" => snake(node.name),
            "pattern" => container_pattern(node),
          }
        when "ref", "parentRef"
          {
            "kind" => snake(node.name),
            "name" => node["name"],
          }.compact
        when "externalRef"
          { "kind" => "external_ref", "href" => node["href"] }.compact
        when "data"
          data_pattern(node)
        when "value"
          {
            "kind" => "value",
            "text" => node.text,
            "type" => node["type"],
          }.compact
        when "grammar"
          grammar(node).merge("kind" => "grammar")
        else
          { "kind" => snake(node.name) }.compact
        end
      end

      def named_pattern(node)
        out = { "kind" => node.name }
        name = node["name"]
        if name
          out["name"] = name
          out["ns"] = node["ns"] if node["ns"]
        else
          name_class = Introspection.element_children(node).find do |child|
            NAME_CLASSES.include?(child.name)
          end
          out["name_class"] = name_class_node(name_class) if name_class
        end
        if node.name == "element"
          content = Introspection.element_children(node).select do |child|
            valid_pattern?(child)
          end
          out["content"] =
            case content.length
            when 0 then nil
            when 1 then pattern(content.first)
            else
              {
                "kind" => "group",
                "patterns" => content.map { |child| pattern(child) },
              }
            end
        end
        out
      end

      def name_class_node(node)
        return nil unless node

        case node.name
        when "name"
          { "kind" => "name", "text" => node.text, "ns" => node["ns"] }.compact
        when "nsName"
          { "kind" => "ns_name", "ns" => node["ns"], "except" => node["except"] }
            .compact
        when "anyName"
          { "kind" => "any_name", "except" => node["except"] }.compact
        when "choice"
          {
            "kind" => "choice",
            "names" => Introspection.element_children(node)
              .filter_map { |child| name_class_node(child) },
          }
        end
      end

      def data_pattern(node)
        params = Introspection.element_children(node).select do |child|
          child.name == "param"
        end.map do |child|
          { "name" => child["name"], "value" => child.text }.compact
        end
        except = Introspection.element_children(node).find do |child|
          child.name == "except"
        end
        out = { "kind" => "data", "type" => node["type"] }
        out["params"] = params unless params.empty?
        if except
          out["except"] = Introspection.element_children(except)
            .filter_map { |child| pattern(child) }
        end
        out.compact
      end

      def snake(name)
        name.gsub(Moxml::RactorLocal.regexp(/([A-Z])/)) do
          "_#{Regexp.last_match(1).downcase}"
        end
      end
    end
  end
end
