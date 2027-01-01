# frozen_string_literal: true

module Moxml
  module Introspection
    # The TOML↔JSON Schema 2020-12 mapping introspector (moxml#1004):
    # the JSON Schema IR annotated with the TOML-native type each node
    # maps to, following the engine's committed mapping (teptris
    # SCHEMAS.md): tables ↔ objects, arrays of tables ↔ arrays of
    # objects, TOML's four datetime kinds ↔ string formats (offset
    # datetime satisfies `date-time`, local datetime `date-time-local`,
    # date `date`, local time `time-local`), `number` accepts TOML
    # integers and floats (the 2020-12 numeric model), and `null` in
    # the type array means "the key may be absent" (TOML has no null).
    module TOMLIntrospector
      module_function

      # Introspects a JSON Schema as the TOML mapping document
      # (schema_format "toml_mapping"); every node carries a "toml"
      # annotation: {"types" => [...], "optional" => true}.
      def introspect(source)
        document = JSONSchemaIntrospector.introspect(source, toml: true)
        document.merge("schema_format" => Introspection::TOML_MAPPING_FORMAT)
      end

      # The TOML mapping annotation for one IR node.
      def mapping(node, _schema, optional: false)
        types = Array(node["types"])
        nullable = types.include?("null")
        toml_types =
          if types.empty?
            infer_types(node)
          else
            types.reject { |type| type == "null" }
              .flat_map { |type| type_for(type, node) }
          end
        result = {}
        result["types"] = toml_types.uniq unless toml_types.empty?
        result["optional"] = true if optional || nullable
        result
      end

      def infer_types(node)
        case node["kind"]
        when "object" then ["table"]
        when "array" then array_type(node)
        when "string" then string_type(node)
        when "integer" then ["integer"]
        when "number" then %w[integer float]
        when "boolean" then ["boolean"]
        else []
        end
      end

      def type_for(type, node)
        case type
        when "object" then ["table"]
        when "array" then array_type(node)
        when "string" then string_type(node)
        when "integer" then ["integer"]
        when "number" then %w[integer float]
        when "boolean" then ["boolean"]
        else []
        end
      end

      def array_type(node)
        items = node["items"]
        item_types = items.is_a?(Hash) ? Array(items["types"]) : []
        if item_types.include?("object") ||
            (items.is_a?(Hash) && items["kind"] == "object")
          ["array_of_tables"]
        else
          ["array"]
        end
      end

      def string_type(node)
        case node["format"]
        when "date-time" then ["offset_datetime"]
        when "date-time-local", "partial-date-time" then ["local_datetime"]
        when "date" then ["local_date"]
        when "time-local", "partial-time", "time" then ["local_time"]
        else ["string"]
        end
      end
    end
  end
end
