# frozen_string_literal: true

require "spec_helper"

RSpec.describe "XPath 2.0 FLWOR and conditionals" do
  let(:doc) do
    Moxml.new.parse(
      '<r><a id="1" n="10">x</a><a id="2" n="20">y</a><a id="3" n="10">z</a></r>',
    )
  end

  def ev(expression)
    Moxml::XPath2.evaluate(doc, expression)
  end

  describe "for expressions" do
    it "binds each item of the in-sequence" do
      expect(ev("for $x in (1, 2, 3) return $x * 2")).to eq([2, 4, 6])
    end

    it "binds nodes and returns sequences" do
      expect(ev("for $a in //a return $a/@id/string()")).to eq(%w[1 2 3])
    end

    it "concatenates return results including empty ones" do
      expect(ev("for $x in (1, 2, 3) return if ($x mod 2 = 0) then $x else ()"))
        .to eq(2)
    end

    it "iterates the cartesian product of multiple bindings" do
      expect(ev("for $x in (1, 2), $y in (10, 20) return $x + $y"))
        .to eq([11, 21, 12, 22])
    end

    it "lets later bindings see earlier variables" do
      expect(ev("for $x in (1, 2), $y in ($x * 10) return $y")).to eq([10, 20])
    end

    it "binds positional variables with at" do
      expect(ev("for $x at $i in ('a', 'b') return $i || ':' || $x"))
        .to eq(["1:a", "2:b"])
    end

    it "returns the empty sequence when the in-sequence is empty" do
      expect(ev("for $x in () return $x")).to be_nil
    end

    it "supports mixed for/let clauses" do
      expect(
        ev("for $a in //a let $id := $a/@id/string() return $id"),
      ).to eq(%w[1 2 3])
    end
  end

  describe "let expressions" do
    it "binds sequences" do
      expect(ev("let $s := (1, 2, 3) return sum($s)")).to eq(6)
    end

    it "binds multiple variables sequentially" do
      expect(ev("let $x := 2, $y := $x + 3 return $y")).to eq(5)
    end

    it "evaluates the binding expression once" do
      expect(ev("let $n := count(//a) return ($n, $n)")).to eq([3, 3])
    end

    it "keeps let bindings lexical in closures" do
      expect(
        ev("let $k := 10 return (function($x) { $x + $k })(5)"),
      ).to eq(15)
    end
  end

  describe "quantified expressions" do
    it "evaluates some" do
      expect(ev("some $x in (1, 2, 3) satisfies $x = 2")).to be(true)
      expect(ev("some $x in (1, 2, 3) satisfies $x = 9")).to be(false)
    end

    it "evaluates every" do
      expect(ev("every $x in (1, 2, 3) satisfies $x > 0")).to be(true)
      expect(ev("every $x in (1, 2, 3) satisfies $x > 1")).to be(false)
    end

    it "handles multiple bindings" do
      expect(ev("some $x in (1, 2), $y in (2, 3) satisfies $x + $y = 5"))
        .to be(true)
      expect(ev("every $x in (1, 2), $y in (1, 2) satisfies $x + $y > 0"))
        .to be(true)
    end

    it "answers vacuously on empty sequences" do
      expect(ev("some $x in () satisfies true()")).to be(false)
      expect(ev("every $x in () satisfies false()")).to be(true)
    end

    it "uses the effective boolean value of the satisfies expression" do
      expect(ev("some $a in //a satisfies $a/@n = 20")).to be(true)
      expect(ev("every $a in //a satisfies $a/@id")).to be(true)
    end
  end

  describe "if/then/else" do
    it "selects the branch from the EBV of the condition" do
      expect(ev("if (1 = 1) then 'yes' else 'no'")).to eq("yes")
      expect(ev("if (1 = 2) then 'yes' else 'no'")).to eq("no")
      expect(ev("if (()) then 'yes' else 'no'")).to eq("no")
      expect(ev("if (//a) then 'yes' else 'no'")).to eq("yes")
    end

    it "returns sequences from branches" do
      expect(ev("if (true()) then (1, 2) else 3")).to eq([1, 2])
    end

    it "nests in the else branch" do
      expect(
        ev("if (1 = 1) then 'a' else if (2 = 2) then 'b' else 'c'"),
      ).to eq("a")
    end

    it "parses at ExprSingle precedence inside sequence expressions" do
      expect(ev("(if (1 = 1) then 1 else 2, 3)")).to eq([1, 3])
    end
  end

  describe "logical operators" do
    it "computes and/or with effective boolean values" do
      expect(ev("true() and false()")).to be(false)
      expect(ev("true() or false()")).to be(true)
      expect(ev("(1) and true()")).to be(true)
      expect(ev("() or false()")).to be(false)
      expect { ev("(1, 2) and true()") }
        .to raise_error(Moxml::XPath::EvaluationError, /FORG0006/)
    end

    it "short-circuits" do
      expect(ev("false() and error()")).to be(false)
      expect(ev("true() or error()")).to be(true)
      expect { ev("true() and error()") }
        .to raise_error(Moxml::XPath::EvaluationError)
    end
  end

  describe "string concatenation operator" do
    it "concatenates with ||" do
      expect(ev("'a' || 'b' || 'c'")).to eq("abc")
      expect(ev("1 || 2")).to eq("12")
      expect(ev("() || 'x'")).to eq("x")
    end

    it "has lower precedence than arithmetic and range" do
      expect(ev("1 + 2 || '!'")).to eq("3!")
      expect(ev("(1 to 3) => count() || ' items'")).to eq("3 items")
    end
  end
end
