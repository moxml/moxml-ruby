# frozen_string_literal: true

module Moxml
  module XPath2
    # Recursive-descent parser for the XPath 2.0/3.0/3.1 subset of the
    # reference engine. Produces {Moxml::XPath::AST::Node} trees.
    #
    # The grammar follows XPath 3.1 (which subsumes 2.0 and 3.0); the
    # +version+ selects which constructs are accepted — maps, arrays,
    # lookup (`?`), arrow (`=>`) and JSON functions need 3.1; inline
    # functions, simple map (`!`) and `||` need 3.0; everything else is
    # 2.0.
    class Parser
      CACHE = Moxml::XPath::Cache.shared(:xpath2_parser, 500)

      AXES = %w[
        ancestor ancestor-or-self attribute child descendant
        descendant-or-self following following-sibling namespace
        parent preceding preceding-sibling self
      ].freeze

      KIND_TEST_NAMES = %w[
        node text comment processing-instruction element attribute
        document-node namespace-node schema-element schema-attribute
      ].freeze

      VALUE_COMPARISON_NAMES = %w[eq ne lt le gt ge].freeze

      COMPARISON_KEYWORDS = {
        "eq" => :value_eq,
        "ne" => :value_ne,
        "lt" => :value_lt,
        "le" => :value_le,
        "gt" => :value_gt,
        "ge" => :value_ge,
        "is" => :node_is,
      }.freeze

      TOKEN_OPERATORS = {
        eq: :general_eq,
        neq: :general_ne,
        lt: :general_lt,
        lte: :general_le,
        gt: :general_gt,
        gte: :general_ge,
        lshift: :node_before,
        rshift: :node_after,
      }.freeze

      MULTIPLICATIVE_KEYWORDS = {
        "div" => :div,
        "idiv" => :idiv,
        "mod" => :mod,
      }.freeze

      OCCURRENCE_INDICATORS = {
        qmark: "?",
        star: "*",
        plus: "+",
      }.freeze

      def self.parse(expression, version: XPath2::DEFAULT_VERSION)
        new(expression, version: version).parse
      end

      def self.parse_with_cache(expression, version: XPath2::DEFAULT_VERSION)
        key = "v#{version}:#{expression}"
        CACHE.get_or_set(key) { parse(expression, version: version) }
      end

      def initialize(expression, version: XPath2::DEFAULT_VERSION)
        @expression = expression.to_s
        @version = version.to_f
        @tokens = Lexer.new(@expression).tokenize
        @position = 0
        @stop_names = []
      end

      def parse
        if @tokens.empty?
          syntax_error("Empty XPath expression")
        end

        result = parse_expr
        unless at_end?
          syntax_error("Unexpected token #{describe(current_token)}")
        end
        result
      end

      private

      def at_least?(version)
        @version >= version
      end

      def ast(type, children = [], value = nil)
        Moxml::XPath::AST::Node.new(type, children, value)
      end

      def current_token
        @tokens[@position]
      end

      def peek_token(offset = 1)
        @tokens[@position + offset]
      end

      def current_type
        current_token&.first
      end

      def current_value
        current_token&.[](1)
      end

      def at_end?
        @position >= @tokens.length
      end

      def advance
        token = current_token
        @position += 1
        token
      end

      def match_type?(*types)
        types.include?(current_type)
      end

      def current_name?(word)
        current_type == :name && current_value == word
      end

      def peek_type?(*args)
        offset = args.first.is_a?(Integer) ? args.shift : 1
        types = args
        types.include?(peek_token(offset)&.first)
      end

      def peek_name?(word, offset = 1)
        token = peek_token(offset)
        token && token.first == :name && token[1] == word
      end

      def consume(type, message)
        if current_type == type
          advance
        else
          syntax_error(message)
        end
      end

      def consume_name(word, message = nil)
        if current_name?(word)
          advance
        else
          syntax_error(message || "Expected '#{word}'")
        end
      end

      def syntax_error(message)
        position = current_token&.[](2) || @expression.length
        XPath2.syntax_error(message, expression: @expression,
                                     position: position)
      end

      def describe(token)
        return "<end of expression>" if token.nil?

        "#{token[0]} #{token[1].inspect} at position #{token[2]}"
      end

      # --- Expressions -----------------------------------------------

      def parse_expr
        first = parse_expr_single
        return first unless match_type?(:comma)

        items = [first]
        while match_type?(:comma)
          advance
          items << parse_expr_single
        end
        ast(:sequence, items)
      end

      def parse_expr_single
        if flwor_start?
          parse_flwor
        elsif quantified_start?
          parse_quantified
        elsif if_start?
          parse_if
        else
          parse_or
        end
      end

      def flwor_start?
        (current_name?("for") || current_name?("let")) &&
          peek_type?(1, :dollar)
      end

      def quantified_start?
        (current_name?("some") || current_name?("every")) &&
          peek_type?(1, :dollar)
      end

      def if_start?
        current_name?("if") && peek_type?(1, :lparen)
      end

      def parse_flwor
        clauses = []
        loop do
          if current_name?("for") && peek_type?(1, :dollar)
            advance
            clauses << [:for, parse_for_bindings]
          elsif current_name?("let") && peek_type?(1, :dollar)
            advance
            clauses << [:let, parse_let_bindings]
          else
            break
          end
        end

        if !at_least?(3.0) && clauses.size > 1
          syntax_error("Mixed FLWOR clauses require XPath 3.0")
        end

        consume_name("return", "Expected 'return' in FLWOR expression")
        body = parse_expr_single
        ast(:flwor, [body], clauses)
      end

      def parse_for_bindings
        bindings = []
        loop do
          consume(:dollar, "Expected '$' in for binding")
          name_token = consume(:name, "Expected variable name after '$'")
          position_name = nil
          if current_name?("at") && peek_type?(1, :dollar)
            advance
            advance
            position_token = consume(:name,
                                     "Expected positional variable name")
            position_name = position_token[1]
          end
          consume_name("in", "Expected 'in' in for binding")
          expr = parse_with_stop("return") { parse_expr_single }
          bindings << { name: name_token[1], expr: expr,
                        position: position_name }
          break unless match_type?(:comma)

          advance
          unless match_type?(:dollar)
            syntax_error("Expected '$' after ',' in for binding list")
          end
        end
        bindings
      end

      def parse_let_bindings
        bindings = []
        loop do
          consume(:dollar, "Expected '$' in let binding")
          name_token = consume(:name, "Expected variable name after '$'")
          consume(:assign, "Expected ':=' in let binding")
          expr = parse_with_stop("return") { parse_expr_single }
          bindings << { name: name_token[1], expr: expr }
          break unless match_type?(:comma)

          advance
          unless match_type?(:dollar)
            syntax_error("Expected '$' after ',' in let binding list")
          end
        end
        bindings
      end

      def parse_quantified
        kind = current_value.to_sym
        advance
        bindings = []
        loop do
          consume(:dollar, "Expected '$' in quantified binding")
          name_token = consume(:name, "Expected variable name after '$'")
          position_name = nil
          if current_name?("at") && peek_type?(1, :dollar)
            advance
            advance
            position_token = consume(:name,
                                     "Expected positional variable name")
            position_name = position_token[1]
          end
          consume_name("in", "Expected 'in' in quantified binding")
          expr = parse_with_stop("satisfies") { parse_expr_single }
          bindings << { name: name_token[1], expr: expr,
                        position: position_name }
          break unless match_type?(:comma)

          advance
          unless match_type?(:dollar)
            syntax_error("Expected '$' after ',' in quantified bindings")
          end
        end
        consume_name("satisfies", "Expected 'satisfies' in quantified expression")
        body = parse_expr_single
        ast(:quantified, [body], { kind: kind, bindings: bindings })
      end

      def parse_if
        advance # if
        consume(:lparen, "Expected '(' after 'if'")
        condition = parse_expr
        consume(:rparen, "Expected ')' after if condition")
        consume_name("then", "Expected 'then' in if expression")
        then_expr = parse_with_stop("else") { parse_expr_single }
        consume_name("else", "Expected 'else' in if expression")
        else_expr = parse_expr_single
        ast(:if, [condition, then_expr, else_expr])
      end

      def parse_with_stop(word)
        @stop_names.push(word)
        yield
      ensure
        @stop_names.pop
      end

      def parse_or
        left = parse_and
        while current_name?("or")
          advance
          right = parse_and
          left = ast(:binary, [left, right], :or)
        end
        left
      end

      def parse_and
        left = parse_comparison
        while current_name?("and")
          advance
          right = parse_comparison
          left = ast(:binary, [left, right], :and)
        end
        left
      end

      def parse_comparison
        left = parse_string_concat
        operator = comparison_operator
        return left if operator.nil?

        advance
        right = parse_string_concat
        ast(:comparison, [left, right], operator)
      end

      def parse_string_concat
        left = parse_range
        while match_type?(:dpipe)
          syntax_error("The '||' operator requires XPath 3.0") unless at_least?(3.0)
          advance
          right = parse_range
          left = ast(:binary, [left, right], :concat)
        end
        left
      end

      def comparison_operator
        return TOKEN_OPERATORS[current_type] if TOKEN_OPERATORS.key?(current_type)
        return nil unless current_type == :name

        COMPARISON_KEYWORDS[current_value]
      end

      def parse_range
        left = parse_additive
        if current_name?("to")
          advance
          right = parse_additive
          return ast(:range, [left, right])
        end
        left
      end

      def parse_additive
        left = parse_multiplicative
        while match_type?(:plus, :minus)
          operator = current_type == :plus ? :add : :sub
          advance
          right = parse_multiplicative
          left = ast(:binary, [left, right], operator)
        end
        left
      end

      def parse_multiplicative
        left = parse_union
        loop do
          operator = multiplicative_operator
          break if operator.nil?

          advance
          right = parse_union
          left = ast(:binary, [left, right], operator)
        end
        left
      end

      def multiplicative_operator
        return :mul if current_type == :star
        return nil unless current_type == :name

        MULTIPLICATIVE_KEYWORDS[current_value]
      end

      def parse_union
        left = parse_intersect_except
        while match_type?(:pipe) || current_name?("union")
          advance
          right = parse_intersect_except
          left = ast(:binary, [left, right], :union)
        end
        left
      end

      def parse_intersect_except
        left = parse_instance_of
        while current_name?("intersect") || current_name?("except")
          operator = current_value == "intersect" ? :intersect : :except
          advance
          right = parse_instance_of
          left = ast(:binary, [left, right], operator)
        end
        left
      end

      def parse_instance_of
        left = parse_treat
        if current_name?("instance") && peek_name?("of")
          advance
          advance
          type = parse_sequence_type
          return ast(:instance_of, [left], type)
        end
        left
      end

      def parse_treat
        left = parse_castable
        if current_name?("treat") && peek_name?("as")
          advance
          advance
          type = parse_sequence_type
          return ast(:treat, [left], type)
        end
        left
      end

      def parse_castable
        left = parse_cast
        if current_name?("castable") && peek_name?("as")
          advance
          advance
          type = parse_single_type
          return ast(:castable, [left], type)
        end
        left
      end

      def parse_cast
        left = parse_arrow
        if current_name?("cast") && peek_name?("as")
          advance
          advance
          type = parse_single_type
          return ast(:cast, [left], type)
        end
        left
      end

      def parse_arrow
        left = parse_unary
        while match_type?(:arrow)
          syntax_error("The arrow operator requires XPath 3.1") unless at_least?(3.1)
          advance
          left = parse_arrow_call(left)
        end
        left
      end

      def parse_arrow_call(left)
        specifier = if match_type?(:dollar)
                      advance
                      name_token = consume(:name,
                                           "Expected variable name after '$'")
                      ast(:variable, [], name_token[1])
                    elsif match_type?(:lparen)
                      advance
                      expr = parse_expr
                      consume(:rparen, "Expected ')' after arrow specifier")
                      expr
                    elsif match_type?(:name)
                      name = current_value
                      advance
                      name
                    else
                      syntax_error("Expected function specifier after '=>'")
                    end

        consume(:lparen, "Expected '(' after arrow function specifier")
        args = parse_function_arguments
        if specifier.is_a?(String)
          ast(:function_call, [left] + args, specifier)
        else
          ast(:dynamic_call, [specifier, left] + args)
        end
      end

      def parse_unary
        signs = []
        while match_type?(:plus, :minus)
          signs << (current_type == :minus ? :minus : :plus)
          advance
        end
        expr = parse_simple_map
        signs.reverse_each do |sign|
          expr = ast(:unary, [expr], sign)
        end
        expr
      end

      def parse_simple_map
        left = parse_path_expr
        while match_type?(:bang)
          syntax_error("The simple map operator requires XPath 3.0") unless at_least?(3.0)
          advance
          right = parse_path_expr
          left = ast(:simple_map, [left, right])
        end
        left
      end

      def parse_path_expr
        if match_type?(:slash)
          advance
          if step_start?
            steps = parse_relative_path_steps
            ast(:path, [ast(:root)] + steps)
          else
            ast(:root)
          end
        elsif match_type?(:dslash)
          advance
          syntax_error("Expected a step after '//'") unless step_start?
          steps = parse_relative_path_steps
          ast(:path, [ast(:root), descendant_or_self_step] + steps)
        else
          ast(:path, parse_relative_path_steps)
        end
      end

      def descendant_or_self_step
        ast(:axis_step, [
              "descendant-or-self",
              ast(:kind_test, [], { kind: "node" }),
            ])
      end

      def step_start?
        if current_type == :name
          return false if @stop_names.include?(current_value)

          following = peek_token(1)
          if following && following.first == :name &&
              %w[instance cast castable treat].include?(current_value) &&
              %w[of as].include?(following[1])
            return false
          end
        end

        %i[name star at dot ddot lbracket dollar lparen
           string integer decimal double].include?(current_type)
      end

      def parse_relative_path_steps
        steps = [parse_step_expr]
        while match_type?(:slash, :dslash)
          dslash = match_type?(:dslash)
          advance
          steps << descendant_or_self_step if dslash
          unless step_start?
            syntax_error("Expected a step after '#{dslash ? '//' : '/'}'")
          end
          steps << parse_step_expr
        end
        steps
      end

      def parse_step_expr
        if postfix_start?
          parse_postfix_expr
        else
          parse_axis_step
        end
      end

      def postfix_start?
        return true if %i[string integer decimal double dollar lparen
                          lbracket dot].include?(current_type)
        return false unless current_type == :name

        name = current_value
        return false if KIND_TEST_NAMES.include?(name) && peek_type?(:lparen)
        return true if peek_type?(:lparen)

        %w[map array].include?(name) && peek_type?(:lbrace) && at_least?(3.1)
      end

      def parse_axis_step
        if match_type?(:ddot)
          advance
          return ast(:axis_step, [
                       "parent",
                       ast(:kind_test, [], { kind: "node" }),
                     ])
        end

        axis = "child"
        if match_type?(:at)
          advance
          axis = "attribute"
        elsif current_type == :name && peek_type?(:dcolon)
          axis = current_value
          unless AXES.include?(axis)
            syntax_error("Unknown axis #{axis.inspect}")
          end
          advance
          consume(:dcolon, "Expected '::' after axis name")
        end
        test = parse_node_test

        predicates = parse_predicates
        ast(:axis_step, [axis, test] + predicates)
      end

      def parse_predicates
        predicates = []
        while match_type?(:lbracket)
          advance
          expr = parse_expr
          consume(:rbracket, "Expected ']' after predicate")
          predicates << ast(:predicate, [expr])
        end
        predicates
      end

      def parse_node_test
        if match_type?(:star)
          advance
          return ast(:name_test, [], { prefix: nil, local: "*" })
        end

        if current_type == :name
          name = current_value
          if KIND_TEST_NAMES.include?(name) && peek_type?(:lparen)
            return parse_kind_test(name)
          end

          advance
          return ast(:name_test, [], split_qname_token(name))
        end

        syntax_error("Expected node test")
      end

      def split_qname_token(value)
        if value.start_with?("*:")
          { prefix: "*", local: value[2..] }
        elsif value.end_with?(":*")
          { prefix: value[0..-3], local: "*" }
        elsif value.include?(":")
          prefix, local = value.split(":", 2)
          { prefix: prefix, local: local }
        else
          { prefix: nil, local: value }
        end
      end

      def parse_kind_test(kind)
        advance # kind name
        consume(:lparen, "Expected '(' after #{kind}")
        case kind
        when "node", "text", "comment", "namespace-node"
          consume(:rparen, "Expected ')' after #{kind}()")
          ast(:kind_test, [], { kind: kind })
        when "processing-instruction"
          target = nil
          if match_type?(:string, :name)
            target = current_value
            advance
          end
          consume(:rparen,
                  "Expected ')' after processing-instruction test")
          ast(:kind_test, [], { kind: kind, target: target })
        when "element", "attribute", "schema-element", "schema-attribute"
          test_name = nil
          unless match_type?(:rparen)
            if match_type?(:star)
              advance
              test_name = { prefix: nil, local: "*" }
            elsif match_type?(:name)
              test_name = split_qname_token(current_value)
              advance
            else
              syntax_error("Expected name in #{kind}() test")
            end
            if match_type?(:comma)
              advance
              # Type annotation: parse and ignore (no schema awareness).
              unless match_type?(:name, :star)
                syntax_error("Expected type name in #{kind}() test")
              end
              advance
            end
          end
          consume(:rparen, "Expected ')' after #{kind}() test")
          actual_kind = case kind
                        when "schema-element" then "element"
                        when "schema-attribute" then "attribute"
                        else kind
                        end
          ast(:kind_test, [], { kind: actual_kind, name: test_name })
        when "document-node"
          inner = nil
          unless match_type?(:rparen)
            inner = parse_node_test
          end
          consume(:rparen, "Expected ')' after document-node() test")
          ast(:kind_test, [], { kind: kind, inner: inner })
        else
          syntax_error("Unknown kind test #{kind.inspect}")
        end
      end

      # --- Postfix / primary expressions -----------------------------

      def parse_postfix_expr
        expr = parse_primary
        loop do
          case current_type
          when :lbracket
            advance
            predicate = parse_expr
            consume(:rbracket, "Expected ']' after predicate")
            expr = ast(:filter, [expr, ast(:predicate, [predicate])])
          when :qmark
            syntax_error("Lookup expressions require XPath 3.1") unless at_least?(3.1)
            advance
            key = parse_lookup_key
            expr = ast(:lookup, [expr], key.value)
          when :lparen
            syntax_error("Dynamic function calls require XPath 3.0") unless at_least?(3.0)
            advance
            args = parse_function_arguments
            expr = ast(:dynamic_call, [expr] + args)
          else
            break
          end
        end
        expr
      end

      def parse_lookup_key
        if match_type?(:star)
          advance
          ast(:lookup_key, [], { kind: :star })
        elsif match_type?(:integer)
          value = current_value.to_i
          advance
          ast(:lookup_key, [], { kind: :integer, value: value })
        elsif match_type?(:name)
          value = current_value
          advance
          ast(:lookup_key, [], { kind: :name, value: value })
        elsif match_type?(:lparen)
          advance
          expr = parse_expr
          consume(:rparen, "Expected ')' after lookup key expression")
          ast(:lookup_key, [], { kind: :expr, expr: expr })
        else
          syntax_error("Expected lookup key after '?'")
        end
      end

      def parse_primary
        case current_type
        when :string
          value = current_value
          advance
          ast(:string_literal, [], value)
        when :integer
          value = current_value.to_i
          advance
          ast(:number_literal, [], Atomic.new(:integer, value))
        when :decimal
          atomic = Atomic.new(:decimal, Atomic.parse_decimal(current_value))
          advance
          ast(:number_literal, [], atomic)
        when :double
          atomic = Atomic.new(:double, current_value.to_f)
          advance
          ast(:number_literal, [], atomic)
        when :dollar
          advance
          name_token = consume(:name, "Expected variable name after '$'")
          ast(:variable, [], name_token[1])
        when :lparen
          advance
          if match_type?(:rparen)
            advance
            ast(:empty_sequence)
          else
            expr = parse_expr
            consume(:rparen, "Expected ')' after expression")
            expr
          end
        when :dot
          advance
          ast(:context_item)
        when :lbracket
          syntax_error("Square array constructors require XPath 3.1") unless at_least?(3.1)
          parse_square_array
        when :name
          parse_primary_name
        else
          syntax_error("Expected primary expression")
        end
      end

      def parse_primary_name
        name = current_value
        if name == "map" && peek_type?(:lbrace)
          syntax_error("Map constructors require XPath 3.1") unless at_least?(3.1)
          advance
          parse_map_constructor
        elsif name == "array" && peek_type?(:lbrace)
          syntax_error("Array constructors require XPath 3.1") unless at_least?(3.1)
          advance
          parse_array_constructor
        elsif name == "function" && peek_type?(:lparen)
          syntax_error("Inline functions require XPath 3.0") unless at_least?(3.0)
          advance
          parse_inline_function
        elsif peek_type?(:lparen)
          advance
          consume(:lparen, "Expected '(' after function name")
          args = parse_function_arguments
          ast(:function_call, args, name)
        else
          syntax_error("Unexpected name #{name.inspect}")
        end
      end

      def parse_function_arguments
        args = []
        if match_type?(:rparen)
          advance
          return args
        end

        loop do
          if match_type?(:qmark) &&
              peek_type?(1, :comma, :rparen)
            syntax_error("Argument placeholders are not supported")
          end
          args << parse_expr_single
          break unless match_type?(:comma)

          advance
        end
        consume(:rparen, "Expected ')' after function arguments")
        args
      end

      def parse_inline_function
        consume(:lparen, "Expected '(' after 'function'")
        params = []
        unless match_type?(:rparen)
          loop do
            consume(:dollar, "Expected '$' in function parameter list")
            name_token = consume(:name, "Expected parameter name")
            type = nil
            if current_name?("as")
              advance
              type = parse_sequence_type
            end
            params << { name: name_token[1], type: type }
            break unless match_type?(:comma)

            advance
          end
        end
        consume(:rparen, "Expected ')' after function parameters")
        return_type = nil
        if current_name?("as")
          advance
          return_type = parse_sequence_type
        end
        consume(:lbrace, "Expected '{' before function body")
        body = parse_expr
        consume(:rbrace, "Expected '}' after function body")
        ast(:inline_function, [body],
            { params: params, return_type: return_type })
      end

      def parse_map_constructor
        consume(:lbrace, "Expected '{' after 'map'")
        entries = []
        unless match_type?(:rbrace)
          loop do
            key = parse_expr_single
            consume(:colon, "Expected ':' between map key and value")
            value = parse_expr_single
            entries << ast(:map_entry, [key, value])
            break unless match_type?(:comma)

            advance
          end
        end
        consume(:rbrace, "Expected '}' after map constructor")
        ast(:map_constructor, entries)
      end

      def parse_array_constructor
        consume(:lbrace, "Expected '{' after 'array'")
        expr = parse_expr
        consume(:rbrace, "Expected '}' after array constructor")
        ast(:array_constructor, [expr])
      end

      def parse_square_array
        consume(:lbracket, "Expected '['")
        entries = []
        unless match_type?(:rbracket)
          loop do
            entries << parse_expr_single
            break unless match_type?(:comma)

            advance
          end
        end
        consume(:rbracket, "Expected ']' after array constructor")
        ast(:square_array, entries)
      end

      # --- Sequence types --------------------------------------------

      def parse_sequence_type
        if current_name?("empty-sequence") && peek_type?(:lparen)
          advance
          consume(:lparen, "Expected '(' after empty-sequence")
          consume(:rparen, "Expected ')' after empty-sequence(")
          return ast(:sequence_type,
                     [ast(:item_type, [], { kind: :empty })], nil)
        end

        item_type = parse_item_type
        occurrence = nil
        if OCCURRENCE_INDICATORS.key?(current_type)
          occurrence = OCCURRENCE_INDICATORS.fetch(current_type)
          advance
        end
        ast(:sequence_type, [item_type], occurrence)
      end

      def parse_item_type
        syntax_error("Expected sequence type") unless current_type == :name

        name = current_value
        if KIND_TEST_NAMES.include?(name) && peek_type?(:lparen)
          return parse_node_test
        end

        case name
        when "item"
          if peek_type?(:lparen)
            advance
            consume(:lparen, "Expected '(' after item")
            consume(:rparen, "Expected ')' after item(")
            return ast(:item_type, [], { kind: :item })
          end
        when "function"
          if peek_type?(:lparen)
            return parse_function_test
          end
        when "map"
          if peek_type?(:lparen)
            return parse_map_test
          end
        when "array"
          if peek_type?(:lparen)
            return parse_array_test
          end
        end

        advance
        ast(:atomic_type, [], name)
      end

      def parse_function_test
        advance # function
        consume(:lparen, "Expected '(' after function")
        skip_balanced_parens
        ast(:item_type, [], { kind: :function })
      end

      def skip_balanced_parens
        depth = 1
        while depth.positive? && !at_end?
          case current_type
          when :lparen then depth += 1
          when :rparen then depth -= 1
          end
          advance
        end
        syntax_error("Unterminated function test") unless depth.zero?
      end

      def parse_map_test
        advance # map
        consume(:lparen, "Expected '(' after map")
        if match_type?(:star)
          advance
          consume(:rparen, "Expected ')' after map(*)")
          return ast(:item_type, [], { kind: :map })
        end
        key_type = parse_sequence_type
        consume(:comma, "Expected ',' in map(K, V) test")
        value_type = parse_sequence_type
        consume(:rparen, "Expected ')' after map(K, V) test")
        ast(:item_type, [], { kind: :map, key_type: key_type,
                              value_type: value_type })
      end

      def parse_array_test
        advance # array
        consume(:lparen, "Expected '(' after array")
        if match_type?(:star)
          advance
          consume(:rparen, "Expected ')' after array(*)")
          return ast(:item_type, [], { kind: :array })
        end
        member_type = parse_sequence_type
        consume(:rparen, "Expected ')' after array(T) test")
        ast(:item_type, [], { kind: :array, member_type: member_type })
      end

      def parse_single_type
        unless current_type == :name
          syntax_error("Expected atomic type name")
        end
        name = current_value
        advance
        allow_empty = false
        if match_type?(:qmark)
          allow_empty = true
          advance
        end
        ast(:single_type, [], { name: name, allow_empty: allow_empty })
      end
    end
  end
end
