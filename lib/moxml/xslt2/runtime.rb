# frozen_string_literal: true

module Moxml
  module XSLT2
    # Executes a compiled stylesheet against a source document.
    class Runtime
      VARIABLE_KINDS = %i[variable param].freeze

      # Execution context for one instruction evaluation.
      Frame = Struct.new(
        :item, :position, :context_size, :variables, :mode, :current_item,
        :current_rule, :current_group, :current_grouping_key,
        :regex_groups,
        keyword_init: true
      ) do
        def with(**changes)
          self.class.new(**to_h, **changes)
        end
      end

      XPATH_FUNCTIONS_NAMESPACE = "http://www.w3.org/2005/xpath-functions"

      def initialize(stylesheet, context:, current_datetime: nil,
                     host_functions: nil)
        @stylesheet = stylesheet
        @context = context
        @current_datetime = current_datetime || ::DateTime.now
        @namespaces = stylesheet.namespaces.merge("xml" => XML_NAMESPACE)
        @functions = stylesheet.functions
        @host_functions = host_functions || {}
        @templates = stylesheet.templates
        @named_templates = stylesheet.named_templates
        @attribute_sets = stylesheet.attribute_sets
        @globals = stylesheet.globals
        @decimal_formats = stylesheet.decimal_formats
        @character_maps = stylesheet.character_maps
        @strip_rules = stylesheet.strip_rules
        @keys_by_name = build_keys_index(stylesheet.keys)
        @pattern_cache = {}
        @key_indexes = {}
        @document_cache = {}
        @generated_ids = {}.compare_by_identity
        @generated_prefixes = {}
        @prefix_counter = 0
        @result_documents = nil
        @global_variables = {}
        @doc_context = nil
      end

      def transform(document, params: {}, documents: nil)
        @result_documents = documents
        @doc_context = document.is_a?(Moxml::Node) ? document.context : @context
        source_tree = strip_source(document)
        @global_variables = evaluate_globals(source_tree, params)
        frame = Frame.new(
          item: source_tree, position: 1, context_size: 1,
          variables: @global_variables, mode: nil,
          current_item: source_tree, current_rule: nil,
          current_group: nil, current_grouping_key: nil,
          regex_groups: nil
        )
        items = apply_to_item(source_tree, frame, [], nil)
        result_document = Result::DocumentNode.new
        append_items(result_document, items)
        properties = @stylesheet.output_properties("")
        serialized = Serializer.new(
          properties, character_maps: @character_maps
        ).serialize(result_document)
        TransformResult.new(
          output: serialized,
          output_method: properties.method,
          documents: @result_documents,
        )
      rescue Moxml::XPath::Error, Moxml::ParseError => e
        raise Moxml::XsltError, "transform failed: #{e.message}"
      end

      private

      # --- Globals ---------------------------------------------------

      def build_keys_index(keys)
        index = Hash.new { |hash, key| hash[key] = [] }
        keys.each { |definition| index[definition.name] << definition }
        index
      end

      def evaluate_globals(source_tree, params)
        external = normalize_external_params(params)
        variables = {}
        @globals.each do |declaration|
          frame = Frame.new(
            item: source_tree, position: 1, context_size: 1,
            variables: variables, mode: nil,
            current_item: source_tree, current_rule: nil,
            current_group: nil, current_grouping_key: nil,
            regex_groups: nil
          )
          variables[declaration.name] =
            if declaration.kind == :param && external.key?(declaration.name)
              coerce_to_type(external[declaration.name],
                             declaration.as_type, frame)
            else
              evaluate_binding(
                select_ast: declaration.select_ast,
                content: declaration.content,
                as_type: declaration.as_type,
                frame: frame,
              )
            end
        end
        variables
      end

      def normalize_external_params(params)
        return {} if params.nil?

        params.each_with_object({}) do |(key, value), out|
          out[key.to_s] = if value.is_a?(::Array)
                            value.filter_map { |item| XPath2.to_item(item) }
                          elsif value.nil?
                            []
                          else
                            [XPath2.to_item(value)]
                          end
        end
      end

      # --- Whitespace stripping --------------------------------------

      def strip_source(document)
        return document unless @strip_rules.any? { |rule| rule.kind == :strip }

        xml = document.respond_to?(:to_xml) ? document.to_xml : document.to_s
        clone = @doc_context.parse(xml)
        strip_element(clone, preserve: false)
        clone
      rescue Moxml::ParseError
        document
      end

      def strip_element(element, preserve:)
        preserve = xml_space_preserve?(element, preserve)
        element.children.each do |child|
          if child.is_a?(Moxml::Element)
            strip_element(child, preserve: preserve)
          elsif child.is_a?(Moxml::Text) || child.is_a?(Moxml::Cdata)
            next if preserve || !child.content.to_s.match?(Moxml::RactorLocal.regexp(/\A\s*\z/))
            next unless strip_whitespace_for?(element)

            child.remove
          end
        end
      end

      def xml_space_preserve?(element, inherited)
        (element.is_a?(Moxml::Element) ? element.attributes : []).each do |attribute|
          ns = attribute.namespace
          next unless attribute.name == "space"
          next unless ns && ns.uri == XML_NAMESPACE

          return attribute.value == "preserve"
        end
        inherited
      end

      def strip_whitespace_for?(element)
        matching = @strip_rules.select { |rule| strip_rule_matches?(rule, element) }
        return false if matching.empty?

        best = matching.max_by do |rule|
          specificity = [rule.local == "*" ? 0 : 1, rule.prefix == "*" ? 0 : 1]
          [rule.precedence, specificity, rule.kind == :preserve ? 1 : 0, rule.order]
        end
        best.kind == :strip
      end

      def strip_rule_matches?(rule, element)
        uri = element.namespace_uri.to_s
        local = element.name.to_s
        local_match = ["*", local].include?(rule.local)
        uri_match = if rule.prefix == "*"
                      true
                    elsif rule.prefix.nil?
                      uri.empty?
                    else
                      uri == rule.prefix
                    end
        local_match && uri_match
      end

      # --- XPath evaluation ------------------------------------------

      def eval_expr(ast, frame, item: frame.item, position: frame.position,
                    context_size: frame.context_size, variables: frame.variables)
        interpreter = XPath2::Interpreter.new(
          version: @stylesheet.xpath_version,
          namespaces: @namespaces,
          variables: variables,
          current_datetime: @current_datetime,
          function_resolver: extension_resolver(frame),
          decimal_formats: @decimal_formats,
          base_uri: @stylesheet.base_uri,
        )
        interpreter.evaluate(ast, item, variables: variables,
                                        position: position, size: context_size)
      end

      def extension_resolver(frame)
        lambda do |name, args, ctx|
          call_xslt_function(name, args, ctx, frame)
        end
      end

      def call_xslt_function(name, args, ctx, frame)
        prefix, local = name.include?(":") ? name.split(":", 2) : [nil, name]
        if prefix && !%w[fn xsl].include?(prefix)
          uri = ctx.interpreter.namespaces[prefix]
          function = uri && @functions["{#{uri}}#{local}"]
          return call_user_function(function, args, ctx, frame) if function

          host = @host_functions[name]
          return call_host_function(host, args) if host

          return nil
        end

        if prefix.nil? || %w[fn xsl].include?(prefix)
          function = @functions["{#{XPATH_FUNCTIONS_NAMESPACE}}#{local}"]
          return call_user_function(function, args, ctx, frame) if function

          result = call_xslt_extension(local, args, ctx, frame)
          return result unless result.nil?

          host = @host_functions[name] || @host_functions[local]
          return call_host_function(host, args) if host
        end
        nil
      end

      # Invokes a host-registered extension function (pure-Ruby lane).
      # Arguments are stringified (first item string value, matching the
      # moxml-rs string-valued callback contract); the String result is
      # returned as a single xs:string item.
      def call_host_function(function, args)
        values = args.map { |sequence| host_function_argument(sequence) }
        [XPath2::Atomic.new(:string, function.invoke(values))]
      end

      def host_function_argument(sequence)
        items = sequence.is_a?(Array) ? sequence : [sequence]
        item = items.first
        return "" if item.nil?

        XPath2::Values.string_value(item)
      end

      def call_xslt_extension(name, args, ctx, frame)
        case name
        when "current" then xslt_current(args, frame)
        when "current-group" then xslt_current_group(args, frame)
        when "current-grouping-key" then xslt_current_grouping_key(args, frame)
        when "key" then xslt_key(args, ctx, frame)
        when "document", "doc" then xslt_document(args, ctx, frame)
        when "doc-available" then xslt_doc_available(args, ctx, frame)
        when "regex-group" then xslt_regex_group(args, frame)
        when "generate-id" then xslt_generate_id(args, ctx, frame)
        when "system-property" then xslt_system_property(args)
        when "element-available" then xslt_element_available(args)
        when "current-match-mode" then xslt_current_match_mode(args, frame)
        when "unparsed-text" then xslt_unparsed_text(args, ctx, frame)
        when "unparsed-text-available" then xslt_unparsed_text_available(args, ctx, frame)
        when "unparsed-text-lines" then xslt_unparsed_text_lines(args, ctx, frame)
        when "function-available" then xslt_function_available(args, ctx)
        end
      end

      def xslt_current(args, frame)
        XPath2::Functions.arity!("current", args, 0)
        if frame.current_item.nil?
          raise XPath2.evaluation_error("XPDY0002",
                                        "current() has no current template item")
        end
        [frame.current_item]
      end

      def xslt_current_group(args, frame)
        XPath2::Functions.arity!("current-group", args, 0)
        if frame.current_group.nil?
          raise XPath2.evaluation_error("XTDE1061",
                                        "current-group() called outside xsl:for-each-group")
        end
        frame.current_group.dup
      end

      def xslt_current_grouping_key(args, frame)
        XPath2::Functions.arity!("current-grouping-key", args, 0)
        if frame.current_group.nil?
          raise XPath2.evaluation_error("XTDE1071",
                                        "current-grouping-key() called outside xsl:for-each-group")
        end
        (frame.current_grouping_key || []).dup
      end

      def xslt_regex_group(args, frame)
        XPath2::Functions.arity!("regex-group", args, 1)
        number = XPath2::Values.as_integer(args[0], "regex-group argument")
        number = number.value if number.is_a?(XPath2::Atomic)
        if frame.regex_groups.nil?
          raise XPath2.evaluation_error("XTDE1061",
                                        "regex-group() called outside xsl:matching-substring")
        end
        [XPath2::Atomic.new(:string, frame.regex_groups[number].to_s)]
      end

      def xslt_current_match_mode(args, frame)
        XPath2::Functions.arity!("current-match-mode", args, 0)
        [XPath2::Atomic.new(:string, frame.mode.to_s)]
      end

      def xslt_system_property(args)
        XPath2::Functions.arity!("system-property", args, 1)
        name = XPath2::Functions.required_string(args[0], "system-property name")
        value = case name
                when "xsl:version" then format("%.1f", @stylesheet.version)
                when "xsl:vendor" then "Moxml"
                when "xsl:vendor-url" then "https://moxml.org"
                when "xsl:product-name" then "Moxml XSLT2"
                when "xsl:product-version"
                  defined?(Moxml::VERSION) ? Moxml::VERSION.to_s : "0"
                else ""
                end
        [XPath2::Atomic.new(:string, value)]
      end

      def xslt_element_available(args)
        XPath2::Functions.arity!("element-available", args, 1)
        name = XPath2::Functions.required_string(args[0], "element-available name")
        local = name.start_with?("xsl:") ? name[4..] : name
        supported = Compiler::SUPPORTED_INSTRUCTIONS.include?(local)
        [XPath2::Atomic.new(:boolean, supported)]
      end

      def xslt_function_available(args, ctx)
        XPath2::Functions.arity!("function-available", args, 1, 2)
        name = XPath2::Functions.required_string(args[0], "function-available name")
        [XPath2::Atomic.new(:boolean, function_known?(name, ctx))]
      end

      def function_known?(name, ctx)
        prefix, local = name.include?(":") ? name.split(":", 2) : [nil, name]
        if prefix && !%w[fn xs xsd map array xsl].include?(prefix)
          uri = ctx.interpreter.namespaces[prefix]
          return true if uri && @functions["{#{uri}}#{local}"]
          return true if @host_functions[name]

          return false
        end

        known_extensions = %w[current current-group current-grouping-key key
                              document doc doc-available regex-group generate-id
                              system-property element-available function-available
                              current-match-mode unparsed-text
                              unparsed-text-available unparsed-text-lines]
        return true if known_extensions.include?(local)
        return true if @functions["{#{XPATH_FUNCTIONS_NAMESPACE}}#{local}"]
        return true if @host_functions[name] || @host_functions[local]

        XPath2::Functions.known_builtin?(local)
      end

      def xslt_generate_id(args, _ctx, frame)
        XPath2::Functions.arity!("generate-id", args, 0, 1)
        item = if args.empty?
                 frame.item
               else
                 XPath2::Values.single_item(args[0], "generate-id argument")
               end
        if item.nil?
          return [XPath2::Atomic.new(:string, "")]
        end
        unless item.is_a?(Moxml::Node)
          raise XPath2.evaluation_error("XPTY0004",
                                        "generate-id argument must be a node")
        end

        id = @generated_ids[item.native] ||=
          "id#{@generated_ids.size + 1}"
        [XPath2::Atomic.new(:string, id)]
      end

      def xslt_key(args, ctx, frame)
        XPath2::Functions.arity!("key", args, 2, 3)
        name_text = XPath2::Functions.required_string(args[0], "key name")
        key_name = resolve_key_name(name_text, ctx.interpreter.namespaces)
        top = if args.size == 3
                item = XPath2::Values.single_item(args[2], "key third argument")
                return [] if item.nil?

                item
              else
                frame.item
              end
        unless top.is_a?(Moxml::Node)
          raise XPath2.evaluation_error("XTDE1270",
                                        "key() requires a context node")
        end

        document = XPath2::Values.node_document(top)
        index = key_index(key_name, document, frame)
        nodes = []
        XPath2::Values.atomize(args[1]).each do |atomic|
          nodes.concat(index[key_token(atomic)] || [])
        end
        XPath2::Values.document_order(XPath2::Values.dedup_nodes(nodes))
      end

      def resolve_key_name(name, namespaces)
        return name unless name.include?(":")

        prefix, local = name.split(":", 2)
        uri = namespaces[prefix]
        uri ? "{#{uri}}#{local}" : name
      end

      def key_index(key_name, document, _frame)
        cache_key = [key_name, document.native.object_id]
        cached = @key_indexes[cache_key]
        return cached if cached

        index = Hash.new { |hash, key| hash[key] = [] }
        definitions = @keys_by_name.key?(key_name) ? @keys_by_name[key_name] : []
        definitions.each do |definition|
          node_frame = Frame.new(
            item: document, position: 1, context_size: 1,
            variables: @global_variables, mode: nil,
            current_item: document, current_rule: nil,
            current_group: nil, current_grouping_key: nil,
            regex_groups: nil
          )
          nodes = pattern_nodes(definition.match_pattern, document, node_frame)
          nodes.each do |node|
            use_frame = node_frame.with(item: node, position: 1, context_size: 1)
            values = eval_expr(definition.use_ast, use_frame)
            XPath2::Values.atomize(values).each do |atomic|
              token = key_token(atomic)
              list = index[token]
              list << node unless list.any? { |n| XPath2::Values.same_node?(n, node) }
            end
          end
        end
        @key_indexes[cache_key] = index
      end

      def key_token(atomic)
        if atomic.type == :untypedAtomic
          atomic = XPath2::Atomic.cast(atomic, :string)
        end
        if atomic.numeric?
          value = atomic.value.to_f
          if value.respond_to?(:nan?) && value.nan?
            "n:NaN"
          elsif value.zero?
            "n:0"
          else
            "n:#{value}"
          end
        elsif atomic.string_like?
          "s:#{atomic}"
        elsif atomic.type == :boolean
          "b:#{atomic.value ? 'true' : 'false'}"
        else
          "t:#{atomic.type}:#{atomic}"
        end
      end

      # --- document() and unparsed-text() ----------------------------

      def xslt_document(args, ctx, frame)
        XPath2::Functions.arity!("document", args, 1, 2)
        base = document_base(args[1], ctx)
        documents = []
        args[0].each do |item|
          uri = string_value(item)
          loaded = load_document(uri, base, frame)
          documents.concat(loaded)
        end
        documents
      end

      def xslt_doc_available(args, ctx, frame)
        XPath2::Functions.arity!("doc-available", args, 1)
        uri = XPath2::Functions.required_string(args[0], "doc-available URI")
        begin
          loaded = load_document(uri, document_base(nil, ctx), frame)
          [XPath2::Atomic.new(:boolean, !loaded.empty?)]
        rescue Moxml::XsltError, Moxml::ParseError
          [XPath2::Atomic.new(:boolean, false)]
        end
      end

      def document_base(arg, _ctx)
        if arg && !arg.empty?
          item = XPath2::Values.single_item(arg, "document() base node")
          return nil if item.nil?
        end
        @stylesheet.base_uri
      end

      def load_document(uri, base, _frame)
        return [@stylesheet.source_document] if uri.empty?

        resolved = resolve_uri(uri, base)
        cached = @document_cache[resolved]
        return [cached] if cached

        content = read_resource(uri, base)
        document = @doc_context.parse(content)
        @document_cache[resolved] = document
        [document]
      end

      def resolve_uri(uri, base)
        return uri if uri.match?(Moxml::RactorLocal.regexp(/\A[a-z][a-z0-9+.-]*:\/\//i))

        base = base.to_s.delete_prefix("file://")
        if base.empty?
          File.expand_path(uri.delete_prefix("file://"), Dir.pwd)
        else
          File.expand_path(uri.delete_prefix("file://"), File.dirname(base))
        end
      end

      def read_resource(uri, base)
        if @stylesheet.resolver
          content = @stylesheet.resolver.call(uri, base)
          if content.nil?
            raise Moxml::XsltError, "cannot resolve document #{uri.inspect}"
          end

          return content.to_s
        end

        path = resolve_uri(uri, base)
        unless File.file?(path)
          raise Moxml::XsltError, "document not found: #{uri.inspect}"
        end

        File.read(path)
      end

      def xslt_unparsed_text(args, ctx, _frame)
        XPath2::Functions.arity!("unparsed-text", args, 1, 2)
        uri = XPath2::Functions.required_string(args[0], "unparsed-text URI")
        base = document_base(args[1], ctx)
        [XPath2::Atomic.new(:string, read_resource(uri, base))]
      end

      def xslt_unparsed_text_available(args, ctx, _frame)
        XPath2::Functions.arity!("unparsed-text-available", args, 1, 2)
        uri = XPath2::Functions.required_string(args[0], "unparsed-text-available URI")
        base = document_base(args[1], ctx)
        begin
          available = !read_resource(uri, base).nil?
        rescue Moxml::XsltError
          available = false
        end
        [XPath2::Atomic.new(:boolean, available)]
      end

      def xslt_unparsed_text_lines(args, ctx, _frame)
        XPath2::Functions.arity!("unparsed-text-lines", args, 1, 2)
        uri = XPath2::Functions.required_string(args[0], "unparsed-text-lines URI")
        base = document_base(args[1], ctx)
        text = read_resource(uri, base)
        text.split(Moxml::RactorLocal.regexp(/\r\n|\r|\n/)).map do |line|
          XPath2::Atomic.new(:string, line)
        end
      end

      # --- User-defined functions ------------------------------------

      def call_user_function(function, args, _ctx, caller_frame = nil)
        if args.size != function.params.size
          raise XPath2.evaluation_error(
            "XPTY0004",
            "function #{function.lexical_name} expects #{function.params.size} " \
            "argument(s), got #{args.size}",
          )
        end

        variables = {}
        function.params.each_with_index do |param, index|
          frame = Frame.new(
            item: nil, position: nil, context_size: nil, variables: variables,
            mode: nil, current_item: nil, current_rule: nil,
            current_group: nil, current_grouping_key: nil,
            regex_groups: nil
          )
          name = param.attrs[:name]
          value = args[index]
          as_type = param.attrs[:as_type]
          value = coerce_to_type(value, as_type, frame) if as_type
          variables[name] = value
        end

        func_frame = Frame.new(
          item: nil, position: nil, context_size: nil, variables: variables,
          mode: nil,
          current_item: caller_frame&.current_item,
          current_rule: nil, current_group: nil,
          current_grouping_key: nil, regex_groups: nil
        )
        items = execute_sequence(function.body, func_frame)
        result = result_nodes_to_xpath(items)
        result = coerce_to_type(result, function.as_type, func_frame) if function.as_type
        result
      end

      # --- Variables and parameters ----------------------------------

      def evaluate_binding(select_ast:, content:, as_type:, frame:)
        if select_ast
          sequence = eval_expr(select_ast, frame)
          return as_type ? coerce_to_type(sequence, as_type, frame) : sequence
        end

        items = execute_sequence(content, frame)
        if as_type
          coerce_to_type(content_result_items(items), as_type, frame)
        else
          build_temporary_tree(items)
        end
      end

      def content_result_items(items)
        items
      end

      def evaluate_with_params(with_params, frame)
        with_params.to_h do |param|
          [param.name, evaluate_binding(
            select_ast: param.select_ast,
            content: param.content,
            as_type: param.as_type,
            frame: frame,
          )]
        end
      end

      def bind_template_params(params, passed, caller_frame)
        variables = @global_variables.dup
        params.each do |param|
          name = param.attrs[:name]
          frame = Frame.new(
            item: caller_frame.item, position: caller_frame.position,
            context_size: caller_frame.context_size, variables: variables,
            mode: nil, current_item: caller_frame.current_item,
            current_rule: nil, current_group: nil,
            current_grouping_key: nil, regex_groups: nil
          )
          variables[name] =
            if passed.key?(name)
              as_type = param.attrs[:as_type]
              as_type ? coerce_to_type(passed[name], as_type, frame) : passed[name]
            else
              evaluate_binding(
                select_ast: param.attrs[:select_ast],
                content: param.children,
                as_type: param.attrs[:as_type],
                frame: frame,
              )
            end
        end
        variables
      end

      # --- Sequence constructors -------------------------------------

      def execute_sequence(instructions, frame)
        result = []
        current = frame
        instructions.each do |instruction|
          if VARIABLE_KINDS.include?(instruction.kind)
            value = evaluate_binding(
              select_ast: instruction.attrs[:select_ast],
              content: instruction.children,
              as_type: instruction.attrs[:as_type],
              frame: current,
            )
            variables = current.variables.merge(instruction.attrs[:name] => value)
            current = current.with(variables: variables)
          else
            value = execute_instruction(instruction, current)
            result.concat(value) if value
          end
        end
        result
      end

      def execute_instruction(instruction, frame)
        case instruction.kind
        when :text
          [Result::TextNode.new(instruction.meta[:text])]
        when :value_of then execute_value_of(instruction, frame)
        when :sequence
          eval_expr(instruction.meta[:select_ast], frame)
        when :apply_templates then execute_apply_templates(instruction, frame)
        when :call_template then execute_call_template(instruction, frame)
        when :apply_imports then execute_apply_imports(instruction, frame)
        when :next_match then execute_next_match(instruction, frame)
        when :for_each then execute_for_each(instruction, frame)
        when :for_each_group then execute_for_each_group(instruction, frame)
        when :if
          if XPath2::Values.ebv(eval_expr(instruction.meta[:test_ast], frame))
            execute_sequence(instruction.children, frame)
          else
            []
          end
        when :choose then execute_choose(instruction, frame)
        when :literal_element then [execute_literal_element(instruction, frame)]
        when :element then [execute_element(instruction, frame)]
        when :attribute then [execute_attribute(instruction, frame)]
        when :copy then execute_copy(instruction, frame)
        when :copy_of then execute_copy_of(instruction, frame)
        when :comment then [execute_comment(instruction, frame)]
        when :processing_instruction then [execute_pi(instruction, frame)]
        when :number then execute_number(instruction, frame)
        when :analyze_string then execute_analyze_string(instruction, frame)
        when :result_document then execute_result_document(instruction, frame)
        when :message then execute_message(instruction, frame)
        when :namespace then [execute_namespace(instruction, frame)]
        when :variable, :param
          []
        else
          raise Moxml::XsltError,
                "transform failed: unsupported instruction #{instruction.kind}"
        end
      end

      def execute_value_of(instruction, frame)
        meta = instruction.meta
        items = if meta[:select_ast]
                  eval_expr(meta[:select_ast], frame)
                else
                  execute_sequence(instruction.children, frame)
                end
        separator = if meta[:separator_avt]
                      eval_avt(meta[:separator_avt], frame)
                    else
                      meta[:default_separator].to_s
                    end
        text = items.map { |item| Result.string_value(item) }.join(separator)
        text.empty? ? [] : [Result::TextNode.new(text)]
      end

      def execute_choose(instruction, frame)
        instruction.meta[:branches].each do |test_ast, body|
          return execute_sequence(body, frame) if XPath2::Values.ebv(eval_expr(test_ast, frame))
        end
        execute_sequence(instruction.meta[:otherwise], frame)
      end

      # --- Elements and attributes -----------------------------------

      def execute_literal_element(instruction, frame)
        meta = instruction.meta
        element = Result::ElementNode.new(
          meta[:name], prefix: meta[:prefix],
                       namespace_uri: meta[:namespace_uri],
                       namespace_declarations: meta[:namespace_declarations].dup
        )
        apply_attribute_sets(element, meta[:use_attribute_sets], frame, {})
        meta[:attributes].each do |attribute|
          element.add_attribute(
            Result::AttributeNode.new(
              attribute.name, eval_avt(attribute.avt, frame),
              prefix: attribute.prefix,
              namespace_uri: attribute.namespace_uri
            ),
          )
        end
        append_items(element, execute_sequence(instruction.children, frame))
        element
      end

      def execute_element(instruction, frame)
        meta = instruction.meta
        name = eval_avt(meta[:name_avt], frame).strip
        namespace = meta[:namespace_avt] ? eval_avt(meta[:namespace_avt], frame) : nil
        local, prefix, uri = resolve_element_name(name, namespace)
        element = Result::ElementNode.new(local, prefix: prefix,
                                                 namespace_uri: uri)
        apply_attribute_sets(element, meta[:use_attribute_sets], frame, {})
        append_items(element, execute_sequence(instruction.children, frame))
        element
      end

      def resolve_element_name(name, namespace)
        if name.empty?
          raise Moxml::XsltError, "transform failed: xsl:element name is empty"
        end

        if name.include?(":")
          prefix, local = name.split(":", 2)
          uri = if namespace.nil?
                  @namespaces[prefix]
                elsif namespace.empty?
                  nil
                else
                  namespace
                end
          if uri.nil? && namespace.nil?
            raise Moxml::XsltError,
                  "transform failed: undeclared prefix #{prefix.inspect} " \
                  "in xsl:element name #{name.inspect}"
          end

          [local, prefix, uri]
        else
          if namespace.nil?
            uri = @namespaces[""]
            uri = nil if uri == XSLT_NAMESPACE || uri.to_s.empty?
          elsif namespace.empty?
            uri = nil
          else
            uri = namespace
          end
          [name, nil, uri]
        end
      end

      def execute_attribute(instruction, frame)
        meta = instruction.meta
        name = eval_avt(meta[:name_avt], frame).strip
        namespace = meta[:namespace_avt] ? eval_avt(meta[:namespace_avt], frame) : nil
        local, prefix, uri = resolve_attribute_name(name, namespace)
        items = if meta[:select_ast]
                  eval_expr(meta[:select_ast], frame)
                else
                  execute_sequence(instruction.children, frame)
                end
        separator = if meta[:separator_avt]
                      eval_avt(meta[:separator_avt], frame)
                    elsif meta[:select_ast]
                      " "
                    else
                      ""
                    end
        value = items.map { |item| Result.string_value(item) }.join(separator)
        Result::AttributeNode.new(local, value, prefix: prefix,
                                                namespace_uri: uri)
      end

      def resolve_attribute_name(name, namespace)
        if name.empty?
          raise Moxml::XsltError, "transform failed: xsl:attribute name is empty"
        end

        if name.include?(":")
          prefix, local = name.split(":", 2)
          uri = if namespace.nil?
                  @namespaces[prefix]
                elsif namespace.empty?
                  nil
                else
                  namespace
                end
          if uri.nil? && namespace.nil?
            raise Moxml::XsltError,
                  "transform failed: undeclared prefix #{prefix.inspect} " \
                  "in xsl:attribute name #{name.inspect}"
          end

          [local, prefix, uri]
        elsif namespace.nil? || namespace.empty? || namespace == XSLT_NAMESPACE
          [name, nil, nil]
        else
          [name, generate_prefix(namespace), namespace]
        end
      end

      def generate_prefix(uri)
        existing = @namespaces.find { |prefix, bound| prefix != "" && bound == uri }
        return existing.first if existing

        @generated_prefixes[uri] ||= begin
          @prefix_counter += 1
          "ns#{@prefix_counter}"
        end
      end

      def execute_namespace(instruction, frame)
        meta = instruction.meta
        prefix = eval_avt(meta[:name_avt], frame).strip
        items = if meta[:select_ast]
                  eval_expr(meta[:select_ast], frame)
                else
                  execute_sequence(instruction.children, frame)
                end
        uri = items.map { |item| Result.string_value(item) }.join
        Result::NamespaceNode.new(prefix, uri)
      end

      def apply_attribute_sets(element, names, frame, seen)
        names.each do |name|
          definition = @attribute_sets[name]
          if definition.nil?
            raise Moxml::XsltError,
                  "transform failed: unknown attribute-set #{name.inspect}"
          end
          if seen[name]
            raise Moxml::XsltError,
                  "transform failed: circular attribute-set reference #{name}"
          end

          seen = seen.merge(name => true)
          apply_attribute_sets(element, definition.use_attribute_sets, frame, seen)
          execute_sequence(definition.instructions, frame).each do |item|
            element.add_attribute(item) if item.is_a?(Result::AttributeNode)
          end
        end
      end

      # --- copy / copy-of --------------------------------------------

      def execute_copy_of(instruction, frame)
        meta = instruction.meta
        items = eval_expr(meta[:select_ast], frame)
        items.map do |item|
          copied = case item
                   when Moxml::Node then Result.from_moxml(item)
                   when Result::Node then item.deep_copy
                   else item
                   end
          copied = without_namespaces(copied) unless meta[:copy_namespaces]
          copied
        end
      end

      def without_namespaces(node)
        return node unless node.is_a?(Result::ElementNode)

        copy = Result::ElementNode.new(
          node.name, prefix: node.prefix,
                     namespace_uri: node.namespace_uri
        )
        node.attributes.each { |attribute| copy.add_attribute(attribute.deep_copy) }
        node.children.each { |child| copy.add_child(without_namespaces(child)) }
        copy
      end

      def execute_copy(instruction, frame)
        meta = instruction.meta
        item = if meta[:select_ast]
                 sequence = eval_expr(meta[:select_ast], frame)
                 XPath2::Values.single_item(sequence, "xsl:copy select")
               else
                 frame.item
               end
        return [] if item.nil?

        copy_frame = meta[:select_ast] ? frame.with(item: item) : frame
        result = case item
                 when Moxml::Document
                   copy_document_instruction(instruction, copy_frame)
                 when Moxml::Element
                   if Result.temporary_tree_wrapper?(item)
                     copy_document_instruction(instruction, copy_frame)
                   else
                     copy_element_instruction(item, instruction, copy_frame, meta)
                   end
                 when Moxml::Attribute
                   Result::AttributeNode.new(
                     item.name, item.value,
                     prefix: Result.attribute_prefix(item),
                     namespace_uri: Result.attribute_uri(item)
                   )
                 when Moxml::Text, Moxml::Cdata
                   Result::TextNode.new(item.content.to_s)
                 when Moxml::Comment
                   Result::CommentNode.new(item.content.to_s)
                 when Moxml::ProcessingInstruction
                   Result::ProcessingInstructionNode.new(
                     item.target.to_s, item.content.to_s
                   )
                 when Moxml::Namespace
                   Result::NamespaceNode.new(item.prefix.to_s, item.uri.to_s)
                 when Result::Node
                   item.deep_copy
                 else
                   Result::TextNode.new(Result.string_value(item))
                 end
        [result]
      end

      def copy_document_instruction(instruction, frame)
        document = Result::DocumentNode.new
        append_items(document, execute_sequence(instruction.children, frame))
        document
      end

      def copy_element_instruction(item, instruction, frame, meta)
        element = Result::ElementNode.new(
          item.name, prefix: item.namespace_prefix,
                     namespace_uri: item.namespace_uri,
                     namespace_declarations:
            meta[:copy_namespaces] ? Result.namespace_declarations(item) : {}
        )
        append_items(element, execute_sequence(instruction.children, frame))
        element
      end

      # --- Built-in template rules and template invocation -----------

      def apply_to_item(item, frame, with_params, mode)
        if item.is_a?(Moxml::Node)
          matches = matching_template_rules(item, mode, frame)
          if matches.any?
            best = matches.first
            return execute_template_rule(
              best, item, frame, with_params, mode,
              current_item: item
            )
          end
          return built_in_rule(item, frame, mode)
        end

        built_in_rule(item, frame, mode)
      end

      def built_in_rule(item, frame, mode)
        case item
        when Moxml::Document, Moxml::Element
          children = item.children.to_a
          result = []
          children.each_with_index do |child, index|
            child_frame = frame.with(
              item: child, position: index + 1, context_size: children.size,
              mode: mode, current_rule: nil
            )
            result.concat(apply_to_item(child, child_frame, [], mode))
          end
          result
        when Moxml::Text, Moxml::Cdata
          [Result::TextNode.new(item.content.to_s)]
        when Moxml::Attribute
          [Result::TextNode.new(item.value.to_s)]
        when Moxml::Namespace
          [Result::TextNode.new(item.uri.to_s)]
        else
          [Result::TextNode.new(Result.string_value(item))]
        end
      end

      def execute_template_rule(match_info, item, frame, with_params, mode,
                                current_item:)
        rule = match_info.rule
        variables = bind_template_params(rule.params, with_params, frame)
        template_frame = Frame.new(
          item: item, position: frame.position, context_size: frame.context_size,
          variables: variables, mode: mode, current_item: current_item,
          current_rule: match_info, current_group: nil,
          current_grouping_key: nil, regex_groups: nil
        )
        execute_sequence(rule.body, template_frame)
      end

      def execute_apply_templates(instruction, frame)
        meta = instruction.meta
        items = eval_expr(meta[:select_ast], frame)
        unless meta[:sorts].empty?
          items = sort_entries(
            items.each_with_index.map do |item, index|
              [item, frame.with(item: item, position: index + 1, context_size: items.size)]
            end,
            meta[:sorts], frame
          ).map(&:first)
        end
        with_params = evaluate_with_params(meta[:with_params], frame)
        modes = resolve_apply_modes(meta[:mode_spec], frame)
        result = []
        modes.each do |mode|
          items.each_with_index do |item, index|
            item_frame = frame.with(
              item: item, position: index + 1, context_size: items.size, mode: mode,
            )
            result.concat(apply_to_item(item, item_frame, with_params, mode))
          end
        end
        result
      end

      def resolve_apply_modes(spec, frame)
        case spec[:kind]
        when :current then [frame.mode]
        when :modes then spec[:modes]
        else [nil]
        end
      end

      def execute_call_template(instruction, frame)
        meta = instruction.meta
        rule = @named_templates[meta[:name]]
        if rule.nil?
          raise Moxml::XsltError,
                "transform failed: unknown named template #{meta[:name].inspect}"
        end
        with_params = evaluate_with_params(meta[:with_params], frame)
        variables = bind_template_params(rule.params, with_params, frame)
        execute_sequence(rule.body, frame.with(variables: variables))
      end

      def execute_next_match(instruction, frame)
        current = frame.current_rule
        if current.nil?
          raise Moxml::XsltError,
                "transform failed: xsl:next-match with no current template rule"
        end
        matches = matching_template_rules(frame.item, frame.mode, frame)
        current_rank = [current.precedence, current.priority, current.order]
        candidate = matches.find do |match|
          ([match.precedence, match.priority, match.order] <=> current_rank).negative?
        end
        return [] if candidate.nil?

        with_params = evaluate_with_params(instruction.meta[:with_params], frame)
        execute_template_rule(candidate, frame.item, frame, with_params,
                              frame.mode, current_item: frame.item)
      end

      def execute_apply_imports(instruction, frame)
        current = frame.current_rule
        if current.nil?
          raise Moxml::XsltError,
                "transform failed: xsl:apply-imports with no current template rule"
        end
        matches = matching_template_rules(frame.item, frame.mode, frame)
        candidate = matches.find do |match|
          match.precedence < current.precedence
        end
        return [] if candidate.nil?

        with_params = evaluate_with_params(instruction.meta[:with_params], frame)
        execute_template_rule(candidate, frame.item, frame, with_params,
                              frame.mode, current_item: frame.item)
      end

      def matching_template_rules(item, mode, frame)
        matches = []
        @templates.each do |rule|
          next if rule.patterns.nil?
          next unless mode_matches?(rule.modes, mode)

          priority = pattern_match_priority(rule.patterns, item, frame)
          next if priority.nil?

          matches << MatchInfo.new(
            rule: rule,
            priority: rule.priority.nil? ? priority : rule.priority,
            precedence: rule.import_precedence,
            order: rule.order,
          )
        end
        matches.sort_by! do |match|
          [-match.precedence, -match.priority, -match.order]
        end
        matches
      end

      def mode_matches?(modes, mode)
        return true if modes == :all

        modes.include?(mode)
      end

      def pattern_match_priority(pattern, item, frame)
        return nil unless item.is_a?(Moxml::Node)

        document = XPath2::Values.node_document(item)
        best = nil
        pattern.alternatives.each do |alternative|
          set = pattern_match_set(alternative, document, frame)
          next unless set.key?(item.native)

          best = alternative.priority if best.nil? || alternative.priority > best
        end
        best
      end

      def match_pattern?(pattern, item, frame)
        pattern_match_priority(pattern, item, frame)
      end

      def pattern_nodes(pattern, document, frame)
        seen = {}.compare_by_identity
        nodes = []
        pattern.alternatives.each do |alternative|
          eval_expr(alternative.expression_ast,
                    frame.with(item: document, position: 1, context_size: 1,
                               variables: @global_variables),
                    item: document, position: 1, context_size: 1,
                    variables: @global_variables).each do |node|
            next unless node.is_a?(Moxml::Node)
            next if seen.key?(node.native)

            seen[node.native] = true
            nodes << node
          end
        end
        XPath2::Values.document_order(nodes)
      end

      def pattern_match_set(alternative, document, frame)
        key = [alternative.object_id, document.native.object_id]
        cached = @pattern_cache[key]
        return cached if cached

        nodes = eval_expr(alternative.expression_ast,
                          frame.with(item: document, position: 1, context_size: 1,
                                     variables: @global_variables),
                          item: document, position: 1, context_size: 1,
                          variables: @global_variables)
        set = {}.compare_by_identity
        nodes.each do |node|
          set[node.native] = true if node.is_a?(Moxml::Node)
        end
        @pattern_cache[key] = set
      end

      # --- for-each / for-each-group --------------------------------

      def execute_for_each(instruction, frame)
        meta = instruction.meta
        items = eval_expr(meta[:select_ast], frame)
        entries = if meta[:sorts].empty?
                    items.each_with_index.map do |item, index|
                      [item, frame.with(item: item, position: index + 1,
                                        context_size: items.size)]
                    end
                  else
                    sort_entries(
                      items.each_with_index.map do |item, index|
                        [item, frame.with(item: item, position: index + 1,
                                          context_size: items.size)]
                      end,
                      meta[:sorts], frame
                    )
                  end
        result = []
        entries.each_with_index do |(item, entry_frame), index|
          iter_frame = entry_frame.with(
            item: item, position: index + 1, context_size: entries.size,
            variables: frame.variables
          )
          result.concat(execute_sequence(instruction.children, iter_frame))
        end
        result
      end

      def execute_for_each_group(instruction, frame)
        meta = instruction.meta
        items = eval_expr(meta[:select_ast], frame)
        groups = build_groups(items, meta[:group], meta[:composite], frame)
        entries = groups.each_with_index.map do |group, index|
          group_frame = frame.with(
            item: group[:first_item], position: index + 1, context_size: groups.size,
            current_group: group[:items],
            current_grouping_key: group[:key]
          )
          [group, group_frame]
        end
        entries = sort_entries(entries, meta[:sorts], frame) unless meta[:sorts].empty?
        result = []
        entries.each_with_index do |(group, group_frame), index|
          iter_frame = group_frame.with(
            item: group[:first_item], position: index + 1, context_size: entries.size,
            current_group: group[:items],
            current_grouping_key: group[:key],
            variables: frame.variables
          )
          result.concat(execute_sequence(instruction.children, iter_frame))
        end
        result
      end

      def build_groups(items, group_spec, composite, frame)
        case group_spec[:kind]
        when :by then groups_by(items, group_spec[:ast], composite, frame)
        when :adjacent then groups_adjacent(items, group_spec[:ast], composite, frame)
        when :starting_with then groups_boundary(items, group_spec[:pattern], true, frame)
        else groups_boundary(items, group_spec[:pattern], false, frame)
        end
      end

      def groups_by(items, ast, composite, frame)
        groups = []
        by_token = {}
        items.each_with_index do |item, index|
          item_frame = frame.with(item: item, position: index + 1, context_size: items.size)
          atomics = XPath2::Values.atomize(eval_expr(ast, item_frame))
          atomics = atomics.map do |atomic|
            atomic.type == :untypedAtomic ? XPath2::Atomic.cast(atomic, :string) : atomic
          end
          if composite
            token = composite_token(atomics)
            group = by_token[token]
            if group.nil?
              group = { items: [], key: atomics, first_item: item }
              by_token[token] = group
              groups << group
            end
            group[:items] << item
          else
            next if atomics.empty?

            atomics.each do |atomic|
              token = key_token(atomic)
              group = by_token[token]
              if group.nil?
                group = { items: [], key: [atomic], first_item: item }
                by_token[token] = group
                groups << group
              end
              group[:items] << item
            end
          end
        end
        groups
      end

      def groups_adjacent(items, ast, composite, frame)
        groups = []
        items.each_with_index do |item, index|
          item_frame = frame.with(item: item, position: index + 1, context_size: items.size)
          atomics = XPath2::Values.atomize(eval_expr(ast, item_frame))
          atomics = atomics.map do |atomic|
            atomic.type == :untypedAtomic ? XPath2::Atomic.cast(atomic, :string) : atomic
          end
          if composite
            token = composite_token(atomics)
            key = atomics
          else
            if atomics.size != 1
              raise Moxml::XsltError,
                    "transform failed: group-adjacent must evaluate to one value"
            end
            token = key_token(atomics.first)
            key = [atomics.first]
          end
          last = groups.last
          if last && last[:token] == token
            last[:items] << item
          else
            groups << { items: [item], key: key, first_item: item,
                        token: token }
          end
        end
        groups
      end

      def groups_boundary(items, pattern, starting, frame)
        groups = []
        items.each_with_index do |item, index|
          matches = item.is_a?(Moxml::Node) &&
            match_pattern?(pattern, item, frame)
          if starting
            if groups.empty? || matches
              groups << { items: [item], key: [], first_item: item }
            else
              groups.last[:items] << item
            end
          elsif groups.empty?
            groups << { items: [item], key: [], first_item: item }
          else
            groups.last[:items] << item
            groups << { items: [], key: [], first_item: nil } if matches && index < items.size - 1
          end
        end
        groups.reject { |group| group[:items].empty? }
          .each { |group| group[:first_item] ||= group[:items].first }
      end

      def composite_token(atomics)
        atomics.map { |atomic| key_token(atomic) }.join("\u0001")
      end

      # --- Sorting ---------------------------------------------------

      def sort_entries(entries, sorts, _frame)
        decorated = entries.each_with_index.map do |(item, entry_frame), index|
          keys = sorts.map { |sort| sort_key(sort, entry_frame) }
          [keys, index, item, entry_frame]
        end
        decorated.sort do |left, right|
          comparison = compare_sort_keys(left[0], right[0])
          comparison.zero? ? left[1] <=> right[1] : comparison
        end.map { |_keys, _index, item, entry_frame| [item, entry_frame] }
      end

      def sort_key(sort, frame)
        sequence = eval_expr(sort.select_ast, frame)
        order = eval_avt(sort.order_avt, frame).strip
        data_type = eval_avt(sort.data_type_avt, frame).strip
        collation = sort.collation_avt ? eval_avt(sort.collation_avt, frame) : nil
        {
          empty: sequence.empty?,
          value: sort_key_value(sequence, data_type),
          order: order == "descending" ? :descending : :ascending,
          data_type: data_type == "number" ? :number : :text,
          collation: collation.to_s,
        }
      end

      def sort_key_value(sequence, data_type)
        if sequence.empty?
          return data_type == "number" ? Float::NAN : ""
        end

        atomics = XPath2::Values.atomize(sequence)
        if data_type == "number"
          values = atomics.map { |atomic| numeric_sort_value(atomic) }
          values.compact.first || Float::NAN
        else
          atomics.join(" ")
        end
      end

      def numeric_sort_value(atomic)
        case atomic.type
        when :integer, :decimal, :double, :float then atomic.value.to_f
        when :untypedAtomic, :string, :anyURI
          Float(atomic.value.to_s.strip, exception: false)
        end
      end

      def compare_sort_keys(left_keys, right_keys)
        left_keys.each_with_index do |left, index|
          right = right_keys[index]
          result = compare_sort_key(left, right)
          return result unless result.zero?
        end
        0
      end

      def compare_sort_key(left, right)
        result = if left[:empty] && right[:empty]
                   0
                 elsif left[:empty]
                   -1
                 elsif right[:empty]
                   1
                 elsif left[:data_type] == :number
                   compare_numbers(left[:value], right[:value])
                 else
                   compare_strings(left[:value], right[:value], left[:collation])
                 end
        left[:order] == :descending ? -result : result
      end

      def compare_numbers(left, right)
        left_nan = left.respond_to?(:nan?) && left.nan?
        right_nan = right.respond_to?(:nan?) && right.nan?
        return 0 if left_nan && right_nan
        return -1 if left_nan
        return 1 if right_nan

        left <=> right
      end

      def compare_strings(left, right, collation)
        if collation.include?("case-insensitive")
          left.downcase <=> right.downcase
        else
          left <=> right
        end
      end

      # --- xsl:number ------------------------------------------------

      def execute_number(instruction, frame)
        meta = instruction.meta
        format = eval_avt(meta[:format_avt], frame)
        grouping_separator = eval_avt(meta[:grouping_separator_avt], frame)
        grouping_size = eval_avt(meta[:grouping_size_avt], frame).to_i
        ordinal = eval_avt(meta[:ordinal_avt], frame) == "yes"
        numbers = if meta[:value_ast]
                    number_values(eval_expr(meta[:value_ast], frame))
                  else
                    compute_number_list(meta, frame)
                  end
        return [] if numbers.nil? || numbers.empty?

        text = Numbering.format(
          numbers, format,
          grouping_separator: grouping_separator,
          grouping_size: grouping_size,
          ordinal: ordinal
        )
        text.empty? ? [] : [Result::TextNode.new(text)]
      end

      def number_values(sequence)
        sequence.map do |item|
          atomic = item.is_a?(Moxml::Node) ? XPath2::Values.atomize_item(item) : item
          atomic = XPath2::Values.atomize_item(atomic) unless atomic.is_a?(XPath2::Atomic)
          case atomic.type
          when :integer then atomic.value
          when :decimal then atomic.value.round
          when :double, :float
            if atomic.value.respond_to?(:nan?) && atomic.value.nan?
              raise Moxml::XsltError, "transform failed: xsl:number value is NaN"
            end

            atomic.value.round
          else
            begin
              Float(atomic.to_s).round
            rescue ArgumentError
              raise Moxml::XsltError,
                    "transform failed: xsl:number value #{atomic.to_s.inspect} " \
                    "is not a number"
            end
          end
        end
      end

      def compute_number_list(meta, frame)
        context = frame.item
        unless context.is_a?(Moxml::Node)
          raise Moxml::XsltError,
                "transform failed: xsl:number requires a context node"
        end

        case meta[:level]
        when "multiple" then number_multiple(meta, frame, context)
        when "any" then number_any(meta, frame, context)
        else number_single(meta, frame, context)
        end
      end

      def number_single(meta, frame, context)
        boundary = find_from_boundary(meta[:from_pattern], context, frame)
        return [] if meta[:from_pattern] && boundary.nil?

        selected = nil
        current = context
        while current
          break if boundary && XPath2::Values.same_node?(current, boundary)

          if matches_count?(current, meta[:count_pattern], frame, context)
            selected = current
            break
          end
          current = parent_node(current)
        end
        return [] if selected.nil?

        [1 + preceding_sibling_count(selected, meta[:count_pattern], frame,
                                     context)]
      end

      def number_multiple(meta, frame, context)
        boundary = find_from_boundary(meta[:from_pattern], context, frame)
        return [] if meta[:from_pattern] && boundary.nil?

        nodes = []
        current = context
        while current
          break if boundary && XPath2::Values.same_node?(current, boundary)

          if matches_count?(current, meta[:count_pattern], frame, context)
            nodes << current
          end
          current = parent_node(current)
        end
        nodes.reverse!
        return [] if nodes.empty?

        nodes.map do |node|
          1 + preceding_sibling_count(node, meta[:count_pattern], frame, context)
        end
      end

      def number_any(meta, frame, context)
        document = XPath2::Values.node_document(context)
        all = document_nodes_in_order(document)
        context_index = all.index { |node| XPath2::Values.same_node?(node, context) }
        return [] if context_index.nil?

        start = 0
        if meta[:from_pattern]
          last_from = -1
          (0..context_index).each do |index|
            if match_pattern?(meta[:from_pattern], all[index], frame)
              last_from = index
            end
          end
          start = last_from + 1
        end
        count = 0
        (start..context_index).each do |index|
          count += 1 if matches_count?(all[index], meta[:count_pattern], frame,
                                       context)
        end
        count.zero? ? [] : [count]
      end

      def find_from_boundary(pattern, context, frame)
        return nil if pattern.nil?

        current = context
        while current
          return current if match_pattern?(pattern, current, frame)

          current = parent_node(current)
        end
        nil
      end

      def parent_node(node)
        return nil if node.is_a?(Moxml::Document)

        node.parent
      end

      def matches_count?(candidate, count_pattern, frame, context)
        if count_pattern
          !match_pattern?(count_pattern, candidate, frame).nil?
        else
          default_count_match?(candidate, context)
        end
      end

      def default_count_match?(candidate, context)
        case context
        when Moxml::Element
          candidate.is_a?(Moxml::Element) &&
            candidate.name == context.name &&
            candidate.namespace_uri == context.namespace_uri
        when Moxml::Attribute
          candidate.is_a?(Moxml::Attribute) &&
            candidate.name == context.name &&
            candidate.namespace_uri == context.namespace_uri
        when Moxml::Document
          candidate.is_a?(Moxml::Document)
        when Moxml::Text, Moxml::Cdata
          candidate.is_a?(Moxml::Text) || candidate.is_a?(Moxml::Cdata)
        when Moxml::Comment
          candidate.is_a?(Moxml::Comment)
        when Moxml::ProcessingInstruction
          candidate.is_a?(Moxml::ProcessingInstruction) &&
            candidate.target == context.target
        else
          XPath2::Values.same_node?(candidate, context)
        end
      end

      def preceding_sibling_count(node, count_pattern, frame, context)
        count = 0
        if node.is_a?(Moxml::Attribute)
          owner = node.parent
          return 0 unless owner

          owner.attributes.each do |attribute|
            break if XPath2::Values.same_node?(attribute, node)

            count += 1 if matches_count?(attribute, count_pattern, frame, context)
          end
          return count
        end
        current = node.previous_sibling
        while current
          count += 1 if matches_count?(current, count_pattern, frame, context)
          current = current.previous_sibling
        end
        count
      end

      def document_nodes_in_order(node, out = [])
        out << node
        if node.is_a?(Moxml::Document)
          node.children.each { |child| document_nodes_in_order(child, out) }
        elsif node.is_a?(Moxml::Element)
          node.attributes.each { |attribute| out << attribute }
          node.children.each { |child| document_nodes_in_order(child, out) }
        end
        out
      end

      # --- xsl:analyze-string ----------------------------------------

      def execute_analyze_string(instruction, frame)
        meta = instruction.meta
        input = eval_expr(meta[:select_ast], frame)
          .map { |item| Result.string_value(item) }.join
        regex_text = eval_avt(meta[:regex_avt], frame)
        flags = meta[:flags_avt] ? eval_avt(meta[:flags_avt], frame) : ""
        regex = XPath2::Regex.compile(regex_text, flags)
        matches = collect_matches(regex, input)
        result = []
        last = 0
        matches.each do |match|
          non_matching = input[last...match.begin(0)]
          if meta[:non_matching] && !non_matching.empty?
            result.concat(analyze_content(meta[:non_matching], frame,
                                          non_matching, nil))
          end
          if meta[:matching]
            result.concat(analyze_content(meta[:matching], frame,
                                          match[0].to_s, match))
          end
          last = match.end(0)
        end
        trailing = last < input.length ? input[last..] : ""
        if meta[:non_matching] && !trailing.empty?
          result.concat(analyze_content(meta[:non_matching], frame, trailing, nil))
        end
        result
      end

      def collect_matches(regex, input)
        matches = []
        offset = 0
        while offset <= input.length
          match = regex.match(input, offset)
          break if match.nil?

          if match.begin(0) == match.end(0)
            raise Moxml::XsltError,
                  "transform failed: analyze-string regex matches an empty string"
          end
          matches << match
          offset = match.end(0)
          break if offset >= input.length
        end
        matches
      end

      def analyze_content(instructions, frame, text, match)
        content_frame = frame.with(
          item: XPath2::Atomic.new(:string, text),
          position: 1, context_size: 1,
          regex_groups: match&.to_a
        )
        execute_sequence(instructions, content_frame)
      end

      # --- xsl:result-document ---------------------------------------

      def execute_result_document(instruction, frame)
        meta = instruction.meta
        href = meta[:href_avt] ? eval_avt(meta[:href_avt], frame) : ""
        output_name = if meta[:attributes]["format"]
                        eval_avt(meta[:attributes]["format"], frame)
                      else
                        ""
                      end
        properties = @stylesheet.output_properties(output_name)
        overrides = result_document_overrides(meta, frame)
        properties = properties.merge(overrides)
        items = execute_sequence(instruction.children, frame)
        document = Result::DocumentNode.new
        append_items(document, items)
        serialized = Serializer.new(
          properties, character_maps: @character_maps
        ).serialize(document)
        @result_documents[href] = serialized if @result_documents
        []
      end

      def result_document_overrides(meta, frame)
        overrides = {}
        attributes = meta[:attributes]
        Compiler::OUTPUT_ATTRIBUTES.each do |name, key|
          next unless attributes[name]

          value = eval_avt(attributes[name], frame)
          overrides[key] = case key
                           when :omit_xml_declaration, :indent
                             value == "yes"
                           when :standalone
                             value == "omit" ? nil : value
                           else value
                           end
        end
        if attributes["cdata-section-elements"]
          names = eval_avt(attributes["cdata-section-elements"], frame)
          overrides[:cdata_section_elements] =
            parse_output_names(names, meta[:namespaces])
        end
        if attributes["use-character-maps"]
          value = eval_avt(attributes["use-character-maps"], frame)
          overrides[:use_character_maps] = value.split(Moxml::RactorLocal.regexp(/\s+/)).reject(&:empty?)
        end
        if attributes["item-separator"]
          overrides[:item_separator] = eval_avt(attributes["item-separator"], frame)
        end
        overrides
      end

      def parse_output_names(value, namespaces)
        value.split(Moxml::RactorLocal.regexp(/\s+/)).reject(&:empty?).map do |token|
          if token.include?(":")
            prefix, local = token.split(":", 2)
            uri = namespaces[prefix] || @namespaces[prefix]
            if uri.nil?
              raise Moxml::XsltError,
                    "transform failed: undeclared prefix #{prefix.inspect}"
            end
            [uri, local]
          else
            ["", token]
          end
        end
      end

      def execute_message(instruction, frame)
        meta = instruction.meta
        text = if meta[:select_ast]
                 eval_expr(meta[:select_ast], frame)
                   .map { |item| Result.string_value(item) }.join
               else
                 execute_sequence(instruction.children, frame)
                   .map { |item| Result.string_value(item) }.join
               end
        if eval_avt(meta[:terminate_avt], frame) == "yes"
          raise Moxml::XsltError, "transform terminated: #{text}"
        end

        []
      end

      # --- Comments and processing instructions ----------------------

      def execute_comment(instruction, frame)
        meta = instruction.meta
        text = if meta[:select_ast]
                 eval_expr(meta[:select_ast], frame)
                   .map { |item| Result.string_value(item) }.join
               else
                 execute_sequence(instruction.children, frame)
                   .map { |item| Result.string_value(item) }.join
               end
        Result::CommentNode.new(text)
      end

      def execute_pi(instruction, frame)
        meta = instruction.meta
        target = eval_avt(meta[:name_avt], frame).strip
        if target.empty? || target.match?(Moxml::RactorLocal.regexp(/[^A-Za-z0-9_.-]/)) ||
            target.casecmp("xml").zero?
          raise Moxml::XsltError,
                "transform failed: invalid processing-instruction target #{target.inspect}"
        end
        content = if meta[:select_ast]
                    eval_expr(meta[:select_ast], frame)
                      .map { |item| Result.string_value(item) }.join
                  else
                    execute_sequence(instruction.children, frame)
                      .map { |item| Result.string_value(item) }.join
                  end
        Result::ProcessingInstructionNode.new(target, content.strip)
      end

      # --- Value helpers ---------------------------------------------

      def eval_avt(avt, frame)
        return "" if avt.nil?
        return avt.literal if avt.literal?

        avt.segments.map do |kind, value|
          if kind == :text
            value
          else
            eval_expr(value, frame).map { |item| Result.string_value(item) }.join(" ")
          end
        end.join
      end

      def string_value(item)
        Result.string_value(item)
      end

      # --- Result consolidation and temporary trees ------------------

      def append_items(parent, items)
        previous_atomic = false
        items.each do |item|
          case item
          when Result::AttributeNode
            if parent.is_a?(Result::ElementNode)
              parent.add_attribute(item)
            else
              raise Moxml::XsltError,
                    "transform failed: attribute node cannot be added to a document"
            end
            previous_atomic = false
          when Result::NamespaceNode
            if parent.is_a?(Result::ElementNode)
              parent.add_namespace_declaration(item.prefix, item.uri)
            end
            previous_atomic = false
          when Result::TextNode
            parent.add_text(item.value)
            previous_atomic = false
          when Result::DocumentNode
            append_items(parent, item.children)
            previous_atomic = false
          when Result::Node
            node = item.parent.nil? ? item : item.deep_copy
            parent.add_child(node)
            previous_atomic = false
          when Moxml::Node
            converted = Result.from_moxml(item)
            append_items(parent, [converted])
            previous_atomic = false
          else
            parent.add_text(" ") if previous_atomic
            parent.add_text(Result.string_value(item))
            previous_atomic = true
          end
        end
        parent
      end

      def build_temporary_tree(items)
        document = Result::DocumentNode.new
        append_items(document, items)
        temp_tree_to_xpath(document)
      end

      def temp_tree_to_xpath(document)
        return [@doc_context.create_document] if document.children.empty?

        xml = serialize_result_children(document)
        if document.children.one?(Result::ElementNode)
          begin
            return [@doc_context.parse(xml)]
          rescue Moxml::ParseError
            # Fall through to the wrapping parse.
          end
        end
        wrapper_xml =
          %(<#{TEMP_TREE_PREFIX}:#{TEMP_TREE_ELEMENT} xmlns:#{TEMP_TREE_PREFIX}="#{TEMP_TREE_NAMESPACE}">) +
          xml + "</#{TEMP_TREE_PREFIX}:#{TEMP_TREE_ELEMENT}>"
        [@doc_context.parse(wrapper_xml).root]
      rescue Moxml::ParseError => e
        raise Moxml::XsltError,
              "transform failed: cannot build temporary tree: #{e.message}"
      end

      def serialize_result_children(document)
        properties = OutputProperties.new(
          method: "xml", omit_xml_declaration: true, encoding: "UTF-8",
        )
        Serializer.new(properties).serialize(document)
      end

      def result_nodes_to_xpath(items)
        out = []
        items.each do |item|
          if item.is_a?(Result::Node)
            out.concat(result_node_to_xpath(item))
          else
            out << item
          end
        end
        out
      end

      def result_node_to_xpath(node)
        case node
        when Result::DocumentNode
          temp_tree_to_xpath(node)
        when Result::TextNode, Result::CommentNode,
             Result::ProcessingInstructionNode, Result::ElementNode
          xml = serialize_node_for_wrapper(node)
          wrapper = @doc_context.parse(
            "<__moxml_xslt_tmp__>#{xml}</__moxml_xslt_tmp__>",
          ).root
          wrapper.children.to_a
        else
          []
        end
      rescue Moxml::ParseError
        []
      end

      def serialize_node_for_wrapper(node)
        properties = OutputProperties.new(
          method: "xml", omit_xml_declaration: true, encoding: "UTF-8",
        )
        Serializer.new(properties).serialize(
          Result::DocumentNode.new([node.deep_copy]),
        )
      end

      # --- Type coercion ---------------------------------------------

      def coerce_to_type(sequence, as_type, _frame)
        return sequence if as_type.nil?

        type = as_type.strip
        occurrence = nil
        if type.end_with?("?", "*", "+")
          occurrence = type[-1]
          type = type[0..-2].strip
        end
        return [] if type == "empty-sequence()"

        check_cardinality!(sequence, occurrence, as_type)

        if type == "item()"
          return sequence
        end

        target = atomic_type_for(type)
        if target
          return sequence.map { |item| cast_item_to(item, target) }
        end

        if type.match?(Moxml::RactorLocal.regexp(/\A(node|element|attribute|document-node|text|comment|processing-instruction)\(/))
          converted = result_nodes_to_xpath(sequence)
          validate_node_type!(converted, type, as_type)
          return converted
        end

        result_nodes_to_xpath(sequence)
      end

      def check_cardinality!(sequence, occurrence, as_type)
        ok = case occurrence
             when nil then sequence.size == 1
             when "?" then sequence.size <= 1
             when "+" then !sequence.empty?
             else true
             end
        return if ok

        raise Moxml::XsltError,
              "transform failed: value does not match declared type #{as_type}"
      end

      def atomic_type_for(type)
        if type.include?(":")
          prefix, local = type.split(":", 2)
          return nil unless %w[xs xsd].include?(prefix)
          return :anyAtomicType if local == "anyAtomicType"

          XPath2::Atomic::XSD_TYPE_NAMES[local]
        end
      end

      def cast_item_to(item, target)
        atomic = if item.is_a?(XPath2::Atomic)
                   item
                 elsif item.is_a?(Moxml::Node) || item.is_a?(Result::Node)
                   XPath2::Atomic.new(:untypedAtomic, Result.string_value(item))
                 else
                   XPath2::Atomic.new(:untypedAtomic, item.to_s)
                 end
        return atomic if target == :anyAtomicType

        XPath2::Atomic.cast(atomic, target)
      rescue Moxml::XPath::Error => e
        raise Moxml::XsltError, "transform failed: #{e.message}"
      end

      def validate_node_type!(items, type, as_type)
        valid = items.all? do |item|
          case type
          when Moxml::RactorLocal.regexp(/\Anode\(\)/) then item.is_a?(Moxml::Node)
          when Moxml::RactorLocal.regexp(/\Aelement\(/) then item.is_a?(Moxml::Element)
          when Moxml::RactorLocal.regexp(/\Aattribute\(/) then item.is_a?(Moxml::Attribute)
          when Moxml::RactorLocal.regexp(/\Adocument-node\(/) then item.is_a?(Moxml::Document)
          when Moxml::RactorLocal.regexp(/\Atext\(\)/) then item.is_a?(Moxml::Text) || item.is_a?(Moxml::Cdata)
          when Moxml::RactorLocal.regexp(/\Acomment\(\)/) then item.is_a?(Moxml::Comment)
          when Moxml::RactorLocal.regexp(/\Aprocessing-instruction\(/)
            item.is_a?(Moxml::ProcessingInstruction)
          else true
          end
        end
        return if valid

        raise Moxml::XsltError,
              "transform failed: value does not match declared type #{as_type}"
      end
    end
  end
end
