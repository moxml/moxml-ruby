# frozen_string_literal: true

require "date"

module Moxml
  # XPath 2.0 / 3.1 reference engine.
  #
  # XPath 1.0 remains the default lane of {Moxml::XPath.evaluate}. This
  # module is the opt-in XPath 2.0/3.1 lane of the pure-Ruby reference
  # engine: sequences, atomization, FLWOR, quantified expressions,
  # value/general/node comparisons, sequence types and constructors,
  # the 2.0 function library, and the XPath 3.1 map/array/JSON subset.
  #
  # @example Evaluate an XPath 2.0 expression
  #   doc = Moxml.new.parse("<r><a>1</a><a>2</a></r>")
  #   Moxml::XPath2.evaluate(doc, "sum(//a)")
  #   # => 3
  #   Moxml::XPath2.evaluate_sequence(doc, "//a/string()")
  #   # => ["1", "2"]
  #
  # @example Version switch through the shared entry point
  #   Moxml::XPath.evaluate(doc, "1 to 3", {}, version: 2.0)
  #   # => [1, 2, 3]
  #
  # @see docs/_references/processing-model.adoc (XPath 2.0/3.1 section)
  module XPath2
    DEFAULT_VERSION = 3.1

    autoload :Atomic, "moxml/xpath2/atomic"
    autoload :Duration, "moxml/xpath2/atomic"
    autoload :QName, "moxml/xpath2/atomic"
    autoload :Values, "moxml/xpath2/values"
    autoload :Map, "moxml/xpath2/items"
    autoload :ArrayValue, "moxml/xpath2/items"
    autoload :Function, "moxml/xpath2/items"
    autoload :Lexer, "moxml/xpath2/lexer"
    autoload :Parser, "moxml/xpath2/parser"
    autoload :Interpreter, "moxml/xpath2/interpreter"
    autoload :Functions, "moxml/xpath2/functions"
    autoload :Regex, "moxml/xpath2/regex"
    autoload :Format, "moxml/xpath2/format"

    module_function

    # Evaluate an XPath 2.0/3.1 expression and return the result in the
    # ergonomic form: nil for the empty sequence, the single item when
    # the sequence has one item, or an Array of items otherwise.
    #
    # Items are exported to Ruby values: nodes stay Moxml node wrappers;
    # xs:integer is Integer, xs:decimal is Rational (exact), xs:double
    # and xs:float are Float, xs:boolean is true/false, xs:string (and
    # anyURI/untypedAtomic) is String, xs:date is Date, xs:dateTime is
    # DateTime, durations are {Duration}, QNames are {QName}, and
    # XPath 3.1 maps and arrays are {Map} and {ArrayValue}.
    #
    # @param node [Moxml::Node, Object] context item (wrapped or native)
    # @param expression [String] XPath 2.0/3.1 expression
    # @param namespaces [Hash] prefix => namespace URI bindings
    # @param version [Float] 2.0, 3.0 or 3.1 (default 3.1)
    # @param variables [Hash] external variable bindings
    # @param current_datetime [Time, DateTime, nil] injected clock for
    #   current-dateTime()/current-date()/current-time()
    # @return [Object, Array, nil] exported result
    def evaluate(node, expression, namespaces = {}, version: DEFAULT_VERSION,
                 variables: {}, current_datetime: nil, adapter: nil)
      export(run(node, expression, namespaces, version: version,
                                               variables: variables,
                                               current_datetime: current_datetime,
                                               adapter: adapter))
    end

    # Evaluate an expression and always return a Ruby Array (the
    # sequence form): [] for the empty sequence, one element per item
    # otherwise. Each item is exported as described on {.evaluate}.
    #
    # @return [Array] exported items
    def evaluate_sequence(node, expression, namespaces = {},
                          version: DEFAULT_VERSION, variables: {},
                          current_datetime: nil, adapter: nil)
      run(node, expression, namespaces, version: version,
                                        variables: variables,
                                        current_datetime: current_datetime,
                                        adapter: adapter)
        .map { |item| export_item(item) }
    end

    # Evaluate to the raw internal sequence (nodes, {Atomic}, maps,
    # arrays, functions). Internal API used by tests and tools.
    #
    # @api private
    def run(node, expression, namespaces = {}, version: DEFAULT_VERSION,
            variables: {}, current_datetime: nil, adapter: nil)
      context = if node.is_a?(Moxml::Node)
                  node.context
                else
                  ::Moxml::Context.new(adapter)
                end
      wrapped = node.is_a?(Moxml::Node) ? node : Moxml::Node.wrap(node, context)
      ast = Parser.parse_with_cache(expression.to_s, version: version)
      interpreter = Interpreter.new(
        version: version,
        namespaces: normalize_namespaces(namespaces),
        variables: normalize_variables(variables),
        current_datetime: normalize_datetime(current_datetime),
      )
      interpreter.evaluate(ast, wrapped)
    end

    # Export a raw sequence in the {.evaluate} shape.
    def export(sequence)
      return nil if sequence.empty?
      return export_item(sequence.first) if sequence.size == 1

      sequence.map { |item| export_item(item) }
    end

    # Export one item to its Ruby representation.
    def export_item(item)
      return export_atomic(item) if item.is_a?(Atomic)

      item
    end

    def export_atomic(atomic)
      case atomic.type
      when :date then atomic.value.to_date
      when :double, :float then atomic.value.to_f
      when :string, :untypedAtomic, :anyURI then atomic.value.to_s
      else atomic.value
      end
    end

    def normalize_namespaces(namespaces)
      return {} if namespaces.nil?

      namespaces.each_with_object({}) do |(key, value), out|
        out[key.to_s] = value.to_s
      end
    end

    def normalize_variables(variables)
      return {} if variables.nil?

      variables.each_with_object({}) do |(key, value), out|
        out[key.to_s] = normalize_variable_value(value)
      end
    end

    def normalize_variable_value(value)
      if value.nil?
        []
      elsif value.is_a?(::Array)
        value.filter_map { |item| to_item(item) }
      else
        [to_item(value)]
      end
    end

    def to_item(value)
      case value
      when Atomic, Map, ArrayValue, Function, Moxml::Node
        value
      when true, false, Integer, Float, Rational, String, ::Date, ::DateTime,
           Duration, QName
        Atomic.from_ruby(value)
      else
        raise evaluation_error("XPTY0004",
                               "cannot use #{value.class} as an XPath item")
      end
    end

    def normalize_datetime(value)
      case value
      when nil then ::DateTime.now
      when ::DateTime then value
      when ::Time, ::Date then value.to_datetime
      else
        raise ArgumentError, "current_datetime must be Time, DateTime or Date"
      end
    end

    # Raise a syntax error in the shared XPath error hierarchy.
    def syntax_error(message, expression:, position: nil)
      raise Moxml::XPath::SyntaxError.new(
        message, expression: expression, position: position
      )
    end

    # Raise an evaluation error carrying its XPath error code.
    def evaluation_error(code, message)
      raise Moxml::XPath::EvaluationError.new("#{code}: #{message}")
    end

    # Raise an unknown-function error in the shared hierarchy.
    def function_error(name, message)
      raise Moxml::XPath::FunctionError.new(
        message, function_name: name
      )
    end
  end
end
