# frozen_string_literal: true

module Moxml
  # The cross-runtime capability report (moxml-ruby#965).
  #
  # The same 24 capability names are reported by the Ruby, Rust,
  # Python and TypeScript runtimes; moxml-testsuite's
  # tools/capability_matrix.rb queries every runtime and publishes the
  # generated matrix. Values describe the default runtime
  # (`Moxml.new(:leptris)`) and are derived from the live API/engine
  # capability report — never hard-coded claims about unrelated
  # adapters.
  #
  # `false` entries are documented gaps, not hidden shims:
  #
  # * `source_spans` — explicit decision: unsupported in the Ruby layer;
  #   leptris exposes `byte_offset` but no end offset, so
  #   `Node#source_span` stays nil (use moxml-rs/moxml-py/moxml-ts).
  # * `data_plane_rows` — explicit decision: the batch element-rows
  #   contract is the Rust/Python/TypeScript data-plane export; Ruby
  #   serves per-node access and lazy bulk XPath rows.
  # * `unified` — explicit decision: the unified five-format model is
  #   served by moxml-rs/moxml-py; Ruby keeps dedicated YAML/JSON/TOML
  #   format faces.
  #
  # See `docs/_pages/capabilities.adoc` for the cross-runtime decisions.
  module Capabilities
    # Model capability names, in the cross-runtime report order.
    KEYS = %i[
      parse dom xpath xpath2 css xsd xsd_set relaxng schematron xslt
      c14n streaming digest html signature source_spans
      parse_error_positions recover_diagnostics untrusted_profile
      data_plane_rows unified yaml json toml
    ].freeze

    module_function

    # Returns the runtime capability report as a frozen,
    # Ractor-shareable Hash with one boolean per model key.
    #
    # @param adapter [Symbol] `:leptris` (the only runtime whose
    #   capability report maps onto the model keys today)
    def report(adapter: :leptris)
      unless %i[leptris native].include?(adapter.to_sym)
        raise ArgumentError,
              "capability report is defined for :leptris and :native only " \
              "(got #{adapter.inspect})"
      end

      adapter_class = Moxml::Adapter.load(adapter.to_sym)
      engine = adapter_class.capabilities
      formats = Moxml::Formats.capabilities
      native = adapter.to_sym == :native
      report = {
        parse: true,
        dom: true,
        xpath: true,
        xpath2: true,
        css: true,
        xsd: !!engine[:xsd],
        xsd_set: true,
        relaxng: !!engine[:relaxng],
        schematron: true,
        xslt: !!engine[:xslt],
        c14n: true,
        streaming: true,
        digest: !!engine[:digest],
        html: true,
        signature: true,
        source_spans: native,
        parse_error_positions: true,
        recover_diagnostics: true,
        untrusted_profile: true,
        data_plane_rows: false,
        unified: false,
        yaml: !!formats[:yaml],
        json: !!formats[:json],
        toml: !!formats[:toml],
      }
      raise "capability key order drifted" unless report.keys == KEYS

      Moxml::RactorLocal.shareable(report.freeze)
    end
  end
end
