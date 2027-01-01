# frozen_string_literal: true

module Moxml
  module XSLT2
    # Parses stylesheet modules (xsl:stylesheet / xsl:transform,
    # xsl:import, xsl:include) and compiles them into the instruction
    # tree and declaration tables executed by {Runtime}.
    class Compiler
      RESERVED_PREFIXES = %w[xml xmlns].freeze
      QUOTE_CHARS = ["'", '"'].freeze
      OPENING_BRACKETS = ["(", "["].freeze
      CLOSING_BRACKETS = [")", "]"].freeze

      SUPPORTED_INSTRUCTIONS = %w[
        text value-of sequence apply-templates call-template apply-imports
        next-match for-each for-each-group if choose variable param element
        attribute copy copy-of comment processing-instruction number
        analyze-string result-document document message namespace fallback
        matching-substring non-matching-substring when otherwise sort
        with-param
      ].freeze

      KEYWORDS = %w[
        and or div idiv mod is to for in return let some every satisfies
        then else if eq ne lt le gt ge union intersect except instance treat
        as cast castable of
      ].freeze

      OUTPUT_ATTRIBUTES = {
        "method" => :method,
        "version" => :version,
        "encoding" => :encoding,
        "omit-xml-declaration" => :omit_xml_declaration,
        "standalone" => :standalone,
        "indent" => :indent,
        "media-type" => :media_type,
        "doctype-public" => :doctype_public,
        "doctype-system" => :doctype_system,
      }.freeze

      DECIMAL_FORMAT_ATTRIBUTES = {
        "decimal-separator" => :decimal_separator,
        "grouping-separator" => :grouping_separator,
        "infinity" => :infinity,
        "NaN" => :nan,
        "minus-sign" => :minus_sign,
        "percent" => :percent,
        "per-mille" => :per_mille,
        "zero-digit" => :zero_digit,
        "digit" => :digit,
        "pattern-separator" => :pattern_separator,
      }.freeze

      ModuleNode = Struct.new(:root, :document, :base_uri, :imports, :includes)

      attr_reader :context, :base_uri, :resolver

      def initialize(context: nil, base_uri: nil, resolver: nil,
                     functions: nil)
        @context = context || ::Moxml.new
        @base_uri = base_uri
        @resolver = resolver
        @host_functions = functions || {}
      end

      def compile(source)
        document = source.is_a?(Moxml::Document) ? source : @context.parse(source.to_s)
        root = stylesheet_root(document)
        version = parse_version(root)
        @xpath_version = if version >= 3.0
                           [version, 3.1].min
                         else
                           2.0
                         end

        @templates = []
        @named_templates = {}
        @functions = {}
        @attribute_sets = {}
        @keys = []
        @globals = []
        @outputs = {}
        @character_maps = {}
        @decimal_formats = {}
        @strip_rules = []
        @namespaces = {}
        @module_roots = []
        @precedence = 0
        @order = 0
        @include_counter = 0

        node = build_module(document, @base_uri, root, [])
        process_module(node)

        CompiledStylesheet.new(
          {
            version: version,
            xpath_version: @xpath_version,
            namespaces: @namespaces,
            templates: @templates,
            named_templates: @named_templates,
            functions: @functions,
            attribute_sets: @attribute_sets,
            keys: @keys,
            globals: @globals,
            outputs: @outputs,
            character_maps: @character_maps,
            decimal_formats: @decimal_formats,
            strip_rules: @strip_rules,
            base_uri: @base_uri,
            resolver: @resolver,
            context: @context,
            source_document: document,
            host_functions: @host_functions,
          },
        )
      rescue Moxml::XPath::Error => e
        raise Moxml::XsltError, "stylesheet compile failed: #{e.message}"
      end

      private

      # --- Module graph and declarations -----------------------------

      def stylesheet_root(document)
        root = document.is_a?(Moxml::Document) ? document.root : document
        unless root.is_a?(Moxml::Element) &&
            root.namespace_uri == XSLT_NAMESPACE &&
            %w[stylesheet transform].include?(root.name)
          raise Moxml::XsltError,
                "stylesheet compile failed: root element is not " \
                "xsl:stylesheet or xsl:transform"
        end
        root
      end

      def parse_version(root)
        value = plain_attr(root, "version")
        if value.nil? || value.strip.empty?
          raise Moxml::XsltError,
                "stylesheet compile failed: xsl:stylesheet requires @version"
        end

        Float(value)
      rescue ArgumentError
        raise Moxml::XsltError,
              "stylesheet compile failed: invalid version #{value.inspect}"
      end

      def build_module(document, module_base_uri, root, stack)
        key = module_base_uri.to_s
        key = "document:#{document.object_id}" if key.empty?
        if stack.include?(key)
          raise Moxml::XsltError,
                "stylesheet compile failed: circular include/import of #{key}"
        end

        node = ModuleNode.new(root, document, module_base_uri, [], [])
        new_stack = stack + [key]
        root.children.each do |child|
          next unless xsl_element?(child)

          case child.name
          when "import"
            node.imports << load_child_module(child, module_base_uri, new_stack)
          when "include"
            node.includes << load_child_module(child, module_base_uri, new_stack)
          end
        end
        node
      end

      def load_child_module(element, current_base, stack)
        href = plain_attr(element, "href")
        if href.nil? || href.empty?
          raise Moxml::XsltError,
                "stylesheet compile failed: xsl:#{element.name} requires @href"
        end

        content, child_base = resolve_module_source(href, current_base)
        document = @context.parse(content)
        root = stylesheet_root(document)
        build_module(document, child_base, root, stack)
      rescue Moxml::ParseError => e
        raise Moxml::XsltError,
              "stylesheet compile failed: cannot parse module #{href.inspect}: #{e.message}"
      end

      def resolve_module_source(href, current_base)
        if @resolver
          content = @resolver.call(href, current_base)
          if content.nil?
            raise Moxml::XsltError,
                  "stylesheet compile failed: cannot resolve module #{href.inspect}"
          end

          return [content.to_s, resolve_path(href, current_base)]
        end

        path = resolve_path(href, current_base)
        unless File.file?(path)
          raise Moxml::XsltError,
                "stylesheet compile failed: module not found: #{href.inspect}"
        end

        [File.read(path), path]
      end

      def resolve_path(href, current_base)
        href = href.delete_prefix("file://")
        return href if href.match?(Moxml::RactorLocal.regexp(/\A[a-z][a-z0-9+.-]*:\/\//i))

        base = current_base.to_s
        base = base.delete_prefix("file://")
        if base.empty?
          File.expand_path(href, Dir.pwd)
        else
          File.expand_path(href, File.dirname(base))
        end
      end

      def process_module(node)
        merge_module_namespaces(node.root)
        imports = collect_imports(node, [])
        imports.each { |import_node| process_module(import_node) }
        @precedence += 1
        precedence = @precedence
        process_declarations(node, precedence, [])
      end

      def collect_imports(node, seen)
        return [] if seen.include?(node.object_id)

        seen << node.object_id
        result = node.imports.dup
        node.includes.each { |include_node| result.concat(collect_imports(include_node, seen)) }
        result
      end

      def process_declarations(node, precedence, seen)
        merge_module_namespaces(node.root)
        if seen.include?(node.object_id)
          raise Moxml::XsltError,
                "stylesheet compile failed: circular xsl:include"
        end

        seen = seen + [node.object_id]
        node.root.children.each do |child|
          next unless xsl_element?(child)

          case child.name
          when "import"
            next
          when "include"
            include_node = node.includes.shift
            process_declarations(include_node, precedence, seen) if include_node
          when "template"
            add_template(child, precedence)
          when "function"
            add_function(child, precedence)
          when "variable", "param"
            add_global(child, precedence)
          when "attribute-set"
            add_attribute_set(child, precedence)
          when "key"
            add_key(child, precedence)
          when "output"
            add_output(child, precedence)
          when "character-map"
            add_character_map(child)
          when "decimal-format"
            add_decimal_format(child)
          when "strip-space"
            add_strip_rule(child, :strip, precedence)
          when "preserve-space"
            add_strip_rule(child, :preserve, precedence)
          when "namespace-alias", "import-schema"
            raise Moxml::XsltError,
                  "stylesheet compile failed: xsl:#{child.name} is not supported"
          else
            raise Moxml::XsltError,
                  "stylesheet compile failed: unsupported top-level instruction " \
                  "xsl:#{child.name}"
          end
        end
      end

      # Merge every in-scope namespace binding in a module into the
      # runtime namespace map; declarations closer to the root win.
      def merge_module_namespaces(root)
        return if @module_roots.include?(root.object_id)

        @module_roots << root.object_id
        stack = [root]
        until stack.empty?
          element = stack.pop
          element_namespaces(element).each do |prefix, uri|
            @namespaces[prefix] = uri unless @namespaces.key?(prefix)
          end
          element.children.each do |child|
            stack << child if child.is_a?(Moxml::Element)
          end
        end
      end

      def add_template(element, precedence)
        namespaces = element_namespaces(element)
        match = plain_attr(element, "match")
        name = plain_attr(element, "name")
        if match.nil? && name.nil?
          raise Moxml::XsltError,
                "stylesheet compile failed: xsl:template requires match or name"
        end

        patterns = match ? compile_pattern(match, element) : nil
        modes = parse_template_modes(plain_attr(element, "mode"), namespaces)
        priority = plain_attr(element, "priority")
        priority = priority.nil? ? nil : Float(priority)
        params, body = extract_params_and_body(element)
        rule = TemplateRule.new(
          patterns: patterns,
          name: if name
                  expanded_qname(name, namespaces,
                                 what: "template name")
                end,
          modes: modes,
          priority: priority,
          params: params,
          body: body,
          import_precedence: precedence,
          order: next_order,
        )
        @templates << rule
        return unless rule.name

        existing = @named_templates[rule.name]
        if existing.nil? || precedence >= existing.import_precedence
          @named_templates[rule.name] = rule
        end
      end

      def add_function(element, precedence)
        namespaces = element_namespaces(element)
        lexical = plain_attr(element, "name")
        if lexical.nil? || lexical.empty?
          raise Moxml::XsltError,
                "stylesheet compile failed: xsl:function requires @name"
        end

        if lexical.include?(":")
          name = expanded_qname(lexical, namespaces, what: "function name")
        else
          uri = namespaces[""]
          if uri.nil? || uri.empty? || uri == XSLT_NAMESPACE
            raise Moxml::XsltError,
                  "stylesheet compile failed: xsl:function name #{lexical.inspect} " \
                  "must be in a namespace"
          end

          name = "{#{uri}}#{lexical}"
        end
        params, body = extract_params_and_body(element)
        function = FunctionDef.new(
          name: name,
          lexical_name: lexical,
          params: params,
          as_type: plain_attr(element, "as"),
          body: body,
          import_precedence: precedence,
          order: next_order,
        )
        existing = @functions[name]
        if existing.nil? || precedence >= existing.import_precedence
          @functions[name] = function
        end
      end

      def extract_params_and_body(element)
        children = element.children.to_a
        params = []
        index = 0
        while index < children.size
          child = children[index]
          if ignored_stylesheet_node?(child)
            index += 1
            next
          end
          break unless xsl_element?(child) && child.name == "param"

          params << compile_binding(child, :param)
          index += 1
        end
        preserve = xml_space_preserve?(element, false)
        body = compile_nodes(children[index..] || [], element, preserve)
        [params, body]
      end

      def add_global(element, precedence)
        binding = compile_binding(element, element.name.to_sym)
        name = binding.attrs[:name]
        existing = @globals.find { |decl| decl.name == name }
        decl = GlobalDecl.new(
          kind: binding.kind,
          name: name,
          select_ast: binding.attrs[:select_ast],
          content: binding.children,
          as_type: binding.attrs[:as_type],
          import_precedence: precedence,
          order: next_order,
        )
        if existing
          if precedence >= existing.import_precedence
            @globals[@globals.index(existing)] = decl
          end
        else
          @globals << decl
        end
      end

      def add_attribute_set(element, precedence)
        namespaces = element_namespaces(element)
        name = expanded_qname(required_attr(element, "name"), namespaces,
                              what: "attribute-set name")
        uses = parse_qname_list(plain_attr(element, "use-attribute-sets"),
                                namespaces, what: "attribute-set name")
        preserve = xml_space_preserve?(element, false)
        instructions = compile_nodes(element.children.to_a, element, preserve)
        definition = AttributeSetDef.new(
          name: name,
          use_attribute_sets: uses,
          instructions: instructions,
          import_precedence: precedence,
          order: next_order,
        )
        existing = @attribute_sets[name]
        if existing.nil? || precedence > existing.import_precedence
          @attribute_sets[name] = definition
        elsif precedence == existing.import_precedence
          # Same precedence: merge by appending later instructions.
          existing.instructions = existing.instructions + instructions
          existing.use_attribute_sets = existing.use_attribute_sets + uses
        end
      end

      def add_key(element, precedence)
        namespaces = element_namespaces(element)
        name = expanded_qname(required_attr(element, "name"), namespaces,
                              what: "key name")
        match = required_attr(element, "match")
        use = required_attr(element, "use")
        @keys << KeyDef.new(
          name: name,
          match_pattern: compile_pattern(match, element),
          use_ast: parse_xpath(use, element),
          collation: plain_attr(element, "collation"),
          import_precedence: precedence,
          order: next_order,
        )
      end

      def add_output(element, _precedence)
        namespaces = element_namespaces(element)
        name = plain_attr(element, "name") || ""
        properties = {}
        OUTPUT_ATTRIBUTES.each do |attribute, key|
          value = plain_attr(element, attribute)
          next if value.nil?

          properties[key] = case key
                            when :omit_xml_declaration, :indent
                              value == "yes"
                            when :standalone
                              value == "omit" ? nil : value
                            else value
                            end
        end
        cdata = plain_attr(element, "cdata-section-elements")
        if cdata
          properties[:cdata_section_elements] = parse_cdata_names(cdata, namespaces)
        end
        maps = plain_attr(element, "use-character-maps")
        if maps
          properties[:use_character_maps] = maps.split(Moxml::RactorLocal.regexp(/\s+/)).reject(&:empty?)
        end
        item_separator = plain_attr(element, "item-separator")
        properties[:item_separator] = item_separator if item_separator
        @outputs[name] = (@outputs[name] || {}).merge(properties)
      end

      def add_character_map(element)
        name = required_attr(element, "name")
        map = (@character_maps[name] || {}).dup
        element.children.each do |child|
          next unless xsl_element?(child) && child.name == "output-character"

          character = plain_attr(child, "character")
          string = plain_attr(child, "string")
          next if character.nil? || string.nil?

          map[character] = string
        end
        @character_maps[name] = map
      end

      def add_decimal_format(element)
        name = plain_attr(element, "name") || ""
        format = (@decimal_formats[name] || {}).dup
        DECIMAL_FORMAT_ATTRIBUTES.each do |attribute, key|
          value = plain_attr(element, attribute)
          format[key] = value unless value.nil?
        end
        @decimal_formats[name] = format
      end

      def add_strip_rule(element, kind, precedence)
        namespaces = element_namespaces(element)
        tokens = required_attr(element, "elements").split(Moxml::RactorLocal.regexp(/\s+/)).reject(&:empty?)
        tokens.each do |token|
          prefix, local = parse_name_test(token, namespaces)
          @strip_rules << StripSpaceRule.new(
            kind: kind, prefix: prefix, local: local,
            precedence: precedence, order: next_order
          )
        end
      end

      def parse_name_test(token, namespaces)
        if token == "*"
          ["*", "*"]
        elsif token.start_with?("*:")
          ["*", token[2..]]
        elsif token.end_with?(":*")
          prefix = token[0..-3]
          [resolve_prefix_uri(prefix, namespaces, "strip-space"), "*"]
        elsif token.include?(":")
          prefix, local = token.split(":", 2)
          [resolve_prefix_uri(prefix, namespaces, "strip-space"), local]
        else
          [nil, token]
        end
      end

      def resolve_prefix_uri(prefix, namespaces, what)
        uri = namespaces[prefix]
        if uri.nil?
          raise Moxml::XsltError,
                "stylesheet compile failed: undeclared prefix #{prefix.inspect} " \
                "in #{what}"
        end
        uri
      end

      def parse_cdata_names(value, namespaces)
        value.split(Moxml::RactorLocal.regexp(/\s+/)).reject(&:empty?).map do |token|
          qualified = expanded_qname(token, namespaces, what: "cdata-section-elements")
          if qualified.start_with?("{")
            uri, local = qualified[1..].split("}", 2)
            [uri, local]
          else
            ["", qualified]
          end
        end
      end

      def next_order
        @order += 1
      end

      # --- Content compilation ---------------------------------------

      def compile_nodes(children, _parent_element, preserve_space)
        children.filter_map do |child|
          case child
          when Moxml::Text, Moxml::Cdata
            text = child.content.to_s
            if preserve_space || !text.match?(Moxml::RactorLocal.regexp(/\A\s*\z/))
              Instruction.new(kind: :text, attrs: {}, children: [],
                              meta: { text: text })
            end
          when Moxml::Element
            compile_element(child, preserve_space)
          end
        end
      end

      def compile_element(element, inherited_preserve)
        return nil unless element.is_a?(Moxml::Element)

        if xsl_element?(element)
          compile_xsl_instruction(element, inherited_preserve)
        elsif extension_element?(element)
          raise Moxml::XsltError,
                "stylesheet compile failed: unsupported extension element " \
                "#{element.expanded_name}"
        else
          compile_literal_element(element, inherited_preserve)
        end
      end

      def compile_literal_element(element, inherited_preserve)
        namespaces = element_namespaces(element)
        excluded = excluded_result_prefixes(element)
        ns_declarations = {}
        unless excluded == :all
          namespaces.each do |prefix, uri|
            next if RESERVED_PREFIXES.include?(prefix)
            next if uri == XSLT_NAMESPACE || uri.empty?
            next if excluded.include?(prefix)

            ns_declarations[prefix] = uri
          end
        end

        attributes = []
        use_sets = []
        element.attributes.each do |attribute|
          ns = attribute.namespace
          uri = ns&.uri.to_s
          if uri == XSLT_NAMESPACE
            case attribute.name
            when "use-attribute-sets"
              use_sets = parse_qname_list(attribute.value, namespaces,
                                          what: "use-attribute-sets")
            end
            next
          end
          attributes << LiteralAttribute.new(
            name: attribute.name,
            prefix: ns&.prefix,
            namespace_uri: ns&.uri,
            avt: compile_avt(attribute.value, element),
          )
        end

        preserve = xml_space_preserve?(element, inherited_preserve)
        content = compile_nodes(element.children.to_a, element, preserve)
        Instruction.new(
          kind: :literal_element,
          attrs: {},
          children: content,
          meta: {
            name: element.name,
            prefix: element.namespace_prefix,
            namespace_uri: element.namespace_uri,
            namespace_declarations: ns_declarations,
            attributes: attributes,
            use_attribute_sets: use_sets,
          },
        )
      end

      def excluded_result_prefixes(element)
        values = []
        current = element
        while current.is_a?(Moxml::Element)
          value = plain_attr(current, "exclude-result-prefixes")
          value ||= xsl_attr(current, "exclude-result-prefixes")
          values << value if value
          current = current.parent
        end
        prefixes = []
        all = false
        default = false
        values.each do |value|
          value.split(Moxml::RactorLocal.regexp(/\s+/)).each do |token|
            case token
            when "#all" then all = true
            when "#default" then default = true
            when "" then nil
            else prefixes << token
            end
          end
        end
        return :all if all

        prefixes << "" if default
        prefixes
      end

      def extension_element?(element)
        uri = element.namespace_uri.to_s
        return false if uri.empty?

        namespaces = element_namespaces(element)
        current = element
        while current.is_a?(Moxml::Element)
          value = plain_attr(current, "extension-element-prefixes")
          value ||= xsl_attr(current, "extension-element-prefixes")
          if value
            found = value.split(Moxml::RactorLocal.regexp(/\s+/)).any? do |token|
              if token == "#default"
                namespaces[""] == uri
              elsif !token.empty?
                namespaces[token] == uri
              else
                false
              end
            end
            return true if found
          end
          current = current.parent
        end
        false
      end

      def compile_xsl_instruction(element, inherited_preserve)
        local = element.name
        namespaces = element_namespaces(element)
        preserve = xml_space_preserve?(element, inherited_preserve)

        case local
        when "text"
          text = element.children.select do |child|
            child.is_a?(Moxml::Text) || child.is_a?(Moxml::Cdata)
          end.map { |child| child.content.to_s }.join
          Instruction.new(kind: :text, attrs: {}, children: [],
                          meta: { text: text })
        when "value-of"
          compile_value_of(element)
        when "sequence"
          Instruction.new(
            kind: :sequence, attrs: {},
            children: [],
            meta: { select_ast: parse_xpath(required_attr(element, "select"), element) }
          )
        when "apply-templates"
          compile_apply_templates(element)
        when "call-template"
          compile_call_template(element, namespaces)
        when "apply-imports"
          Instruction.new(kind: :apply_imports, attrs: {}, children: [],
                          meta: { with_params: compile_with_params(element) })
        when "next-match"
          Instruction.new(kind: :next_match, attrs: {}, children: [],
                          meta: { with_params: compile_with_params(element) })
        when "for-each"
          compile_for_each(element, preserve)
        when "for-each-group"
          compile_for_each_group(element, preserve)
        when "if"
          Instruction.new(
            kind: :if, attrs: {}, children: compile_nodes(element.children.to_a,
                                                          element, preserve),
            meta: { test_ast: parse_xpath(required_attr(element, "test"), element) }
          )
        when "choose"
          compile_choose(element, preserve)
        when "variable", "param"
          compile_binding(element, local.to_sym)
        when "element"
          compile_element_instruction(element, namespaces, preserve)
        when "attribute"
          compile_attribute_instruction(element, preserve)
        when "copy"
          compile_copy_instruction(element, preserve)
        when "copy-of"
          copy_namespaces = plain_attr(element, "copy-namespaces") != "no"
          Instruction.new(
            kind: :copy_of, attrs: {}, children: [],
            meta: {
              select_ast: parse_xpath(required_attr(element, "select"), element),
              copy_namespaces: copy_namespaces,
            }
          )
        when "comment"
          Instruction.new(
            kind: :comment, attrs: {},
            children: plain_attr(element, "select") ? [] : compile_nodes(element.children.to_a, element, preserve),
            meta: { select_ast: plain_attr(element, "select") ? parse_xpath(plain_attr(element, "select"), element) : nil }
          )
        when "processing-instruction"
          Instruction.new(
            kind: :processing_instruction, attrs: {},
            children: plain_attr(element, "select") ? [] : compile_nodes(element.children.to_a, element, preserve),
            meta: {
              name_avt: compile_avt(required_attr(element, "name"), element),
              select_ast: plain_attr(element, "select") ? parse_xpath(plain_attr(element, "select"), element) : nil,
            }
          )
        when "number"
          compile_number(element)
        when "analyze-string"
          compile_analyze_string(element, preserve)
        when "result-document", "document"
          compile_result_document(element, namespaces, preserve)
        when "message"
          Instruction.new(
            kind: :message, attrs: {},
            children: compile_nodes(element.children.to_a, element, preserve),
            meta: {
              select_ast: plain_attr(element, "select") ? parse_xpath(plain_attr(element, "select"), element) : nil,
              terminate_avt: compile_avt(plain_attr(element, "terminate") || "no", element),
            }
          )
        when "namespace"
          Instruction.new(
            kind: :namespace, attrs: {},
            children: plain_attr(element, "select") ? [] : compile_nodes(element.children.to_a, element, preserve),
            meta: {
              name_avt: compile_avt(required_attr(element, "name"), element),
              select_ast: plain_attr(element, "select") ? parse_xpath(plain_attr(element, "select"), element) : nil,
            }
          )
        when "fallback"
          nil
        when "sort", "with-param", "matching-substring", "non-matching-substring",
             "when", "otherwise"
          raise Moxml::XsltError,
                "stylesheet compile failed: xsl:#{local} is not allowed here"
        else
          if SUPPORTED_INSTRUCTIONS.include?(local)
            raise Moxml::XsltError,
                  "stylesheet compile failed: unsupported xsl:#{local}"
          end
          raise Moxml::XsltError,
                "stylesheet compile failed: unknown XSLT instruction xsl:#{local}"
        end
      end

      def compile_value_of(element)
        select = plain_attr(element, "select")
        separator = plain_attr(element, "separator")
        content = if select
                    []
                  else
                    compile_nodes(element.children.to_a, element,
                                  xml_space_preserve?(element, false))
                  end
        Instruction.new(
          kind: :value_of,
          attrs: {},
          children: content,
          meta: {
            select_ast: select ? parse_xpath(select, element) : nil,
            separator_avt: separator ? compile_avt(separator, element) : nil,
            default_separator: select ? " " : "",
          },
        )
      end

      def compile_apply_templates(element)
        select = plain_attr(element, "select") || "child::node()"
        mode = plain_attr(element, "mode")
        sorts, with_params = sorts_and_with_params(element)
        Instruction.new(
          kind: :apply_templates, attrs: {}, children: [],
          meta: {
            select_ast: parse_xpath(select, element),
            mode_spec: parse_apply_mode(mode, element),
            sorts: sorts,
            with_params: with_params,
          }
        )
      end

      def compile_call_template(element, namespaces)
        name = expanded_qname(required_attr(element, "name"), namespaces,
                              what: "call-template name")
        Instruction.new(
          kind: :call_template, attrs: {}, children: [],
          meta: { name: name, with_params: compile_with_params(element) }
        )
      end

      def compile_for_each(element, preserve)
        sorts, content_children = sorts_and_content(element)
        content = compile_nodes(content_children, element, preserve)
        Instruction.new(
          kind: :for_each, attrs: {}, children: content,
          meta: {
            select_ast: parse_xpath(required_attr(element, "select"), element),
            sorts: sorts,
          }
        )
      end

      def compile_for_each_group(element, preserve)
        select = required_attr(element, "select")
        group_by = plain_attr(element, "group-by")
        group_adjacent = plain_attr(element, "group-adjacent")
        group_start = plain_attr(element, "group-starting-with")
        group_end = plain_attr(element, "group-ending-with")
        specified = [group_by, group_adjacent, group_start, group_end].compact
        if specified.size != 1
          raise Moxml::XsltError,
                "stylesheet compile failed: xsl:for-each-group needs exactly " \
                "one grouping attribute"
        end

        sorts, others = sorts_and_content(element)
        content = compile_nodes(others, element, preserve)
        group = if group_by
                  { kind: :by, ast: parse_xpath(group_by, element) }
                elsif group_adjacent
                  { kind: :adjacent, ast: parse_xpath(group_adjacent, element) }
                elsif group_start
                  { kind: :starting_with, pattern: compile_pattern(group_start, element) }
                else
                  { kind: :ending_with, pattern: compile_pattern(group_end, element) }
                end
        Instruction.new(
          kind: :for_each_group, attrs: {}, children: content,
          meta: {
            select_ast: parse_xpath(select, element),
            group: group,
            composite: plain_attr(element, "composite") == "yes",
            sorts: sorts,
          }
        )
      end

      def compile_choose(element, preserve)
        branches = []
        otherwise = nil
        element.children.each do |child|
          next if ignored_stylesheet_node?(child) && !child.is_a?(Moxml::Element)
          next unless child.is_a?(Moxml::Element)

          unless xsl_element?(child)
            raise Moxml::XsltError,
                  "stylesheet compile failed: xsl:choose allows only " \
                  "xsl:when/xsl:otherwise children"
          end

          case child.name
          when "when"
            if otherwise
              raise Moxml::XsltError,
                    "stylesheet compile failed: xsl:when after xsl:otherwise"
            end
            test_ast = parse_xpath(required_attr(child, "test"), child)
            body = compile_nodes(child.children.to_a, child,
                                 xml_space_preserve?(child, preserve))
            branches << [test_ast, body]
          when "otherwise"
            otherwise = compile_nodes(child.children.to_a, child,
                                      xml_space_preserve?(child, preserve))
          else
            raise Moxml::XsltError,
                  "stylesheet compile failed: xsl:choose allows only " \
                  "xsl:when/xsl:otherwise children"
          end
        end
        Instruction.new(kind: :choose, attrs: {}, children: [],
                        meta: { branches: branches, otherwise: otherwise || [] })
      end

      def compile_element_instruction(element, namespaces, preserve)
        use_sets = parse_qname_list(plain_attr(element, "use-attribute-sets"),
                                    namespaces, what: "use-attribute-sets")
        Instruction.new(
          kind: :element, attrs: {},
          children: compile_nodes(element.children.to_a, element, preserve),
          meta: {
            name_avt: compile_avt(required_attr(element, "name"), element),
            namespace_avt: plain_attr(element, "namespace") ? compile_avt(plain_attr(element, "namespace"), element) : nil,
            use_attribute_sets: use_sets,
            namespaces: namespaces,
          }
        )
      end

      def compile_attribute_instruction(element, preserve)
        select = plain_attr(element, "select")
        separator = plain_attr(element, "separator")
        content = if select
                    []
                  else
                    compile_nodes(element.children.to_a, element,
                                  xml_space_preserve?(element, preserve))
                  end
        Instruction.new(
          kind: :attribute, attrs: {}, children: content,
          meta: {
            name_avt: compile_avt(required_attr(element, "name"), element),
            namespace_avt: plain_attr(element, "namespace") ? compile_avt(plain_attr(element, "namespace"), element) : nil,
            select_ast: select ? parse_xpath(select, element) : nil,
            separator_avt: separator ? compile_avt(separator, element) : nil,
          }
        )
      end

      def compile_copy_instruction(element, preserve)
        select = plain_attr(element, "select")
        Instruction.new(
          kind: :copy, attrs: {},
          children: compile_nodes(element.children.to_a, element, preserve),
          meta: {
            select_ast: select ? parse_xpath(select, element) : nil,
            copy_namespaces: plain_attr(element, "copy-namespaces") != "no",
          }
        )
      end

      def compile_number(element)
        Instruction.new(
          kind: :number, attrs: {}, children: [],
          meta: {
            level: plain_attr(element, "level") || "single",
            value_ast: plain_attr(element, "value") ? parse_xpath(plain_attr(element, "value"), element) : nil,
            count_pattern: plain_attr(element, "count") ? compile_pattern(plain_attr(element, "count"), element) : nil,
            from_pattern: plain_attr(element, "from") ? compile_pattern(plain_attr(element, "from"), element) : nil,
            format_avt: compile_avt(plain_attr(element, "format") || "1", element),
            grouping_separator_avt: compile_avt(plain_attr(element, "grouping-separator") || "", element),
            grouping_size_avt: compile_avt(plain_attr(element, "grouping-size") || "0", element),
            ordinal_avt: compile_avt(plain_attr(element, "ordinal") || "no", element),
            namespaces: element_namespaces(element),
          }
        )
      end

      def compile_analyze_string(element, preserve)
        matching = nil
        non_matching = nil
        element.children.each do |child|
          next unless child.is_a?(Moxml::Element)
          next unless xsl_element?(child)

          case child.name
          when "matching-substring"
            matching = compile_nodes(child.children.to_a, child,
                                     xml_space_preserve?(child, preserve))
          when "non-matching-substring"
            non_matching = compile_nodes(child.children.to_a, child,
                                         xml_space_preserve?(child, preserve))
          end
        end
        Instruction.new(
          kind: :analyze_string, attrs: {}, children: [],
          meta: {
            select_ast: parse_xpath(required_attr(element, "select"), element),
            regex_avt: compile_avt(required_attr(element, "regex"), element),
            flags_avt: plain_attr(element, "flags") ? compile_avt(plain_attr(element, "flags"), element) : nil,
            matching: matching,
            non_matching: non_matching,
          }
        )
      end

      def compile_result_document(element, namespaces, preserve)
        attributes = {}
        (OUTPUT_ATTRIBUTES.keys + %w[cdata-section-elements use-character-maps
                                     item-separator format]).each do |name|
          value = plain_attr(element, name)
          attributes[name] = compile_avt(value, element) if value
        end
        Instruction.new(
          kind: :result_document, attrs: {},
          children: compile_nodes(element.children.to_a, element, preserve),
          meta: {
            href_avt: plain_attr(element, "href") ? compile_avt(plain_attr(element, "href"), element) : nil,
            attributes: attributes,
            namespaces: namespaces,
          }
        )
      end

      def compile_binding(element, kind)
        select = plain_attr(element, "select")
        as_type = plain_attr(element, "as")
        if select
          select_ast = parse_xpath(select, element)
          content = []
        else
          select_ast = nil
          preserve = xml_space_preserve?(element, false)
          content = compile_nodes(element.children.to_a, element, preserve)
        end
        Instruction.new(
          kind: kind,
          attrs: { name: required_attr(element, "name"),
                   select_ast: select_ast,
                   as_type: as_type },
          children: content,
          meta: { namespaces: element_namespaces(element) },
        )
      end

      def compile_with_params(element)
        element.children.filter_map do |child|
          next unless xsl_element?(child) && child.name == "with-param"

          compile_with_param(child)
        end
      end

      def compile_with_param(child)
        name = required_attr(child, "name")
        select = plain_attr(child, "select")
        select_ast = select ? parse_xpath(select, child) : nil
        content = if select_ast
                    []
                  else
                    compile_nodes(child.children.to_a, child,
                                  xml_space_preserve?(child, false))
                  end
        WithParam.new(
          name: name, select_ast: select_ast, content: content,
          as_type: plain_attr(child, "as"),
          tunnel: plain_attr(child, "tunnel") == "yes"
        )
      end

      def sorts_and_with_params(element)
        sorts = []
        params = []
        element.children.each do |child|
          next if ignored_stylesheet_node?(child)

          if xsl_element?(child) && child.name == "sort"
            sorts << compile_sort(child)
          elsif xsl_element?(child) && child.name == "with-param"
            params << compile_with_param(child)
          elsif child.is_a?(Moxml::Element)
            raise Moxml::XsltError,
                  "stylesheet compile failed: xsl:#{element.name} does not " \
                  "allow #{child.expanded_name} children"
          end
        end
        [sorts, params]
      end

      def sorts_and_content(element)
        sorts = []
        others = []
        element.children.each do |child|
          next if ignored_stylesheet_node?(child)

          if xsl_element?(child) && child.name == "sort"
            sorts << compile_sort(child)
          elsif xsl_element?(child) && child.name == "with-param"
            raise Moxml::XsltError,
                  "stylesheet compile failed: xsl:with-param is not allowed " \
                  "in xsl:#{element.name}"
          else
            others << child
          end
        end
        [sorts, others]
      end

      def compile_sort(element)
        select = plain_attr(element, "select")
        SortSpec.new(
          select_ast: select ? parse_xpath(select, element) : parse_xpath(".", element),
          order_avt: compile_avt(plain_attr(element, "order") || "ascending", element),
          data_type_avt: compile_avt(plain_attr(element, "data-type") || "text", element),
          collation_avt: plain_attr(element, "collation") ? compile_avt(plain_attr(element, "collation"), element) : nil,
          lang_avt: plain_attr(element, "lang") ? compile_avt(plain_attr(element, "lang"), element) : nil,
          stable_avt: plain_attr(element, "stable") ? compile_avt(plain_attr(element, "stable"), element) : nil,
        )
      end

      # --- Attribute value templates ----------------------------------

      def compile_avt(value, element)
        text = value.to_s
        segments = []
        buffer = +""
        index = 0
        while index < text.length
          char = text[index]
          if char == "{"
            if text[index + 1] == "{"
              buffer << "{"
              index += 2
            else
              segments << [:text, buffer] unless buffer.empty?
              buffer = +""
              expression, index = scan_avt_expression(text, index + 1, value)
              segments << [:expr, parse_xpath(expression, element)]
            end
          elsif char == "}"
            if text[index + 1] == "}"
              buffer << "}"
              index += 2
            else
              raise Moxml::XsltError,
                    "stylesheet compile failed: unmatched '}' in attribute " \
                    "value template #{value.inspect}"
            end
          else
            buffer << char
            index += 1
          end
        end
        segments << [:text, buffer] unless buffer.empty?
        segments << [:text, ""] if segments.empty?
        AVT.new(segments: segments, source: value)
      end

      def scan_avt_expression(text, start, original)
        index = start
        quote = nil
        depth = 0
        while index < text.length
          char = text[index]
          if quote
            if char == quote
              if text[index + 1] == quote
                index += 2
                next
              end
              quote = nil
            end
          elsif QUOTE_CHARS.include?(char)
            quote = char
          elsif char == "{"
            depth += 1
          elsif char == "}"
            if depth.zero?
              expression = text[start...index].strip
              if expression.empty?
                raise Moxml::XsltError,
                      "stylesheet compile failed: empty expression in attribute " \
                      "value template #{original.inspect}"
              end
              return [expression, index + 1]
            end
            depth -= 1
          end
          index += 1
        end
        raise Moxml::XsltError,
              "stylesheet compile failed: unclosed '{' in attribute value " \
              "template #{original.inspect}"
      end

      # --- Patterns ---------------------------------------------------

      def compile_pattern(text, element)
        alternatives = split_top_level(text, "|").map do |alternative|
          compile_pattern_alternative(alternative, element)
        end
        if alternatives.empty?
          raise Moxml::XsltError,
                "stylesheet compile failed: empty match pattern"
        end
        Pattern.new(alternatives, source: text)
      end

      def compile_pattern_alternative(text, element)
        source = text.strip
        raise Moxml::XsltError, "stylesheet compile failed: empty match pattern" if source.empty?

        expression = pattern_selection_expression(source)
        ast = parse_xpath(expression, element)
        Pattern::Alternative.new(
          expression_ast: ast,
          priority: default_pattern_priority(source),
          source: source,
        )
      end

      def pattern_selection_expression(pattern)
        return pattern if pattern.start_with?("/")
        return "/self::#{pattern}" if pattern.start_with?("document-node(")
        return "/ | //node()" if pattern == "node()"
        return "/self::#{pattern} | //#{pattern}" if pattern.start_with?("node()[")

        "//#{pattern}"
      end

      def default_pattern_priority(pattern)
        wildcard_forms = %w[* @* node() text() comment() processing-instruction()
                            document-node()]
        return -0.5 if wildcard_forms.include?(pattern)

        base = strip_pattern_predicates(pattern)
        return -0.5 if wildcard_forms.include?(base)
        return -0.5 if base.match?(Moxml::RactorLocal.regexp(/\A@?(?:[A-Za-z_][\w.-]*:)?\*\z/))
        return -0.5 if base.match?(Moxml::RactorLocal.regexp(/\A\*:[A-Za-z_][\w.-]*\z/))
        return -0.5 if base.match?(Moxml::RactorLocal.regexp(/\A(?:element|attribute)\(\s*(?:[A-Za-z_][\w.-]*:)?\*\s*\)\z/))
        return 0.0 if single_named_pattern?(base)

        0.5
      end

      # Strip trailing balanced predicate groups (`[pred][pred]`) from a
      # pattern with a linear backwards scan (quotes respected).
      def strip_pattern_predicates(pattern)
        base_end = pattern.length
        loop do
          while base_end.positive? &&
              pattern[base_end - 1].match?(Moxml::RactorLocal.regexp(/\s/))
            base_end -= 1
          end
          break unless base_end.positive? && pattern[base_end - 1] == "]"

          start = matching_open_bracket(pattern, base_end - 1)
          break if start.nil?

          base_end = start
        end
        pattern[0...base_end].strip
      end

      def matching_open_bracket(pattern, close_index)
        depth = 0
        quote = nil
        index = close_index
        while index >= 0
          char = pattern[index]
          if quote
            if char == quote
              if index.positive? && pattern[index - 1] == quote
                index -= 2
                next
              end
              quote = nil
            end
          elsif QUOTE_CHARS.include?(char)
            quote = char
          elsif char == "]"
            depth += 1
          elsif char == "["
            depth -= 1
            return index if depth.zero?
          end
          index -= 1
        end
        nil
      end

      def single_named_pattern?(base)
        return true if base.match?(Moxml::RactorLocal.regexp(/\A@?(?:[A-Za-z_][\w.-]*:)?[A-Za-z_][\w.-]*\z/))
        return true if base.match?(Moxml::RactorLocal.regexp(/\A(?:element|attribute)\(\s*(?:[A-Za-z_][\w.-]*:)?[A-Za-z_][\w.-]*\s*\)\z/))
        return true if base.match?(Moxml::RactorLocal.regexp(/\Aprocessing-instruction\(\s*(?:'[^']*'|"[^"]*")\s*\)\z/))
        return true if base.match?(Moxml::RactorLocal.regexp(/\Adocument-node\(\s*element\(\s*(?:[A-Za-z_][\w.-]*:)?[A-Za-z_][\w.-]*\s*\)\s*\)\z/))

        false
      end

      def split_top_level(text, separator)
        parts = []
        current = +""
        depth = 0
        quote = nil
        index = 0
        while index < text.length
          char = text[index]
          if quote
            current << char
            if char == quote
              if text[index + 1] == quote
                current << text[index + 1]
                index += 1
              else
                quote = nil
              end
            end
          elsif QUOTE_CHARS.include?(char)
            quote = char
            current << char
          elsif OPENING_BRACKETS.include?(char)
            depth += 1
            current << char
          elsif CLOSING_BRACKETS.include?(char)
            depth -= 1 if depth.positive?
            current << char
          elsif char == separator && depth.zero?
            parts << current
            current = +""
          else
            current << char
          end
          index += 1
        end
        parts << current
        parts.map(&:strip).reject(&:empty?)
      end

      # --- Parse helpers ----------------------------------------------

      def parse_xpath(expression, _element)
        Moxml::XPath2::Parser.parse(expression.to_s,
                                    version: @xpath_version)
      rescue Moxml::XPath::Error => e
        raise Moxml::XsltError,
              "stylesheet compile failed: invalid XPath #{expression.inspect}: #{e.message}"
      end

      def xsl_element?(node)
        node.is_a?(Moxml::Element) && node.namespace_uri == XSLT_NAMESPACE
      end

      def plain_attr(element, name)
        element.attributes.each do |attribute|
          ns = attribute.namespace
          next unless attribute.name == name
          next unless ns.nil? || ns.uri.to_s.empty?

          return attribute.value
        end
        nil
      end

      def xsl_attr(element, name)
        element.attributes.each do |attribute|
          ns = attribute.namespace
          next unless attribute.name == name
          next unless ns && ns.uri == XSLT_NAMESPACE

          return attribute.value
        end
        nil
      end

      def required_attr(element, name)
        value = plain_attr(element, name)
        if value.nil?
          raise Moxml::XsltError,
                "stylesheet compile failed: <xsl:#{element.name}> requires @#{name}"
        end
        value
      end

      def ignored_stylesheet_node?(node)
        return true if node.is_a?(Moxml::Comment) ||
          node.is_a?(Moxml::ProcessingInstruction)
        return false unless node.is_a?(Moxml::Text) || node.is_a?(Moxml::Cdata)

        node.content.to_s.match?(Moxml::RactorLocal.regexp(/\A\s*\z/))
      end

      def xml_space_preserve?(element, inherited)
        element.attributes.each do |attribute|
          ns = attribute.namespace
          next unless attribute.name == "space"
          next unless ns && ns.uri == XML_NAMESPACE

          return attribute.value == "preserve"
        end
        inherited
      end

      def element_namespaces(element)
        result = {}
        element.namespaces.each do |namespace|
          prefix = namespace.prefix.to_s
          next if RESERVED_PREFIXES.include?(prefix)

          result[prefix] = namespace.uri.to_s
        end
        result
      end

      def expanded_qname(qname, namespaces, default_ns: nil, what: "QName")
        if qname.include?(":")
          prefix, local = qname.split(":", 2)
          uri = namespaces[prefix]
          if uri.nil?
            raise Moxml::XsltError,
                  "stylesheet compile failed: undeclared prefix #{prefix.inspect} " \
                  "in #{what} #{qname.inspect}"
          end

          "{#{uri}}#{local}"
        elsif default_ns && !default_ns.empty?
          "{#{default_ns}}#{qname}"
        else
          qname
        end
      end

      def parse_qname_list(value, namespaces, what:)
        return [] if value.nil?

        value.split(Moxml::RactorLocal.regexp(/\s+/)).reject(&:empty?).map do |token|
          expanded_qname(token, namespaces, what: what)
        end
      end

      def parse_template_modes(value, namespaces)
        return [nil] if value.nil?

        trimmed = value.strip
        return :all if trimmed == "#all"
        return [nil] if ["#default", "#current"].include?(trimmed)

        trimmed.split(Moxml::RactorLocal.regexp(/\s+/)).map do |mode|
          expanded_qname(mode, namespaces, what: "mode")
        end
      end

      def parse_apply_mode(value, element)
        return { kind: :default } if value.nil?

        trimmed = value.strip
        return { kind: :current } if trimmed == "#current"
        return { kind: :default } if trimmed == "#default"
        return { kind: :all_but_me } if trimmed == "#all_but_current"

        namespaces = element_namespaces(element)
        modes = trimmed.split(Moxml::RactorLocal.regexp(/\s+/)).map do |mode|
          expanded_qname(mode, namespaces, what: "mode")
        end
        { kind: :modes, modes: modes }
      end

      # --- Expression parsing helpers reused by runtime/model ---------

      def avt_segments(avt)
        avt.segments
      end
    end

    # Result of compiling a stylesheet: declaration tables and the
    # entry point that runs a transformation in the pure-Ruby lane.
    class CompiledStylesheet
      attr_reader :version, :xpath_version, :namespaces, :templates,
                  :named_templates, :functions, :attribute_sets, :keys,
                  :globals, :outputs, :character_maps, :decimal_formats,
                  :strip_rules, :base_uri, :resolver, :context,
                  :source_document, :host_functions

      def initialize(attributes)
        @version = attributes.fetch(:version)
        @xpath_version = attributes.fetch(:xpath_version)
        @namespaces = attributes.fetch(:namespaces)
        @templates = attributes.fetch(:templates)
        @named_templates = attributes.fetch(:named_templates)
        @functions = attributes.fetch(:functions)
        @attribute_sets = attributes.fetch(:attribute_sets)
        @keys = attributes.fetch(:keys)
        @globals = attributes.fetch(:globals)
        @outputs = attributes.fetch(:outputs)
        @character_maps = attributes.fetch(:character_maps)
        @decimal_formats = attributes.fetch(:decimal_formats)
        @strip_rules = attributes.fetch(:strip_rules)
        @base_uri = attributes.fetch(:base_uri)
        @resolver = attributes.fetch(:resolver)
        @context = attributes.fetch(:context)
        @source_document = attributes.fetch(:source_document)
        @host_functions = attributes.fetch(:host_functions, {})
      end

      # Effective output properties for the unnamed format (""), or a
      # named xsl:output format.
      def output_properties(name = "")
        settings = OutputProperties::DEFAULTS.dup
        settings.merge!(@outputs[""]) if @outputs.key?("")
        if name && !name.to_s.empty? && @outputs.key?(name.to_s)
          settings.merge!(@outputs[name.to_s])
        end
        OutputProperties.new(settings)
      end

      def transform(document, params: {}, documents: nil, context: nil,
                    current_datetime: nil, functions: nil)
        merged = (@host_functions || {}).merge(functions || {})
        Runtime.new(self, context: context || @context,
                          current_datetime: current_datetime,
                          host_functions: merged)
          .transform(document, params: params, documents: documents)
      end
    end
  end
end
