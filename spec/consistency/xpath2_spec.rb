# frozen_string_literal: true

# Processing model §XPath evaluation (normative): XPath 2.0/3.1 subset pinned here.

require "spec_helper"

# The XPath 2.0/3.1 subset of the pure-Ruby reference engine, pinned
# across every available adapter and differentially checked against the
# native engines for the XPath 1.0-compatible intersection.
RSpec.describe "XPath 2.0/3.1 reference subset" do
  let(:xml) do
    '<r><a id="1" n="10">x1</a><a id="2" n="20">x2</a>' \
      '<b><a id="3" n="30">x3</a></b></r>'
  end

  XPATH2_FEATURE_ROWS = [ # rubocop:disable Lint/ConstantDefinitionInBlock, RSpec/LeakyConstantDeclaration
    ["sequences", 2.0, "('a', 'b')", %w[a b]],
    ["empty sequence", 2.0, "()", nil],
    ["range", 2.0, "1 to 3", [1, 2, 3]],
    ["for expression", 2.0,
     "for $a in //a return $a/@id/string()", %w[1 2 3]],
    ["let expression", 2.0,
     "let $n := count(//a) return $n", 3],
    ["quantified expression", 2.0,
     "every $a in //a satisfies exists($a/@id)", true],
    ["conditional", 2.0,
     "if (count(//a) = 3) then 'yes' else 'no'", "yes"],
    ["value comparison", 2.0,
     "count(//a[@n eq '20'])", 1],
    ["general comparison", 2.0,
     "count(//a[@n = 20])", 1],
    ["node comparison", 2.0, "(//a)[1] << (//a)[2]", true],
    ["arithmetic", 2.0, "1 + 2 * 3", 7],
    ["idiv", 2.0, "5 idiv 2", 2],
    ["constructor", 2.0, "xs:integer('42') + 1", 43],
    ["instance of", 2.0, "//a instance of element()+", true],
    ["castable", 2.0, "'x' castable as xs:integer", false],
    ["regex matches", 2.0, "matches('ABC', 'abc', 'i')", true],
    ["regex replace", 2.0,
     "replace('a1b2', '[0-9]', 'X')", "aXbX"],
    ["regex tokenize", 2.0,
     "tokenize('a,b', ',')", %w[a b]],
    ["date accessor", 2.0,
     "year-from-date(xs:date('2020-03-15'))", 2020],
    ["duration accessor", 2.0,
     "days-from-duration(xs:duration('P3D'))", 3],
    ["map lookup", 3.1,
     "map:get(map { 'a': 1 }, 'a')", 1],
    ["map size", 3.1,
     "map:size(map { 'a': 1, 'b': 2 })", 2],
    ["array subscript", 3.1,
     "let $a := [10, 20] return $a[2]", 20],
    ["array size", 3.1, "array:size([1, 2])", 2],
    ["parse-json", 3.1,
     %q{parse-json('{"a": 1}')?a}, 1.0],
    ["inline function", 3.1,
     "let $f := function($x) { $x * 2 } return $f(21)", 42],
    ["arrow operator", 3.1, "'abc' => upper-case()", "ABC"],
    ["simple map", 3.1, "(1, 2) ! (. * 2)", [2, 4]],
  ].freeze

  XPATH2_DIFFERENTIAL_ROWS = [ # rubocop:disable Lint/ConstantDefinitionInBlock, RSpec/LeakyConstantDeclaration
    "//a",
    "/r/a",
    "//a/@id",
    "//a[@n = 20]",
    "//a[@n > 10]",
    "//a[1]",
    "//a[position() = 2]",
    "//a/following-sibling::a",
    "//a | //b",
    "count(//a)",
    "string((//a)[1])",
    "concat('a', 'b')",
    "substring('12345', 2, 3)",
    "normalize-space('  a   b ')",
    "contains('abc', 'b')",
    "not(//missing)",
  ].freeze

  def descriptor(node)
    case node
    when Moxml::Element then "element:#{node.path}"
    when Moxml::Attribute then "attribute:#{node.name}=#{node.value}"
    when Moxml::Namespace then "namespace:#{node.prefix}=#{node.uri}"
    when Moxml::ProcessingInstruction
      "pi:#{node.target}=#{node.content}"
    else "#{node.node_type}:#{node.text}"
    end
  end

  def canonical(value)
    case value
    when Moxml::NodeSet then value.to_a.map { |node| descriptor(node) }
    when Moxml::Node then [descriptor(value)]
    when Array
      value.map do |item|
        item.is_a?(Moxml::Node) ? descriptor(item) : canonical_scalar(item)
      end
    else canonical_scalar(value)
    end
  end

  def canonical_scalar(value)
    return value unless value.is_a?(Numeric)
    return :nan if value.is_a?(Float) && value.nan?

    value.to_f
  end

  context "with every available adapter" do
    Moxml::Adapter::AVAILABLE_ADAPTERS.each do |adapter_name|
      context "with #{adapter_name}" do
        let(:ctx) { Moxml.new(adapter_name) }
        let(:doc) { ctx.parse(xml) }

        XPATH2_FEATURE_ROWS.each do |feature, version, expression, expected|
          it "answers the #{feature} row" do
            result = Moxml::XPath2.evaluate(doc, expression, {},
                                            version: version)
            expect(result).to eq(expected), lambda {
              "#{feature}: #{expression} answered #{result.inspect}"
            }
          end
        end

        it "matches the native engine on the XPath 1.0-compatible intersection" do
          XPATH2_DIFFERENTIAL_ROWS.each do |expression|
            native = doc.xpath(expression)
            reference = Moxml::XPath.evaluate(doc, expression, {},
                                              version: 2.0)
            expect(canonical(reference))
              .to eq(canonical(native)),
                  "#{expression}: reference #{canonical(reference).inspect} " \
                  "vs native #{canonical(native).inspect}"
          end
        end

        it "returns nodes wrapped in the adapter's own context" do
          node = Moxml::XPath2.evaluate(doc, "(//a)[1]")
          expect(node).to be_a(Moxml::Element)
          expect(node.context.config.adapter).to eq(doc.root.context.config.adapter)
          expect(node.path).to eq("/r/a[1]")
        end
      end
    end
  end
end
