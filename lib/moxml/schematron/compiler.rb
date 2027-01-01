# frozen_string_literal: true

module Moxml
  module Schematron
    # Compiles a Schematron XML document into the immutable pattern /
    # rule / assertion structure consumed by {Evaluator}.
    #
    # Supported vocabulary: sch:schema (any prefix bound to the
    # Schematron namespace), queryBinding (xslt/xslt1/xpath/xpath1,
    # xslt2/xpath2, xslt3/xpath3), defaultPhase, sch:ns, sch:phase with
    # sch:active and phase lets, sch:pattern, sch:rule (context, flag),
    # sch:extends (local rule id and href), sch:include (local files or
    # a caller-provided resolver), sch:let (value form), sch:assert,
    # sch:report and message content (sch:value-of, sch:name, inline
    # markup).
    class Compiler
      XML_PREFIXES = %w[xml xmlns].freeze

      XPathVersion = Struct.new(:version, :binding, keyword_init: true)

      Compiled = Struct.new(
        :query_binding, :xpath_version, :namespaces, :phases,
        :phase_lets, :default_phase, :global_lets, :patterns,
        :functions, :base_uri, :source_document,
        keyword_init: true
      )

      Pattern = Struct.new(
        :id, :role, :lets, :rules, :documents, :order, keyword_init: true
      )

      Rule = Struct.new(
        :id, :context, :flag, :role, :abstract, :lets, :assertions,
        :order, keyword_init: true
      )

      Assertion = Struct.new(
        :kind, :id, :role, :flag, :test, :message, :order, keyword_init: true
      )

      LetDef = Struct.new(:name, :value, keyword_init: true)

      FunctionDef = Struct.new(:name, :as_type, :params, :instructions, keyword_init: true)
      FunctionParam = Struct.new(:name, :as_type, keyword_init: true)
      FunctionInstruction = Struct.new(:kind, :name, :select, :as_type, keyword_init: true) # rubocop:disable Lint/StructNewOverride -- the XSLT instruction's select attribute

      XSLT_NS = "http://www.w3.org/1999/XSL/Transform"

      SUPPORTED_BINDINGS = {
        "" => 2.0,
        "xslt" => 2.0,
        "xslt1" => 2.0,
        "xpath" => 2.0,
        "xpath1" => 2.0,
        "xslt2" => 2.0,
        "xpath2" => 2.0,
        "xslt3" => 3.0,
        "xpath3" => 3.0,
      }.freeze

      attr_reader :context, :base_uri, :resolver

      def initialize(context:, base_uri: nil, resolver: nil)
        @context = context
        @base_uri = base_uri
        @resolver = resolver
        @document_cache = {}
        @node_base = {}.compare_by_identity
      end

      def compile(document)
        root = schema_root(document)
        binding = (root["queryBinding"] || "").to_s.strip.downcase
        version = SUPPORTED_BINDINGS[binding]
        unless version
          raise CompileError,
                "unsupported Schematron queryBinding #{binding.inspect}: " \
                "supported bindings are xslt/xslt1/xpath/xpath1, " \
                "xslt2/xpath2 and xslt3/xpath3"
        end

        schema_base = base_uri || document_base_uri(document)
        @node_base[root] = schema_base if schema_base
        namespaces, ns_lets = collect_schema_namespaces(root, schema_base)
        global_lets = ns_lets
        phases = {}
        phase_lets = {}
        raw_patterns = []
        functions = {}

        root_children = expanded_children(root, schema_base)
        root_children.each do |child|
          next unless schematron_element?(child)

          case child.name
          when "ns"
            # handled by collect_schema_namespaces
          when "let"
            global_lets << parse_let(child)
          when "phase"
            id = child["id"]
            raise CompileError, "Schematron phase is missing @id" if id.nil? || id.empty?

            active = []
            lets = []
            expanded_children(child, node_base(child, schema_base)).each do |node|
              next unless schematron_element?(node)

              case node.name
              when "active"
                pattern_id = node["pattern"]
                active << pattern_id if pattern_id
              when "let"
                lets << parse_let(node)
              end
            end
            phases[id] = active
            phase_lets[id] = lets
          when "pattern"
            raw_patterns << child
          end
        end

        collect_functions(root_children, namespaces, functions)

        patterns = parse_patterns(raw_patterns, schema_base)
        unless patterns.all? { |p| p.rules.any? || p.id }
          # Empty patterns are legal; no action needed.
        end

        Compiled.new(
          query_binding: binding.empty? ? "xslt" : binding,
          xpath_version: version,
          namespaces: namespaces,
          phases: phases,
          phase_lets: phase_lets,
          default_phase: root["defaultPhase"],
          global_lets: global_lets,
          patterns: patterns,
          functions: functions,
          base_uri: schema_base,
          source_document: document,
        )
      end

      private

      # XSLT extension functions declared by the schema (<xsl:function>).
      def collect_functions(root_children, namespaces, functions)
        root_children.each do |child|
          next unless child.is_a?(Moxml::Element)
          next unless child.namespace_uri == XSLT_NS && child.name == "function"

          function = parse_function(child, namespaces)
          functions[function.name] = function
        end
      end

      def schema_root(document)
        root = document.respond_to?(:root) ? document.root : nil
        unless root.is_a?(Moxml::Element) &&
            root.name == "schema" &&
            root.namespace_uri == SCHEMATRON_NS
          raise CompileError,
                "Schematron root must be <schema xmlns=\"#{SCHEMATRON_NS}\">"
        end
        root
      end

      def document_base_uri(document)
        if document.respond_to?(:base_uri) && document.base_uri
          document.base_uri.to_s
        end
      rescue StandardError
        nil
      end

      def collect_schema_namespaces(root, base)
        namespaces = {}
        root.namespaces.each do |ns|
          prefix = ns.prefix
          next if prefix.nil? || prefix.empty?
          next if XML_PREFIXES.include?(prefix)

          namespaces[prefix] = ns.uri.to_s
        end
        namespaces["xml"] = "http://www.w3.org/XML/1998/namespace"
        namespaces["xs"] ||= XML_SCHEMA_NS
        namespaces["xsd"] ||= XML_SCHEMA_NS if namespaces.key?("xsd")

        lets = []
        expanded_children(root, base).each do |child|
          next unless schematron_element?(child) && child.name == "ns"

          prefix = child["prefix"]
          uri = child["uri"]
          if prefix.nil? || prefix.empty? || uri.nil?
            raise CompileError, "Schematron <ns> requires prefix and uri"
          end

          namespaces[prefix] = uri
        end
        [namespaces, lets]
      end

      def parse_patterns(raw_patterns, schema_base)
        raw_patterns.each_with_index.filter_map do |pattern_el, index|
          base = node_base(pattern_el, schema_base)
          if pattern_el["abstract"] == "true" || pattern_el["is-abstract"] == "true"
            next
          end
          if pattern_el["is-a"]
            raise CompileError,
                  "abstract Schematron patterns (is-a=#{pattern_el['is-a'].inspect}) " \
                  "are not supported; preprocess the schema before compiling"
          end

          pattern_id = pattern_el["id"]
          pattern_role = pattern_el["role"]
          documents = pattern_el["documents"]
          lets = []
          raw_rules = []
          expanded_children(pattern_el, base).each do |child|
            next unless schematron_element?(child)

            case child.name
            when "let"
              lets << parse_let(child)
            when "rule"
              raw_rules << child
            end
          end

          abstract_rules = {}
          raw_rules.each do |rule_el|
            id = rule_el["id"]
            next if id.nil? || id.empty?

            abstract_rules[id] = rule_el
          end

          rules = raw_rules.each_with_index.filter_map do |rule_el, rule_index|
            unless rule_el["abstract"] == "true"
              parse_rule(rule_el, abstract_rules, base, rule_index)
            end
          end

          Pattern.new(
            id: pattern_id,
            role: pattern_role,
            lets: lets,
            rules: rules,
            documents: documents,
            order: index,
          )
        end
      end

      def parse_rule(rule_el, abstract_rules, base, order, stack = [])
        context = rule_el["context"]
        if context.nil? || context.strip.empty?
          raise CompileError, "Schematron rule is missing @context"
        end

        lets = []
        assertions = []
        flag = rule_el["flag"]
        role = rule_el["role"]
        seen_assertions = 0

        children = expanded_rule_children(rule_el, abstract_rules, base, stack)
        children.each do |child|
          next unless schematron_element?(child)

          case child.name
          when "let"
            lets << parse_let(child)
          when "assert", "report"
            assertions << parse_assertion(child, flag, seen_assertions)
            seen_assertions += 1
          end
        end

        Rule.new(
          id: rule_el["id"],
          context: context.strip,
          flag: flag,
          role: role,
          abstract: rule_el["abstract"] == "true",
          lets: lets,
          assertions: assertions,
          order: order,
        )
      end

      def expanded_rule_children(rule_el, abstract_rules, base, stack)
        result = []
        expanded_children(rule_el, base).each do |child|
          if schematron_element?(child) && child.name == "extends"
            rule_id = child["rule"]
            href = child["href"]
            if rule_id && abstract_rules[rule_id]
              if stack.include?(rule_id)
                raise CompileError, "cyclic Schematron rule extension #{rule_id.inspect}"
              end

              target = abstract_rules[rule_id]
              result.concat(
                expanded_rule_children(target, abstract_rules, node_base(target, base), stack + [rule_id]),
              )
            elsif href
              target = load_rule_by_href(href, base)
              target_base = node_base(target, base)
              result.concat(
                expanded_rule_children(target, abstract_rules, target_base, stack + [href]),
              )
            else
              raise CompileError, "Schematron <extends> requires rule or href"
            end
          else
            result << child
          end
        end
        result
      end

      def load_rule_by_href(href, base)
        document = load_document(href, base)
        rule = find_rule(document.root)
        raise CompileError, "Schematron extends href #{href.inspect} has no rule" unless rule

        rule
      end

      def find_rule(element)
        return element if element.is_a?(Moxml::Element) &&
          element.namespace_uri == SCHEMATRON_NS && element.name == "rule"

        element.elements.each do |child|
          found = find_rule(child)
          return found if found
        end
        nil
      end

      def parse_assertion(element, rule_flag, order)
        test = element["test"]
        if test.nil? || test.strip.empty?
          raise CompileError,
                "Schematron <#{element.name}> is missing @test"
        end
        flag = element["flag"] || rule_flag
        Assertion.new(
          kind: element.name == "report" ? :successful_report : :failed_assert,
          id: element["id"],
          role: element["role"],
          flag: flag,
          test: test.strip,
          message: parse_message_parts(element),
          order: order,
        )
      end

      def parse_let(element)
        name = element["name"]
        value = element["value"]
        if name.nil? || name.empty?
          raise CompileError, "Schematron <let> is missing @name"
        end
        if value.nil?
          raise CompileError,
                "Schematron <let name=#{name.inspect}> must use the @value form; " \
                "element-content lets are not supported"
        end
        LetDef.new(name: name.to_s, value: value.to_s)
      end

      def parse_message_parts(element)
        parts = []
        element.children.each do |child|
          if child.text? || child.cdata?
            parts << [:text, child.text.to_s]
          elsif child.element?
            if child.namespace_uri == SCHEMATRON_NS && child.name == "value-of"
              select = child["select"]
              raise CompileError, "Schematron <value-of> is missing @select" unless select

              parts << [:value_of, select.to_s]
            elsif child.namespace_uri == SCHEMATRON_NS && child.name == "name"
              parts << [:name, (child["select"] || child["path"])&.to_s]
            else
              parts.concat(parse_message_parts(child))
            end
          end
        end
        parts
      end

      def expanded_children(element, base)
        result = []
        element.elements.each do |child|
          if schematron_element?(child) && child.name == "include"
            result.concat(include_children(child, base))
          else
            @node_base[child] ||= base if base
            result << child
          end
        end
        result
      end

      def include_children(include_el, base)
        href = include_el["href"]
        raise CompileError, "Schematron <include> is missing @href" unless href

        included = load_document(href, base)
        root = included.root
        included_base = node_base(root, base)
        if root.is_a?(Moxml::Element) &&
            root.namespace_uri == SCHEMATRON_NS &&
            root.name == "schema"
          expanded_children(root, included_base)
        else
          [root]
        end
      end

      def load_document(href, base)
        return @document_cache[href] if @document_cache.key?(href)

        content, resolved_base = read_resource(href, base)
        document = context.parse(content.to_s)
        root = document.root
        @node_base[root] = resolved_base if resolved_base && root
        @document_cache[href] = document
      end

      def read_resource(href, base)
        if resolver
          content = resolver.call(href, base)
          if content.nil?
            raise CompileError, "cannot resolve Schematron include #{href.inspect}"
          end

          return [content.to_s, resolve_path(href, base)]
        end

        if href.match?(Moxml::RactorLocal.regexp(/\A[a-z][a-z0-9+.-]*:\/\//i)) &&
            !href.start_with?("file://")
          raise CompileError,
                "refusing network Schematron include #{href.inspect}: " \
                "pass a resolver to load remote resources explicitly"
        end

        path = resolve_path(href, base)
        unless File.file?(path)
          raise CompileError, "Schematron include not found: #{href.inspect} (#{path})"
        end

        [File.read(path), path]
      end

      def resolve_path(href, base)
        clean = href.to_s.delete_prefix("file://")
        return File.expand_path(clean) if clean.start_with?("/")

        base_path = base.to_s.delete_prefix("file://")
        if base_path.empty?
          File.expand_path(clean, Dir.pwd)
        else
          dir = File.directory?(base_path) ? base_path : File.dirname(base_path)
          File.expand_path(clean, dir)
        end
      end

      def node_base(element, fallback)
        @node_base[element] || fallback
      end

      def parse_function(element, namespaces)
        lexical_name = element["name"].to_s
        if lexical_name.empty?
          raise CompileError, "xsl:function is missing @name"
        end

        prefix, local = lexical_name.include?(":") ? lexical_name.split(":", 2) : [nil, lexical_name]
        uri = prefix ? namespaces[prefix] : nil
        if prefix && (uri.nil? || uri.empty?)
          raise CompileError,
                "xsl:function #{lexical_name.inspect} uses unbound namespace prefix #{prefix.inspect}"
        end
        key = uri ? "{#{uri}}#{local}" : local
        params = []
        instructions = []
        element.elements.each do |child|
          next unless child.is_a?(Moxml::Element)
          next unless child.namespace_uri == XSLT_NS

          case child.name
          when "param"
            params << FunctionParam.new(name: child["name"].to_s, as_type: child["as"])
          when "variable"
            instructions << FunctionInstruction.new(
              kind: :variable,
              name: child["name"].to_s,
              select: child["select"]&.to_s,
              as_type: child["as"],
            )
          when "sequence"
            instructions << FunctionInstruction.new(
              kind: :sequence,
              select: child["select"]&.to_s,
            )
          when "choose", "if", "for-each", "value-of", "copy-of"
            raise CompileError,
                  "xsl:function #{lexical_name.inspect} uses unsupported instruction " \
                  "<xsl:#{child.name}>; supported body instructions are " \
                  "xsl:param, xsl:variable and xsl:sequence"
          end
        end
        FunctionDef.new(
          name: key,
          as_type: element["as"],
          params: params,
          instructions: instructions,
        )
      end

      def schematron_element?(node)
        node.is_a?(Moxml::Element) && node.namespace_uri == SCHEMATRON_NS
      end
    end
  end
end
