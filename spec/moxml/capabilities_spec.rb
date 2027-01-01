# frozen_string_literal: true

require "spec_helper"

# The model-level runtime capability report (moxml-ruby#965): the same
# 24 capability names reported by the Ruby, Rust, Python and
# TypeScript runtimes. Values describe the default :leptris runtime
# and are derived from the live engine/format capability reports.
RSpec.describe "runtime capability report" do
  let(:report) { Moxml.capabilities }

  it "reports the model's 24 capability names in order" do
    expect(report.keys).to eq(
      %i[
        parse dom xpath xpath2 css xsd xsd_set relaxng schematron xslt
        c14n streaming digest html signature source_spans
        parse_error_positions recover_diagnostics untrusted_profile
        data_plane_rows unified yaml json toml
      ],
    )
    expect(Moxml::Capabilities::KEYS).to eq(report.keys)
  end

  it "answers booleans for every key and is frozen" do
    expect(report).to be_frozen
    expect(report.values).to all(be(true).or(be(false)))
  end

  it "reports the faces the Ruby runtime serves" do
    %i[
      parse dom xpath xpath2 css xsd xsd_set relaxng schematron xslt c14n
      streaming digest html signature parse_error_positions
      recover_diagnostics untrusted_profile yaml json toml
    ].each do |face|
      expect(report[face]).to be(true), "#{face} should be served"
    end
  end

  it "reports the documented Ruby gaps as false" do
    %i[source_spans data_plane_rows unified].each do |face|
      expect(report[face]).to be(false), "#{face} is a documented gap"
    end
  end

  it "derives engine-backed faces from the live adapter report" do
    engine = Moxml::Adapter::Leptris.capabilities
    expect(report[:xsd]).to eq(!!engine[:xsd])
    expect(report[:relaxng]).to eq(!!engine[:relaxng])
    expect(report[:xslt]).to eq(!!engine[:xslt])
    expect(report[:digest]).to eq(!!engine[:digest])
  end

  it "derives format faces from Moxml::Formats.capabilities" do
    formats = Moxml::Formats.capabilities
    expect(report[:yaml]).to eq(!!formats[:yaml])
    expect(report[:json]).to eq(!!formats[:json])
    expect(report[:toml]).to eq(!!formats[:toml])
  end

  it "rejects unsupported adapter names loudly" do
    expect { Moxml.capabilities(adapter: :unknown) }
      .to raise_error(ArgumentError, /:leptris and :native only/)
  end

  it "reports the native runtime from the magnus extension when built" do
    skip "Moxml::Native extension not available (run: bundle exec rake native:build)" unless Moxml::Native.available?

    native = Moxml.capabilities(adapter: :native)
    expect(native.keys).to eq(Moxml::Capabilities::KEYS)
    expect(native).to be_frozen
    expect(native.values).to all(be(true).or(be(false)))
    expect(native[:source_spans]).to be(true)
  end
end
