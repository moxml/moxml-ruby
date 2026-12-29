# frozen_string_literal: true

require "spec_helper"
require "precono"

RSpec.describe "Moxml Precono integration" do
  # A real handler recording every message handed to it (no doubles).
  let(:recorder_class) do
    Class.new do
      attr_reader :diagnostics, :events

      def initialize
        @diagnostics = []
        @events = []
      end

      def emit_diagnostic(diagnostic)
        @diagnostics << diagnostic
      end

      def emit_log_event(event)
        @events << event
      end
    end
  end

  let(:sink) { recorder_class.new }

  describe Moxml::Diagnostics do
    it "declares a valid moxml profile" do
      profile = Moxml.precono_profile
      expect(Precono.validate_profile(profile)).to be_empty
      expect(profile["source"]).to eq("moxml")
      expect(profile["channels"].map { |channel| channel["name"] })
        .to include("moxml.parse")
    end

    it "exposes a frozen, shareable profile" do
      expect(Moxml.precono_profile).to be_frozen
      expect(Ractor.shareable?(Moxml.precono_profile)).to be(true) if defined?(Ractor)
    end

    it "exposes the declared channels through the provider API" do
      expect(Moxml.precono_channels).to eq(Moxml.precono_profile["channels"])
      expect(described_class.channels.map { |channel| channel["name"] })
        .to include("moxml.parse")
    end

    it "builds a valid diagnostic for a declared code" do
      diagnostic = described_class.diagnostic(
        code: "MOXML_ENTITY_LOAD_NOOP",
        message: "no-op",
      )
      expect(diagnostic).to be_a(Precono::Diagnostic)
      expect(diagnostic.source).to eq("moxml")
      expect(diagnostic.severity).to eq("warning")
      expect(Precono.validate("diagnostic", diagnostic.to_h)).to be_empty
      expect(
        Precono.validate_with_registry(
          "diagnostic", diagnostic.to_h, [Moxml.precono_profile]
        ),
      ).to be_empty
    end

    it "rejects an undeclared diagnostic code" do
      expect do
        described_class.diagnostic(code: "MOXML_NOPE", message: "x")
      end.to raise_error(ArgumentError, /undeclared/)
    end

    it "delivers emitted diagnostics to the configured handler" do
      described_class.with_handler(sink) do
        returned = described_class.warn(
          code: "MOXML_ADAPTER_DEPRECATED",
          message: "adapter deprecated",
          metadata: { "moxml.adapter" => "libxml" },
        )
        expect(sink.diagnostics).to eq([returned])
        expect(
          Precono.validate_with_registry(
            "diagnostic", returned.to_h, [Moxml.precono_profile]
          ),
        ).to be_empty
      end
    end

    it "keeps stderr warning output through the default handler" do
      expect do
        Moxml::EntityRegistry.new.load_html5
      end.to output(/no-op/).to_stderr
    end

    it "delivers EntityRegistry warnings as diagnostics" do
      described_class.with_handler(sink) do
        Moxml::EntityRegistry.new.load_all
      end
      expect(sink.diagnostics.last).to be_a(Precono::Diagnostic)
      expect(sink.diagnostics.last.code).to eq("MOXML_ENTITY_LOAD_NOOP")
    end
  end

  describe "channel logging" do
    it "emits a LogEvent on the declared moxml.parse channel during parse" do
      Moxml::Diagnostics.with_channel_handler(sink) do
        Moxml::Context.new(:rexml).parse("<root/>")
      end
      expect(sink.events.size).to eq(1)
      event = sink.events.first
      expect(event).to be_a(Precono::LogEvent)
      expect(event.channel).to eq("moxml.parse")
      expect(Precono.validate("log_event", event.to_h)).to be_empty
    end

    it "discards telemetry with the default NullHandler" do
      expect(
        Moxml::Diagnostics.log("moxml.parse", level: "info", message: "x"),
      ).to be_nil
    end

    it "rejects undeclared channels" do
      expect do
        Moxml::Diagnostics.log("moxml.nope", level: "info")
      end.to raise_error(ArgumentError, /undeclared channel/)
    end

    it "filters events below the channel's declared level" do
      Moxml::Diagnostics.with_channel_handler(sink) do
        expect(
          Moxml::Diagnostics.log("moxml.parse", level: "debug"),
        ).to be_nil
      end
      expect(sink.events).to be_empty
    end
  end
end
