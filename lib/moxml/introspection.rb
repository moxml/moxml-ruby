# frozen_string_literal: true

module Moxml
  # Structured, serializable schema introspection (moxml#1004): the
  # versioned Schema IR v1 document consumed by canon's Schema IR
  # (moxml/canon#543). Every introspector returns a plain
  # JSON-serializable Hash (String keys) conforming to
  # data/schema-introspection-v1.json:
  #
  #     {"introspection_version" => 1,
  #      "schema_format" => "json_schema_2020_12" | "toml_mapping" |
  #                         "xsd" | "dtd" | "relax_ng" | "schematron",
  #      "dialect" => ..., "id" => ..., "title" => ..., "description" => ...,
  #      "schema" => { ... format-specific structured description ... }}
  #
  # moxml-ruby is the reference producer; moxml-rs mirrors the shape
  # (moxml/moxml-rs#110) and the pins live in
  # spec/consistency/schema_faces_spec.rb. SHACL and ShEx
  # introspection are engine-blocked (Moxml::SHACL / Moxml::ShEx raise
  # the named NotImplementedError; leptris/reptirs#3).
  module Introspection
    VERSION = 1
    JSON_SCHEMA_FORMAT = "json_schema_2020_12"
    TOML_MAPPING_FORMAT = "toml_mapping"

    autoload :JSONSchemaIntrospector, "moxml/introspection/json_schema"
    autoload :TOMLIntrospector, "moxml/introspection/toml"
    autoload :XSDIntrospector, "moxml/introspection/xsd"
    autoload :DTDIntrospector, "moxml/introspection/dtd"
    autoload :RelaxNGIntrospector, "moxml/introspection/relax_ng"
    autoload :SchematronIntrospector, "moxml/introspection/schematron"

    module_function

    # Introspects a JSON Schema 2020-12 document (JSON/YAML text or a
    # Ruby Hash).
    def json_schema(source)
      JSONSchemaIntrospector.introspect(source)
    end

    # Introspects a JSON Schema 2020-12 document as the TOML↔JSON
    # Schema mapping: each node carries its TOML-native type.
    def toml_schema(source)
      TOMLIntrospector.introspect(source)
    end

    # Introspects an XSD 1.0/1.1 schema source (the source document;
    # include/import members are listed, not resolved).
    def xsd(source, context: nil)
      XSDIntrospector.introspect(source, context: context)
    end

    # Introspects a DTD source (or a parsed Moxml::DTD::Model).
    def dtd(source)
      DTDIntrospector.introspect(source)
    end

    # Introspects a RELAX NG grammar or pattern source.
    def relax_ng(source, context: nil)
      RelaxNGIntrospector.introspect(source, context: context)
    end

    # Introspects a compiled Schematron schema (query binding, phases,
    # namespaces, patterns/rules/asserts).
    def schematron(source, context: nil)
      SchematronIntrospector.introspect(source, context: context)
    end

    # The common introspection envelope: version, schema format, the
    # optional identity/annotation fields and the format payload. nil
    # fields are omitted.
    def envelope(schema_format, schema:, dialect: nil, id: nil, title: nil,
                 description: nil)
      {
        "introspection_version" => VERSION,
        "schema_format" => schema_format,
        "dialect" => dialect,
        "id" => id,
        "title" => title,
        "description" => description,
        "schema" => schema,
      }.compact
    end

    # Coerces an XML schema source to a Moxml::Document (a Document
    # passes through; a Node uses its document).
    def document(source, context = nil)
      return source if source.is_a?(Moxml::Document)
      return source.document if source.is_a?(Moxml::Node)

      ctx = context || Moxml.new
      ctx.parse(source.is_a?(String) ? source : source.read)
    end

    # Element children of a node (skipping text/comments/PIs).
    def element_children(node)
      node.children.select(&:element?)
    end
  end
end
