# frozen_string_literal: true

require "spec_helper"

RSpec.describe "Moxml::XPath2" do
  let(:doc) { Moxml.new.parse("<r><a>1</a><a>2</a></r>") }

  def ev(expression, **options)
    Moxml::XPath2.evaluate(doc, expression, {}, **options)
  end

  describe "entry points" do
    it "evaluates through XPath2.evaluate" do
      expect(ev("1 + 1")).to eq(2)
      expect(ev("//a")).to all(be_a(Moxml::Element))
    end

    it "returns nil for the empty sequence" do
      expect(ev("()")).to be_nil
    end

    it "unwraps a single item and returns an Array for multi-item sequences" do
      expect(ev("(42)")).to eq(42)
      expect(ev("(1, 2)")).to eq([1, 2])
    end

    it "evaluates through evaluate_sequence always returning an Array" do
      expect(Moxml::XPath2.evaluate_sequence(doc, "()")).to eq([])
      expect(Moxml::XPath2.evaluate_sequence(doc, "42")).to eq([42])
      expect(Moxml::XPath2.evaluate_sequence(doc, "1 to 3")).to eq([1, 2, 3])
    end

    it "accepts namespace bindings as strings and symbols" do
      ns_doc = Moxml.new.parse('<r xmlns:p="urn:p"><p:a>x</p:a></r>')
      result = Moxml::XPath2.evaluate(ns_doc, "//p:a", { p: "urn:p" })
      expect(result).to be_a(Moxml::Element)
      expect(result.name).to eq("a")
    end

    it "accepts external variables" do
      expect(Moxml::XPath2.evaluate(doc, "$x + $y", {},
                                    variables: { "x" => 2, "y" => 40 })).to eq(42)
    end

    it "accepts a variable holding a sequence" do
      expect(Moxml::XPath2.evaluate(doc, "count($seq)", {},
                                    variables: { "seq" => [1, 2, 3] })).to eq(3)
    end

    it "routes through Moxml::XPath.evaluate when a version is given" do
      expect(Moxml::XPath.evaluate(doc, "1 to 3", {}, version: 2.0))
        .to eq([1, 2, 3])
      expect(Moxml::XPath.evaluate(doc, "1 + 1", {}, version: 3.1))
        .to eq(2)
      expect(Moxml::XPath.evaluate_natives(doc, "1 to 2", {}, version: 2.0))
        .to eq([1, 2])
    end

    it "keeps the XPath 1.0 lane as the default of XPath.evaluate" do
      expect(Moxml::XPath.evaluate(doc, "1 + 1")).to eq(2.0)
      expect(Moxml::XPath.evaluate(doc, "count(//a)")).to eq(2.0)
      expect(Moxml::XPath.evaluate(doc, "//a")).to be_a(Moxml::NodeSet)
    end

    it "exposes the reference AST class" do
      ast = Moxml::XPath2::Parser.parse("1 + 1")
      expect(ast).to be_a(Moxml::XPath::AST::Node)
    end
  end

  describe "version selection" do
    it "supports XPath 2.0 constructs at version 2.0" do
      expect(ev("1 to 3", version: 2.0)).to eq([1, 2, 3])
      expect(ev("for $x in 1 to 2 return $x", version: 2.0)).to eq([1, 2])
    end

    it "rejects XPath 3.0 constructs at version 2.0" do
      expect { ev("1 ! (. + 1)", version: 2.0) }
        .to raise_error(Moxml::XPath::SyntaxError, /XPath 3\.0/)
      expect { ev('"a" || "b"', version: 2.0) }
        .to raise_error(Moxml::XPath::SyntaxError, /XPath 3\.0/)
      expect { ev("function($x) { $x }", version: 2.0) }
        .to raise_error(Moxml::XPath::SyntaxError, /XPath 3\.0/)
    end

    it "rejects XPath 3.1 constructs below version 3.1" do
      expect { ev('map { "a": 1 }', version: 2.0) }
        .to raise_error(Moxml::XPath::SyntaxError)
      expect { ev('map { "a": 1 }', version: 3.0) }
        .to raise_error(Moxml::XPath::SyntaxError)
      expect { ev('"a" => upper-case()', version: 3.0) }
        .to raise_error(Moxml::XPath::SyntaxError, /XPath 3\.1/)
      expect { ev("array { 1 }", version: 3.0) }
        .to raise_error(Moxml::XPath::SyntaxError)
    end

    it "accepts XPath 3.1 constructs at version 3.1" do
      expect(ev('"a" => upper-case()', version: 3.1)).to eq("A")
      expect(ev("array { 1, 2 }", version: 3.1)).to be_a(Moxml::XPath2::ArrayValue)
    end
  end

  describe "error reporting" do
    it "raises SyntaxError for malformed expressions" do
      expect { ev("1 +") }.to raise_error(Moxml::XPath::SyntaxError)
      expect { ev("for $x in 1") }.to raise_error(Moxml::XPath::SyntaxError)
      expect { ev("if (1) then 2") }.to raise_error(Moxml::XPath::SyntaxError)
      expect { ev("") }.to raise_error(Moxml::XPath::SyntaxError)
      expect { ev("1 2") }.to raise_error(Moxml::XPath::SyntaxError)
    end

    it "raises FunctionError for unknown functions" do
      expect { ev("no-such-function()") }
        .to raise_error(Moxml::XPath::FunctionError, /XPST0017/)
      expect { ev("no:such()") }
        .to raise_error(Moxml::XPath::FunctionError, /XPST0017/)
      expect { ev("concat()") }
        .to raise_error(Moxml::XPath::FunctionError)
    end

    it "raises EvaluationError for undefined variables" do
      expect { ev("$missing") }
        .to raise_error(Moxml::XPath::EvaluationError, /XPST0008/)
    end

    it "carries XPath error codes in the message" do
      expect { ev("1 div 0") }
        .to raise_error(Moxml::XPath::EvaluationError, /FOAR0001/)
      expect { ev('"x" cast as xs:integer') }
        .to raise_error(Moxml::XPath::EvaluationError, /FORG0001/)
      expect { ev("(1, 2) + 1") }
        .to raise_error(Moxml::XPath::EvaluationError, /XPTY0004/)
    end

    it "ignores XPath comments" do
      expect(ev("1 (: comment :) + 2")).to eq(3)
      expect(ev("1 (: nested (: comment :) ok :) + 2")).to eq(3)
    end
  end

  describe "static context" do
    it "normalizes float versions" do
      expect(ev("1 to 2", version: 2)).to eq([1, 2])
      expect(ev("1 to 2", version: "3.1")).to eq([1, 2])
    end
  end
end
