# frozen_string_literal: true

# Processing model §Engine selection, capability manifests and lane parity (normative): pinned here.
#
# The native and FFI-only leptris lanes must answer identically for
# every model operation: the lane is a deployment channel, never a
# semantic one. The spec runs the same corpus script in two child
# processes (LEPTRIS_NO_NATIVE unset vs =1) and compares the
# observations row for row; the lane-specific report (lane name,
# native_read_layer) is the only permitted difference.

require "json"
require "open3"
require "rbconfig"
require "spec_helper"

RSpec.describe "leptris lane parity (moxml#1005)" do
  def root_dir
    File.expand_path("../..", __dir__)
  end

  def lib_dir
    File.join(root_dir, "lib")
  end

  def corpus_script
    <<~'RUBY'
      require "moxml"
      require "json"
      require "digest"

      ctx = Moxml.new(:leptris)
      doc = ctx.parse('<root a="1"><item id="i1">one</item>' \
                      '<item id="i2"><![CDATA[two]]></item></root>')
      observations = {}
      observations["lane"] = Moxml::Engines.lane("leptris").to_s
      observations["native_read_layer"] =
        !Moxml::Adapter::Leptris::NATIVE_READ_LAYER.nil?
      observations["engine_faces"] = Moxml::Adapter::Leptris.capabilities
        .slice(:xsd, :relaxng, :xslt, :digest, :byte_offset, :source_spans)
        .transform_values { |value| value == true }
      observations["xml"] = doc.to_xml
      observations["root"] = doc.root.name
      observations["attribute"] = doc.root["a"]
      observations["children"] = doc.root.children.grep(Moxml::Element)
        .map(&:name)
      observations["text"] = doc.root.children.grep(Moxml::Element)
        .map { |child| child.children.grep(Moxml::Text).map(&:content).join }
      observations["xpath_count"] = doc.xpath("count(//item)").to_s
      observations["xpath_ids"] = doc.xpath("//item/@id").to_a
        .map(&:value)
      observations["c14n"] = Moxml::C14n.canonicalize(doc)
      observations["digest"] = Digest::SHA256.hexdigest(observations["c14n"])

      child = doc.root.add_element("extra", "k" => "v")
      child.content = "text"
      observations["mutated"] = doc.to_xml
      doc.root["a"] = "2"
      observations["attribute_after"] = doc.root["a"]

      other = ctx.parse("<other><from>x</from></other>")
      doc.root.add_child(other.root.children.grep(Moxml::Element).first)
      observations["cross_doc"] = doc.to_xml

      schema = ctx.xsd(
        '<xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema">' \
        '<xs:element name="r" type="xs:string"/></xs:schema>'
      )
      observations["xsd_valid"] = schema.valid?(ctx.parse("<r>ok</r>"))
      observations["xsd_invalid"] = schema.valid?(ctx.parse("<q/>"))

      print JSON.generate(observations)
    RUBY
  end

  def run_lane(env)
    stdout, stderr, status = Open3.capture3(
      env.merge("RUBYOPT" => "-rbundler/setup"),
      RbConfig.ruby, "-I", lib_dir, "-e", corpus_script,
      chdir: root_dir
    )
    raise "lane script failed:\n#{stderr}\n#{stdout}" unless status.success?

    JSON.parse(stdout)
  end

  def normalize(observations)
    observations.except("lane", "native_read_layer")
  end

  let(:native) { run_lane("LEPTRIS_NO_NATIVE" => nil) }
  let(:ffi) { run_lane("LEPTRIS_NO_NATIVE" => "1") }

  it "runs the FFI lane through the binding override" do
    expect(ffi["lane"]).to eq("ffi")
    expect(ffi["native_read_layer"]).to be(false)
  end

  it "reports the native lane when the bundle is available" do
    if native["native_read_layer"]
      expect(native["lane"]).to eq("native")
    else
      skip "requires the leptris native bundle (unavailable on this platform)"
    end
  end

  it "answers every model operation identically on both lanes" do
    expect(normalize(ffi)).to eq(normalize(native))
  end

  it "keeps the engine-backed capability faces equal across lanes" do
    expect(ffi["engine_faces"]).to eq(native["engine_faces"])
    expect(ffi["engine_faces"]).to include(
      "xsd" => true, "relaxng" => true, "xslt" => true,
      "digest" => true, "source_spans" => false
    )
  end
end
