# frozen_string_literal: true

# Processing model §Engine selection, capability manifests and lane parity (normative): pinned here.

require "spec_helper"
require "fileutils"
require "tmpdir"

# Installs without the compiled native bundle (a ruby-platform gem, or a
# Ruby without a per-minor native build) run the FFI-only lane: the
# native_layer require fails and every native gate has to fall back to
# the binding path (#793). A load-path blocker stands in for the
# missing bundle in a subprocess.
RSpec.describe "FFI-only leptris lane" do
  def run_ffi_lane_script(script)
    Dir.mktmpdir do |dir|
      blocker = File.join(dir, "leptris", "xml")
      FileUtils.mkdir_p(blocker)
      File.write(File.join(blocker, "native_layer.rb"),
                 'raise LoadError, "simulated FFI-only lane"')
      IO.popen(
        [RbConfig.ruby, "-I", dir, "-e", script],
        err: %i[child out],
        "RUBYOPT" => "-rbundler/setup",
        &:read
      )
    end
  end

  it "adds an element, reports capabilities and materializes a struct plan" do
    out = run_ffi_lane_script(<<~'RUBY')
      require "moxml"
      ctx = Moxml.new(:leptris)
      root = ctx.parse("<root/>").root
      abort "native layer loaded" if Moxml::Adapter::Leptris::NATIVE_READ_LAYER

      child = root.add_element("child", "x" => "1")
      abort "add_element: #{child.inspect}" unless child.name == "child" &&
        child["x"] == "1"

      caps = Moxml::Adapter::Leptris.capabilities
      abort "capabilities named the native layer" if caps[:native_plan_structs]

      record = Struct.new(:id, :fields)
      field = Struct.new(:name, :text)
      plan = Moxml::StructPlan.new do
        element "record", record, attrs: { "id" => :id }, children: :fields
        element "field", field, attrs: { "name" => :name }, text: :text
      end
      rows = plan.parse(
        '<catalog><record id="r1"><field name="f1">v1</field></record></catalog>',
        ctx,
      )
      abort "struct plan: #{rows.inspect}" unless rows.size == 1 &&
        rows.first.id == "r1" && rows.first.fields.first.text == "v1"

      puts "FFI_LANE_OK"
    RUBY
    expect(out).to include("FFI_LANE_OK"), "subprocess output:\n#{out}"
  end
end
