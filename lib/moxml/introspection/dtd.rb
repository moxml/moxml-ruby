# frozen_string_literal: true

module Moxml
  module Introspection
    # DTD introspection (moxml#1004): the declaration tables of a
    # parsed DTD as Schema IR v1 — element declarations with their
    # content types and content-model trees, attribute definitions
    # (types, enumerations, defaults/fixed), entities and notations,
    # with source locations where the parser records them.
    module DTDIntrospector
      module_function

      def introspect(source)
        model, findings = parse_model(source)
        schema = {
          "doctype" => {
            "name" => model.doctype_name,
            "public_id" => model.public_id,
            "system_id" => model.system_id,
          }.compact,
          "elements" => elements(model),
          "entities" => entities(model),
          "notations" => notations(model),
          "findings" => findings.map { |item| finding(item) },
        }
        schema = schema.compact
        schema.delete("findings") if schema["findings"].empty?
        Introspection.envelope(
          "dtd",
          schema: schema,
          id: model.doctype_name,
        )
      end

      def parse_model(source)
        if source.is_a?(Moxml::DTD::Model)
          [source, source.findings.dup]
        else
          Moxml::DTD.parse(source.is_a?(String) ? source : source.read)
        end
      end

      def elements(model)
        model.elements.to_h do |name, decl|
          [name, element_decl(model, name, decl)]
        end
      end

      def element_decl(model, name, decl)
        out = {
          "content_type" => decl.content_type.to_s,
          "mixed_names" => decl.mixed_names,
          "location" => location(decl.location),
        }.compact
        out["content_model"] = particle(decl.model.root) if decl.model
        attributes = model.attributes_for(name).map do |attr_name, attr|
          attribute_decl(attr_name, attr)
        end
        out["attributes"] = attributes unless attributes.empty?
        out
      end

      def particle(node)
        return nil unless node

        base = { "occurrence" => node.occurrence.to_s }
        case node
        when Moxml::DTD::ContentModel::Element
          base.merge("kind" => "element", "name" => node.name)
        when Moxml::DTD::ContentModel::Sequence
          base.merge("kind" => "sequence",
                     "children" => node.children.map { |child| particle(child) })
        when Moxml::DTD::ContentModel::Choice
          base.merge("kind" => "choice",
                     "children" => node.children.map { |child| particle(child) })
        else
          base.merge("kind" => node.class.name.split("::").last.downcase)
        end
      end

      def attribute_decl(name, attr)
        {
          "name" => name,
          "type" => attr.type.to_s,
          "enumeration" => attr.enumeration,
          "default_kind" => attr.default_kind&.to_s,
          "default_value" => attr.default_value,
          "fixed" => attr.fixed?,
          "location" => location(attr.location),
        }.compact
      end

      def entities(model)
        all = model.entities.to_a + model.parameter_entities.to_a
        all.map do |name, entity|
          {
            "name" => name,
            "parameter" => entity.parameter,
            "external" => entity.external?,
            "unparsed" => entity.unparsed?,
            "value" => entity.value,
            "system_id" => entity.system_id,
            "public_id" => entity.public_id,
            "ndata" => entity.ndata,
            "location" => location(entity.location),
          }.compact
        end
      end

      def notations(model)
        model.notations.map do |name, notation|
          {
            "name" => name,
            "system_id" => notation.system_id,
            "public_id" => notation.public_id,
            "location" => location(notation.location),
          }.compact
        end
      end

      def finding(item)
        {
          "message" => item.message.to_s,
          "line" => item.respond_to?(:line) ? item.line : nil,
          "column" => item.respond_to?(:column) ? item.column : nil,
          "file" => item.respond_to?(:file) ? item.file : nil,
        }.compact
      end

      def location(loc)
        return nil unless loc

        { "line" => loc.line, "column" => loc.column, "file" => loc.file }
          .compact
      end
    end
  end
end
