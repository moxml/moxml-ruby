# frozen_string_literal: true

module Moxml
  module Adapter
    # Extension contract (#494): adding an adapter is exactly the trio
    # below — nothing else, anywhere. The dispatch is open for
    # extension and closed against edit: registration is data, the
    # load path is generic, and spec/moxml/adapter_registry_spec.rb
    # walks the registry mechanically so a skipped leg fails there.
    #
    #   1. one entry in AVAILABLE_ADAPTERS,
    #   2. a requireable file at moxml/adapter/<name> (a
    #      `Customized<Name>` namespace module is optional),
    #   3. a subclass of Adapter::Base in that file.
    #
    # Deprecated adapters live in DEPRECATED_ADAPTERS (still fully
    # registered and loadable) until their removal milestone.
    autoload :Base, "moxml/adapter/base"
    autoload :CustomizedRexml, "moxml/adapter/customized_rexml"
    autoload :CustomizedLibxml, "moxml/adapter/customized_libxml"
    autoload :CustomizedLeptris, "moxml/adapter/customized_leptris"

    AVAILABLE_ADAPTERS = %i[nokogiri rexml libxml leptris].freeze

    # Opt-in adapters whose platform prerequisite is a separately built
    # native extension rather than a bundled gem: :native (the magnus
    # 0.9.5 extension over moxml-rs). They join the registry when the
    # extension is available (`Moxml::Native.available?`); when it is
    # absent `Adapter.load(:native)` raises NotBuiltError with build
    # instructions and the gem stays fully loadable.
    OPT_IN_ADAPTERS = %i[native].freeze

    # Engines whose Ruby binding can run in a non-main Ractor. The
    # C-extension bindings (nokogiri, libxml) raise raw
    # Ractor::UnsafeError/IsolationError on first use; Adapter.load
    # names that boundary instead of leaking the gem error.
    RACTOR_CAPABLE_ADAPTERS = %i[leptris rexml native].freeze

    # Registry mapping adapter names to their class name suffixes.
    # Special cases live here instead of a case statement, keeping the
    # dispatch open for extension.
    CONST_NAME_MAP = {}.freeze

    # Adapters in their deprecation cycle (#491): warned once per
    # process at configuration, removed after the cycle. The value is
    # the migration guidance shown in the warning. The :oga adapter
    # (#552) completed its cycle and was removed.
    DEPRECATED_ADAPTERS = {
      libxml: "use :nokogiri — the same libxml2 engine, governed by the consistency suite",
    }.freeze

    class << self
      # One-time deprecation notice per adapter per Ractor (#491).
      def warn_deprecated!(name)
        guidance = DEPRECATED_ADAPTERS[name.to_sym]
        return unless guidance

        warned = if RactorLocal.available? && !RactorLocal.main?
                   RactorLocal.fetch(:__moxml_adapter_deprecation_warned__) do
                     {}
                   end
                 else
                   @deprecation_warned ||= {}
                 end
        return if warned[name.to_sym]

        warned[name.to_sym] = true
        Diagnostics.warn(
          code: "MOXML_ADAPTER_DEPRECATED",
          message: "moxml: the :#{name} adapter is deprecated and will be " \
                   "removed; #{guidance}",
          metadata: { "moxml.adapter" => name.to_s },
        )
      end

      def load(name)
        validate_platform!(name)
        const_name = const_name_for(name)
        if RactorLocal.available? && !RactorLocal.main? &&
            !ractor_capable?(name)
          raise Moxml::AdapterError.new(
            "the :#{name} adapter cannot run in a non-main Ractor; " \
            "use :leptris or :rexml",
            adapter: name,
            operation: "ractor_load",
          )
        end
        # A non-main Ractor cannot require (Ruby < 3.4), so reuse an
        # adapter constant the main Ractor already loaded.
        if RactorLocal.available? && !RactorLocal.main? &&
            const_defined?(const_name, false)
          return const_get(const_name, false)
        end

        require_adapter(name)
        klass = const_get(const_name)
        preload_adapter_global_content!(name, const_name)
        klass
      rescue LoadError => e
        raise Moxml::AdapterError.new(
          adapter_load_error_message(name),
          adapter: name,
          operation: "load",
          native_error: e,
        )
      end

      def available?(name)
        platform_adapters.include?(name.to_sym)
      end

      def ractor_capable?(name)
        RACTOR_CAPABLE_ADAPTERS.include?(name.to_sym)
      end

      def platform_adapters
        opt_in = OPT_IN_ADAPTERS.select { |name| opt_in_available?(name) }
        opt_in.empty? ? AVAILABLE_ADAPTERS : AVAILABLE_ADAPTERS + opt_in
      end

      # Whether an opt-in adapter's platform prerequisite is present.
      def opt_in_available?(name)
        return true unless name == :native

        Moxml::Native.available?
      rescue StandardError
        false
      end

      private

      # The load failure names the missing gem; when a fallback adapter
      # was chosen because the preferred leptris install is present but
      # unusable (#384, #929), say so — otherwise the consumer sees only
      # "Failed to load nokogiri adapter" frames away from the real
      # cause.
      def adapter_load_error_message(name)
        message = "Could not load #{name} adapter. " \
                  "Please ensure the #{name} gem is installed"
        if name.to_sym != :leptris && leptris_broken?
          message += " (the leptris adapter is installed but unusable — " \
                     "see the MOXML_ADAPTER_FALLBACK warning for the " \
                     "underlying error)"
        end
        message
      end

      def leptris_broken?
        ::Moxml::Config.leptris_preferred_available? == :broken
      rescue StandardError
        false
      end

      def validate_platform!(name)
        return if platform_adapters.include?(name.to_sym)

        available = platform_adapters.join(", ")
        raise Moxml::AdapterError.new(
          "The '#{name}' adapter is not available on this platform. Available: #{available}",
          adapter: name,
          operation: "platform_check",
        )
      end

      def const_name_for(name)
        CONST_NAME_MAP[name.to_sym] || name.to_s.capitalize
      end

      def require_adapter(name)
        require "moxml/adapter/base"
        require "moxml/adapter/#{name}"
      rescue LoadError
        begin
          require name.to_s
          require "moxml/adapter/#{name}"
        rescue LoadError => e
          raise Moxml::AdapterError.new(
            "Failed to load #{name} adapter",
            adapter: name,
            operation: "require",
            native_error: e,
          )
        end
      end

      # Resolve the adapter's own nested autoloads on the Ractor that
      # loaded it: non-main Ractors on Ruby < 3.4 cannot trigger
      # autoload later. The adapter's gem is already required here.
      # A non-main Ractor that loads the adapter itself (Ruby >= 3.4
      # per-Ractor require) keeps the lazy path: eagerly resolving a
      # gem's whole namespace can touch Ractor-unsafe setup.
      def preload_adapter_global_content!(name, const_name)
        return unless RactorLocal.available? && RactorLocal.main?

        preload_namespace_autoloads!(const_get(const_name, false))
        custom_name = "Customized#{const_name}"
        if const_defined?(custom_name, false)
          preload_namespace_autoloads!(const_get(custom_name, false))
        end
        # The leptris binding lazy-loads its node kind classes
        # (Namespace, DocType, ...); the adapter's node_type walks
        # them, so resolve the binding's namespace here too.
        preload_external_autoloads!(::Leptris::XML) if name == :leptris
      rescue LoadError
        nil
      end

      def preload_namespace_autoloads!(namespace, seen = {}.compare_by_identity)
        return unless namespace.is_a?(Module)
        return if seen[namespace]

        seen[namespace] = true
        namespace.constants(false).each do |name|
          value = begin
            namespace.const_get(name, false)
          rescue LoadError
            next
          end
          next unless value.is_a?(Module) &&
            value.name.to_s.start_with?("Moxml")

          preload_namespace_autoloads!(value, seen)
        end
      end

      def preload_external_autoloads!(namespace, seen = {}.compare_by_identity)
        return unless namespace.is_a?(Module)
        return if seen[namespace]

        seen[namespace] = true
        namespace.constants(false).each do |name|
          value = begin
            namespace.const_get(name, false)
          rescue LoadError
            next
          end
          preload_external_autoloads!(value, seen) if value.is_a?(Module)
        end
      end
    end
  end
end
