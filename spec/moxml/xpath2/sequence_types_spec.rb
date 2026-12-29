# frozen_string_literal: true

require "spec_helper"

RSpec.describe "XPath 2.0 sequence types and casts" do
  let(:doc) { Moxml.new.parse("<r><a>1</a><a>2</a></r>") }

  def ev(expression)
    Moxml::XPath2.evaluate(doc, expression)
  end

  describe "instance of" do
    it "tests atomic types" do
      expect(ev("1 instance of xs:integer")).to be(true)
      expect(ev("1 instance of xs:decimal")).to be(true)
      expect(ev("1 instance of xs:double")).to be(false)
      expect(ev("xs:decimal(1) instance of xs:integer")).to be(false)
      expect(ev("xs:double(1) instance of xs:double")).to be(true)
      expect(ev("'x' instance of xs:string")).to be(true)
      expect(ev("true() instance of xs:boolean")).to be(true)
      expect(ev("1 instance of xs:string")).to be(false)
      expect(ev("1 instance of xs:anyAtomicType")).to be(true)
    end

    it "tests occurrence indicators" do
      expect(ev("(1, 2) instance of xs:integer+")).to be(true)
      expect(ev("(1, 2) instance of xs:integer*")).to be(true)
      expect(ev("(1, 2) instance of xs:integer?")).to be(false)
      expect(ev("(1, 2) instance of xs:integer")).to be(false)
      expect(ev("() instance of xs:integer?")).to be(true)
      expect(ev("() instance of xs:integer*")).to be(true)
      expect(ev("() instance of xs:integer")).to be(false)
      expect(ev("() instance of empty-sequence()")).to be(true)
      expect(ev("(1) instance of empty-sequence()")).to be(false)
    end

    it "tests item()" do
      expect(ev("1 instance of item()")).to be(true)
      expect(ev("(1, 2) instance of item()+")).to be(true)
      expect(ev("//a instance of item()*")).to be(true)
    end

    it "tests node kind tests" do
      expect(ev("//a instance of element()+")).to be(true)
      expect(ev("//a instance of element(a)+")).to be(true)
      expect(ev("//a instance of element()+ and //a instance of element(a)+"))
        .to be(true)
      expect(ev("//a instance of node()+")).to be(true)
      expect(ev("//a instance of text()")).to be(false)
      expect(ev("count(//a) instance of xs:integer")).to be(true)
    end

    it "tests function item types" do
      expect(ev("function($x) { $x } instance of function(*)")).to be(true)
      expect(ev("map {} instance of map(*)")).to be(true)
      expect(ev("map {} instance of array(*)")).to be(false)
      expect(ev("[1] instance of array(*)")).to be(true)
      expect(ev("[] instance of function(*)")).to be(true)
      expect(ev("map {'a': 1} instance of map(xs:string, xs:integer)"))
        .to be(true)
      expect(ev("map {'a': 'x'} instance of map(xs:string, xs:integer)"))
        .to be(false)
      expect(ev("[1, 2] instance of array(xs:integer)")).to be(true)
      expect(ev("[1, 'x'] instance of array(xs:integer)")).to be(false)
    end

    it "raises on unknown type names" do
      expect { ev("1 instance of xs:noSuchType") }
        .to raise_error(Moxml::XPath::EvaluationError, /XPST0051/)
    end
  end

  describe "cast as" do
    it "casts between atomic types" do
      expect(ev('"42" cast as xs:integer')).to eq(42)
      expect(ev("42 cast as xs:string")).to eq("42")
      expect(ev("42 cast as xs:decimal")).to eq(42)
      expect(ev('"1.5" cast as xs:decimal')).to eq(1.5)
      expect(ev('"2.5" cast as xs:double')).to eq(2.5)
      expect(ev('"true" cast as xs:boolean')).to be(true)
      expect(ev('"0" cast as xs:boolean')).to be(false)
      expect(ev("1 cast as xs:boolean")).to be(true)
      expect(ev("true() cast as xs:integer")).to eq(1)
      expect(ev("xs:double('INF') cast as xs:double")).to eq(Float::INFINITY)
    end

    it "atomizes nodes before casting" do
      expect(ev("(//a[1]) cast as xs:integer")).to eq(1)
      expect(ev("(//a[1]/text()) cast as xs:integer")).to eq(1)
    end

    it "supports the optional occurrence indicator" do
      expect(ev("() cast as xs:integer?")).to be_nil
      expect(ev("1 cast as xs:integer?")).to eq(1)
      expect { ev("() cast as xs:integer") }
        .to raise_error(Moxml::XPath::EvaluationError, /XPTY0004/)
      expect { ev("(1, 2) cast as xs:integer") }
        .to raise_error(Moxml::XPath::EvaluationError, /XPTY0004/)
    end

    it "raises FORG0001 for invalid lexical forms" do
      expect { ev('"abc" cast as xs:integer') }
        .to raise_error(Moxml::XPath::EvaluationError, /FORG0001/)
      expect { ev('"1.5" cast as xs:integer') }
        .to raise_error(Moxml::XPath::EvaluationError, /FORG0001/)
      expect { ev('"maybe" cast as xs:boolean') }
        .to raise_error(Moxml::XPath::EvaluationError, /FORG0001/)
    end

    it "supports date, dateTime and duration types" do
      date = ev("'2020-01-15' cast as xs:date")
      expect(date).to be_a(Date)
      expect(date).to eq(Date.new(2020, 1, 15))
      dt = ev("'2020-01-15T10:20:30Z' cast as xs:dateTime")
      expect(dt).to be_a(DateTime)
      expect(dt.year).to eq(2020)
      expect(dt.hour).to eq(10)
      duration = ev("'P1Y2M' cast as xs:duration")
      expect(duration).to be_a(Moxml::XPath2::Duration)
      expect(duration.months).to eq(14)
      expect { ev("'2020-02-30' cast as xs:date") }
        .to raise_error(Moxml::XPath::EvaluationError, /FORG0001/)
    end
  end

  describe "castable as" do
    it "answers whether a cast would succeed" do
      expect(ev('"42" castable as xs:integer')).to be(true)
      expect(ev('"x" castable as xs:integer')).to be(false)
      expect(ev("() castable as xs:integer?")).to be(true)
      expect(ev("() castable as xs:integer")).to be(false)
      expect(ev("(1, 2) castable as xs:integer")).to be(false)
      expect(ev("map {} castable as xs:string")).to be(false)
    end
  end

  describe "treat as" do
    it "returns the sequence when it matches" do
      expect(ev("(1, 2) treat as xs:integer+")).to eq([1, 2])
      expect(ev("//a treat as element()+")).to all(be_a(Moxml::Element))
    end

    it "raises when the sequence does not match" do
      expect { ev("1 treat as xs:string") }
        .to raise_error(Moxml::XPath::EvaluationError, /XPDY0050/)
      expect { ev("() treat as xs:integer") }
        .to raise_error(Moxml::XPath::EvaluationError, /XPDY0050/)
    end
  end

  describe "constructor functions" do
    it "constructs atomic values with xs: functions" do
      expect(ev("xs:string(42)")).to eq("42")
      expect(ev('xs:integer("42")')).to eq(42)
      expect(ev('xs:decimal("1.25")')).to eq(1.25)
      expect(ev("xs:double(3)")).to eq(3.0)
      expect(ev("xs:boolean('false')")).to be(false)
      expect(ev("xs:boolean('true')")).to be(true)
      expect(ev("xs:date('2020-01-15')")).to eq(Date.new(2020, 1, 15))
      expect(ev("xs:dateTime('2020-01-15T10:20:30Z')")).to be_a(DateTime)
      expect(ev("xs:duration('PT5M')").seconds).to eq(300)
    end

    it "returns empty for an empty argument" do
      expect(ev("xs:integer(())")).to be_nil
      expect(ev("xs:date(())")).to be_nil
    end

    it "raises on unknown constructor names" do
      expect { ev("xs:nope(1)") }
        .to raise_error(Moxml::XPath::FunctionError, /XPST0017/)
    end

    it "supports the dateTime() constructor from date and time" do
      dt = ev("dateTime(xs:date('2020-01-15'), xs:time('10:20:30'))")
      expect(dt).to be_a(DateTime)
      expect(dt.year).to eq(2020)
      expect(dt.hour).to eq(10)
      expect(dt.minute).to eq(20)
    end
  end
end
