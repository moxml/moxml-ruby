# frozen_string_literal: true

require "precono"

# Precono autoloads its value classes (an autoload fires `require`, which
# a non-main Ractor cannot do on Ruby < 3.4). The diagnostics paths run
# on worker Ractors — a deprecated adapter is warned from Context.new —
# so the namespace is resolved here, on the Ractor that loads this file,
# the same rule moxml applies to its own autoloads.
Precono.constants(false).each do |name|
  Precono.const_get(name, false)
rescue LoadError
  nil
end

require_relative "diagnostics/null_handler"
require_relative "diagnostics/stderr_handler"
require_relative "diagnostics/channel_logger"

module Moxml
  # Precono integration for Moxml: the moxml profile fragment, its declared
  # channels, diagnostic emission and per-Ractor channel logging.
  #
  # Libraries never print directly. A warning becomes a Precono::Diagnostic
  # delivered to the current handler; the default StderrHandler writes the
  # message to $stderr, preserving the historical warning output. Telemetry
  # goes through a declared channel (e.g. "moxml.parse") to the current
  # Ractor's ChannelLogger, whose default NullHandler discards events. A host
  # replaces either handler through the provider API (handler= /
  # channel_handler=, or the scoped with_handler / with_channel_handler).
  module Diagnostics
    SOURCE = "moxml"

    # Embedded (not read from profile.json) so loading Moxml never
    # depends on the host process not stubbing File.read
    # (moxml/moxml-ruby#953). profile.json stays the canonical copy.
    PROFILE = Precono::DeepFreeze.call(
      {
        "profile" => "moxml",
        "profile_version" => "0.1.0",
        "schema_version" => "0.1.0",
        "source" => "moxml",
        "description" => "Moxml — a unified XML manipulation library covering multiple parser engines (leptris, nokogiri, rexml, libxml).",
        "code_prefixes" => [
          "MOXML_",
        ],
        "codes" => {
          "MOXML_ADAPTER_DEPRECATED" => {
            "source" => "moxml",
            "default_severity" => "warning",
            "summary" => "A deprecated adapter was selected; guidance points at the governed adapter matrix.",
            "doc_url" => "https://www.precono.org/docs/",
          },
          "MOXML_ADAPTER_FALLBACK" => {
            "source" => "moxml",
            "default_severity" => "warning",
            "summary" => "The preferred leptris adapter is installed but unusable, so another adapter handles the operation.",
            "doc_url" => "https://www.precono.org/docs/",
          },
          "MOXML_ENTITY_LOAD_NOOP" => {
            "source" => "moxml",
            "default_severity" => "warning",
            "summary" => "EntityRegistry#load_html5/load_mathml/load_iso/load_all is a no-op because every entity set loads during initialize.",
            "doc_url" => "https://www.precono.org/docs/",
          },
          "MOXML_PARSE_ERROR" => {
            "source" => "moxml",
            "default_severity" => "error",
            "summary" => "Strict XML parsing failed; Moxml::ParseError carries line/column/source (and offset where the engine reports it).",
            "doc_url" => "https://www.precono.org/docs/",
          },
          "MOXML_PARSE_DIAGNOSTIC" => {
            "source" => "moxml",
            "default_severity" => "warning",
            "summary" => "A recover-mode parse diagnostic (one parse_diagnostics / parse_errors entry).",
            "doc_url" => "https://www.precono.org/docs/",
          },
          "MOXML_VALIDATION_ERROR" => {
            "source" => "moxml",
            "default_severity" => "error",
            "summary" => "Schema validation reported a finding (XSD, RELAX NG or Schematron) with message and line/column/path where the engine reports them.",
            "doc_url" => "https://www.precono.org/docs/",
          },
          "MOXML_DTD_SYNTAX_ERROR" => {
            "source" => "moxml",
            "default_severity" => "error",
            "summary" => "DTD syntax or well-formedness constraint violation in the DTD subset (declaration grammar, parameter-entity nesting, recursive entities).",
            "doc_url" => "https://www.precono.org/docs/",
          },
          "MOXML_DTD_VALIDITY_ERROR" => {
            "source" => "moxml",
            "default_severity" => "error",
            "summary" => "DTD validity constraint violation (element content, attributes, ID/IDREF, defaults, standalone declaration) with line/column/path where known.",
            "doc_url" => "https://www.precono.org/docs/",
          },
        },
        "extensions" => {
          "moxml.adapter" => {
            "type" => "string",
            "description" => "Adapter name involved in the diagnostic, e.g. \"leptris\".",
            "applies_to" => [
              "Diagnostic",
              "LogEvent",
            ],
          },
        },
        "channels" => [
          {
            "name" => "moxml.parse",
            "level" => "info",
            "source" => "moxml",
            "description" => "XML document parsing telemetry.",
          },
        ],
      },
    )

    HANDLER_KEY = :__moxml_diagnostics_handler__
    CHANNEL_HANDLER_KEY = :__moxml_diagnostics_channel_handler__
    CHANNEL_LOGGER_KEY = :__moxml_diagnostics_channel_logger__
    private_constant :HANDLER_KEY, :CHANNEL_HANDLER_KEY, :CHANNEL_LOGGER_KEY

    class << self
      # ---- Provider API --------------------------------------------------

      # The frozen profile fragment declared in precono-schema/profiles/moxml.json.
      def profile
        PROFILE
      end

      # The channels declared by the profile.
      def channels
        PROFILE["channels"]
      end

      # ---- Diagnostic sink (host configurable, per Ractor) ----------------

      # The current Ractor's diagnostic handler. Defaults to StderrHandler,
      # which keeps the historical warning output on $stderr.
      def handler
        if RactorLocal.available?
          RactorLocal.get(HANDLER_KEY) || StderrHandler.instance
        else
          @handler || StderrHandler.instance
        end
      end

      # Install the current Ractor's diagnostic handler.
      def handler=(sink)
        if RactorLocal.available?
          RactorLocal.store(HANDLER_KEY, sink)
        else
          @handler = sink
        end
        sink
      end

      # Run the block with +sink+ as the current Ractor's diagnostic handler.
      def with_handler(sink)
        previous = handler
        self.handler = sink
        yield sink
      ensure
        self.handler = previous
      end

      # ---- Channel logger (per Ractor, NullHandler default) --------------

      # The current Ractor's channel event handler. Defaults to NullHandler.
      def channel_handler
        if RactorLocal.available?
          RactorLocal.get(CHANNEL_HANDLER_KEY) || NullHandler.instance
        else
          @channel_handler || NullHandler.instance
        end
      end

      # Install the current Ractor's channel event handler.
      def channel_handler=(sink)
        if RactorLocal.available?
          RactorLocal.store(CHANNEL_HANDLER_KEY, sink)
          RactorLocal.store(CHANNEL_LOGGER_KEY, nil)
        else
          @channel_handler = sink
          @channel_logger = nil
        end
        sink
      end

      # Run the block with +sink+ as the current Ractor's channel handler.
      def with_channel_handler(sink)
        previous = channel_handler
        self.channel_handler = sink
        yield sink
      ensure
        self.channel_handler = previous
      end

      # The current Ractor's channel logger, materialised from the frozen
      # profile and the Ractor's channel handler.
      def channel_logger
        if RactorLocal.available?
          RactorLocal.fetch(CHANNEL_LOGGER_KEY) do
            ChannelLogger.new(profile: PROFILE, handler: channel_handler)
          end
        else
          @channel_logger ||= ChannelLogger.new(profile: PROFILE,
                                                handler: channel_handler)
        end
      end

      # ---- Error / diagnostic codes --------------------------------------

      # Precono codes declared by the moxml profile for the error classes:
      # parse failures are MOXML_PARSE_ERROR and validation findings are
      # MOXML_VALIDATION_ERROR (recover-mode parse diagnostics are
      # MOXML_PARSE_DIAGNOSTIC).
      ERROR_CODES = {
        "Moxml::ParseError" => "MOXML_PARSE_ERROR",
        "Moxml::ValidationError" => "MOXML_VALIDATION_ERROR",
        "Moxml::XSD::ValidationError" => "MOXML_VALIDATION_ERROR",
        "Moxml::DTD::ValidationError" => "MOXML_DTD_VALIDITY_ERROR",
      }.freeze

      # The declared Precono code for an error instance (walking the error
      # class ancestry), or nil when no code is declared for it. An error
      # carrying an explicit declared +code+ (DTD findings select syntax
      # vs validity) answers that code first.
      def error_code(error)
        if error.respond_to?(:code)
          explicit = error.code
          return explicit if explicit && PROFILE["codes"].key?(explicit)
        end
        klass = error.class
        while klass
          code = ERROR_CODES[klass.name]
          return code if code

          klass = klass.superclass
        end
        nil
      end

      # Build a Precono::Diagnostic for an error with its declared code
      # and, for positional errors, a line/column location. Nothing is
      # emitted — the host decides whether to report it. +adapter+ is
      # recorded in the "moxml.adapter" metadata extension when given.
      # Raises ArgumentError for an error class with no declared code.
      def error_diagnostic(error, adapter: nil)
        code = error_code(error)
        unless code
          raise ArgumentError,
                "no declared moxml diagnostic code for #{error.class}"
        end

        options = {}
        location = error_location(error)
        options[:location] = location if location
        options[:metadata] = { "moxml.adapter" => adapter.to_s } if adapter
        diagnostic(code: code, message: error.message, **options)
      end

      # Build a Precono::Diagnostic for one parse_diagnostics entry
      # ({kind:, message:, line:, column:}) carrying
      # MOXML_PARSE_DIAGNOSTIC, with the line/column location when the
      # engine reported one. Nothing is emitted.
      def parse_diagnostic(entry, adapter: nil)
        options = {}
        line = entry[:line] || entry["line"]
        column = entry[:column] || entry["column"]
        options[:location] = position_location(line, column) if line
        options[:metadata] = { "moxml.adapter" => adapter.to_s } if adapter
        diagnostic(
          code: "MOXML_PARSE_DIAGNOSTIC",
          message: (entry[:message] || entry["message"]).to_s,
          **options,
        )
      end

      # ---- Emit ----------------------------------------------------------

      # Build a validated Precono::Diagnostic for a code declared by the
      # moxml profile.
      def diagnostic(code:, message:, **options)
        entry = PROFILE["codes"][code]
        raise ArgumentError, "undeclared moxml diagnostic code: #{code.inspect}" unless entry

        Precono::Diagnostic.new(
          code: code,
          severity: options.delete(:severity) ||
            entry["default_severity"] || "warning",
          message: message,
          source: SOURCE,
          **options,
        )
      end

      # Build a diagnostic and deliver it to the current handler. Returns
      # the diagnostic value.
      def emit(code:, message:, **options)
        record = diagnostic(code: code, message: message, **options)
        handler.emit_diagnostic(record)
        record
      end

      # Emit a warning diagnostic (severity "warning").
      def warn(code:, message:, **options)
        emit(code: code, message: message, severity: "warning", **options)
      end

      # Emit a telemetry event on a declared channel through the current
      # Ractor's channel logger. Returns the Precono::LogEvent, or nil when
      # the event is filtered or the handler is NullHandler.
      def log(channel, level: "info", message: nil, attributes: nil,
              correlation_id: nil)
        channel_logger.log(
          channel,
          level: level,
          message: message,
          attributes: attributes,
          correlation_id: correlation_id,
        )
      end

      private

      # A Precono Location for a 1-based line/column point (range
      # start == end; Precono Positions are 1-based line/column).
      def position_location(line, column)
        position = Precono::Position.new(line: line, column: column || 1)
        range = Precono::Range.from_hash(
          "start" => position.to_h, "end" => position.to_h,
        )
        Precono::Location.new(range: range)
      end

      # The location a positional error carries: ParseError line/column,
      # or an XSD validation finding's line/column. Nil when the error
      # has no position.
      def error_location(error)
        positional = error.is_a?(Moxml::ParseError) ||
          (defined?(Moxml::XSD::ValidationError) &&
            error.is_a?(Moxml::XSD::ValidationError)) ||
          (defined?(Moxml::DTD::ValidationError) &&
            error.is_a?(Moxml::DTD::ValidationError))
        return nil unless positional && error.line

        position_location(error.line, error.column)
      end
    end
  end
end
