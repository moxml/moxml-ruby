# frozen_string_literal: true

require "spec_helper"
require "json"
require "open3"
require "tmpdir"

RSpec.describe Moxml::Validation do
  let(:schema_xml) do
    <<~SCH
      <schema xmlns="http://purl.oclc.org/dsdl/schematron">
        <pattern id="p">
          <rule context="item">
            <assert id="id-required" flag="fatal" test="@id">item needs an id</assert>
            <report id="note-id" test="@id = 'warn'">warning item</report>
          </rule>
        </pattern>
      </schema>
    SCH
  end

  it "returns deterministic ordered findings and ignores informational reports for validity" do # rubocop:disable RSpec/MultipleExpectations
    Dir.mktmpdir("moxml-validation") do |dir|
      schema = File.join(dir, "check.sch")
      doc = File.join(dir, "doc.xml")
      File.write(schema, schema_xml)
      File.write(doc, '<root><item id="warn"/><item/></root>')

      result = described_class.validate(doc, schematron: [schema])
      expect(result.valid).to be(false)
      expect(result.findings.map(&:id)).to eq(%w[note-id id-required])
      expect(result.findings.map(&:kind)).to eq(%w[successful-report failed-assert])
      expect(result.findings.map(&:severity)).to eq(%w[note error])

      json = JSON.parse(described_class.json(result))
      expect(json.keys).to eq(%w[file valid findings])
      expect(json["valid"]).to be(false)
      expect(json["findings"].first.keys).to include("validator", "message", "path", "line", "column", "severity")
      expect(described_class.json(result)).to eq(described_class.json(described_class.validate(doc, schematron: [schema])))

      sarif = described_class.sarif(result)
      expect(sarif["version"]).to eq("2.1.0")
      run = sarif["runs"].first
      expect(run["tool"]["driver"]["name"]).to eq("moxml-validate")
      expect(run["results"].map { |entry| entry["ruleId"] }).to eq(["schematron/note-id", "schematron/id-required"])
      expect(run["results"].last["level"]).to eq("error")
      expect(run["results"].last.dig("locations", 0, "physicalLocation", "region", "startLine")).to eq(1)
      expect(described_class.sarif(result)).to eq(sarif)
    end
  end

  it "reports a parse error as invalid with a parse finding" do
    Dir.mktmpdir("moxml-validation") do |dir|
      schema = File.join(dir, "check.sch")
      doc = File.join(dir, "broken.xml")
      File.write(schema, schema_xml)
      File.write(doc, "<root><unclosed></root>")

      result = described_class.validate(doc, schematron: [schema])
      expect(result.valid).to be(false)
      expect(result.findings.map(&:validator)).to eq(["parse"])
      expect(result.findings.first.kind).to eq("parse-error")
      expect(result.findings.first.severity).to eq("error")
    end
  end

  it "supports XSD validation through a context adapter" do
    Dir.mktmpdir("moxml-validation") do |dir|
      xsd = File.join(dir, "doc.xsd")
      doc = File.join(dir, "doc.xml")
      File.write(xsd, <<~XSD)
        <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema">
          <xs:element name="root">
            <xs:complexType>
              <xs:sequence>
                <xs:element name="item" type="xs:string" maxOccurs="unbounded"/>
              </xs:sequence>
            </xs:complexType>
          </xs:element>
        </xs:schema>
      XSD
      File.write(doc, "<root><item>ok</item></root>")

      valid = described_class.validate(doc, xsd: [xsd], adapter: :nokogiri)
      expect(valid.valid).to be(true)
      expect(valid.findings).to be_empty

      File.write(doc, "<root><other/></root>")
      invalid = described_class.validate(doc, xsd: [xsd], adapter: :nokogiri)
      expect(invalid.valid).to be(false)
      expect(invalid.findings.map(&:validator)).to eq(["xsd"])

      sarif = described_class.sarif(invalid)
      expect(sarif["runs"].first["results"].first["ruleId"]).to eq("xsd")
    end
  end

  it "provides the moxml-validate CLI with stable JSON/SARIF/text output and exit codes" do
    Dir.mktmpdir("moxml-validation") do |dir|
      schema = File.join(dir, "check.sch")
      doc = File.join(dir, "doc.xml")
      invalid = File.join(dir, "invalid.xml")
      File.write(schema, schema_xml)
      File.write(doc, '<root><item id="a"/></root>')
      File.write(invalid, "<root><item/></root>")

      lib = File.expand_path("../../lib", __dir__)
      exe = File.expand_path("../../exe/moxml-validate", __dir__)
      env = { "RUBYOPT" => nil }

      stdout, stderr, status = Open3.capture3(
        env, RbConfig.ruby, "-I", lib, exe, "--schematron", schema, doc
      )
      expect(status.exitstatus).to eq(0), stderr
      expect(JSON.parse(stdout)["valid"]).to be(true)

      stdout, stderr, status = Open3.capture3(
        env, RbConfig.ruby, "-I", lib, exe, "--schematron", schema, "--format", "sarif", invalid
      )
      expect(status.exitstatus).to eq(1), stderr
      expect(JSON.parse(stdout).dig("runs", 0, "results", 0, "ruleId")).to eq("schematron/id-required")

      stdout, _stderr, status = Open3.capture3(
        env, RbConfig.ruby, "-I", lib, exe, "--schematron", schema, "--format", "text", invalid
      )
      expect(status.exitstatus).to eq(1)
      expect(stdout).to include("schematron[id-required]")
      expect(stdout.lines.last.strip).to eq("invalid")

      _stdout, stderr, status = Open3.capture3(
        env, RbConfig.ruby, "-I", lib, exe, "--schematron", File.join(dir, "missing.sch"), doc
      )
      expect(status.exitstatus).to eq(2)
      expect(stderr).to include("moxml-validate:")
    end
  end
end
