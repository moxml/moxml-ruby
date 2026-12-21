# frozen_string_literal: true

require "spec_helper"
require "timeout"

RSpec.describe "Moxml from a non-main Ractor" do
  def ractor_value(probe)
    ractor = Ractor.new(&probe)
    Timeout.timeout(30) do
      defined?(Ractor::Port) ? ractor.value : ractor.take
    end
  end

  it "parses a document in a worker Ractor (leptris adapter)" do
    probe = proc do
      begin
        doc = Moxml.parse("<r><a t=\"1\">x &amp; y</a></r>",
                          adapter: :leptris)
        [:ok, doc.root.name, doc.root.attribute("t").to_s]
      rescue Exception => err
        [:err, err.class.name, err.message]
      end
    end
    got = ractor_value(probe)
    expect(got[0]).to eq(:ok), got.inspect
    expect(got[1]).to eq("r")
  end

  it "reads Moxml::Config.default in a worker Ractor" do
    probe = proc { [:ok, Moxml::Config.default.adapter_name.to_s] }
    got = ractor_value(probe)
    expect(got[0]).to eq(:ok), got.inspect
  end
end
