# frozen_string_literal: true

require "open3"
require "rbconfig"
require "spec_helper"

# CI guard for the runnable migration recipes (moxml-ruby#967).
RSpec.describe "migration example recipes" do
  let(:repo) { File.expand_path("../..", __dir__) }

  it "runs the Nokogiri-to-moxml recipe end to end" do
    script = File.join(repo, "examples", "migration", "nokogiri_to_moxml.rb")
    expect(File.file?(script)).to be(true)
    out, err, status = Open3.capture3(
      RbConfig.ruby, "-Ilib", script, chdir: repo
    )
    expect(status).to be_success, "recipe failed:\n#{err}\n#{out}"
    expect(out.strip).to eq("ok")
  end
end
