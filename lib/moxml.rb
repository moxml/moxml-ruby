# frozen_string_literal: true

module Moxml
  class << self
    def new(adapter = nil, &block)
      context = Context.new(adapter)
      context.config.instance_eval(&block) if block
      context
    end

    def parse(xml, adapter: nil, **options)
      Context.new(adapter).parse(xml, options)
    end

    # The runtime capability report: one boolean per model capability
    # name, matching the report shape of the Rust, Python and
    # TypeScript runtimes (moxml-ruby#965).
    def capabilities(adapter: :leptris)
      Capabilities.report(adapter: adapter)
    end

    # Precono provider API: the frozen moxml profile fragment and its
    # declared channels. A host aggregates them into a Precono::Registry.
    def precono_profile
      Diagnostics.profile
    end

    def precono_channels
      Diagnostics.channels
    end

    # Fragment builder (#584): several sibling top-level nodes
    # serializing as standalone concatenated markup — no root, no
    # declaration. The metanorma #noko shape.
    #
    #   Moxml.fragment(:leptris) do
    #     element("p") { text("a") }
    #     element("p") { text("b") }
    #   end.to_xml # => "<p>a</p><p>b</p>"
    def fragment(adapter = nil, &block)
      builder = Builder.new(Context.new(adapter), fragment: true)
      builder.build(&block) if block
      builder
    end

    def configure
      yield Config.default if block_given?
    end

    def with_config(adapter_name = nil, strict_parsing = nil,
                    default_encoding = nil)
      original = Config.default
      saved_values = {
        adapter: original.adapter_name,
        strict_parsing: original.strict_parsing,
        default_encoding: original.default_encoding,
        default_indent: original.default_indent,
        default_line_ending: original.default_line_ending,
        entity_load_mode: original.entity_load_mode,
        restore_entities: original.restore_entities,
        namespace_validation_mode: original.namespace_validation_mode,
        entity_restoration_mode: original.entity_restoration_mode,
        preload_entity_sets: original.preload_entity_sets.dup,
      }
      saved_default_adapter = Config.stored_default_adapter

      configure do |config|
        config.adapter = adapter_name unless adapter_name.nil?
        config.strict_parsing = strict_parsing unless strict_parsing.nil?
        config.default_encoding = default_encoding unless default_encoding.nil?
      end

      yield if block_given?
    ensure
      # Config#default_adapter=(name) also stores the class-level
      # default; restore it (nil included) or the engine choice made
      # in the block outlives the block.
      Config.default_adapter = saved_default_adapter
      configure do |config|
        config.adapter = saved_values[:adapter]
        config.strict_parsing = saved_values[:strict_parsing]
        config.default_encoding = saved_values[:default_encoding]
        config.default_indent = saved_values[:default_indent]
        config.default_line_ending = saved_values[:default_line_ending]
        config.entity_load_mode = saved_values[:entity_load_mode]
        config.restore_entities = saved_values[:restore_entities]
        config.namespace_validation_mode = saved_values[:namespace_validation_mode]
        config.entity_restoration_mode = saved_values[:entity_restoration_mode]
        config.preload_entity_sets = saved_values[:preload_entity_sets]
      end
    end

    def preprocess_entities(xml)
      Adapter::Base.preprocess_entities(xml)
    end

    def restore_entities(text)
      Adapter::Base.restore_entities(text)
    end

    # ---- Format faces (moxml#941, moxml#942) ---------------------------

    # Parses the first document of a YAML stream to plain Ruby values
    # (Moxml::YAML.parse). +max_depth+ bounds nesting (0 = engine
    # default); `schema: :psych` selects the Psych-compatible schema
    # (see Moxml::YAML).
    def parse_yaml(input, max_depth: 0, schema: nil, permitted_classes: nil,
                   aliases: nil)
      YAML.parse(input, max_depth: max_depth, schema: schema,
                        permitted_classes: permitted_classes,
                        aliases: aliases)
    end

    # Every document of a YAML multi-document stream (moxml-ts
    # parseYamlAll; Moxml::YAML.parse_stream). Accepts the same schema
    # options as Moxml.parse_yaml.
    def parse_yaml_all(input, max_depth: 0, schema: nil,
                       permitted_classes: nil, aliases: nil)
      YAML.parse_stream(input, max_depth: max_depth, schema: schema,
                               permitted_classes: permitted_classes,
                               aliases: aliases)
    end

    # Serializes a Ruby value to YAML text.
    def serialize_yaml(value)
      YAML.serialize(value)
    end

    # Parses strict JSON to plain Ruby values. +strict+ rejects
    # duplicate object keys deterministically; +allow_duplicate_key+
    # selects last-value-wins (it wins when both are given). See
    # Moxml::JSON.parse.
    def parse_json(input, strict: false, allow_duplicate_key: false)
      JSON.parse(input, strict: strict,
                        allow_duplicate_key: allow_duplicate_key)
    end

    # Serializes a Ruby value to compact JSON (the model's default
    # non-finite policy: refuse NaN/Infinity). Moxml::JSON.serialize
    # takes the non_finite: policy.
    def serialize_json(value)
      JSON.serialize(value)
    end

    # Parses a TOML document to a Hash with String keys.
    def parse_toml(input)
      TOML.parse(input)
    end

    # Serializes a Hash to canonical TOML.
    def serialize_toml(value)
      TOML.serialize(value)
    end

    # Parses a CBOR data item to plain Ruby values (moxml#1003).
    def parse_cbor(input, strict: false)
      CBOR.parse(input, strict: strict)
    end

    # Serializes a Ruby value to deterministic CBOR bytes
    # (RFC 8949 §4.2.1, the Moxml::CBOR.serialize default).
    def serialize_cbor(value)
      CBOR.serialize(value)
    end

    # Lazy loading is the default: `require "moxml"` leaves every
    # autoload unresolved. Non-main Ractors cannot trigger autoload
    # (workers on Ruby < 3.4 call require, and Ruby 4.x raises
    # NameError on an unresolved autoload), so a host that spawns
    # worker Ractors calls {preload_for_ractors!} on the main Ractor
    # after requiring moxml and before creating workers. Adapter gems
    # stay lazy: Adapter.load resolves the adapter's own nested
    # autoloads on the main Ractor when an adapter is actually selected.
    def preload_for_ractors!
      preload_global_content!
      # Ruby < 3.4 cannot require or autoload from a worker Ractor,
      # so the format engines a worker's face call touches are loaded
      # and their autoloads resolved here, on the main Ractor. On
      # Ruby 3.4+ workers load the engines lazily themselves.
      if defined?(::Ractor) && RUBY_ENGINE == "ruby"
        major, minor = RUBY_VERSION.split(".").map(&:to_i)
        if major < 3 || (major == 3 && minor < 4)
          preload_engines_for_ractors!
        end
      end
      # Plain install-invariant tables are published shareable on the
      # loading Ractor; workers read them instead of rebuilding.
      Node.node_type_map
      Node.contract_modules
      nil
    end

    # Resolves the format engines' Ruby faces on the calling (main)
    # Ractor: requires each engine and resolves its autoloads so a
    # Ruby < 3.4 worker Ractor can call the format faces. Optional
    # engines (teptris) warm only when installed. Safe to call
    # repeatedly.
    def preload_engines_for_ractors!
      preload_engine_namespace(Formats.yeptris, {}.compare_by_identity)
      begin
        engine = Formats.teptris
      rescue Moxml::NotImplementedError
        engine = nil
      end
      preload_engine_namespace(engine, {}.compare_by_identity) if engine
      nil
    end

    # Resolves every autoload under +namespace+ (an engine gem's
    # namespace) on the calling Ractor. Engine internals load on the
    # main Ractor only; workers then read the resolved constants.
    def preload_engine_namespace(namespace, seen)
      return if seen[namespace]

      seen[namespace] = true
      namespace.constants(false).each do |name|
        value = begin
          namespace.const_get(name, false)
        rescue LoadError, NameError
          next
        end
        next unless value.is_a?(Module) &&
          value.name.to_s.start_with?("#{namespace.name}::")

        preload_engine_namespace(value, seen)
      end
    end

    # Resolves every autoloaded pure-Ruby moxml file on the calling
    # (main) Ractor. Adapter gems remain lazy. Used by
    # {preload_for_ractors!} and safe to call repeatedly.
    def preload_global_content!(namespace = Moxml, seen = {}.compare_by_identity)
      return if seen[namespace]

      seen[namespace] = true
      namespace.constants(false).each do |name|
        path = "#{namespace.name}::#{name}"
        # Adapter gems stay lazy: Adapter.load resolves the adapter's
        # own namespace (and the Customized<Name> helpers) on the
        # main Ractor when an adapter is actually selected.
        next if path == "Moxml::Adapter"
        next if path == "Moxml::Native"
        next if path.start_with?("Moxml::Adapter::Customized")

        value = begin
          namespace.const_get(name, false)
        rescue LoadError
          next
        end
        next unless value.is_a?(Module) &&
          value.name.to_s.start_with?("Moxml")
        # Compat shims are opt-in: the namespace file is loaded (so
        # its autoload resolves), but walking into it would load the
        # shim and install its top-level constant on `require "moxml"`.
        next if path == "Moxml::Compat"

        preload_global_content!(value, seen)
      end
    end
  end

  autoload :VERSION, "moxml/version"
  autoload :Config, "moxml/config"
  autoload :Diagnostics, "moxml/diagnostics"
  autoload :RactorLocal, "moxml/ractor_local"
  autoload :Capabilities, "moxml/capabilities"
  autoload :VersionCompare, "moxml/version_compare"
  autoload :Context, "moxml/context"
  autoload :ParsePolicy, "moxml/parse_policy"
  autoload :StrictWF, "moxml/strict_wf"
  autoload :Node, "moxml/node"
  autoload :Wrappers, "moxml/wrappers"
  autoload :NodeSet, "moxml/node_set"
  autoload :LazyNodeSet, "moxml/lazy_node_set"
  autoload :LazyBulkRows, "moxml/lazy_bulk_rows"
  autoload :Reader, "moxml/reader"
  autoload :Document, "moxml/document"
  autoload :Element, "moxml/element"
  autoload :Text, "moxml/text"
  autoload :Cdata, "moxml/cdata"
  autoload :Comment, "moxml/comment"
  autoload :Attribute, "moxml/attribute"
  autoload :AttributeResolver, "moxml/attribute_resolver"
  autoload :ProcessingInstruction, "moxml/processing_instruction"
  autoload :Declaration, "moxml/declaration"
  autoload :Namespace, "moxml/namespace"
  autoload :Doctype, "moxml/doctype"
  autoload :EntityReference, "moxml/entity_reference"
  autoload :DocumentBuilder, "moxml/document_builder"
  autoload :HtmlFragment, "moxml/html_fragment"
  autoload :HtmlFragmentContext, "moxml/html_fragment_context"
  autoload :HtmlEncoding, "moxml/html_encoding"
  autoload :HtmlSerializer, "moxml/html_serializer"
  autoload :HtmlTokenizer, "moxml/html_tokenizer"
  autoload :HtmlScripting, "moxml/html_scripting"
  autoload :DocumentFragment, "moxml/document_fragment"
  autoload :Css, "moxml/css"
  autoload :Builder, "moxml/builder"
  autoload :Entity, "moxml/entity"
  autoload :EntityRegistry, "moxml/entity_registry"
  autoload :SerializationCases, "moxml/serialization_cases"
  autoload :C14nCases, "moxml/c14n_cases"
  autoload :IdentityCases, "moxml/identity_cases"
  autoload :XsdStructuralCases, "moxml/xsd_structural_cases"
  autoload :NativeAttachment, "moxml/native_attachment"
  autoload :Native, "moxml/native"
  autoload :XmlUtils, "moxml/xml_utils"
  autoload :XmlEmitter, "moxml/xml_emitter"
  autoload :Materializer, "moxml/materializer"
  autoload :Plan, "moxml/plan"
  autoload :StructPlan, "moxml/struct_plan"
  autoload :Formats, "moxml/formats"
  autoload :Engines, "moxml/engines"
  autoload :YAML, "moxml/yaml"
  autoload :JSON, "moxml/json"
  autoload :TOML, "moxml/toml"
  autoload :CBOR, "moxml/cbor"
  autoload :JSONLD, "moxml/jsonld"
  autoload :RDF, "moxml/rdf"
  autoload :Adapter, "moxml/adapter"
  autoload :XPath, "moxml/xpath"
  autoload :XPath2, "moxml/xpath2"
  autoload :SAX, "moxml/sax"
  autoload :Streaming, "moxml/streaming"
  autoload :Signature, "moxml/signature"
  autoload :Encryption, "moxml/encryption"
  autoload :C14n, "moxml/c14n"
  autoload :Reference, "moxml/reference"
  autoload :XSLT, "moxml/xslt"
  autoload :XSLT2, "moxml/xslt2"
  autoload :Compat, "moxml/compat"
  autoload :XSD, "moxml/xsd"
  autoload :RelaxNG, "moxml/relaxng"
  autoload :Schematron, "moxml/schematron"
  autoload :JSONSchema, "moxml/json_schema"
  autoload :Introspection, "moxml/introspection"
  autoload :SHACL, "moxml/shacl"
  autoload :ShEx, "moxml/shex"
  autoload :Validation, "moxml/validation"
  autoload :DTD, "moxml/dtd"
  autoload :Catalog, "moxml/catalog"
  autoload :XInclude, "moxml/xinclude"
  autoload :NamespaceFixup, "moxml/namespace_fixup"

  # Error hierarchy — each subclass autoloads from the same file
  autoload :Error, "moxml/error"
  autoload :NotImplementedError, "moxml/error"
  autoload :ValidationError, "moxml/error"
  autoload :ParseError, "moxml/error"
  autoload :DocumentStructureError, "moxml/error"
  autoload :NamespaceError, "moxml/error"
  autoload :XPathError, "moxml/error"
  autoload :AdapterError, "moxml/error"
  autoload :XsltError, "moxml/error"
  autoload :ParsePolicyError, "moxml/error"
  autoload :DoctypeForbiddenError, "moxml/error"
  autoload :ExternalEntityError, "moxml/error"
  autoload :EntityLimitError, "moxml/error"
  autoload :DepthLimitError, "moxml/error"
  autoload :InvalidEncodingError, "moxml/error"
  autoload :UndefinedEntityError, "moxml/error"
  autoload :UnboundPrefixError, "moxml/error"
  autoload :DuplicateAttributeError, "moxml/error"
  autoload :NamespaceViolationError, "moxml/error"
  autoload :CatalogError, "moxml/error"
  autoload :XIncludeError, "moxml/error"
  autoload :FormatParseError, "moxml/error"
  autoload :FormatSerializationError, "moxml/error"
  autoload :SchemaError, "moxml/error"
  autoload :EngineError, "moxml/error"
  autoload :EngineSelectionError, "moxml/error"
  autoload :EngineCompatibilityError, "moxml/error"

  # Ruby < 3.4 cannot trigger autoload in a non-main Ractor (it raises
  # Ractor::UnsafeError), so those versions preload here to preserve the
  # historical worker contract. Ruby 3.4+ autoloads from any Ractor, so
  # loading stays lazy and Ractor hosts need no explicit preload.
  if defined?(::Ractor) && RUBY_ENGINE == "ruby"
    major, minor = RUBY_VERSION.split(".").map(&:to_i)
    if major < 3 || (major == 3 && minor < 4)
      preload_global_content!
      Node.node_type_map
      Node.contract_modules
    end
  end
end
