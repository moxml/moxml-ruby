# frozen_string_literal: true

require "json"
require "open3"
require "rbconfig"

# `require "moxml"` resolves the Diagnostics autoload eagerly under a
# defined Ractor, and Diagnostics must not read its profile through
# File.read: a host that stubs File.read before requiring moxml (a common
# test pattern) would otherwise feed the stub to JSON.parse
# (moxml/moxml-ruby#953). The load runs in a child process because the
# suite already has moxml loaded.
RSpec.describe "the embedded diagnostics profile" do
  def in_fresh_process(script)
    lib = File.expand_path("../../lib", __dir__)
    Open3.capture3(RbConfig.ruby, "-I", lib, "-e", script)
  end

  it "ignores a File.read stub installed before requiring moxml" do
    stdout, stderr, status = in_fresh_process(<<~RUBY)
      class << File
        def read(*, **)
          "<CodeList></CodeList>"
        end
      end
      require "moxml"
      print Moxml.precono_profile["profile"]
    RUBY

    expect(status.success?).to be(true), stderr
    expect(stdout).to eq("moxml")
  end

  it "stays identical to lib/moxml/diagnostics/profile.json" do
    path = File.expand_path(
      "../../lib/moxml/diagnostics/profile.json", __dir__
    )
    file_profile = JSON.parse(File.read(path, encoding: "UTF-8"))
    expect(Moxml::Diagnostics::PROFILE).to eq(file_profile)
  end
end
