# frozen_string_literal: true

module Moxml
  module XPath2
    # Evaluation context for one XPath 2.0/3.1 evaluation.
    class EvalContext
      attr_reader :item, :position, :size, :variables, :interpreter

      def initialize(item:, position:, size:, variables:, interpreter:)
        @item = item
        @position = position
        @size = size
        @variables = variables
        @interpreter = interpreter
        freeze
      end

      def with_item(item, position: nil, size: nil)
        EvalContext.new(item: item,
                        position: position.nil? ? @position : position,
                        size: size.nil? ? @size : size,
                        variables: @variables,
                        interpreter: @interpreter)
      end

      def with_variables(variables)
        EvalContext.new(item: @item, position: @position, size: @size,
                        variables: variables, interpreter: @interpreter)
      end
    end

    # Tree-walking evaluator for the XPath 2.0/3.1 AST. Every
    # expression evaluates to a sequence: a Ruby Array of items (Moxml
    # nodes, {Atomic} values, {Map}, {ArrayValue}, {Function}).
    class Interpreter
      XML_NAMESPACE = "http://www.w3.org/XML/1998/namespace"

      attr_reader :version, :namespaces, :current_datetime,
                  :implicit_timezone, :function_resolver, :decimal_formats,
                  :base_uri

      def initialize(version: XPath2::DEFAULT_VERSION, namespaces: {},
                     variables: {}, current_datetime: nil,
                     function_resolver: nil, decimal_formats: nil,
                     base_uri: nil)
        @version = version.to_f
        @namespaces = namespaces || {}
        @variables = variables || {}
        @current_datetime = current_datetime || ::DateTime.now
        @implicit_timezone = timezone_offset(@current_datetime)
        @function_resolver = function_resolver
        @decimal_formats = decimal_formats || {}
        @base_uri = base_uri
      end

      def evaluate(ast, context_node, variables: @variables, position: 1,
                   size: 1)
        context = EvalContext.new(
          item: context_node,
          position: position,
          size: size,
          variables: variables,
          interpreter: self,
        )
        eval_node(ast, context)
      end

      # Consult the host language's function resolver (XSLT functions,
      # user-defined xsl:function). A resolver returns a raw sequence
      # or nil when it does not know the function. Called by
      # {Functions} for functions outside the built-in library.
      def call_extension_function(name, args, ctx)
        resolver = @function_resolver
        return nil if resolver.nil?

        resolver.call(name, args, ctx)
      end

      # Named/unnamed decimal format supplied by the host language
      # (xsl:decimal-format); "" is the unnamed default.
      def decimal_format(name)
        @decimal_formats[name]
      end

      def eval_node(ast, ctx)
        case ast.type
        when :empty_sequence then []
        when :string_literal then [Atomic.new(:string, ast.value)]
        when :number_literal then [ast.value]
        when :context_item then [require_context_item(ctx)]
        when :variable then lookup_variable(ast.value, ctx)
        when :sequence then ast.children.flat_map { |child| eval_node(child, ctx) }
        when :unary then eval_unary(ast, ctx)
        when :binary then eval_binary(ast, ctx)
        when :comparison then eval_comparison(ast, ctx)
        when :range then eval_range(ast, ctx)
        when :path then eval_path(ast, ctx)
        when :root then [root_node(ctx)]
        when :axis_step then eval_axis_step(ast, ctx)
        when :filter then eval_filter(ast, ctx)
        when :lookup then eval_lookup(ast, ctx)
        when :function_call then eval_function_call(ast, ctx)
        when :dynamic_call then eval_dynamic_call(ast, ctx)
        when :if then eval_if(ast, ctx)
        when :flwor then eval_flwor(ast, ctx)
        when :quantified then eval_quantified(ast, ctx)
        when :instance_of then eval_instance_of(ast, ctx)
        when :treat then eval_treat(ast, ctx)
        when :cast then eval_cast(ast, ctx)
        when :castable then eval_castable(ast, ctx)
        when :map_constructor then [eval_map_constructor(ast, ctx)]
        when :array_constructor then [eval_array_constructor(ast, ctx)]
        when :square_array then [eval_square_array(ast, ctx)]
        when :inline_function then [eval_inline_function(ast, ctx)]
        when :simple_map then eval_simple_map(ast, ctx)
        else
          raise XPath2.evaluation_error(
            "XPST0003", "unsupported AST node #{ast.type.inspect}"
          )
        end
      end

      # --- Basic expressions -----------------------------------------

      def require_context_item(ctx)
        if ctx.item.nil?
          raise XPath2.evaluation_error(
            "XPDY0002", "the context item is absent"
          )
        end
        ctx.item
      end

      def lookup_variable(name, ctx)
        value = ctx.variables[name]
        if value.nil?
          raise XPath2.evaluation_error(
            "XPST0008", "undefined variable $#{name}"
          )
        end
        value
      end

      def eval_unary(ast, ctx)
        sequence = eval_node(ast.children[0], ctx)
        Values.unary_arithmetic(sequence, ast.value)
      end

      def eval_binary(ast, ctx)
        left_ast, right_ast = ast.children
        case ast.value
        when :or
          return [Atomic.new(:boolean, true)] if Values.ebv(eval_node(left_ast, ctx))

          [Atomic.new(:boolean, Values.ebv(eval_node(right_ast, ctx)))]
        when :and
          return [Atomic.new(:boolean, false)] if !Values.ebv(eval_node(left_ast, ctx))

          [Atomic.new(:boolean, Values.ebv(eval_node(right_ast, ctx)))]
        when :add, :sub, :mul, :div, :idiv, :mod
          Values.arithmetic(eval_node(left_ast, ctx),
                            eval_node(right_ast, ctx), ast.value)
        when :union, :intersect, :except
          eval_node_set_operator(ast.value, left_ast, right_ast, ctx)
        when :concat
          left = Values.as_string(eval_node(left_ast, ctx), "|| operand")
          right = Values.as_string(eval_node(right_ast, ctx), "|| operand")
          [Atomic.new(:string, left + right)]
        else
          raise XPath2.evaluation_error("XPST0003",
                                        "unknown operator #{ast.value}")
        end
      end

      def eval_node_set_operator(operator, left_ast, right_ast, ctx)
        left = eval_node(left_ast, ctx)
        right = eval_node(right_ast, ctx)
        unless left.all?(Moxml::Node) && right.all?(Moxml::Node)
          raise XPath2.evaluation_error(
            "XPTY0004", "operand of '#{operator}' must be a sequence of nodes"
          )
        end

        result = case operator
                 when :union
                   Values.dedup_nodes(left + right)
                 when :intersect
                   Values.dedup_nodes(left).select do |node|
                     right.any? { |other| Values.same_node?(node, other) }
                   end
                 when :except
                   Values.dedup_nodes(left).reject do |node|
                     right.any? { |other| Values.same_node?(node, other) }
                   end
                 end
        order_nodes(result)
      end

      def eval_comparison(ast, ctx)
        operator = ast.value
        left_ast, right_ast = ast.children

        if node_comparison?(operator)
          eval_node_comparison(operator, left_ast, right_ast, ctx)
        elsif value_comparison?(operator)
          Values.compare_sequences(eval_node(left_ast, ctx),
                                   eval_node(right_ast, ctx),
                                   value_operator(operator),
                                   value_comparison: true)
        else
          Values.compare_sequences(eval_node(left_ast, ctx),
                                   eval_node(right_ast, ctx),
                                   general_operator(operator))
        end
      end

      def node_comparison?(operator)
        %i[node_is node_before node_after].include?(operator)
      end

      def value_comparison?(operator)
        %i[value_eq value_ne value_lt value_le value_gt value_ge].include?(operator)
      end

      def value_operator(operator)
        operator.to_s.delete_prefix("value_").to_sym
      end

      def general_operator(operator)
        operator.to_s.delete_prefix("general_").to_sym
      end

      def eval_node_comparison(operator, left_ast, right_ast, ctx)
        left = node_operand(eval_node(left_ast, ctx))
        right = node_operand(eval_node(right_ast, ctx))
        return [] if left.nil? || right.nil?

        result = case operator
                 when :node_is then Values.same_node?(left, right)
                 when :node_before then Values.node_before?(left, right)
                 when :node_after then Values.node_before?(right, left)
                 end
        [Atomic.new(:boolean, result)]
      end

      def node_operand(sequence)
        return nil if sequence.empty?
        if sequence.size > 1 || !sequence.first.is_a?(Moxml::Node)
          raise XPath2.evaluation_error(
            "XPTY0004", "node comparison operands must be single nodes"
          )
        end

        sequence.first
      end

      def eval_range(ast, ctx)
        left = Values.single_item(eval_node(ast.children[0], ctx),
                                  "range operand")
        right = Values.single_item(eval_node(ast.children[1], ctx),
                                   "range operand")
        return [] if left.nil? || right.nil?

        left = Values.atomize_item(left)
        right = Values.atomize_item(right)
        unless left.type == :integer && right.type == :integer
          raise XPath2.evaluation_error(
            "XPTY0004", "'to' operands must be xs:integer values"
          )
        end
        return [] if left.value > right.value

        (left.value..right.value).map { |value| Atomic.new(:integer, value) }
      end

      # --- Paths -----------------------------------------------------

      def eval_path(ast, ctx)
        steps = ast.children
        if steps.size == 1
          step = steps.first
          case step.type
          when :root then return [root_node(ctx)]
          when :axis_step
            return order_nodes(eval_node(step, ctx))
          else return eval_node(step, ctx)
          end
        end

        first = steps.first
        current = case first.type
                  when :root then [root_node(ctx)]
                  else eval_node(first, ctx)
                  end

        rest = steps[1..]
        rest.each_with_index do |step, index|
          unless current.all?(Moxml::Node)
            raise XPath2.evaluation_error(
              "XPTY0019", "a path step requires a node sequence"
            )
          end

          ordered = order_nodes(current)
          results = []
          ordered.each_with_index do |node, position|
            step_ctx = ctx.with_item(node, position: position + 1,
                                           size: ordered.size)
            results.concat(eval_node(step, step_ctx))
          end

          if index == rest.size - 1
            nodes, non_nodes = results.partition { |item| item.is_a?(Moxml::Node) }
            if !nodes.empty? && !non_nodes.empty?
              raise XPath2.evaluation_error(
                "XPTY0018", "path step returns both nodes and atomic values"
              )
            end
            return nodes.empty? ? results : order_nodes(nodes)
          end

          unless results.all?(Moxml::Node)
            raise XPath2.evaluation_error(
              "XPTY0019", "an intermediate path step must return nodes"
            )
          end
          current = results
        end

        current
      end

      def root_node(ctx)
        item = require_context_item(ctx)
        unless item.is_a?(Moxml::Node)
          raise XPath2.evaluation_error(
            "XPTY0020", "the context item is not a node"
          )
        end

        Values.node_document(item)
      end

      def order_nodes(nodes)
        Values.document_order(Values.dedup_nodes(nodes))
      end

      # --- Axis steps ------------------------------------------------

      def eval_axis_step(ast, ctx)
        axis = ast.children[0]
        test = ast.children[1]
        predicates = ast.children[2..]
        node = require_context_item(ctx)
        unless node.is_a?(Moxml::Node)
          raise XPath2.evaluation_error(
            "XPTY0020", "the context item is not a node"
          )
        end

        candidates = axis_nodes(axis, node)
        matched = candidates.select { |candidate| node_test_match?(candidate, test, axis) }
        apply_predicates(matched, predicates, ctx)
      end

      def axis_nodes(axis, node)
        case axis
        when "child"
          node.is_a?(Moxml::Document) || node.is_a?(Moxml::Element) ? node.children.to_a : []
        when "self"
          [node]
        when "parent"
          if node.is_a?(Moxml::Document)
            []
          else
            node.parent ? [node.parent] : []
          end
        when "descendant"
          descendants_of(node)
        when "descendant-or-self"
          if node.is_a?(Moxml::Document) || node.is_a?(Moxml::Element)
            [node] + descendants_of(node)
          else
            [node]
          end
        when "ancestor"
          ancestors_of(node)
        when "ancestor-or-self"
          [node] + ancestors_of(node)
        when "attribute"
          node.is_a?(Moxml::Element) ? node.attributes.to_a : []
        when "namespace"
          node.is_a?(Moxml::Element) ? node.namespaces.to_a : []
        when "following-sibling"
          return [] if node.is_a?(Moxml::Attribute) ||
            node.is_a?(Moxml::Namespace) || node.is_a?(Moxml::Document)

          node.following_siblings.to_a
        when "preceding-sibling"
          return [] if node.is_a?(Moxml::Attribute) ||
            node.is_a?(Moxml::Namespace) || node.is_a?(Moxml::Document)

          node.preceding_siblings.to_a.reverse
        when "following"
          return [] if node.is_a?(Moxml::Attribute) ||
            node.is_a?(Moxml::Namespace)

          node.following_nodes.to_a
        when "preceding"
          return [] if node.is_a?(Moxml::Attribute) ||
            node.is_a?(Moxml::Namespace)

          node.preceding_nodes.to_a
        else
          raise XPath2.evaluation_error(
            "XPST0003", "unknown axis #{axis.inspect}"
          )
        end
      end

      def descendants_of(node)
        if node.is_a?(Moxml::Document)
          results = []
          node.children.each do |child|
            results << child
            results.concat(child.each_node.to_a) unless child.is_a?(Moxml::Document)
          end
          results
        elsif node.is_a?(Moxml::Element)
          node.each_node.to_a
        else
          []
        end
      end

      def ancestors_of(node)
        result = []
        return result if node.is_a?(Moxml::Document)

        current = node.parent
        while current
          result << current
          break if current.is_a?(Moxml::Document)

          current = current.parent
        end
        result
      end

      def principal_kind(axis)
        case axis
        when "attribute" then :attribute
        when "namespace" then :namespace
        else :element
        end
      end

      def node_test_match?(node, test, axis)
        case test.type
        when :name_test
          name_test_match?(node, test.value, axis)
        when :kind_test
          kind_test_match?(node, test.value)
        else
          false
        end
      end

      def principal_node?(node, principal)
        case principal
        when :element then node.is_a?(Moxml::Element)
        when :attribute then node.is_a?(Moxml::Attribute)
        when :namespace then node.is_a?(Moxml::Namespace)
        else false
        end
      end

      def name_test_match?(node, info, axis)
        prefix = info[:prefix]
        local = info[:local]
        principal = principal_kind(axis)
        return false unless principal_node?(node, principal)

        if principal == :namespace
          return true if prefix.nil? && local == "*"

          return node.prefix.to_s == local.to_s
        end

        return true if prefix.nil? && local == "*"
        return false unless local == "*" || Values.node_local_name(node) == local

        namespace_matches?(node, prefix, principal)
      end

      def namespace_matches?(node, prefix, principal)
        case prefix
        when nil
          Values.node_namespace_uri(node).nil?
        when "*"
          true
        else
          if @namespaces.key?(prefix)
            uri = @namespaces[prefix]
            if uri.to_s.empty?
              Values.node_namespace_uri(node).nil?
            else
              Values.node_namespace_uri(node) == uri
            end
          elsif prefix == "xmlns"
            if principal == :element
              namespace = node.namespace
              namespace && namespace.prefix.to_s.empty? &&
                !namespace.uri.to_s.empty?
            else
              false
            end
          elsif prefix == "xml"
            Values.node_namespace_uri(node) == XML_NAMESPACE
          else
            namespace = node.namespace
            namespace && namespace.prefix.to_s == prefix
          end
        end
      end

      def kind_test_match?(node, info)
        kind = info[:kind]
        case kind
        when "node"
          true
        when "text"
          node.is_a?(Moxml::Text) || node.is_a?(Moxml::Cdata)
        when "comment"
          node.is_a?(Moxml::Comment)
        when "processing-instruction"
          node.is_a?(Moxml::ProcessingInstruction) &&
            (info[:target].nil? || node.target == info[:target])
        when "element"
          node.is_a?(Moxml::Element) &&
            (info[:name].nil? || name_matches_hash?(node, info[:name], :element))
        when "attribute"
          node.is_a?(Moxml::Attribute) &&
            (info[:name].nil? || name_matches_hash?(node, info[:name], :attribute))
        when "document-node"
          node.is_a?(Moxml::Document) &&
            (info[:inner].nil? || inner_document_match?(node, info[:inner]))
        when "namespace-node"
          node.is_a?(Moxml::Namespace)
        else
          false
        end
      end

      def inner_document_match?(document, inner)
        root = document.root
        return false if root.nil?

        node_test_match?(root, inner, "child")
      end

      def name_matches_hash?(node, info, principal)
        name_test_match?(node, info, principal == :attribute ? "attribute" : "child")
      end

      def apply_predicates(items, predicates, ctx)
        predicates.reduce(items) do |current, predicate|
          expression = predicate.children[0]
          size = current.size
          current.each_with_index.filter_map do |item, index|
            position = index + 1
            predicate_ctx = ctx.with_item(item, position: position, size: size)
            result = eval_node(expression, predicate_ctx)
            item if predicate_true?(result, position)
          end
        end
      end

      def predicate_true?(result, position)
        if result.size == 1
          item = result.first
          if item.is_a?(Atomic) && item.numeric?
            return numeric_matches_position?(item, position)
          end
        end
        Values.ebv(result)
      end

      def numeric_matches_position?(atomic, position)
        value = atomic.value
        if %i[double float].include?(atomic.type)
          return false if value.nan?

          (value - position.to_f).zero?
        else
          value == position
        end
      end

      # --- Filter, lookup, dynamic call ------------------------------

      def eval_filter(ast, ctx)
        base = eval_node(ast.children[0], ctx)
        predicate = ast.children[1]

        if base.size == 1 && base.first.is_a?(ArrayValue)
          return array_subscript(base.first, predicate, ctx)
        end

        apply_predicates(base, [predicate], ctx)
      end

      def array_subscript(array, predicate, ctx)
        expression = predicate.children[0]
        predicate_ctx = ctx.with_item(array, position: 1, size: 1)
        result = eval_node(expression, predicate_ctx)

        if result.size == 1 && result.first.is_a?(Atomic) &&
            result.first.numeric?
          position = integer_subscript(result.first)
          return [] if position.nil?

          member = array.raw_member(position)
          return member.nil? ? [] : member
        end

        Values.ebv(result) ? [array] : []
      end

      def integer_subscript(atomic)
        value = atomic.value
        if %i[double float].include?(atomic.type)
          return nil if value.nan? || value.infinite?
        elsif value.denominator != 1
          return nil
        end

        truncated = value.truncate
        (value - truncated).zero? ? truncated : nil
      end

      def eval_lookup(ast, ctx)
        base = eval_node(ast.children[0], ctx)
        key_info = ast.value
        results = []

        base.each do |item|
          case item
          when Map
            results.concat(lookup_map(item, key_info, ctx))
          when ArrayValue
            results.concat(lookup_array(item, key_info, ctx))
          else
            raise XPath2.evaluation_error(
              "XPTY0004",
              "lookup requires a map or array, got #{item.class}",
            )
          end
        end
        results
      end

      def lookup_map(map, key_info, ctx)
        case key_info[:kind]
        when :star
          map.raw_entries.flat_map { |_key, value| value }
        when :name
          map.raw_lookup(Atomic.new(:string, key_info[:value])) || []
        when :integer
          map.raw_lookup(Atomic.new(:integer, key_info[:value])) || []
        when :expr
          keys = eval_node(key_info[:expr], ctx)
          keys.flat_map do |key|
            atomic = map_lookup_atomic(key)
            map.raw_lookup(atomic) || []
          end
        end
      end

      def lookup_array(array, key_info, ctx)
        case key_info[:kind]
        when :star
          array.raw_members.flat_map { |member| member }
        when :integer
          array.raw_member(key_info[:value]) || []
        when :expr
          keys = eval_node(key_info[:expr], ctx)
          keys.flat_map do |key|
            atomic = Values.atomize_item(key)
            position = integer_subscript(atomic)
            if position.nil?
              raise XPath2.evaluation_error(
                "XPTY0004", "array lookup key must be an integer"
              )
            end
            array.raw_member(position) || []
          end
        else
          raise XPath2.evaluation_error(
            "XPTY0004", "array lookup keys must be integers"
          )
        end
      end

      def map_lookup_atomic(item)
        atomic = Values.atomize_item(item)
        atomic.type == :untypedAtomic ? Atomic.cast(atomic, :string) : atomic
      end

      def eval_dynamic_call(ast, ctx)
        target = eval_node(ast.children[0], ctx)
        unless target.size == 1
          raise XPath2.evaluation_error(
            "XPTY0004", "dynamic function call target must be a single item"
          )
        end

        target_item = target.first
        arguments = ast.children[1..].map { |arg| eval_node(arg, ctx) }
        case target_item
        when Function
          invoke_function(target_item, arguments, ctx)
        when ArrayValue
          dynamic_array_call(target_item, arguments)
        when Map
          dynamic_map_call(target_item, arguments)
        else
          raise XPath2.evaluation_error(
            "XPTY0004",
            "cannot call #{target_item.class} as a function",
          )
        end
      end

      def dynamic_array_call(array, arguments)
        unless arguments.size == 1
          raise XPath2.evaluation_error(
            "XPTY0004", "array call expects one position argument"
          )
        end

        atomic = Values.single_item(arguments.first, "array position")
        return [] if atomic.nil?

        position = integer_subscript(Values.atomize_item(atomic))
        if position.nil?
          raise XPath2.evaluation_error("XPTY0004",
                                        "array position must be an integer")
        end

        array.raw_member(position) || []
      end

      def dynamic_map_call(map, arguments)
        unless arguments.size == 1
          raise XPath2.evaluation_error(
            "XPTY0004", "map call expects one key argument"
          )
        end

        atomic = Values.single_item(arguments.first, "map key")
        return [] if atomic.nil?

        map.raw_lookup(map_lookup_atomic(atomic)) || []
      end

      # --- Conditions, FLWOR, quantified -----------------------------

      def eval_if(ast, ctx)
        condition, then_expr, else_expr = ast.children
        if Values.ebv(eval_node(condition, ctx))
          eval_node(then_expr, ctx)
        else
          eval_node(else_expr, ctx)
        end
      end

      def eval_flwor(ast, ctx)
        clauses = ast.value
        body = ast.children[0]
        results = []
        eval_clauses(clauses, 0, ctx.variables, ctx) do |variables|
          results.concat(eval_node(body, ctx.with_variables(variables)))
        end
        results
      end

      def eval_clauses(clauses, index, variables, ctx, &block)
        return yield(variables) if index >= clauses.size

        kind, bindings = clauses[index]
        case kind
        when :for
          eval_for_bindings(bindings, 0, variables, ctx) do |vars|
            eval_clauses(clauses, index + 1, vars, ctx, &block)
          end
        when :let
          vars = eval_let_bindings(bindings, 0, variables, ctx)
          eval_clauses(clauses, index + 1, vars, ctx, &block)
        end
      end

      def eval_for_bindings(bindings, index, variables, ctx, &block)
        if index >= bindings.size
          return yield(variables)
        end

        binding = bindings[index]
        sequence = eval_node(binding[:expr], ctx.with_variables(variables))
        sequence.each_with_index do |item, position|
          vars = variables.merge(binding[:name] => [item])
          if binding[:position]
            vars = vars.merge(binding[:position] =>
              [Atomic.new(:integer, position + 1)])
          end
          eval_for_bindings(bindings, index + 1, vars, ctx, &block)
        end
      end

      def eval_let_bindings(bindings, index, variables, ctx)
        return variables if index >= bindings.size

        binding = bindings[index]
        sequence = eval_node(binding[:expr], ctx.with_variables(variables))
        eval_let_bindings(bindings, index + 1,
                          variables.merge(binding[:name] => sequence), ctx)
      end

      def eval_quantified(ast, ctx)
        info = ast.value
        bindings = info[:bindings]
        body = ast.children[0]
        kind = info[:kind]

        result = eval_quantified_bindings(bindings, 0, ctx.variables, ctx,
                                          kind, body)
        [Atomic.new(:boolean, result)]
      end

      def eval_quantified_bindings(bindings, index, variables, ctx, kind,
                                   body)
        root_ctx = ctx
        if index >= bindings.size
          body_ctx = root_ctx.with_variables(variables)
          return Values.ebv(eval_node(body, body_ctx))
        end

        binding = bindings[index]
        sequence = eval_node(binding[:expr],
                             root_ctx.with_variables(variables))
        sequence.each_with_index do |item, position|
          vars = variables.merge(binding[:name] => [item])
          if binding[:position]
            vars = vars.merge(binding[:position] =>
              [Atomic.new(:integer, position + 1)])
          end
          matched = eval_quantified_bindings(bindings, index + 1, vars, ctx,
                                             kind, body)
          return true if kind == :some && matched
          return false if kind == :every && !matched
        end
        kind == :every
      end

      # --- Sequence types, casts -------------------------------------

      def eval_instance_of(ast, ctx)
        sequence = eval_node(ast.children[0], ctx)
        type = ast.value
        [Atomic.new(:boolean,
                    matches_sequence_type?(sequence, type, ctx))]
      end

      def eval_treat(ast, ctx)
        sequence = eval_node(ast.children[0], ctx)
        type = ast.value
        unless matches_sequence_type?(sequence, type, ctx)
          raise XPath2.evaluation_error(
            "XPDY0050",
            "value does not match the required sequence type",
          )
        end
        sequence
      end

      def eval_cast(ast, ctx)
        sequence = eval_node(ast.children[0], ctx)
        cast_sequence(sequence, ast.value)
      end

      def eval_castable(ast, ctx)
        sequence = eval_node(ast.children[0], ctx)
        cast_sequence(sequence, ast.value)
        [Atomic.new(:boolean, true)]
      rescue Moxml::XPath::Error
        [Atomic.new(:boolean, false)]
      end

      def cast_sequence(sequence, single_type)
        info = single_type.value
        target = resolve_atomic_type(info[:name], info[:name])
        if sequence.empty?
          return [] if info[:allow_empty]

          raise XPath2.evaluation_error(
            "XPTY0004",
            "empty sequence cannot be cast to xs:#{target}",
          )
        end
        if sequence.size > 1
          raise XPath2.evaluation_error(
            "XPTY0004",
            "cast as xs:#{target} requires a single-item operand",
          )
        end

        atomic = Values.atomize_item(sequence.first)
        [Atomic.cast(atomic, target, implicit_timezone: @implicit_timezone)]
      end

      def resolve_atomic_type(name, original)
        if name.include?(":")
          prefix, local = name.split(":", 2)
          prefix_uri = @namespaces[prefix]
          if %w[xs xsd].include?(prefix) || prefix_uri == Atomic::XSD_NAMESPACE
            type = Atomic::XSD_TYPE_NAMES[local]
            return :anyAtomicType if type.nil? && local == "anyAtomicType"
            return type if type
          end
        else
          type = Atomic::XSD_TYPE_NAMES[name]
          return :anyAtomicType if type.nil? && name == "anyAtomicType"
          return type if type
        end

        raise XPath2.evaluation_error(
          "XPST0051", "unknown atomic type #{original.inspect}"
        )
      end

      def matches_sequence_type?(sequence, type_node, ctx)
        occurrence = type_node.value
        item_type = type_node.children[0]
        return true if sequence.empty? && item_type.value.is_a?(Hash) &&
          item_type.value[:kind] == :empty && occurrence.nil?
        return false if item_type.value.is_a?(Hash) &&
          item_type.value[:kind] == :empty

        case occurrence
        when nil
          return false unless sequence.size == 1
        when "?"
          return false if sequence.size > 1
        when "+"
          return false if sequence.empty?
        when "*"
          # any size
        end

        sequence.all? { |item| matches_item_type?(item, item_type, ctx) }
      end

      def matches_item_type?(item, item_type, ctx)
        case item_type.type
        when :kind_test
          item.is_a?(Moxml::Node) && kind_test_match?(item, item_type.value)
        when :atomic_type
          return false unless item.is_a?(Atomic)

          target = resolve_atomic_type(item_type.value, item_type.value)
          atomic_type_matches?(item, target)
        when :item_type
          info = item_type.value
          case info[:kind]
          when :item then true
          when :function
            item.is_a?(Function) || item.is_a?(Map) || item.is_a?(ArrayValue)
          when :map
            item.is_a?(Map) && matches_map_type?(item, info, ctx)
          when :array
            item.is_a?(ArrayValue) && matches_array_type?(item, info, ctx)
          else false
          end
        else
          false
        end
      end

      def atomic_type_matches?(atomic, target)
        return true if target == :anyAtomicType
        return %i[integer decimal].include?(atomic.type) if target == :decimal

        atomic.type == target
      end

      def matches_map_type?(map, info, ctx)
        return true if info[:key_type].nil?

        map.raw_entries.all? do |key, value|
          matches_sequence_type?([key], info[:key_type], ctx) &&
            matches_sequence_type?(value, info[:value_type], ctx)
        end
      end

      def matches_array_type?(array, info, ctx)
        return true if info[:member_type].nil?

        array.raw_members.all? do |member|
          matches_sequence_type?(member, info[:member_type], ctx)
        end
      end

      # --- Constructors, inline functions, simple map -----------------

      def eval_map_constructor(ast, ctx)
        entries = []
        ast.children.each do |entry|
          key_sequence = eval_node(entry.children[0], ctx)
          atomic = map_key_from(key_sequence)
          if entries.any? { |existing, _value| Atomic.same_value?(existing, atomic) }
            raise XPath2.evaluation_error(
              "XQDY0137", "duplicate key in map constructor: #{atomic.to_s.inspect}"
            )
          end
          value_sequence = eval_node(entry.children[1], ctx)
          entries << [atomic, value_sequence]
        end
        Map.new(entries)
      end

      def map_key_from(sequence)
        unless sequence.size == 1
          raise XPath2.evaluation_error(
            "XPTY0004", "map key must be a single atomic value"
          )
        end

        atomic = Values.atomize_item(sequence.first)
        atomic.type == :untypedAtomic ? Atomic.cast(atomic, :string) : atomic
      end

      def eval_array_constructor(ast, ctx)
        sequence = eval_node(ast.children[0], ctx)
        ArrayValue.new(sequence.zip)
      end

      def eval_square_array(ast, ctx)
        members = ast.children.map { |entry| eval_node(entry, ctx) }
        ArrayValue.new(members)
      end

      def eval_inline_function(ast, ctx)
        info = ast.value
        params = info[:params].map { |param| param[:name] }
        Function.new(
          params: params,
          body: ast.children[0],
          closure: ctx.variables,
          engine: self,
          return_type: info[:return_type],
          parameter_types: info[:params].map { |param| { type: param[:type] } },
        )
      end

      def eval_simple_map(ast, ctx)
        input = eval_node(ast.children[0], ctx)
        right = ast.children[1]
        results = []
        size = input.size
        input.each_with_index do |item, index|
          item_ctx = ctx.with_item(item, position: index + 1, size: size)
          results.concat(eval_node(right, item_ctx))
        end
        results
      end

      # Invoked by Functions for map:for-each/array:for-each and inline
      # function calls.
      def invoke_function(function, arguments, call_ctx)
        if arguments.size != function.arity
          raise XPath2.evaluation_error(
            "XPTY0004",
            "function expects #{function.arity} argument(s), " \
            "got #{arguments.size}",
          )
        end

        variables = function.raw_closure.dup
        param_types = function.parameter_types
        arguments.each_with_index do |argument, index|
          param_name = function.params[index]
          type = param_types[index] && param_types[index][:type]
          variables[param_name] = convert_argument(argument, type, call_ctx)
        end

        body_ctx = EvalContext.new(item: nil, position: nil, size: nil,
                                   variables: variables, interpreter: self)
        result = eval_node(function.raw_body, body_ctx)
        check_return_type(result, function.return_type, call_ctx)
      end

      def convert_argument(sequence, type_node, ctx)
        return sequence if type_node.nil?
        return sequence if matches_sequence_type?(sequence, type_node, ctx)

        # Function conversion rules: untypedAtomic casts to the expected
        # atomic type; otherwise a type error.
        item_type = type_node.children[0]
        if item_type.type == :atomic_type
          target = resolve_atomic_type(item_type.value, item_type.value)
          converted = sequence.map do |item|
            atomic = Values.atomize_item(item)
            atomic.type == :untypedAtomic ? Atomic.cast(atomic, target) : atomic
          end
          return converted if matches_sequence_type?(converted, type_node, ctx)
        end

        raise XPath2.evaluation_error(
          "XPTY0004", "function argument does not match declared type"
        )
      end

      def check_return_type(sequence, type_node, ctx)
        return sequence if type_node.nil?
        return sequence if matches_sequence_type?(sequence, type_node, ctx)

        item_type = type_node.children[0]
        if item_type.type == :atomic_type
          target = resolve_atomic_type(item_type.value, item_type.value)
          converted = sequence.map do |item|
            atomic = Values.atomize_item(item)
            atomic.type == :untypedAtomic ? Atomic.cast(atomic, target) : atomic
          end
          if matches_sequence_type?(converted, type_node, ctx)
            return converted
          end
        end

        raise XPath2.evaluation_error(
          "XPTY0004", "function result does not match declared return type"
        )
      end

      # --- Function calls --------------------------------------------

      def eval_function_call(ast, ctx)
        name = ast.value
        arguments = ast.children.map { |arg| eval_node(arg, ctx) }
        Functions.call(name, arguments, ctx)
      end

      # --- Time ------------------------------------------------------

      def timezone_offset(datetime)
        zone = datetime.zone
        return "+00:00" if zone.nil?

        zone
      end
    end
  end
end
