# frozen_string_literal: true

module Moxml
  class Config
    LINE_ENDING_LF = "\n"
    LINE_ENDING_CRLF = "\r\n"
    VALID_LINE_ENDINGS = [LINE_ENDING_LF, LINE_ENDING_CRLF].freeze
    VALID_ADAPTERS = %i[nokogiri oga rexml ox headed_ox libxml leptris].freeze
    # Preferred CRuby default (issue #96): fastest on every measured
    # operation and the cleanest deployment story. Only takes effect
    # when the installed leptris supports programmatic document
    # construction (Leptris::XML::Document.create); otherwise moxml
    # falls back to FALLBACK_ADAPTER so released-gem environments keep
    # working.
    PREFERRED_ADAPTER = :leptris
    FALLBACK_ADAPTER = :nokogiri

    # Entity loading modes:
    # - :required - Must load entities, raise error if unavailable (default)
    # - :optional - Try to load, continue silently if unavailable
    # - :disabled - Don't load entities, use empty registry
    # - :custom - Use custom entity provider via entity_provider callback
    # Entity-reference preservation mode (leptris-ruby#212 / upstream
    # #1094): :expand (default) keeps the shipped behavior (entities
    # expanded at parse, marker-driven round-trip); :keep enables
    # first-class EntityReference nodes and skips the marker machinery
    # when the binding supports it (leptris >= 1.9.177).
    ENTITY_MODES = %i[expand keep].freeze

    ENTITY_LOAD_MODES = %i[required optional disabled custom].freeze

    DEFAULT_CONFIG_KEY = :__moxml_config_default__
    LEPTRIS_PREFERRED_KEY = :__moxml_leptris_preferred_available__
    DEFAULT_ADAPTER_OVERRIDE_KEY = :__moxml_default_adapter_override__

    class << self
      def default_adapter=(name)
        name = name&.to_sym
        if RactorLocal.available? && !RactorLocal.main?
          RactorLocal.store(DEFAULT_ADAPTER_OVERRIDE_KEY, { value: name })
        else
          @default_adapter = name
        end
      end

      def default
        if RactorLocal.available?
          RactorLocal.fetch(DEFAULT_CONFIG_KEY) do
            build_default_config
          end
        else
          @default ||= build_default_config
        end
      end

      def build_default_config
        snapshot = ractor_snapshot
        if snapshot && RactorLocal.available? && !RactorLocal.main?
          return from_ractor_snapshot(snapshot)
        end

        config = new(default_adapter, true, "UTF-8")
        if !RactorLocal.available? || RactorLocal.main?
          config.mark_default_source!
        end
        config
      end

      def ractor_snapshot
        @ractor_snapshot
      end

      def store_ractor_snapshot!(snapshot)
        @ractor_snapshot = snapshot
      end

      def from_ractor_snapshot(snapshot)
        allocate.tap { |config| config.apply_ractor_snapshot!(snapshot) }
      end

      def default_adapter
        stored_default_adapter || runtime_default_adapter
      end

      # The stored default (nil = resolve from the runtime probe), as
      # opposed to #default_adapter, which answers the effective
      # choice. Moxml.with_config restores the stored value so a block
      # that sets the default does not pin it past its own scope.
      def stored_default_adapter
        override = RactorLocal.get(DEFAULT_ADAPTER_OVERRIDE_KEY)
        return override[:value] if override

        @default_adapter
      end

      def runtime_default_adapter
        preferred = leptris_preferred_available?
        return PREFERRED_ADAPTER if preferred == true

        # Issue #384: a PRESENT-but-unusable leptris (broken native
        # bundle, adapter load failure) must not degrade silently —
        # validation semantics differ per adapter, so the
        # substitution is announced. A machine without the gem at
        # all is a normal nokogiri/rexml deployment: no noise.
        if preferred == :broken
          Kernel.warn(
            "moxml: the leptris adapter is installed but unusable " \
            "(see the preceding error); falling back to " \
            "#{detect_loaded_adapter || FALLBACK_ADAPTER} — " \
            "adapter-specific behavior (XSD validation, " \
            "serialization) will differ",
          )
        end

        detect_loaded_adapter || FALLBACK_ADAPTER
      end

      # Clears the memoized adapter-selection state (capability-probe
      # verdict, resolved default name, default Config instance).
      # Call after repointing default_adapter= at runtime; tests
      # exercising selection from cold use it too (#523).
      def reset_adapter_selection!
        if RactorLocal.available?
          RactorLocal.store(DEFAULT_CONFIG_KEY, nil)
          RactorLocal.store(LEPTRIS_PREFERRED_KEY, nil)
          if RactorLocal.main?
            @leptris_preferred_available = nil
            @default_adapter = nil
            @default = nil
            @ractor_snapshot = nil
          else
            RactorLocal.store(DEFAULT_ADAPTER_OVERRIDE_KEY, { value: nil })
          end
        else
          @leptris_preferred_available = nil
          @default_adapter = nil
          @default = nil
        end
      end

      # True when the leptris gem is installed AND meets the adapter's
      # binding floor (issue #149) AND answers a one-shot native
      # capability probe (moxml#523). Memoized per Ractor: the probe
      # runs once per Ractor.
      # Below the floor, or when the engine's native build fails at
      # runtime (Ruby 4.0's ABI: every plan build answers status=-5,
      # leptris#1966 — the poison-process analog of the yeptris gate,
      # lutaml-model#978), the default falls back to Nokogiri rather
      # than driving a lane that breaks on first serialize.
      def leptris_preferred_available?
        if RactorLocal.available?
          memo = RactorLocal.get(LEPTRIS_PREFERRED_KEY)
          return memo unless memo.nil?

          result = compute_leptris_preferred_available
          RactorLocal.store(LEPTRIS_PREFERRED_KEY, result)
          result
        else
          return @leptris_preferred_available unless @leptris_preferred_available.nil?

          @leptris_preferred_available = compute_leptris_preferred_available
        end
      end

      def compute_leptris_preferred_available
        require "leptris"
        Moxml::Adapter.load(:leptris)
        if VersionCompare.at_least?(
          ::Leptris::VERSION,
          Moxml::Adapter::Leptris::MINIMUM_BINDING_VERSION,
        )
          leptris_native_probe
        else
          false
        end
      rescue LoadError
        # Not installed: a normal deployment shape, silent.
        false
      rescue StandardError
        # Installed but unusable — adapter load failure (NameError,
        # AdapterError; #384) or the native probe answering with a
        # failure status (Ruby 4.0 plan builds, leptris#1966): loud.
        :broken
      end

      # One-shot native capability probe (moxml#523): parse + serialize
      # a tiny document through the leptris lane — the smallest
      # faithful walk of the plan-build path whose status=-5 failure
      # poisons the whole lane under broken-ABI rubies (leptris#1966).
      # The Config carries every knob explicitly so nothing here
      # consults Config.default, which would re-enter selection
      # (probe → default → probe). The caller memoizes the outcome
      # per Ractor.
      def leptris_native_probe
        config = new(PREFERRED_ADAPTER, true, "UTF-8")
        Moxml::Context.new(config)
          .parse("<r><a t=\"1\">x</a></r>").to_xml
        true
      end

      def detect_loaded_adapter
        return :nokogiri if Object.const_defined?(:Nokogiri)
        return :ox if Object.const_defined?(:Ox)
        return :oga if Object.const_defined?(:Oga)

        nil
      end
    end

    NAMESPACE_VALIDATION_MODES = %i[strict lenient].freeze

    # Entity restoration modes:
    # - :lenient (default) — restore any known entity from the registry
    # - :strict — only restore DTD-declared entities (falls back to lenient until DTD parsing is implemented)
    ENTITY_RESTORATION_MODES = %i[strict lenient].freeze

    # Ox whitespace policy (issue #189): ::Ox.parse hardcodes
    # skip: :skip_white, which collapses whitespace runs inside text
    # content — xml:space="preserve" documents round-trip mangled.
    # The adapter parses with ::Ox.load instead; these defaults keep
    # every character of text content (inter-element indentation is
    # dropped by Ox's generic mode under every skip setting, so the
    # child lists stay identical to the old parse).
    OX_DEFAULT_SKIP = :skip_none
    OX_DEFAULT_MODE = :generic
    OX_VALID_SKIPS = %i[skip_none skip_white skip_off].freeze
    OX_VALID_MODES = %i[generic hash object].freeze

    attr_reader :adapter_name, :default_line_ending, :strict_parsing,
                :builder_strict, :default_encoding, :default_indent,
                :restore_entities, :preload_entity_sets, :entity_load_mode,
                :entity_provider, :namespace_validation_mode,
                :entity_restoration_mode, :entity_mode, :ox_skip, :ox_mode

    def strict_parsing=(value)
      @strict_parsing = value
      sync_ractor_snapshot!
    end

    def builder_strict=(value)
      @builder_strict = value
      sync_ractor_snapshot!
    end

    def default_encoding=(value)
      @default_encoding = value
      sync_ractor_snapshot!
    end

    def default_indent=(value)
      @default_indent = value
      sync_ractor_snapshot!
    end

    def restore_entities=(value)
      @restore_entities = value
      sync_ractor_snapshot!
    end

    def preload_entity_sets=(value)
      @preload_entity_sets = value
      sync_ractor_snapshot!
    end

    def entity_provider=(value)
      @entity_provider = value
      sync_ractor_snapshot!
    end

    def ox_skip=(value)
      unless OX_VALID_SKIPS.include?(value)
        raise ArgumentError,
              "Invalid ox_skip: #{value.inspect}. Must be one of #{OX_VALID_SKIPS.inspect}"
      end

      @ox_skip = value
      sync_ractor_snapshot!
    end

    def ox_mode=(value)
      unless OX_VALID_MODES.include?(value)
        raise ArgumentError,
              "Invalid ox_mode: #{value.inspect}. Must be one of #{OX_VALID_MODES.inspect}"
      end

      @ox_mode = value
      sync_ractor_snapshot!
    end

    def default_line_ending=(value)
      unless VALID_LINE_ENDINGS.include?(value)
        raise ArgumentError,
              "Invalid line_ending: #{value.inspect}. " \
              "Must be Config::LINE_ENDING_LF or Config::LINE_ENDING_CRLF"
      end

      @default_line_ending = value
      sync_ractor_snapshot!
    end

    def initialize(adapter_name = nil, strict_parsing = nil,
                   default_encoding = nil)
      self.adapter = adapter_name || Config.default.adapter_name
      @strict_parsing = strict_parsing || Config.default.strict_parsing
      # Constant-initialized (not Config.default fallback): the
      # default Config constructs via Config.default — a fallback
      # read there recurses. Global-default propagation for these
      # knobs is not part of the contract; per-context is (#189).
      @ox_skip = OX_DEFAULT_SKIP
      @ox_mode = OX_DEFAULT_MODE
      @default_encoding = default_encoding || Config.default.default_encoding
      @default_indent = 2
      @default_line_ending = LINE_ENDING_LF
      @restore_entities = false
      @preload_entity_sets = []
      @entity_load_mode = :required
      @entity_provider = nil
      @namespace_validation_mode = :strict
      @entity_restoration_mode = :lenient
      # #371: Builder method_missing creates elements for unknown
      # methods (the DSL contract). builder_strict flips that to
      # raising NoMethodError — external helper calls stop
      # silently becoming empty elements.
      @builder_strict = false
      @entity_mode = :expand
    end

    def adapter=(name)
      name = name.to_sym
      @adapter = nil

      unless VALID_ADAPTERS.include?(name)
        raise Moxml::AdapterError.new(
          "Invalid adapter: #{name}",
          adapter: name,
          operation: "set_adapter",
        )
      end

      @adapter_name = name
      sync_ractor_snapshot!
      # Load lazily (the #adapter reader): assignment must not require
      # the adapter's gem. Moxml.new(:rexml) on a nokogiri-less machine
      # crashed here because Config#initialize consults Config.default,
      # whose construction eagerly loaded the FALLBACK adapter. The
      # load now happens at first use and raises the same AdapterError
      # there.
    end

    def default_adapter=(name)
      self.adapter = name
      self.class.default_adapter = name
    end

    def adapter
      @adapter ||= Adapter.load(@adapter_name)
    end

    def entity_load_mode=(mode)
      mode = mode.to_sym
      unless ENTITY_LOAD_MODES.include?(mode)
        raise ArgumentError,
              "Invalid entity_load_mode: #{mode}. Must be one of: #{ENTITY_LOAD_MODES.join(', ')}"
      end

      @entity_load_mode = mode
      sync_ractor_snapshot!
    end

    def namespace_validation_mode=(mode)
      mode = mode.to_sym
      unless NAMESPACE_VALIDATION_MODES.include?(mode)
        raise ArgumentError,
              "Invalid namespace_validation_mode: #{mode}. Must be one of: #{NAMESPACE_VALIDATION_MODES.join(', ')}"
      end

      @namespace_validation_mode = mode
      sync_ractor_snapshot!
    end

    def entity_mode=(mode)
      mode = mode.to_sym
      unless ENTITY_MODES.include?(mode)
        raise ArgumentError,
              "Invalid entity_mode: #{mode.inspect}. Must be one of: #{ENTITY_MODES.join(', ')}"
      end

      @entity_mode = mode
      sync_ractor_snapshot!
    end

    def entity_restoration_mode=(mode)
      mode = mode.to_sym
      unless ENTITY_RESTORATION_MODES.include?(mode)
        raise ArgumentError,
              "Invalid entity_restoration_mode: #{mode}. Must be one of: #{ENTITY_RESTORATION_MODES.join(', ')}"
      end

      @entity_restoration_mode = mode
      sync_ractor_snapshot!
    end

    # Backward compatibility: convert old boolean to new symbol
    def load_external_entities=(value)
      @entity_load_mode = case value
                          when true then :required
                          when false then :disabled
                          else value
                          end
      sync_ractor_snapshot!
    end

    def load_external_entities
      @entity_load_mode == :required
    end

    # Internal: mark this Config as the main Ractor's default so its
    # changes are snapshotted for new Ractors, and seed a per-Ractor
    # Config from that snapshot.
    def mark_default_source!
      @ractor_default_source = true
      sync_ractor_snapshot!
    end

    def apply_ractor_snapshot!(snapshot)
      @adapter = nil
      @adapter_name = snapshot[:adapter_name]
      @strict_parsing = snapshot[:strict_parsing]
      @ox_skip = snapshot[:ox_skip]
      @ox_mode = snapshot[:ox_mode]
      @default_encoding = snapshot[:default_encoding]
      @default_indent = snapshot[:default_indent]
      @default_line_ending = snapshot[:default_line_ending]
      @restore_entities = snapshot[:restore_entities]
      @preload_entity_sets = snapshot[:preload_entity_sets].dup
      @entity_load_mode = snapshot[:entity_load_mode]
      @entity_provider = snapshot[:entity_provider]
      @namespace_validation_mode = snapshot[:namespace_validation_mode]
      @entity_restoration_mode = snapshot[:entity_restoration_mode]
      @builder_strict = snapshot[:builder_strict]
      @entity_mode = snapshot[:entity_mode]
      self
    end

    def sync_ractor_snapshot!
      return unless @ractor_default_source

      self.class.store_ractor_snapshot!(ractor_snapshot_values)
    end
    private :sync_ractor_snapshot!

    def ractor_snapshot_values
      provider = @entity_provider
      unless defined?(::Ractor) && ::Ractor.respond_to?(:shareable?) &&
          ::Ractor.shareable?(provider)
        provider = nil
      end

      values = {
        adapter_name: @adapter_name,
        strict_parsing: @strict_parsing,
        default_encoding: freeze_ractor_value(@default_encoding),
        default_indent: @default_indent,
        default_line_ending: @default_line_ending,
        restore_entities: @restore_entities,
        preload_entity_sets: Array(@preload_entity_sets)
          .map { |v| freeze_ractor_value(v) }.freeze,
        entity_load_mode: @entity_load_mode,
        entity_provider: provider,
        namespace_validation_mode: @namespace_validation_mode,
        entity_restoration_mode: @entity_restoration_mode,
        entity_mode: @entity_mode,
        ox_skip: @ox_skip,
        ox_mode: @ox_mode,
        builder_strict: @builder_strict,
      }.freeze
      if defined?(::Ractor) && ::Ractor.respond_to?(:make_shareable)
        ::Ractor.make_shareable(values)
      else
        values
      end
    end
    private :ractor_snapshot_values

    def freeze_ractor_value(value)
      value.is_a?(String) ? value.dup.freeze : value
    end
    private :freeze_ractor_value
  end
end
