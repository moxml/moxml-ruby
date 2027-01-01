# frozen_string_literal: true

# The model-coverage matrix (TODO.sota/01, TODO.sota/07): every face
# family of the processing model mapped to the normative section it
# cites, the pin that enforces it, and per-adapter dispositions
# (registered divergence or named loud error). One source of truth for
# the audit, the model-document pin lists, and the published coverage
# page.
module ModelCoverage
  MODEL_COVERAGE_MATRIX = {
    "document order and children listing" => {
      section: "Document order and traversal",
      pin: "spec/consistency/adapter_parity_spec.rb",
    },
    "document order of mixed node-sets" => {
      section: "Document order and traversal",
      pin: "spec/consistency/xpath_idioms_spec.rb",
    },
    "name resolution" => {
      section: "Names and namespaces",
      pin: "spec/consistency/xpath_idioms_spec.rb",
    },
    "namespace resolution and bindings normalization" => {
      section: "Names and namespaces",
      pin: "spec/consistency/xpath_idioms_spec.rb",
    },
    "namespace declaration writes" => {
      section: "Names and namespaces",
      pin: "spec/consistency/namespace_declarations_spec.rb",
    },
    "namespace declaration removal" => {
      section: "Names and namespaces",
      pin: "spec/consistency/namespace_declarations_spec.rb",
      loud: { nokogiri: "Moxml::NotImplementedError",
              libxml: "Moxml::NotImplementedError" },
    },
    "default declaration reach" => {
      section: "Names and namespaces",
      pin: "spec/consistency/namespace_declarations_spec.rb",
    },
    "attribute access" => {
      section: "Access semantics",
      pin: "spec/moxml/attribute_resolver_spec.rb",
    },
    "text/content/raw_content" => {
      section: "Access semantics",
      pin: "spec/moxml/text_spec.rb",
    },
    "parsing modes and diagnostics" => {
      section: "Parsing",
      pin: "spec/moxml/document_parse_diagnostics_spec.rb",
    },
    "EOL normalization" => {
      section: "Parsing",
      pin: "spec/consistency/eol_normalization_spec.rb",
    },
    "entity modes" => {
      section: "Parsing",
      pin: "spec/moxml/entity_spec.rb",
    },
    "entity marker collision (GHSA-rxc2-66gj-vrmx)" => {
      section: "Parsing",
      pin: "spec/moxml/entity_marker_collision_spec.rb",
    },
    "entity marker keys (per document)" => {
      section: "Parsing",
      pin: "spec/moxml/entity_marker_key_spec.rb",
    },
    "document base URI" => {
      section: "Parsing",
      pin: "spec/consistency/base_uri_spec.rb",
    },
    "XPath evaluation and declared idioms" => {
      section: "XPath evaluation",
      pin: "spec/consistency/xpath_idioms_spec.rb",
    },
    "XPath 2.0/3.1 reference subset" => {
      section: "XPath evaluation",
      pin: "spec/consistency/xpath2_spec.rb",
    },
    "serialization shapes (xml/html/xhtml)" => {
      section: "Serialization",
      pin: "spec/moxml/xhtml_output_spec.rb",
    },
    "indentation knobs" => {
      section: "Serialization",
      pin: "spec/moxml/to_html_spec.rb",
      exempt: { libxml: "D-09", leptris: "D-09" },
    },
    "canonicalization" => {
      section: "Canonicalization",
      pin: "spec/moxml/c14n/adapter_delegation_spec.rb",
    },
    "XSLT" => {
      section: "XSLT",
      pin: "spec/consistency/xslt_spec.rb",
      loud: { rexml: "Moxml::NotImplementedError",
              libxml: "Moxml::NotImplementedError" },
    },
    "XML catalogs (OASIS XML Catalogs 1.1)" => {
      section: "XML catalogs (OASIS XML Catalogs 1.1)",
      pin: "spec/moxml/catalog/resolver_spec.rb",
    },
    "XML catalog integration (DTD, entities, XSD, XSLT)" => {
      section: "XML catalogs (OASIS XML Catalogs 1.1)",
      pin: "spec/moxml/catalog_integration_spec.rb",
    },
    "XInclude (XInclude 1.0)" => {
      section: "XInclude (XInclude 1.0)",
      pin: "spec/moxml/x_include_spec.rb",
    },
    "SAX" => {
      section: "SAX",
      pin: "spec/moxml/sax_spec.rb",
    },
    "materialization" => {
      section: "Materialization",
      pin: "spec/moxml/plan_conformance_spec.rb",
    },
    "validation" => {
      section: "Validation",
      pin: "spec/moxml/xsd_spec.rb",
    },
    "validation under-detections" => {
      section: "Validation",
      pin: "spec/moxml/xsd_underdetection_spec.rb",
    },
    "validation version reporting" => {
      section: "Validation",
      pin: "spec/moxml/xsd_version_spec.rb",
    },
    "validation engine metadata" => {
      section: "Validation",
      pin: "spec/moxml/xsd_engine_meta_spec.rb",
    },
    "validation regex dismissal" => {
      section: "Validation",
      pin: "spec/moxml/xsd_regex_spec.rb",
    },
    "validation builtin lexical table" => {
      section: "Validation",
      pin: "spec/moxml/xsd_builtin_lexical_spec.rb",
    },
    "validation schema sets" => {
      section: "Validation",
      pin: "spec/moxml/xsd_set_spec.rb",
    },
    "validation substitution dismissal" => {
      section: "Validation",
      pin: "spec/moxml/xsd_substitution_spec.rb",
    },
    "validation schema compile constraints" => {
      section: "Validation",
      pin: "spec/moxml/xsd_schema_constraints_spec.rb",
    },
    "validation XSD 1.1 core" => {
      section: "Validation",
      pin: "spec/moxml/xsd11_spec.rb",
    },
    "untrusted-document profile" => {
      section: "Security: the untrusted-document profile",
      pin: "spec/consistency/security_profile_spec.rb",
    },
    "loud capability contracts" => {
      section: "Errors and loud degradation",
      pin: "spec/consistency/loud_degradation_spec.rb",
    },
    "engine capability report" => {
      section: "Errors and loud degradation",
      pin: "spec/moxml/adapter_capabilities_spec.rb",
    },
    "data format faces (JSON, YAML, TOML)" => {
      section: "Data format faces (JSON, YAML, TOML)",
      pin: "spec/consistency/format_faces_spec.rb",
    },
    "JSON format face" => {
      section: "Data format faces (JSON, YAML, TOML)",
      pin: "spec/moxml/json_face_spec.rb",
    },
    "YAML format face" => {
      section: "Data format faces (JSON, YAML, TOML)",
      pin: "spec/moxml/yaml_face_spec.rb",
    },
    "TOML format face" => {
      section: "Data format faces (JSON, YAML, TOML)",
      pin: "spec/moxml/toml_face_spec.rb",
    },
    "data format faces (CBOR, JSON-LD, RDF)" => {
      section: "Data format faces — CBOR, JSON-LD and RDF",
      pin: "spec/consistency/cbor_face_spec.rb",
    },
    "CBOR format face" => {
      section: "Data format faces — CBOR, JSON-LD and RDF",
      pin: "spec/moxml/cbor_face_spec.rb",
    },
    "JSON-LD and RDF engine blockers" => {
      section: "Data format faces — CBOR, JSON-LD and RDF",
      pin: "spec/moxml/jsonld_rdf_faces_spec.rb",
    },
    "schema faces and introspection" => {
      section: "Schema faces — JSON Schema 2020-12 and introspection",
      pin: "spec/consistency/schema_faces_spec.rb",
    },
    "JSON Schema 2020-12 face" => {
      section: "Schema faces — JSON Schema 2020-12 and introspection",
      pin: "spec/moxml/json_schema_spec.rb",
    },
    "schema introspection" => {
      section: "Schema faces — JSON Schema 2020-12 and introspection",
      pin: "spec/moxml/introspection_spec.rb",
    },
    "SHACL and ShEx blockers" => {
      section: "Schema faces — JSON Schema 2020-12 and introspection",
      pin: "spec/moxml/shacl_shex_spec.rb",
    },
    "engine selection and capability manifests" => {
      section: "Engine selection, capability manifests and lane parity",
      pin: "spec/moxml/engine_registry_spec.rb",
    },
    "leptris lane parity" => {
      section: "Engine selection, capability manifests and lane parity",
      pin: "spec/consistency/lane_parity_spec.rb",
    },
    "FFI-only lane degradation" => {
      section: "Engine selection, capability manifests and lane parity",
      pin: "spec/moxml/adapter/leptris_ffi_lane_spec.rb",
    },
  }.freeze

  # Normative sections that are not face families (meta/apparatus).
  MODEL_COVERAGE_NON_FACE = [
    "Status and precedence",
    "Mission and invariant",
    "Object model",
    "Source spans and diagnostics",
    "The data plane (row contracts)",
    "Performance: a declared, non-semantic channel",
  ].freeze

  MODEL_COVERAGE_ADAPTERS = %i[nokogiri rexml libxml leptris].freeze

  module_function

  def families
    MODEL_COVERAGE_MATRIX.keys
  end

  def sections
    MODEL_COVERAGE_MATRIX.values.map { |cell| cell[:section] }.uniq
  end

  def pins_for(section)
    MODEL_COVERAGE_MATRIX.values.select { |cell| cell[:section] == section }
      .filter_map { |cell| cell[:pin] }.uniq.sort
  end

  def disposition(family, adapter)
    cell = MODEL_COVERAGE_MATRIX.fetch(family)
    if (id = (cell[:exempt] || {})[adapter])
      [:specd, id]
    elsif (error = (cell[:loud] || {})[adapter])
      [:loud, error]
    else
      [:equivalent, nil]
    end
  end

  def cell_text(family, adapter)
    kind, detail = disposition(family, adapter)
    case kind
    when :specd then detail
    when :loud then "loud (#{detail.split('::').last})"
    else "equivalent"
    end
  end

  # The published page block, deterministic (no clock, no engine
  # versions): the page is a view of the committed matrix and register,
  # so a data change without regeneration fails CI.
  def render_page_block
    lines = []
    lines << "Generated by `bundle exec rake docs:coverage` from the " \
             "coverage matrix and the divergence register. Do not edit " \
             "by hand: `spec/consistency/published_docs_spec.rb` fails " \
             "when this block is stale."
    lines << ""
    lines << %([cols="4#{',1' * MODEL_COVERAGE_ADAPTERS.size}",options="header"])
    lines << "|==="
    lines << "| Face family | " \
             "#{MODEL_COVERAGE_ADAPTERS.map { |adapter| adapter.to_s.tr('_', ' ') }.join(' | ')}"
    families.each do |family|
      lines << "| #{family} | " \
               "#{MODEL_COVERAGE_ADAPTERS.map { |adapter| cell_text(family, adapter) }.join(' | ')}"
    end
    lines << "|==="
    lines << ""
    lines << "*equivalent* — all adapters answer the same observable " \
             "result. *loud (...)* — the adapter raises the named error " \
             "for that face. *D-NN* — a registered divergence in " \
             "link:divergences.html[the register], with its rationale. " \
             "Every cell cites a pin; see the processing model's " \
             "`Pins::` line for the enforcing specs."
    lines.join("\n")
  end
end
