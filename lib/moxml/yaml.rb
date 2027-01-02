# frozen_string_literal: true

# rubocop:disable Naming/VariableNumber -- YAML schema names core_12 /
# compat_11 are cross-runtime contract names (moxml#1035)

require "date"

module Moxml
  # The YAML format face (moxml#941, moxml#1002, moxml#1035) over the
  # yeptris engine. Mirrors moxml-rs `moxml::yaml` (parse, parse_stream,
  # serialize, document) and moxml-ts (parseYaml, parseYamlAll,
  # serializeYaml).
  #
  # The default `schema: :core_12` materializes YAML 1.2 core-schema
  # values — the same calls the conformance runners drive: mappings are
  # Hash, sequences Array, scalars convert by their resolved tag
  # (:null, :bool, :int, :float; any other tag keeps the scalar text, so
  # timestamps and binary are not coerced into Ruby classes), and
  # aliases resolve through alias_target to the aliased value (the same
  # object in the returned tree).
  #
  # `schema: :psych` (its alias `:compat_11` is the engine's name for
  # the same mode) selects the Psych/libyaml-compatible schema: YAML
  # 1.1 booleans (yes/no/on/off), ISO dates/timestamps as Date/Time,
  # `:symbol` scalars as Symbol (keys included), hetero keys, expanded
  # merge keys and resolved aliases — byte/behavior parity with
  # `Yeptris::YAML.load` and `Psych.safe_load(..., permitted_classes:
  # [Symbol, Date, Time], aliases: true)`. `permitted_classes:`
  # (default [Symbol, Date, Time]) and `aliases:` (default true) mirror
  # the Psych safe_load switches; passing either without an explicit
  # `schema:` implies `:psych`.
  #
  # The document model itself stays observable through
  # {Moxml::YAML::Document#root} and {Moxml::YAML::Node}: node kind,
  # resolved and explicit tags, anchor names, scalar style, alias
  # targets and the mapping/sequence children. In the `:core_12`
  # model a YAML 1.1 merge key is preserved: `<<` is a plain string key
  # whose value is the alias node.
  #
  # +max_depth+ bounds nesting (the engine's depth limit; 0 = the
  # engine default) and raises FormatParseError with reason
  # :depth_limit.
  module YAML
    autoload :Node, "moxml/yaml/node"

    # Implicit-typing schemas accepted by parse/parse_stream/document.
    # :core_12 is the default (the conformance runner's schema);
    # :psych is the Psych/libyaml-compatible schema (moxml#1035).
    SCHEMAS = %i[core_12 psych].freeze

    # Accepted schema spellings that resolve to a canonical schema name:
    # :compat_11 is the engine's (and moxml-rs's) name for :psych.
    SCHEMA_ALIASES = { compat_11: :psych }.freeze

    # The engine's schema names for each canonical schema.
    ENGINE_SCHEMAS = { core_12: :core_12, psych: :compat_11 }.freeze

    # The Psych schema's default permitted classes (the canon
    # safe_load set: symbols, dates and timestamps).
    PSYCH_PERMITTED_CLASSES = [::Symbol, ::Date, ::Time].freeze

    module_function

    # Parses the first document of a YAML stream to plain Ruby values.
    # Raises Moxml::FormatParseError on invalid YAML (including
    # ill-formed UTF-8, which the engine's document parser rejects with
    # the byte offset). +max_depth+ bounds nesting (0 = engine
    # default). `schema: :psych` selects the Psych-compatible schema
    # (see the module documentation); `permitted_classes:` and
    # `aliases:` tune it.
    def parse(input, max_depth: 0, schema: nil, permitted_classes: nil,
              aliases: nil)
      source = Formats.read_source(input)
      schema = resolve_schema(schema, permitted_classes, aliases)
      if schema == :core_12
        return parse_core(source, max_depth: max_depth)
      end

      parse_psych(source, max_depth: max_depth,
                          permitted_classes: permitted_classes, aliases: aliases)
    end

    # Every document of a multi-document stream, in order: [] for an
    # empty stream, nil for an explicit empty document. Mirrors
    # moxml-rs `yaml::parse_stream` and moxml-ts `parseYamlAll`.
    # Accepts the same schema options as {.parse}.
    def parse_stream(input, max_depth: 0, schema: nil, permitted_classes: nil,
                     aliases: nil)
      source = Formats.read_source(input)
      schema = resolve_schema(schema, permitted_classes, aliases)
      if schema == :core_12
        return parse_stream_core(source, max_depth: max_depth)
      end

      parse_stream_psych(source, max_depth: max_depth,
                                 permitted_classes: permitted_classes,
                                 aliases: aliases)
    end

    # Serializes a Ruby value to YAML text. +header: true+ emits the
    # canonical document-start header (`---`) through the engine
    # emitter — byte-identical to
    # `Yeptris::YAML.dump(value, header: true)` (top-level nil is the
    # canonical `"--- \n"` document, root scalars `"--- abc\n"`);
    # the default keeps the round-trip bytes without a header
    # (moxml-ruby#1033).
    def serialize(value, header: false)
      engine = Formats.yeptris
      begin
        engine::YAML.dump(value, header: header)
      rescue ::Yeptris::Error, ArgumentError, ::EncodingError => e
        raise Formats.serialization_error(:yaml, e)
      end
    end

    # Parses a YAML stream into a retained Document handle; nil for an
    # empty stream (no documents). Mirrors moxml-rs
    # `yaml::document`. Accepts the same schema options as {.parse};
    # the document's values, nodes and schema follow the selected
    # schema.
    def document(input, max_depth: 0, schema: nil, permitted_classes: nil,
                 aliases: nil)
      source = Formats.read_source(input)
      schema = resolve_schema(schema, permitted_classes, aliases)
      if schema == :core_12
        return document_core(source, max_depth: max_depth)
      end

      document_psych(source, max_depth: max_depth,
                             permitted_classes: permitted_classes,
                             aliases: aliases)
    end

    # The default YAML 1.2 core-schema parse (moxml#1002).
    def parse_core(source, max_depth:)
      native = parse_document(source, max_depth: max_depth)
      return nil if native.nil?

      begin
        root = native.root(0)
        root.nil? ? nil : core_value(root)
      ensure
        native.free
      end
    end

    # The default YAML 1.2 core-schema stream parse.
    def parse_stream_core(source, max_depth:)
      native = parse_document(source, max_depth: max_depth)
      return [] if native.nil?

      begin
        Array.new(native.document_count) do |index|
          root = native.root(index)
          root.nil? ? nil : core_value(root)
        end
      ensure
        native.free
      end
    end

    # The default YAML 1.2 core-schema retained document.
    def document_core(source, max_depth:)
      native = parse_document(source, max_depth: max_depth)
      native.nil? ? nil : Document.new(native, schema: :core_12)
    end

    # Resolves the schema/options tuple to a canonical schema name:
    # :core_12 or :psych. Passing permitted_classes: or aliases: without
    # schema: selects :psych; contradictions raise ArgumentError.
    def resolve_schema(schema, permitted_classes, aliases)
      resolved =
        if schema.nil?
          permitted_classes.nil? && aliases.nil? ? :core_12 : :psych
        else
          SCHEMA_ALIASES.fetch(schema, schema)
        end
      unless SCHEMAS.include?(resolved)
        raise ArgumentError,
              "schema: must be one of #{SCHEMAS.join(', ')} " \
              "(or its alias :compat_11; got #{schema.inspect})"
      end
      if resolved == :core_12 && (!permitted_classes.nil? || !aliases.nil?)
        raise ArgumentError,
              "permitted_classes: and aliases: require schema: :psych"
      end
      resolved
    end

    # Psych-schema single-document parse: the engine's native fast load
    # when the default permitted classes and aliases are in effect,
    # otherwise the engine's Psych safe_load path.
    def parse_psych(source, max_depth:, permitted_classes:, aliases:)
      Formats.ensure_utf8!(source, :yaml)
      effective_aliases = psych_aliases(aliases)
      if max_depth.positive?
        return psych_document_value(source, max_depth: max_depth,
                                            permitted_classes: permitted_classes,
                                            aliases: effective_aliases)
      end
      if effective_aliases && psych_permits_default_classes?(permitted_classes)
        return psych_load(source)
      end

      psych_safe_load(source, permitted_classes: permitted_classes,
                              aliases: effective_aliases)
    end

    # The Psych-schema stream parse: the engine's native load_stream
    # (which yields [] for an empty stream and nil for an empty
    # document, like Psych.load_stream), with the permitted-class and
    # alias restrictions applied when requested.
    def parse_stream_psych(source, max_depth:, permitted_classes:, aliases:)
      Formats.ensure_utf8!(source, :yaml)
      effective_aliases = psych_aliases(aliases)
      if max_depth.positive?
        return psych_stream_values(source, max_depth: max_depth,
                                           permitted_classes: permitted_classes,
                                           aliases: effective_aliases)
      end
      validate_psych_stream_aliases!(source, max_depth: 0) unless effective_aliases
      engine = Formats.yeptris
      docs =
        begin
          engine::YAML.load_stream(source, schema: :compat_11)
        rescue ::Yeptris::ParseError => e
          raise Formats.yaml_parse_error(e, source)
        end
      if permitted_classes && !psych_permits_default_classes?(permitted_classes)
        docs.each { |doc| check_psych_permitted!(doc, permitted_classes) }
      end
      docs
    end

    # The Psych-schema retained document. Alias and permitted-class
    # restrictions are checked eagerly (when requested) so the handle
    # never exposes values outside the selected policy.
    def document_psych(source, max_depth:, permitted_classes:, aliases:)
      Formats.ensure_utf8!(source, :yaml)
      effective_aliases = psych_aliases(aliases)
      native = parse_document(source, max_depth: max_depth, schema: :psych)
      return nil if native.nil?

      begin
        ensure_psych_aliases!(native) unless effective_aliases
        if permitted_classes && !psych_permits_default_classes?(permitted_classes)
          Array.new(native.document_count) do |index|
            root = native.root(index)
            check_psych_permitted!(root && psych_value(root),
                                   permitted_classes)
          end
        end
      rescue StandardError
        native.free
        raise
      end
      Document.new(native, schema: :psych)
    end

    # The Psych-schema data-model conversion over an engine node. The
    # engine's own recursive Node#to_ruby falls back to its per-node
    # walk for documents it cannot marshal (timestamps, merge keys), and
    # that walk mis-coerces YAML 1.1 soft booleans (`y`/`n`) and
    # rejects binary integers; each scalar here is materialized through
    # the node's own scalar lane (matching Yeptris::YAML.load) and
    # mappings expand `<<` merges like Psych.
    def psych_value(node, memo = {}.compare_by_identity)
      node = node.alias_target while node.kind == :alias
      return memo[node] if memo.key?(node)

      case node.kind
      when :mapping
        psych_mapping_value(node, memo)
      when :sequence
        sequence = []
        memo[node] = sequence
        node.each { |item| sequence << psych_value(item, memo) }
        sequence
      when :scalar
        node.to_ruby
      else
        raise FormatParseError.new(
          "unsupported YAML node kind #{node.kind.inspect}",
          format: :yaml,
        )
      end
    end

    def psych_mapping_value(node, memo)
      mapping = {}
      memo[node] = mapping
      node.each_pair do |key_node, value_node|
        key = psych_value(key_node, memo)
        value = psych_value(value_node, memo)
        if psych_merge_key?(key_node, key)
          psych_merge!(mapping, value_node, value)
        else
          mapping[key] = value
        end
      end
      mapping
    end

    # `<<` is a merge key under the Psych schema unless the key node
    # carries the string tag (quoted or explicit !!str).
    def psych_merge_key?(node, key)
      key == "<<" && node.tag_id != :str
    end

    # Psych's revive_hash merge arm: a mapping or alias merges its
    # mapping, a sequence of mappings merges in reverse order; a
    # non-mapping keeps the literal `<<` pair.
    def psych_merge!(mapping, value_node, value)
      if %i[alias mapping].include?(value_node.kind)
        mapping.merge!(value)
      elsif value_node.kind == :sequence
        merged = {}
        value.reverse_each { |entry| merged.merge!(entry) }
        mapping.merge!(merged)
      else
        mapping["<<"] = value
      end
    rescue TypeError
      mapping["<<"] = value
    end

    # The engine's fast Psych-schema load (moxml#1035 parity target:
    # Yeptris::YAML.load); errors translate to FormatParseError.
    def psych_load(source)
      engine = Formats.yeptris
      begin
        engine::YAML.load(source, schema: :compat_11)
      rescue ::Yeptris::ParseError => e
        raise Formats.yaml_parse_error(e, source)
      end
    end

    # The engine's Psych safe_load (permitted classes / aliases
    # enforcement), translated to the face's error taxonomy.
    def psych_safe_load(source, permitted_classes:, aliases:)
      engine = Formats.yeptris
      permitted = permitted_classes || PSYCH_PERMITTED_CLASSES
      value =
        begin
          engine::YAML.safe_load(source, permitted_classes: permitted,
                                         aliases: aliases)
        rescue ::Yeptris::ParseError, ::Yeptris::Psych::SyntaxError => e
          raise Formats.yaml_parse_error(e, source)
        rescue ::Yeptris::Psych::DisallowedClass => e
          raise psych_disallowed_class_error(e.message)
        rescue ::Yeptris::Psych::AliasesError
          raise psych_aliases_disabled_error
        end
      check_psych_permitted!(value, permitted_classes) if permitted_classes
      value
    end

    # The Psych-schema single-document value with max_depth: through
    # the engine document parser (the depth limit lives there) and the
    # native Psych conversion.
    def psych_document_value(source, max_depth:, permitted_classes:, aliases:)
      native = parse_document(source, max_depth: max_depth, schema: :psych)
      return nil if native.nil?

      begin
        ensure_psych_aliases!(native) unless aliases
        value = native.root(0)&.to_ruby
        check_psych_permitted!(value, permitted_classes) if permitted_classes
        value
      ensure
        native.free
      end
    end

    # Every Psych-schema document value with max_depth: through the
    # engine document parser.
    def psych_stream_values(source, max_depth:, permitted_classes:, aliases:)
      native = parse_document(source, max_depth: max_depth, schema: :psych)
      return [] if native.nil?

      begin
        ensure_psych_aliases!(native) unless aliases
        Array.new(native.document_count) do |index|
          value = native.root(index)&.to_ruby
          check_psych_permitted!(value, permitted_classes) if permitted_classes
          value
        end
      ensure
        native.free
      end
    end

    # Parses the stream through the engine's document parser (the
    # conformance runners' entry point: it validates UTF-8 and stream
    # structure and reports positions). +schema+ is a face schema name
    # (:core_12 or :psych) mapped to the engine's name. Raises
    # FormatParseError.
    def parse_document(source, max_depth: 0, schema: :core_12)
      engine = Formats.yeptris
      engine_schema = ENGINE_SCHEMAS.fetch(schema, schema)
      begin
        engine::Document.parse(source, schema: engine_schema,
                                       max_depth: max_depth)
      rescue ::Yeptris::ParseError => e
        raise Formats.yaml_parse_error(e, source)
      end
    end

    # The Psych schema resolves aliases unless the caller opts out
    # (`aliases: false`); nil selects the default true.
    def psych_aliases(aliases)
      aliases.nil? || aliases
    end

    # true when the permitted-class set keeps the Psych schema's
    # default classes (Symbol, Date, Time) — no class gating needed.
    def psych_permits_default_classes?(permitted_classes)
      return true if permitted_classes.nil?

      PSYCH_PERMITTED_CLASSES.all? do |klass|
        permitted_classes.include?(klass)
      end
    end

    # Rejects values outside the permitted-class set with the same
    # class wording Psych uses (the engine's safe_load gates Date/Time;
    # this also gates Symbol, which Psych's safe_load refuses unless it
    # is permitted).
    def check_psych_permitted!(value, permitted_classes)
      return if psych_permits_default_classes?(permitted_classes)

      stack = [value]
      seen = {}.compare_by_identity
      until stack.empty?
        item = stack.pop
        case item
        when Hash
          next if seen[item]

          seen[item] = true
          item.each do |key, entry|
            stack.push(key)
            stack.push(entry)
          end
        when Array
          next if seen[item]

          seen[item] = true
          stack.concat(item)
        when ::Symbol, ::Date, ::Time
          next if permitted_classes.any? { |klass| klass === item }

          raise psych_disallowed_class_error(
            "Tried to load unspecified class: #{item.class}",
          )
        end
      end
    end

    # Walks every document's node tree and raises when any alias node
    # is present (aliases: false).
    def ensure_psych_aliases!(native)
      Array.new(native.document_count) do |index|
        root = native.root(index)
        raise psych_aliases_disabled_error if root && psych_alias_node?(root)
      end
    end

    # true when the node tree contains an alias node anywhere.
    def psych_alias_node?(node)
      case node.kind
      when :alias
        true
      when :mapping
        node.each_pair.any? do |key, value|
          psych_alias_node?(key) || psych_alias_node?(value)
        end
      when :sequence
        node.each.any? { |item| psych_alias_node?(item) }
      else
        false
      end
    end

    # Validates a stream's nodes for alias use when aliases: false.
    def validate_psych_stream_aliases!(source, max_depth:)
      native = parse_document(source, max_depth: max_depth, schema: :psych)
      return if native.nil?

      begin
        ensure_psych_aliases!(native)
      ensure
        native.free
      end
    end

    def psych_disallowed_class_error(message)
      FormatParseError.new(message, format: :yaml,
                                    reason: :disallowed_class)
    end

    def psych_aliases_disabled_error
      FormatParseError.new(
        "Alias parsing was not enabled for the Psych schema; " \
        "pass aliases: true to resolve aliases",
        format: :yaml, reason: :aliases_disabled,
      )
    end

    # The YAML 1.2 core data-model conversion over an engine node (the
    # conformance runners' core_value convention). +memo+ is keyed by
    # node identity so aliases resolve to the same Ruby object and
    # cyclic aliases terminate.
    def core_value(node, memo = {}.compare_by_identity)
      node = node.alias_target while node.kind == :alias
      return memo[node] if memo.key?(node)

      case node.kind
      when :mapping
        mapping = {}
        memo[node] = mapping
        node.each_pair do |key_node, value_node|
          mapping[core_value(key_node, memo)] = core_value(value_node, memo)
        end
        mapping
      when :sequence
        sequence = []
        memo[node] = sequence
        node.each { |item| sequence << core_value(item, memo) }
        sequence
      when :scalar
        scalar_value(node)
      else
        raise FormatParseError.new(
          "unsupported YAML node kind #{node.kind.inspect}",
          format: :yaml,
        )
      end
    end

    def scalar_value(node)
      case node.tag_id
      when :null then nil
      when :bool then %w[true True TRUE].include?(node.value)
      when :int
        Integer(node.value.delete("_"), exception: false) || node.value
      when :float then float_value(node.value)
      else node.value
      end
    end

    def float_value(text)
      squeezed = text.delete("_")
      case squeezed
      when ".inf", ".Inf", ".INF", "+.inf", "+.Inf", "+.INF"
        Float::INFINITY
      when "-.inf", "-.Inf", "-.INF"
        -Float::INFINITY
      when ".nan", ".NaN", ".NAN"
        Float::NAN
      else
        Float(squeezed, exception: false) || text
      end
    end

    # A parsed YAML stream (moxml-rs `yaml::Document`): the retained
    # engine document whose document values and document-model nodes
    # materialize on demand.
    class Document
      # The implicit-typing schema this document was parsed with:
      # :core_12 (default) or :psych.
      attr_reader :schema

      def self.parse(input, max_depth: 0, schema: nil, permitted_classes: nil,
                     aliases: nil)
        Moxml::YAML.document(input, max_depth: max_depth, schema: schema,
                                    permitted_classes: permitted_classes,
                                    aliases: aliases)
      end

      def initialize(native, schema: :core_12)
        @native = native
        @schema = schema
      end

      # Number of documents in the stream.
      def document_count
        @native.document_count
      end

      # The document-model root node of stream document +index+
      # (0-based; nil when the index is out of range): a
      # {Moxml::YAML::Node} preserving kind, tags, anchor and alias
      # targets. The node borrows this document — release the
      # document only when the nodes are no longer read.
      def root(index = 0)
        root = @native.root(index)
        root && Node.new(root, self)
      end

      # The Ruby value of stream document +index+ (0-based; nil when
      # the index is out of range).
      def value(index = 0)
        root = @native.root(index)
        root && convert_node(root)
      end

      # Every document's Ruby value, in stream order.
      def documents
        Array.new(document_count) { |index| value(index) }
      end

      # Converts one native engine node to this document's schema
      # value: the Psych semantics under :psych (dates, times, symbols,
      # merge keys, hetero keys), the core_value convention under
      # :core_12.
      def convert_node(node)
        if @schema == :psych
          Moxml::YAML.psych_value(node)
        else
          Moxml::YAML.core_value(node)
        end
      end

      # Converts one native scalar node by this document's schema.
      def convert_scalar(node)
        @schema == :psych ? node.to_ruby : Moxml::YAML.scalar_value(node)
      end

      # The stream's canonical YAML text (the engine's emitter).
      def dump(canonical: false)
        @native.serialize(canonical: canonical)
      rescue ::Yeptris::Error => e
        raise Formats.serialization_error(:yaml, e)
      end

      # Releases the retained engine document now. Without this the GC
      # finalizer releases it (main Ractor only; a document created in
      # a worker Ractor is caller-owned).
      def free
        @native.free
      end

      def freed?
        @native.freed?
      end
    end
  end
end
# rubocop:enable Naming/VariableNumber
