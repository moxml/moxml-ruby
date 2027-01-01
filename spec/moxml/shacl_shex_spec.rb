# frozen_string_literal: true

# Processing model §Schema faces — JSON Schema 2020-12 and introspection (normative): pinned here.

require "spec_helper"

# SHACL and ShEx shape faces are engine-blocked (moxml#1004): the
# surfaces are declared and degrade loudly with the model's named
# error — never a missing-constant error and never a silent partial
# implementation. The engine prerequisite is leptris/reptirs#3.
RSpec.describe "SHACL and ShEx blocked faces (moxml#1004)" do
  describe "Moxml::SHACL" do
    it "raises the named error on parse naming the blocker" do
      expect { Moxml::SHACL.parse("@prefix sh: <http://www.w3.org/ns/shacl#> .") }
        .to raise_error(Moxml::NotImplementedError) { |error|
          expect(error.feature).to eq(:shacl)
          expect(error.message).to include("leptris/reptirs#3")
          expect(error.message).to include("SHACL shape parsing")
        }
    end

    it "raises the named error on validate and introspect" do
      expect { Moxml::SHACL.validate("{}", "{}") }
        .to raise_error(Moxml::NotImplementedError) { |error|
          expect(error.feature).to eq(:shacl)
        }
      expect { Moxml::SHACL.introspect("{}") }
        .to raise_error(Moxml::NotImplementedError) { |error|
          expect(error.feature).to eq(:shacl)
        }
    end
  end

  describe "Moxml::ShEx" do
    it "raises the named error on parse, validate and introspect" do
      expect { Moxml::ShEx.parse("PREFIX : <http://example.org/>") }
        .to raise_error(Moxml::NotImplementedError) { |error|
          expect(error.feature).to eq(:shex)
          expect(error.message).to include("leptris/reptirs#3")
        }
      expect { Moxml::ShEx.validate("{}", "{}") }
        .to raise_error(Moxml::NotImplementedError) { |error|
          expect(error.feature).to eq(:shex)
        }
      expect { Moxml::ShEx.introspect("{}") }
        .to raise_error(Moxml::NotImplementedError) { |error|
          expect(error.feature).to eq(:shex)
        }
    end
  end

  describe "schema faces available without the blocked engines" do
    it "keeps JSON Schema validation and introspection usable" do
      expect(Moxml::JSONSchema.available?).to be(true)
      document = Moxml::Introspection.json_schema('{"type":"object"}')
      expect(document["schema_format"]).to eq("json_schema_2020_12")
    end
  end
end
