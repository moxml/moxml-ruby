# frozen_string_literal: true

require "spec_helper"

# NISO STS 1.2 (ANSI/NISO Z39.102-2022, extended MathML 3) pairs a
# mixed base content type with attribute-only complexContent extensions
# (e.g. m:cn extending m:cn.content). The extension's effective content
# is empty, so it inherits the base's content type and the
# mixed/element-only rule does not apply (XSD 1.0 §3.4.2.3.3 cl. 3.2.1,
# cos-ct-extends cl. 1.4.3.2.2.1). moxml/moxml-ruby#952: the engine
# reports the schema as invalid; the facade's SchemaCheck must refute
# that report so the schema compiles and validates.
RSpec.describe "NISO STS 1.2 XSD compilation (#952)" do
  let(:ctx) { Moxml.new(:leptris) }
  let(:schema_path) do
    File.expand_path(
      "../fixtures/xsd/niso-sts-1-2/NISO-STS-extended-1-mathml3.xsd",
      __dir__,
    )
  end

  before do
    skip "leptris XSD engine required" unless
      Moxml::XSD.supported?(ctx) &&
        Moxml::Adapter::Leptris::XSD_SUPPORTED
  end

  it "compiles the NISO STS 1.2 extended MathML 3 schema" do
    schema = ctx.xsd_file(schema_path)
    expect(schema.compile_error).to be_nil
  end
end
