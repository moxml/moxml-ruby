# frozen_string_literal: true

require "json"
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

    PROFILE = Precono::DeepFreeze.call(
      JSON.parse(
        File.read(File.expand_path("diagnostics/profile.json", __dir__)),
      ),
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
    end
  end
end
