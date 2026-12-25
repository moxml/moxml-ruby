# frozen_string_literal: true

require "open3"
require "rbconfig"

# `require "moxml"` resolves the library's own files so a worker on Ruby < 3.4
# can use them, but it must not load an optional native engine while doing
# so: the entity table was parsed with yeptris, which loaded that engine and
# its FFI native layout into every process (moxml/moxml-ruby#783). The
# assertions run in a child process because the suite has yeptris loaded by
# the time any example runs.
RSpec.describe "requiring moxml" do
  def in_fresh_process(script)
    lib = File.expand_path("../lib", __dir__)
    Open3.capture3(RbConfig.ruby, "-I", lib, "-e", script)
  end

  it "leaves the optional yeptris engine unloaded" do
    stdout, stderr, status = in_fresh_process(<<~RUBY)
      require "moxml"
      print Object.const_defined?(:Yeptris)
    RUBY

    expect(status.success?).to be(true), stderr
    expect(stdout).to eq("false")
  end

  it "still loads the entity table for a worker that reaches it first" do
    stdout, stderr, status = in_fresh_process(<<~RUBY)
      require "moxml"
      registry = Moxml::EntityRegistry.new
      print registry.by_name.key?("amp")
    RUBY

    expect(status.success?).to be(true), stderr
    expect(stdout).to eq("true")
  end
end
