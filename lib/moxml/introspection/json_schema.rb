# frozen_string_literal: true

module Moxml
  module Introspection
    # JSON Schema 2020-12 introspection (moxml#1004): the schema
    # document's structure as Schema IR v1 nodes — types, object
    # members and required names, array items/prefixItems, facets,
    # enumerations, combinators and references — with an optional TOML
    # mapping annotation per node ({TOMLIntrospector}).
    module JSONSchemaIntrospector
      # Source keyword -> model field name for the scalar facets and
      # annotations carried through verbatim.
      SCALAR_FIELDS = {
        "minimum" => "minimum",
        "maximum" => "maximum",
        "exclusiveMinimum" => "exclusive_minimum",
        "exclusiveMaximum" => "exclusive_maximum",
        "multipleOf" => "multiple_of",
        "minLength" => "min_length",
        "maxLength" => "max_length",
        "pattern" => "pattern",
        "format" => "format",
        "contentEncoding" => "content_encoding",
        "contentMediaType" => "content_media_type",
        "minItems" => "min_items",
        "maxItems" => "max_items",
        "uniqueItems" => "unique_items",
        "minContains" => "min_contains",
        "maxContains" => "max_contains",
        "minProperties" => "min_properties",
        "maxProperties" => "max_properties",
        "enum" => "enum",
        "const" => "const",
        "default" => "default",
        "examples" => "examples",
        "deprecated" => "deprecated",
        "readOnly" => "read_only",
        "writeOnly" => "write_only",
        "$comment" => "comment",
        "$ref" => "ref",
        "$dynamicRef" => "dynamic_ref",
      }.freeze

      OBJECT_KEYS = %w[
        properties required additionalProperties patternProperties
        propertyNames minProperties maxProperties dependentRequired
        dependentSchemas
      ].freeze
      ARRAY_KEYS = %w[
        items prefixItems contains minItems maxItems uniqueItems
        minContains maxContains
      ].freeze
      COMBINATOR_KEYS = %w[anyOf oneOf allOf not if then else].freeze
      SUBSCHEMA_LIST_KEYS = {
        "allOf" => "all_of",
        "anyOf" => "any_of",
        "oneOf" => "one_of",
        "prefixItems" => "prefix_items",
      }.freeze
      SUBSCHEMA_KEYS = {
        "not" => "not",
        "if" => "if",
        "then" => "then",
        "else" => "else",
        "contains" => "contains",
        "propertyNames" => "property_names",
        "contentSchema" => "content_schema",
        "items" => "items",
      }.freeze

      module_function

      # Builds the Schema IR v1 document for a JSON Schema source.
      # +toml+ adds the TOML mapping annotation to each node.
      def introspect(source, toml: false)
        document = schema_value(source)
        schema = {
          "root" => node(document, toml: toml),
          "defs" => defs(document, toml: toml),
        }.compact
        Introspection.envelope(
          Introspection::JSON_SCHEMA_FORMAT,
          schema: schema,
          dialect: dialect_of(document),
          id: annotation(document, "$id"),
          title: annotation(document, "title"),
          description: annotation(document, "description"),
        )
      end

      def schema_value(source)
        case source
        when Hash, true, false
          source
        when String, IO
          text = source.is_a?(String) ? source : source.read
          Moxml::YAML.parse(text)
        else
          raise ArgumentError,
                "expected a schema String, IO or Hash, got #{source.class}"
        end
      end

      def dialect_of(document)
        annotation(document, "$schema") ||
          Moxml::JSONSchema::DIALECT
      end

      def annotation(document, key)
        document.is_a?(Hash) ? document[key] : nil
      end

      # The root `$defs` / `definitions` map as named nodes.
      def defs(document, toml: false)
        return nil unless document.is_a?(Hash)

        merged = {}
        %w[$defs definitions].each do |key|
          container = document[key]
          next unless container.is_a?(Hash)

          container.each { |name, sub| merged[name] = node(sub, toml: toml) }
        end
        merged.empty? ? nil : merged
      end

      # One schema node. Boolean schemas (`true`/`false`) become
      # `boolean_schema` nodes; every other node carries its kind, the
      # declared types, structural children and the present facets.
      def node(schema, toml: false, optional: false)
        if [true, false].include?(schema)
          return annotate(
            { "kind" => "boolean_schema", "boolean" => schema },
            schema, toml, optional
          )
        end
        schema = {} unless schema.is_a?(Hash)
        out = { "kind" => kind_of(schema) }
        types = declared_types(schema)
        out["types"] = types unless types.empty?
        scalar_fields(schema, out)
        structural_fields(schema, out, toml)
        annotate(out, schema, toml, optional)
      end

      def scalar_fields(schema, out)
        SCALAR_FIELDS.each do |source_key, model_key|
          out[model_key] = schema[source_key] if schema.key?(source_key)
        end
      end

      def structural_fields(schema, out, toml)
        properties = schema["properties"]
        if properties.is_a?(Hash)
          required = Array(schema["required"])
          out["properties"] = properties.to_h do |name, sub|
            [name, node(sub, toml: toml, optional: !required.include?(name))]
          end
        end
        out["required"] = schema["required"] if schema["required"].is_a?(Array)

        patterns = schema["patternProperties"]
        if patterns.is_a?(Hash)
          out["pattern_properties"] = patterns.to_h do |pattern, sub|
            [pattern, node(sub, toml: toml)]
          end
        end
        if schema.key?("additionalProperties")
          out["additional_properties"] =
            inline_node(schema["additionalProperties"], toml)
        end
        if schema["dependentSchemas"].is_a?(Hash)
          out["dependent_schemas"] = schema["dependentSchemas"].to_h do |name, sub|
            [name, node(sub, toml: toml)]
          end
        end
        out["dependent_required"] = schema["dependentRequired"] if
          schema["dependentRequired"].is_a?(Hash)

        SUBSCHEMA_LIST_KEYS.each do |source_key, model_key|
          value = schema[source_key]
          next unless value.is_a?(Array)

          out[model_key] = value.map { |sub| node(sub, toml: toml) }
        end
        SUBSCHEMA_KEYS.each do |source_key, model_key|
          value = schema[source_key]
          next unless value.is_a?(Hash) || value == true || value == false

          out[model_key] = node(value, toml: toml)
        end
        %w[unevaluatedProperties unevaluatedItems].each do |source_key|
          next unless schema.key?(source_key)

          out[snake(source_key)] = inline_node(schema[source_key], toml)
        end
      end

      # A value that may be a boolean or an inline schema (for
      # additionalProperties and the unevaluated* keywords).
      def inline_node(value, toml)
        return value if [true, false].include?(value)

        node(value, toml: toml)
      end

      def declared_types(schema)
        type = schema["type"]
        case type
        when String then [type]
        when Array then type.grep(String)
        else []
        end
      end

      def kind_of(schema)
        return "reference" if schema["$ref"].is_a?(String)
        return "reference" if schema["$dynamicRef"].is_a?(String)

        types = declared_types(schema)
        return types.first if types.length == 1
        return "union" if types.length > 1
        return "combinator" if COMBINATOR_KEYS.any? { |k| schema.key?(k) }
        return "enumeration" if schema.key?("enum") || schema.key?("const")
        return "object" if OBJECT_KEYS.any? { |k| schema.key?(k) }
        return "array" if ARRAY_KEYS.any? { |k| schema.key?(k) }

        "any"
      end

      def annotate(out, schema, toml, optional)
        return out unless toml

        out["toml"] = TOMLIntrospector.mapping(out, schema, optional: optional)
        out
      end

      def snake(name)
        name.gsub(Moxml::RactorLocal.regexp(/([A-Z])/)) do
          "_#{Regexp.last_match(1).downcase}"
        end
      end
    end
  end
end
