# frozen_string_literal: true

require "spec_helper"
require "tmpdir"

RSpec.describe Moxml::Schematron do
  let(:context) { Moxml.new(:leptris) }

  def finding_message(finding)
    finding.message.to_s.gsub(/\s+/, " ").strip
  end

  it "evaluates assert and report rules with structured findings" do # rubocop:disable RSpec/MultipleExpectations
    schema = context.schematron(<<~SCH)
      <schema xmlns="http://purl.oclc.org/dsdl/schematron">
        <pattern id="ids">
          <rule context="item">
            <assert id="id-present" flag="fatal" test="@id">item <name/> needs an id</assert>
            <report id="missing-id" test="not(@id)">missing id</report>
          </rule>
        </pattern>
      </schema>
    SCH

    invalid = context.parse("<root><item/></root>")
    expect(schema.valid?(invalid)).to be(false)
    findings = schema.validate(invalid)
    expect(findings.map(&:kind)).to eq(%i[failed_assert successful_report])
    expect(findings.first.id).to eq("id-present")
    expect(findings.first.flag).to eq("fatal")
    expect(findings.first.path).to eq("/root/item")
    expect(findings.first.line).to eq(1)
    expect(findings.first.column).to be_a(Integer)
    expect(finding_message(findings.first)).to include("needs an id")
    expect(schema.errors(invalid).map(&:id)).to eq(["id-present"])

    valid = context.parse('<root><item id="a"/></root>')
    expect(schema.valid?(valid)).to be(true)
    expect(schema.validate(valid)).to be_empty
  end

  it "applies first-rule-wins per pattern" do
    schema = context.schematron(<<~SCH)
      <schema xmlns="http://purl.oclc.org/dsdl/schematron">
        <pattern id="p">
          <rule context="item[@kind='a']">
            <assert id="first" test="false()">first rule</assert>
          </rule>
          <rule context="item">
            <assert id="second" test="false()">second rule</assert>
          </rule>
        </pattern>
      </schema>
    SCH

    doc = context.parse('<root><item kind="a"/><item/></root>')
    findings = schema.errors(doc)
    expect(findings.map(&:id)).to eq(%w[first second])
    expect(findings.map(&:path)).to eq(["/root/item[1]", "/root/item[2]"])
  end

  it "supports XPath 2.0 queryBinding, lets, quantified expressions, and XSD constructors" do
    schema = context.schematron(<<~SCH)
      <schema xmlns="http://purl.oclc.org/dsdl/schematron" queryBinding="xslt2">
        <pattern id="vars">
          <let name="limit" value="2"/>
        </pattern>
        <pattern id="checks">
          <rule context="line">
            <let name="amount" value="xs:decimal(.)"/>
            <assert id="bounded" test="$amount le xs:decimal($limit)">too large: <value-of select="$amount"/></assert>
            <assert id="positive" test="every $n in (1) satisfies $amount gt 0">must be positive</assert>
            <assert id="email" test="matches('seller@example.org', '^[^@\\s]+@([^@.\\s]+\\.)+[^@.\\s]+$')">bad email</assert>
          </rule>
        </pattern>
      </schema>
    SCH

    doc = context.parse("<root><line>1.5</line><line>3.5</line><line>4.5</line></root>")
    findings = schema.errors(doc)
    expect(findings.map(&:id)).to eq(%w[bounded bounded])
    expect(findings.map(&:path)).to eq(["/root/line[2]", "/root/line[3]"])
    expect(findings.map(&:pattern).uniq).to eq(["checks"])
  end

  it "supports xsl:function, local includes, and local document() resolution" do
    Dir.mktmpdir("moxml-schematron") do |dir|
      File.write(
        File.join(dir, "common.sch"),
        <<~SCH,
          <pattern xmlns="http://purl.oclc.org/dsdl/schematron" id="globals">
            <let name="expected" value="'ok'"/>
          </pattern>
        SCH
      )
      File.write(File.join(dir, "codes.xml"), "<codes><code>ok</code></codes>")
      schema_path = File.join(dir, "main.sch")
      File.write(
        schema_path,
        <<~SCH,
          <schema xmlns="http://purl.oclc.org/dsdl/schematron"
                  xmlns:xsl="http://www.w3.org/1999/XSL/Transform"
                  xmlns:t="urn:test"
                  xmlns:u="urn:util"
                  queryBinding="xslt2">
            <ns prefix="t" uri="urn:test"/>
            <ns prefix="u" uri="urn:util"/>
            <xsl:function name="u:double" as="xs:integer">
              <xsl:param name="n"/>
              <xsl:sequence select="$n * 2"/>
            </xsl:function>
            <include href="common.sch"/>
            <pattern id="p">
              <rule context="t:item">
                <let name="code" value="string(document('codes.xml')/codes/code)"/>
                <assert id="ok" test="string(.) = $expected and $code = 'ok' and u:double(2) = 4">mismatch <value-of select="$code"/></assert>
              </rule>
            </pattern>
          </schema>
        SCH
      )

      schema = context.schematron_file(schema_path)
      expect(schema.query_binding).to eq("xslt2")
      expect(schema.valid?(context.parse('<t:root xmlns:t="urn:test"><t:item>ok</t:item></t:root>'))).to be(true)
      invalid = schema.errors(context.parse('<t:root xmlns:t="urn:test"><t:item>no</t:item></t:root>'))
      expect(invalid.map(&:id)).to eq(["ok"])
    end
  end

  it "refuses network document() references without a resolver" do
    schema = context.schematron(<<~SCH)
      <schema xmlns="http://purl.oclc.org/dsdl/schematron" queryBinding="xslt2">
        <pattern><rule context="r"><assert test="document('https://example.invalid/x.xml')">x</assert></rule></pattern>
      </schema>
    SCH
    expect do
      schema.validate(context.parse("<r/>"))
    end.to raise_error(Moxml::XPath::EvaluationError, /network document\(\) is disabled/)
  end

  it "honors defaultPhase, explicit phase selection, and #ALL" do
    schema = context.schematron(<<~SCH)
      <schema xmlns="http://purl.oclc.org/dsdl/schematron" defaultPhase="one">
        <phase id="one"><active pattern="first"/></phase>
        <phase id="two"><active pattern="second"/></phase>
        <pattern id="first"><rule context="r"><assert id="a" test="false()"/></rule></pattern>
        <pattern id="second"><rule context="r"><assert id="b" test="false()"/></rule></pattern>
      </schema>
    SCH
    doc = context.parse("<r/>")
    expect(schema.errors(doc).map(&:id)).to eq(["a"])
    expect(schema.errors(doc, phase: "two").map(&:id)).to eq(["b"])
    expect(schema.errors(doc, phase: "#DEFAULT").map(&:id)).to eq(["a"])
    expect(schema.errors(doc, phase: "#ALL").map(&:id)).to eq(%w[a b])
    expect { schema.errors(doc, phase: "missing") }
      .to raise_error(Moxml::Schematron::CompileError, /unknown Schematron phase/)
  end

  it "raises clear compile errors for unsupported or malformed schemas" do
    expect { context.schematron("<not-schema/>") }
      .to raise_error(Moxml::Schematron::CompileError, /root must be/)
    expect do
      context.schematron(<<~SCH)
        <schema xmlns="http://purl.oclc.org/dsdl/schematron" queryBinding="python">
          <pattern><rule context="r"><assert id="a" test="true()"/></rule></pattern>
        </schema>
      SCH
    end.to raise_error(Moxml::Schematron::CompileError, /unsupported Schematron queryBinding/)
    expect do
      context.schematron(<<~SCH)
        <schema xmlns="http://purl.oclc.org/dsdl/schematron">
          <pattern><rule context="r"><assert id="a">missing test</assert></rule></pattern>
        </schema>
      SCH
    end.to raise_error(Moxml::Schematron::CompileError, /missing @test/)
    expect do
      context.schematron(<<~SCH)
        <schema xmlns="http://purl.oclc.org/dsdl/schematron">
          <pattern><rule context="r"><let name="x"><foo/></let><assert test="true()"/></rule></pattern>
        </schema>
      SCH
    end.to raise_error(Moxml::Schematron::CompileError, /@value form/)
  end
end
