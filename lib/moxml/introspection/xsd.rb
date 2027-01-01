# frozen_string_literal: true

module Moxml
  module Introspection
    # XSD 1.0/1.1 introspection (moxml#1004): the schema document's
    # declarations and content models as Schema IR v1 — global
    # elements/attributes, complex and simple types (content models,
    # attributes, wildcards, assertions, facets), model and attribute
    # groups, identity constraints and composition references
    # (include/import listed, not resolved).
    module XSDIntrospector
      XSD_NS = "http://www.w3.org/2001/XMLSchema"
      PARTICLE_NAMES = %w[sequence choice all group].freeze
      INLINE_TYPE_NAMES = %w[complexType simpleType].freeze
      CONSTRAINT_NAMES = %w[key keyref unique].freeze
      DERIVATION_NAMES = %w[extension restriction].freeze
      FACET_NAMES = %w[
        minLength maxLength length pattern enumeration whiteSpace
        totalDigits fractionDigits minInclusive maxInclusive
        minExclusive maxExclusive explicitTimezone
      ].freeze

      module_function

      def introspect(source, context: nil)
        document = Introspection.document(source, context)
        root = document.root
        unless root&.element? && root.name == "schema"
          raise SchemaError.new(
            "XSD source root must be <schema>", format: :xsd
          )
        end
        schema = {
          "target_namespace" => root["targetNamespace"],
          "version" => root["version"],
          "element_form_default" => root["elementFormDefault"] || "unqualified",
          "attribute_form_default" =>
            root["attributeFormDefault"] || "unqualified",
          "elements" => [],
          "complex_types" => [],
          "simple_types" => [],
          "attributes" => [],
          "groups" => [],
          "attribute_groups" => [],
          "includes" => [],
          "imports" => [],
        }
        collect_top_level(root, schema)
        schema.reject! { |_key, value| value == [] }
        schema.compact!
        Introspection.envelope(
          "xsd",
          schema: schema,
          dialect: XSD_NS,
          id: root["targetNamespace"],
        )
      end

      def collect_top_level(root, schema)
        Introspection.element_children(root).each do |child|
          case child.name
          when "element"
            schema["elements"] << element_decl(child)
          when "complexType"
            schema["complex_types"] << complex_type(child)
          when "simpleType"
            schema["simple_types"] << simple_type(child)
          when "attribute"
            schema["attributes"] << attribute_decl(child)
          when "group"
            schema["groups"] << group_decl(child)
          when "attributeGroup"
            schema["attribute_groups"] << attribute_group_decl(child)
          when "include"
            schema["includes"] << {
              "schema_location" => child["schemaLocation"],
            }.compact
          when "import"
            schema["imports"] << {
              "namespace" => child["namespace"],
              "schema_location" => child["schemaLocation"],
            }.compact
          end
        end
      end

      def element_decl(node)
        out = {
          "name" => node["name"],
          "type" => node["type"],
          "ref" => node["ref"],
          "min_occurs" => min_occurs(node["minOccurs"]),
          "max_occurs" => max_occurs(node["maxOccurs"]),
          "nillable" => boolean(node["nillable"]),
          "default" => node["default"],
          "fixed" => node["fixed"],
          "abstract" => boolean(node["abstract"]),
          "substitution_group" => node["substitutionGroup"],
          "form" => node["form"],
        }.compact
        inline = Introspection.element_children(node).find do |child|
          INLINE_TYPE_NAMES.include?(child.name)
        end
        out["type_definition"] = inline_type(inline) if inline
        constraints = Introspection.element_children(node).select do |child|
          CONSTRAINT_NAMES.include?(child.name)
        end.map { |child| identity_constraint(child) }
        out["identity_constraints"] = constraints unless constraints.empty?
        out
      end

      def complex_type(node)
        out = {
          "name" => node["name"],
          "mixed" => boolean(node["mixed"]),
          "abstract" => boolean(node["abstract"]),
        }.compact
        attributes = []
        asserts = []
        Introspection.element_children(node).each do |child|
          case child.name
          when "sequence", "choice", "all"
            out["content"] = particle(child)
          when "group"
            out["content"] = group_ref(child)
          when "complexContent", "simpleContent"
            merge_derivation(child, out, attributes, asserts)
          when "attribute"
            attributes << attribute_decl(child)
          when "anyAttribute"
            out["any_attribute"] = wildcard(child)
          when "assert"
            asserts << child["test"]
          when "openContent", "defaultOpenContent"
            out["open_content"] = open_content(child)
          end
        end
        out["attributes"] = attributes unless attributes.empty?
        out["asserts"] = asserts unless asserts.empty?
        out
      end

      def merge_derivation(container, out, attributes, asserts)
        derivation = Introspection.element_children(container).find do |child|
          DERIVATION_NAMES.include?(child.name)
        end
        return unless derivation

        out["derivation"] = derivation.name
        out["base"] = derivation["base"]
        Introspection.element_children(derivation).each do |child|
          case child.name
          when "sequence", "choice", "all"
            out["content"] = particle(child)
          when "group"
            out["content"] = group_ref(child)
          when "attribute"
            attributes << attribute_decl(child)
          when "anyAttribute"
            out["any_attribute"] = wildcard(child)
          when "assert"
            asserts << child["test"]
          when "openContent"
            out["open_content"] = open_content(child)
          end
        end
      end

      def group_decl(node)
        out = { "name" => node["name"] }
        child = Introspection.element_children(node).find do |item|
          PARTICLE_NAMES.include?(item.name)
        end
        out["content"] = particle(child) if child
        out
      end

      def group_ref(node)
        {
          "kind" => "group_ref",
          "ref" => node["ref"],
          "min_occurs" => min_occurs(node["minOccurs"]),
          "max_occurs" => max_occurs(node["maxOccurs"]),
        }.compact
      end

      def attribute_group_decl(node)
        attributes = []
        any_attribute = nil
        Introspection.element_children(node).each do |child|
          case child.name
          when "attribute" then attributes << attribute_decl(child)
          when "anyAttribute" then any_attribute = wildcard(child)
          end
        end
        out = { "name" => node["name"] }
        out["attributes"] = attributes unless attributes.empty?
        out["any_attribute"] = any_attribute if any_attribute
        out
      end

      def particle(node)
        return nil unless node

        base = {
          "min_occurs" => min_occurs(node["minOccurs"]),
          "max_occurs" => max_occurs(node["maxOccurs"]),
        }
        case node.name
        when "element"
          element_particle(node, base)
        when "any"
          base.merge(wildcard(node))
        when "sequence", "choice", "all"
          base.merge(
            "kind" => node.name,
            "particles" => Introspection.element_children(node)
              .filter_map { |child| particle(child) },
          )
        when "group"
          base.merge("kind" => "group_ref", "ref" => node["ref"]).compact
        end
      end

      def element_particle(node, base)
        out = base.merge(
          "kind" => "element",
          "name" => node["name"],
          "ref" => node["ref"],
          "type" => node["type"],
          "nillable" => boolean(node["nillable"]),
          "default" => node["default"],
          "fixed" => node["fixed"],
        ).compact
        inline = Introspection.element_children(node).find do |child|
          INLINE_TYPE_NAMES.include?(child.name)
        end
        out["type_definition"] = inline_type(inline) if inline
        out
      end

      # The inline anonymous type of an element declaration.
      def inline_type(node)
        node.name == "complexType" ? complex_type(node) : simple_type(node)
      end

      def wildcard(node)
        {
          "kind" => "any",
          "namespace" => node["namespace"],
          "process_contents" => node["processContents"],
          "not_namespace" => node["notNamespace"],
          "not_q_name" => node["notQName"],
        }.compact
      end

      def open_content(node)
        out = { "mode" => node["mode"] }
        inner = Introspection.element_children(node).find do |child|
          child.name == "any"
        end
        out.merge!(wildcard(inner)) if inner
        out.compact
      end

      def attribute_decl(node)
        {
          "name" => node["name"],
          "ref" => node["ref"],
          "type" => node["type"],
          "use" => node["use"],
          "default" => node["default"],
          "fixed" => node["fixed"],
          "form" => node["form"],
        }.compact
      end

      def simple_type(node)
        out = { "name" => node["name"] }.compact
        Introspection.element_children(node).each do |child|
          case child.name
          when "restriction"
            out["variety"] = "restriction"
            out["base"] = child["base"]
            inline = Introspection.element_children(child).find do |item|
              item.name == "simpleType"
            end
            out["content"] = simple_type(inline) if inline
            out["facets"] = facets(child)
          when "list"
            out["variety"] = "list"
            out["item_type"] = child["itemType"]
            inline = Introspection.element_children(child).find do |item|
              item.name == "simpleType"
            end
            out["content"] = simple_type(inline) if inline
          when "union"
            out["variety"] = "union"
            out["member_types"] = child["memberTypes"]&.split
            out["content"] = Introspection.element_children(child)
              .select { |item| item.name == "simpleType" }
              .map { |item| simple_type(item) }
          end
        end
        out.reject { |_key, value| value.nil? || value == [] }
      end

      def facets(restriction)
        collected = {}
        Introspection.element_children(restriction).each do |child|
          next unless FACET_NAMES.include?(child.name)

          (collected[child.name] ||= []) << child["value"]
        end
        collected
      end

      def identity_constraint(node)
        selector = Introspection.element_children(node).find do |child|
          child.name == "selector"
        end
        fields = Introspection.element_children(node).select do |child|
          child.name == "field"
        end.map { |child| child["xpath"] }
        {
          "kind" => node.name,
          "name" => node["name"],
          "refer" => node["refer"],
          "selector" => selector && selector["xpath"],
          "fields" => fields,
        }.compact
      end

      def boolean(value)
        return nil if value.nil?

        ["true", "1"].include?(value)
      end

      def min_occurs(value)
        value ? Integer(value, exception: false) || value : 1
      end

      def max_occurs(value)
        return 1 if value.nil?
        return "unbounded" if value == "unbounded"

        Integer(value, exception: false) || value
      end
    end
  end
end
