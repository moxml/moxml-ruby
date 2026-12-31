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
  # * `schematron` — no Schematron validator in the Ruby runtime yet
  #   (Rust and Python serve the ISO Schematron lane).
  # * `source_spans` — no engine exposes a complete byte span
  #   (`Node#source_span` answers nil; `byte_offset` is available on
  #   leptris).
  # * `data_plane_rows` — the element-rows batch contract is served by
  #   Rust, Python and TypeScript; Ruby exposes per-node access and
  #   lazy bulk XPath rows, not the `element_rows` contract.
  # * `unified` — the unified pipeline face is Rust-only.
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
      unless adapter.to_sym == :leptris
        raise ArgumentError,
              "capability report is defined for :leptris only " \
              "(got #{adapter.inspect})"
      end

      adapter_class = Moxml::Adapter.load(adapter.to_sym)
      engine = adapter_class.capabilities
      formats = Moxml::Formats.capabilities
      report = {
        parse: true,
        dom: true,
        xpath: true,
        xpath2: true,
        css: true,
        xsd: !!engine[:xsd],
        xsd_set: true,
        relaxng: !!engine[:relaxng],
        schematron: false,
        xslt: !!engine[:xslt],
        c14n: true,
        streaming: true,
        digest: !!engine[:digest],
        html: true,
        signature: true,
        source_spans: false,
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
