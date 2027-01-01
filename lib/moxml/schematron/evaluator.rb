# frozen_string_literal: true

module Moxml
  module Schematron
    # Evaluates a compiled Schematron schema against a Moxml document.
    #
    # Rules are matched in document order with first-rule-wins semantics
    # per pattern; assertions evaluate through the XPath 2.0/3.1 reference
    # engine. `document()` / `doc()` resolve local files relative to the
    # schema's base URI (or a caller-provided resolver); network URI
    # resolution is refused by default.
    class Evaluator
      XPATH_NS = {
        "fn" => XPATH_FUNCTIONS_NS,
        "xs" => XML_SCHEMA_NS,
      }.freeze
      QUOTE_CHARS = ["'", '"'].freeze
      OPEN_BRACKETS = ["(", "["].freeze
      CLOSE_BRACKETS = [")", "]"].freeze

      attr_reader :compiled, :context, :base_uri, :resolver

      def initialize(compiled, context:, resolver: nil)
        @compiled = compiled
        @context = context
        @base_uri = compiled.base_uri
        @resolver = resolver
        @version = compiled.xpath_version
        @namespaces = XPATH_NS.merge(compiled.namespaces)
        @documents = {}
      end

      # Returns every finding (failed asserts and successful reports)
      # produced for +document+.
      def validate(document, phase: nil)
        patterns, phase_vars = active_phase(phase)
        globals = evaluate_globals(document, phase_vars)
        findings = []

        variables = globals.dup
        patterns.each do |pattern|
          outer = variables
          variables = outer.dup
          pattern.lets.each do |let|
            variables[let.name] = evaluate_let(let, document, variables)
          end

          claimed = {}.compare_by_identity
          pattern.rules.each do |rule|
            next if rule.abstract

            candidates(rule.context, document, variables).each do |node|
              native = node.native
              next if claimed.key?(native)

              claimed[native] = true
              findings.concat(evaluate_rule(rule, pattern, node, variables))
            end
          end

          # New pattern variables are visible to later patterns; a name
          # that shadows an outer variable only shadows it inside this
          # pattern.
          pattern.lets.each do |let|
            outer[let.name] = variables[let.name] unless outer.key?(let.name)
          end
        end

        findings
      end

      # Returns only failed-assert findings (the ones that make a document
      # invalid).
      def errors(document, phase: nil)
        validate(document, phase: phase).select do |finding|
          finding.kind == :failed_assert
        end
      end

      private

      def active_phase(requested)
        phase = requested
        phase = compiled.default_phase if phase.nil? || phase == "#DEFAULT"

        return [compiled.patterns, []] if phase.nil? || phase == "#ALL"

        unless compiled.phases.key?(phase)
          raise CompileError, "unknown Schematron phase #{phase.inspect}"
        end

        active_ids = compiled.phases.fetch(phase)
        selected = compiled.patterns.select do |pattern|
          active_ids.include?(pattern.id)
        end
        [selected, compiled.phase_lets.fetch(phase, [])]
      end

      def evaluate_globals(document, phase_lets)
        variables = {}
        compiled.global_lets.each do |let|
          variables[let.name] = evaluate_let(let, document, variables)
        end
        phase_lets.each do |let|
          variables[let.name] = evaluate_let(let, document, variables)
        end
        variables
      end

      def evaluate_rule(rule, pattern, node, outer_variables)
        variables = outer_variables.dup
        rule.lets.each do |let|
          variables[let.name] = evaluate_let(let, node, variables)
        end

        findings = []
        rule.assertions.each do |assertion|
          result = evaluate(node, assertion.test, variables)
          passed = XPath2::Values.ebv(result)
          fired = if assertion.kind == :failed_assert
                    !passed
                  else
                    passed
                  end
          next unless fired

          findings << build_finding(assertion, rule, pattern, node, variables)
        end
        findings
      end

      def build_finding(assertion, rule, pattern, node, variables)
        path, line, column = location(node)
        Finding.new(
          kind: assertion.kind,
          id: assertion.id,
          role: assertion.role || rule.role || pattern.role,
          flag: assertion.flag || rule.flag,
          test: assertion.test,
          message: render_message(assertion, node, variables),
          pattern: pattern.id,
          rule: rule.id || rule.context,
          path: path,
          line: line,
          column: column,
        )
      end

      def evaluate_let(let, node, variables)
        evaluate(node, let.value, variables)
      end

      def candidates(context_pattern, document, variables)
        nodes = []
        split_union(context_pattern).each do |alternative|
          expression = selection_expression(alternative.strip)
          next if expression.empty?

          result = evaluate(document, expression, variables)
          result.each do |item|
            nodes << item if item.is_a?(Moxml::Node)
          end
        end
        return nodes if nodes.empty?

        # Deduplicate by native identity and order in document order.
        seen = {}.compare_by_identity
        unique = []
        nodes.each do |node|
          native = node.native
          next if seen.key?(native)

          seen[native] = true
          unique << node
        end
        XPath2::Values.document_order(unique)
      end

      def selection_expression(alternative)
        return alternative if alternative == "/"
        return alternative if alternative.start_with?("/")
        return alternative if alternative.start_with?("(")

        "//#{alternative}"
      end

      def split_union(pattern)
        parts = []
        current = +""
        depth = 0
        quote = nil
        index = 0
        while index < pattern.length
          char = pattern[index]
          if quote
            current << char
            if char == quote
              if index + 1 < pattern.length && pattern[index + 1] == quote
                current << pattern[index + 1]
                index += 2
                next
              end
              quote = nil
            end
          elsif QUOTE_CHARS.include?(char)
            quote = char
            current << char
          elsif OPEN_BRACKETS.include?(char)
            depth += 1
            current << char
          elsif CLOSE_BRACKETS.include?(char)
            depth -= 1 if depth.positive?
            current << char
          elsif char == "|" && depth.zero?
            parts << current
            current = +""
          else
            current << char
          end
          index += 1
        end
        parts << current
        parts.reject(&:empty?)
      end

      def evaluate(node, expression, variables)
        ast = XPath2::Parser.parse_with_cache(expression, version: @version)
        interpreter = XPath2::Interpreter.new(
          version: @version,
          namespaces: @namespaces,
          variables: variables,
          function_resolver: extension_resolver,
          base_uri: @base_uri,
        )
        interpreter.evaluate(ast, node, variables: variables)
      end

      def extension_resolver
        lambda do |name, args, ctx|
          function = lookup_function(name)
          next call_user_function(function, args, ctx) if function

          prefix, local = name.include?(":") ? name.split(":", 2) : [nil, name]
          next nil if prefix && !%w[fn xsl].include?(prefix)

          case local
          when "document", "doc" then load_document_function(args, ctx)
          when "doc-available" then doc_available_function(args)
          when "unparsed-text" then unparsed_text_function(args)
          end
        end
      end

      def lookup_function(name)
        prefix, local = name.include?(":") ? name.split(":", 2) : [nil, name]
        uri = prefix ? @namespaces[prefix] : nil
        key = uri ? "{#{uri}}#{local}" : local
        compiled.functions[key]
      end

      def call_user_function(function, args, ctx)
        variables = ctx.variables.dup
        function.params.each_with_index do |param, index|
          variables[param.name] = coerce_argument(param, args[index] || [])
        end
        result = []
        function.instructions.each do |instruction|
          expression = instruction.select
          if expression.nil? || expression.empty?
            raise CompileError,
                  "xsl:function instruction xsl:#{instruction.kind} is missing @select"
          end
          case instruction.kind
          when :variable
            variables[instruction.name] = evaluate(ctx.item, expression, variables)
          when :sequence
            result.concat(evaluate(ctx.item, expression, variables))
          end
        end
        result
      end

      def coerce_argument(param, sequence)
        case param.as_type.to_s.strip
        when "xs:string"
          [XPath2::Atomic.new(:string, sequence_string_value(sequence))]
        when "xs:boolean"
          [XPath2::Atomic.new(:boolean, XPath2::Values.ebv(sequence))]
        else
          sequence
        end
      end

      def sequence_string_value(sequence)
        return "" if sequence.empty?
        return XPath2::Values.string_value(sequence.first) if sequence.length == 1

        sequence.map { |item| XPath2::Values.string_value(item) }.join(" ")
      end

      def load_document_function(args, _ctx)
        arity = args.length
        unless [1, 2].include?(arity)
          raise XPath2.function_error("document", "document() expects one or two arguments")
        end

        args[0].flat_map do |item|
          uri = XPath2::Values.string_value(item).to_s
          [load_document(uri)]
        end
      end

      def doc_available_function(args)
        unless args.length == 1
          raise XPath2.function_error("doc-available", "doc-available() expects one argument")
        end

        uri = XPath2::Values.string_value(args[0].first).to_s
        available = begin
          !load_document(uri).nil?
        rescue Moxml::Error
          false
        end
        [XPath2::Atomic.new(:boolean, available)]
      end

      def unparsed_text_function(args)
        unless [1, 2].include?(args.length)
          raise XPath2.function_error("unparsed-text", "unparsed-text() expects one or two arguments")
        end

        uri = XPath2::Values.string_value(args[0].first).to_s
        path = resolve_path(uri)
        unless path && File.file?(path)
          raise XPath2.evaluation_error("FOUT1170", "unparsed-text cannot resolve #{uri.inspect}")
        end

        [XPath2::Atomic.new(:string, File.read(path))]
      end

      def load_document(uri)
        if uri.empty?
          return compiled.source_document
        end

        resolved = resolve_path(uri)
        return @documents[resolved] if @documents.key?(resolved)

        content = read_resource(uri, resolved)
        document = context.parse(content.to_s)
        @documents[resolved || uri] = document
      end

      def read_resource(uri, resolved_path)
        if resolver
          content = resolver.call(uri, base_uri)
          if content.nil?
            raise XPath2.evaluation_error("FOUT1170", "cannot resolve document #{uri.inspect}")
          end

          return content.to_s
        end

        if uri.match?(Moxml::RactorLocal.regexp(/\A[a-z][a-z0-9+.-]*:\/\//i)) &&
            !uri.start_with?("file://")
          raise XPath2.evaluation_error(
            "FOUT1170",
            "network document() is disabled (refusing #{uri.inspect}); provide a resolver",
          )
        end

        if resolved_path && File.file?(resolved_path)
          return File.read(resolved_path)
        end

        raise XPath2.evaluation_error("FOUT1170", "document not found: #{uri.inspect}")
      end

      def resolve_path(uri)
        clean = uri.to_s.delete_prefix("file://")
        if clean.start_with?("/")
          File.expand_path(clean)
        elsif base_uri && !base_uri.empty?
          base = base_uri.to_s.delete_prefix("file://")
          dir = File.directory?(base) ? base : File.dirname(base)
          File.expand_path(clean, dir)
        else
          File.expand_path(clean, Dir.pwd)
        end
      end

      def render_message(assertion, node, variables)
        assertion.message.map do |kind, value|
          case kind
          when :text
            value.to_s
          when :value_of
            sequence = evaluate(node, value, variables)
            sequence.map { |item| XPath2::Values.string_value(item) }.join(" ")
          when :name
            node_name(node, value, variables)
          else
            ""
          end
        end.join
      end

      def node_name(node, select, variables)
        target = node
        if select && !select.empty?
          sequence = evaluate(node, select, variables)
          target = sequence.find { |item| item.is_a?(Moxml::Node) }
        end
        return "" if target.nil?
        return "#document" if target.is_a?(Moxml::Document)

        if target.is_a?(Moxml::Element) || target.is_a?(Moxml::Attribute)
          target.expanded_name
        else
          target.name.to_s
        end
      rescue StandardError
        ""
      end

      def location(node)
        path = if node.is_a?(Moxml::Document)
                 "/"
               else
                 node.path
               end
        line = node.is_a?(Moxml::Document) ? 1 : node.line_number
        column = nil
        unless node.is_a?(Moxml::Document)
          position = node.source_position
          if position.is_a?(Hash) && position[:col_start]
            column = position[:col_start].to_i + 1
          end
        end
        [path, line, column]
      rescue StandardError
        [if node.is_a?(Moxml::Document)
           "/"
         else
           begin
             node.path
           rescue StandardError
             "/"
           end
         end, nil, nil]
      end
    end
  end
end
