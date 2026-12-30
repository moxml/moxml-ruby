# frozen_string_literal: true

module Moxml
  module DTD
    # Validates a Moxml::Document against its DOCTYPE's DTD.
    #
    # When the document's source is available, validation walks a
    # source-level view (raw attribute values, character-reference
    # provenance) that is checked against the DOM skeleton; if the
    # document was constructed or mutated, the validator falls back to
    # the DOM tree.
    class Validator
      MAX_ENTITY_DEPTH = 32
      MAX_ENTITY_CHARS = 1_000_000
      ATTRIBUTE_WHITESPACE = ["\t", "\n", "\r"].freeze

      attr_reader :findings

      def initialize(document, options = {})
        @document = document
        @options = options
        @findings = []
        @ids = {}
        @idrefs = []
        @model = nil
        @root = nil
        @standalone = nil
        @no_dtd = false
        @source = nil
        @base_uri = nil
        @entity_chars = 0
        @entity_char_limit = options.fetch(:max_entity_expansion,
                                           MAX_ENTITY_CHARS)
        @version = "1.0"
      end

      def validate
        prepare
        return @findings if @no_dtd

        @findings = @model.findings.dup + @findings
        validate_model_constraints
        validate_root if @root
        resolve_idrefs
        @findings
      end

      def apply_defaults
        prepare
        return 0 if @no_dtd || @root.nil?

        validate_model_constraints
        dom_root = @document.respond_to?(:root) ? @document.root : nil
        return 0 unless dom_root

        applied = 0
        apply_defaults_to_element(dom_root) { applied += 1 }
        applied
      end

      private

      # -- preparation -----------------------------------------------------

      def prepare
        @source = @options[:source] || document_source
        @base_uri = @options[:base_uri] || document_base_uri
        stree = @source ? SourceTree.parse(@source, file: @base_uri) : nil
        if stree && source_matches_document?(stree.root)
          @root = stree.root
          doctype = stree.doctype
          @standalone = stree.standalone
          @version = stree.version || "1.0"
        else
          @root = build_dom_tree
          doctype = doctype_from_dom
          @standalone = standalone_from_source
          @version = version_from_source || "1.0"
        end

        if doctype.nil?
          @no_dtd = true
          add_validity(
            "Validation failed: no DTD found",
            location: root_location, path: root_path,
          )
          return
        end

        @model = Model.new
        @model.doctype_name = doctype.name
        @model.public_id = doctype.public_id
        @model.system_id = doctype.system_id
        @model.internal_subset = doctype.internal_subset
        @model.doctype_location = Location.new(
          line: doctype.line, column: doctype.column, file: doctype.file,
        )
        parse_doctype(doctype)
      end

      def parse_doctype(doctype)
        parser = Parser.new(@model, @options)
        if doctype.internal_subset
          subset_location = if doctype.subset_line
                              Location.new(
                                line: doctype.subset_line,
                                column: doctype.subset_column,
                                file: doctype.file,
                              )
                            else
                              Location.new(line: 1, column: 1,
                                           file: doctype.file)
                            end
          parser.parse_internal_subset(
            doctype.internal_subset, location: subset_location,
                                     base_uri: @base_uri, file: doctype.file
          )
        end
        parse_external_subset(parser, doctype)
      end

      def parse_external_subset(parser, doctype)
        system_id = doctype.system_id
        return if system_id.nil? || system_id.to_s.empty?

        loaded = Resolver.load(
          system_id, @base_uri, public_id: doctype.public_id,
                                resolver: @options[:resolver]
        )
        unless loaded
          add_syntax(
            "Cannot load external DTD subset '#{system_id}'",
            location: @model.doctype_location,
          )
          return
        end
        content, path = loaded
        @model.external_subset = content
        @model.external_subset_path = path
        parser.parse_external_subset(
          content, base_uri: path, file: path
        )
      end

      def document_source
        return nil unless @document.respond_to?(:source)

        @document.source
      end

      def document_base_uri
        return nil unless @document.respond_to?(:base_uri)

        @document.base_uri
      end

      def standalone_from_source
        declaration_from_source[:standalone]
      end

      def version_from_source
        declaration_from_source[:version]
      end

      def declaration_from_source
        return {} unless @source

        Moxml::DTD::SourceEncoding.declaration_info(
          Moxml::DTD::SourceEncoding.decode(@source),
        )
      rescue StandardError
        {}
      end

      def doctype_from_dom
        return nil unless @document.respond_to?(:children)

        node = @document.children.find { |child| child.is_a?(Moxml::Doctype) }
        return nil unless node

        SourceTree::DoctypeInfo.new(
          name: node.name, public_id: node.external_id,
          system_id: node.system_id, internal_subset: node.internal_subset,
          line: nil, column: nil, subset_line: nil, subset_column: nil,
          file: nil
        )
      rescue StandardError
        nil
      end

      def root_location
        return nil unless @root

        element_location(@root)
      end

      def root_path
        @root ? "/#{@root.name}" : nil
      end

      # -- source/DOM consistency -----------------------------------------

      def source_matches_document?(source_root)
        return false unless source_root

        dom_root = @document.respond_to?(:root) ? @document.root : nil
        return false unless dom_root

        consistent_element?(source_root, dom_root)
      rescue StandardError
        false
      end

      def consistent_element?(source_element, dom_element)
        return false unless source_element.name == dom_element_name(dom_element)

        dom_attributes = dom_attributes_for(dom_element)
        return false unless source_element.attributes.length == dom_attributes.length

        source_element.attributes.each do |attr|
          value = dom_attributes[attr.name]
          return false if value.nil?

          expected = lenient_basic_value(attr.raw)
          next if expected == value
          # An engine that decoded a declared non-UTF-8 encoding lossily
          # (U+FFFD) does not mean the DOM was edited: keep the source's
          # exact characters for validation.
          next if value.include?("\uFFFD") && !expected.include?("\uFFFD")
          # Adapters normalize attribute whitespace at different times;
          # a whitespace-only difference is not a DOM edit.
          next if comparable_value(expected) == comparable_value(value)

          return false
        end

        dom_children = dom_element.children.select do |child|
          child.node_type == :element
        end
        source_children = source_element.children.grep(SourceTree::Element)
        return false unless dom_children.length == source_children.length

        source_children.zip(dom_children).all? do |source_child, dom_child|
          consistent_element?(source_child, dom_child)
        end
      end

      def comparable_value(value)
        value.gsub(Moxml::RactorLocal.regexp(/[ \t\r\n\u0085\u2028]+/), " ").strip
      end

      # Attribute names/values including namespace declarations, which
      # engines keep apart from the ordinary attribute list.
      def dom_attributes_for(dom_element)
        result = {}
        dom_element.attributes.each do |attr|
          result[dom_attribute_name(attr)] = attr.value.to_s
        end
        if dom_element.respond_to?(:declared_namespaces)
          dom_element.declared_namespaces.each do |prefix, uri|
            name = prefix.nil? || prefix.to_s.empty? ? "xmlns" : "xmlns:#{prefix}"
            result[name] ||= uri.to_s
          end
        end
        result
      rescue StandardError
        result || {}
      end

      # Attribute-value comparison for the source/DOM skeleton check:
      # basic normalization only, leaving entity references literal (as
      # unexpanded engines keep them).
      def lenient_basic_value(raw)
        out = +""
        index = 0
        while index < raw.length
          char = raw[index]
          if char == "&"
            semi = raw.index(";", index + 1)
            unless semi
              out << raw[index..]
              break
            end
            reference = raw[(index + 1)...semi]
            if reference.start_with?("#")
              decoded = decode_charref_value(reference)
              out << decoded if decoded
            elsif (value = PREDEFINED_ENTITIES[reference])
              out << value
            else
              out << "&#{reference};"
            end
            index = semi + 1
          elsif ATTRIBUTE_WHITESPACE.include?(char)
            out << " "
            index += 1
          else
            out << char
            index += 1
          end
        end
        out
      end

      # -- DOM fallback tree ----------------------------------------------

      def build_dom_tree
        return nil unless @document.respond_to?(:root)

        root = @document.root
        root ? build_dom_element(root) : nil
      rescue StandardError
        nil
      end

      def build_dom_element(node)
        location = dom_node_location(node)
        attributes = dom_attributes_for(node).map do |name, value|
          SourceTree::Attribute.new(
            name: name, raw: value, line: location.line,
            column: location.column, file: nil, decoded: true
          )
        end
        children = node.children.filter_map do |child|
          build_dom_child(child)
        end
        SourceTree::Element.new(
          name: dom_element_name(node), attributes: attributes,
          children: children, line: location.line,
          column: location.column, file: nil
        )
      end

      def build_dom_child(node)
        case node.node_type
        when :element
          build_dom_element(node)
        when :text
          content = node.text.to_s
          content = content.gsub(Moxml::RactorLocal.regexp(/\u0085|\u2028/), "\n") if @version == "1.1"
          content.empty? ? nil : SourceTree::TextToken.new(content: content)
        when :cdata
          content = node.respond_to?(:text) ? node.text.to_s : node.content.to_s
          SourceTree::CdataToken.new(content: content)
        when :comment
          SourceTree::CommentToken.new(content: node.content.to_s)
        when :processing_instruction
          SourceTree::PiToken.new(target: node.name, content: node.content.to_s)
        when :entity_reference
          SourceTree::EntityRefToken.new(name: node.name)
        end
      end

      def dom_attribute_name(attr)
        name = attr.respond_to?(:qualified_name) ? attr.qualified_name.to_s : attr.name.to_s
        return name if name.include?(":")

        namespace = attr.respond_to?(:namespace) ? attr.namespace : nil
        prefix = namespace.respond_to?(:prefix) ? namespace.prefix : nil
        prefix && !prefix.to_s.empty? ? "#{prefix}:#{name}" : name
      end

      def dom_element_name(node)
        if node.respond_to?(:expanded_name)
          node.expanded_name.to_s
        elsif node.respond_to?(:qualified_name)
          node.qualified_name.to_s
        else
          node.name.to_s
        end
      end

      def dom_node_location(node)
        line = node.respond_to?(:line_number) ? node.line_number : nil
        column = nil
        if node.respond_to?(:source_position)
          position = node.source_position
          if position.is_a?(Hash) && position[:col_start]
            column = position[:col_start].to_i + 1
          end
        end
        Location.new(line: line, column: column, file: nil)
      rescue StandardError
        Location.new(line: nil, column: nil, file: nil)
      end

      # -- model constraints ----------------------------------------------

      def validate_model_constraints
        validate_entity_notations
        validate_attribute_definitions
        check_circular_entities
      end

      def validate_entity_notations
        @model.entities.each_value do |entity|
          next unless entity.unparsed?
          next if @model.notations.key?(entity.ndata)

          add_validity(
            "Notation '#{entity.ndata}' is not declared",
            location: entity.location,
          )
        end
      end

      def validate_attribute_definitions
        @model.attributes.each do |element_name, attrs|
          id_attrs = attrs.values.select { |adef| adef.type == :id }
          if id_attrs.length > 1
            id_attrs[1..].each do |adef|
              add_validity(
                "Element '#{element_name}' has more than one ID attribute " \
                "declared ('#{id_attrs.first.name}' and '#{adef.name}')",
                location: adef.location,
              )
            end
          end
          attrs.each_value do |adef|
            validate_attribute_definition(element_name, adef)
          end
        end
      end

      def validate_attribute_definition(element_name, adef)
        if adef.type == :id && adef.default?
          add_validity(
            "ID attribute '#{adef.name}' of '#{element_name}' must be " \
            "declared #IMPLIED or #REQUIRED",
            location: adef.location,
          )
        end

        if adef.type == :notation
          (adef.enumeration || []).each do |name|
            next if @model.notations.key?(name)

            add_validity(
              "NOTATION attribute '#{adef.name}' of '#{element_name}' " \
              "references an unknown notation '#{name}'",
              location: adef.location,
            )
          end
        end

        return unless adef.default?

        value = compute_default_value(adef)
        return if value.nil?

        adef.normalized_default = value
        return if adef.type == :id

        check_default_legal(adef, value)
      end

      def compute_default_value(adef)
        basic = attribute_basic_value(
          adef.default_value.to_s, location: adef.location
        )
        return nil if basic.nil?

        adef.tokenized? ? collapse_spaces(basic) : basic
      end

      def check_default_legal(adef, value)
        legal = case adef.type
                when :idref, :entity
                  NameProduction.name?(value)
                when :idrefs, :entities
                  NameProduction.name_list?(value)
                when :nmtoken then NameProduction.nmtoken?(value)
                when :nmtokens then NameProduction.nmtoken_list?(value)
                when :enumeration, :notation
                  (adef.enumeration || []).include?(value)
                else true
                end
        return if legal

        if %i[enumeration notation].include?(adef.type)
          add_validity(
            "Default value '#{value}' for attribute '#{adef.name}' of " \
            "'#{adef.element}' is not among the enumerated set",
            location: adef.location,
          )
        else
          add_validity(
            "Attribute '#{adef.name}' of '#{adef.element}': invalid " \
            "default value",
            location: adef.location,
          )
        end
      end

      def check_circular_entities
        adjacency = {}
        @model.entities.each_value do |entity|
          next if entity.external_entity

          refs = entity_references(entity.value.to_s)
          adjacency[entity.name] = refs.select do |ref|
            target = @model.entities[ref]
            target && !target.external_entity
          end
        end
        visiting = {}
        visited = {}
        adjacency.each_key do |name|
          detect_entity_cycle(name, adjacency, visiting, visited, [])
        end
      end

      def entity_references(value)
        refs = []
        index = 0
        length = value.length
        while index < length
          if value[index, 4] == "<!--"
            close = value.index("-->", index + 4)
            index = close ? close + 3 : length
          elsif value[index, 2] == "<?"
            close = value.index("?>", index + 2)
            index = close ? close + 2 : length
          elsif value[index, 9] == "<![CDATA["
            close = value.index("]]>", index + 9)
            index = close ? close + 3 : length
          elsif value[index] == "&"
            semi = value.index(";", index + 1)
            unless semi
              index += 1
              next
            end
            reference = value[(index + 1)...semi]
            unless reference.start_with?("#") ||
                PREDEFINED_ENTITIES.key?(reference)
              refs << reference
            end
            index = semi + 1
          else
            index += 1
          end
        end
        refs
      end

      def detect_entity_cycle(name, adjacency, visiting, visited, trail)
        if visiting[name]
          start = trail.index(name) || 0
          cycle = trail[start..] + [name]
          entity = @model.entities[name]
          add_syntax(
            "Recursive entity reference: #{cycle.join(' -> ')}",
            location: entity&.location,
          )
          return
        end
        return if visited[name]

        visiting[name] = true
        trail.push(name)
        (adjacency[name] || []).each do |target|
          next unless adjacency.key?(target)

          detect_entity_cycle(target, adjacency, visiting, visited, trail)
        end
        trail.pop
        visiting.delete(name)
        visited[name] = true
      end

      # -- document validation --------------------------------------------

      def validate_root
        root = @root
        return unless root

        path = "/#{root.name}"
        if @model.doctype_name && root.name != @model.doctype_name
          add_validity(
            "root and DTD name do not match '#{root.name}' and " \
            "'#{@model.doctype_name}'",
            location: element_location(root), path: path, element: root,
          )
        end
        validate_element(root, path)
      end

      def validate_element(element, path)
        decl = @model.element(element.name)
        unless decl
          add_validity(
            "No declaration for element '#{element.name}'",
            location: element_location(element), path: path, element: element,
          )
          validate_child_elements(element, path)
          return
        end

        validate_attributes(element, decl, path)
        validate_content(element, decl, path)
      end

      def validate_child_elements(element, path)
        element.children.each do |token|
          next unless token.is_a?(SourceTree::Element)

          validate_element(token, "#{path}/#{token.name}")
        end
      end

      def validate_content(element, decl, path)
        case decl.content_type
        when :empty
          unless element.children.empty?
            add_validity(
              "Element '#{element.name}' was declared EMPTY this one has " \
              "content",
              location: element_location(element), path: path,
              element: element
            )
          end
        when :any
          expanded_tokens(element.children, path).each do |token|
            next unless token.is_a?(SourceTree::Element)

            validate_element(token, "#{path}/#{token.name}")
          end
        when :mixed
          allowed = decl.mixed_names
          expanded_tokens(element.children, path).each do |token|
            case token
            when SourceTree::Element
              unless allowed.include?(token.name)
                add_validity(
                  "Element '#{token.name}' is not declared in " \
                  "'#{element.name}' list of possible children",
                  location: token_location(token, element), path: path,
                  element: token
                )
              end
              validate_element(token, "#{path}/#{token.name}")
            end
          end
        when :children
          validate_children_content(element, decl, path)
        end
      end

      def validate_children_content(element, decl, path)
        tokens = expanded_tokens(element.children, path)
        names = []
        content_error = false
        standalone_error = false
        tokens.each do |token|
          case token
          when SourceTree::Element
            names << token.name
            validate_element(token, "#{path}/#{token.name}")
          when SourceTree::TextToken
            if token.non_whitespace? || token.charref_whitespace?
              add_content_finding(element, decl, path, token) unless content_error
              content_error = true
            elsif standalone_yes? && decl.external &&
                token.contains_whitespace? && !standalone_error
              add_standalone_whitespace_finding(
                element, path, token_location(token, element)
              )
              standalone_error = true
            end
          when SourceTree::CdataToken
            add_content_finding(element, decl, path, token) unless content_error
            content_error = true
            if standalone_yes? && decl.external && !standalone_error &&
                token.content.each_char.any? do |char|
                  XML_WHITESPACE.include?(char)
                end
              add_standalone_whitespace_finding(
                element, path, token_location(token, element)
              )
              standalone_error = true
            end
          end
        end

        return if content_error || decl.model.match?(names)

        allowed = decl.model.names
        bad = names.find { |name| !allowed.include?(name) }
        if bad
          add_validity(
            "Element '#{bad}' is not declared in '#{element.name}' list " \
            "of possible children",
            location: element_location(element), path: path,
            element: element
          )
        else
          add_validity(
            "Element '#{element.name}' content does not follow the DTD, " \
            "expecting #{decl.model}, got (#{names.join(' ')})",
            location: element_location(element), path: path,
            element: element
          )
        end
      end

      def add_content_finding(element, decl, path, token)
        add_validity(
          "Element '#{element.name}' content does not follow the DTD, " \
          "expecting #{decl.model}, got (#{content_description(token)})",
          location: token_location(token, element), path: path,
          element: element
        )
      end

      def content_description(token)
        case token
        when SourceTree::TextToken then token.non_whitespace? ? "text" : "CDATA"
        when SourceTree::CdataToken then "CDATA"
        else "content"
        end
      end

      def add_standalone_whitespace_finding(element, path, location)
        add_validity(
          "standalone: element '#{element.name}' declared in the external " \
          "subset contains white space nodes",
          location: location, path: path, element: element,
        )
      end

      # -- attribute validation -------------------------------------------

      def validate_attributes(element, _decl, path)
        attdefs = @model.attributes_for(element.name)
        explicit = {}
        element.attributes.each { |attr| explicit[attr.name] = attr }

        explicit.each do |name, attr|
          next if attdefs.key?(name)

          add_validity(
            "No declaration for attribute '#{name}' of element " \
            "'#{element.name}'",
            location: attribute_location(element, attr), path: path,
            element: element
          )
        end

        effective = {}
        attdefs.each do |name, adef|
          attr = explicit[name]
          if attr
            basic, normalized = normalized_attribute_values(attr, adef, element)
            next if normalized.nil?

            if adef.fixed? && adef.normalized_default &&
                normalized != adef.normalized_default
              add_validity(
                "Value for attribute '#{name}' of '#{element.name}' is " \
                "different from default '#{adef.normalized_default}'; must " \
                "be '#{adef.normalized_default}'",
                location: attribute_location(element, attr), path: path,
                element: element
              )
            end
            if standalone_yes? && adef.external && adef.tokenized? &&
                basic != normalized
              add_validity(
                "standalone: attribute '#{name}' on '#{element.name}' " \
                "needs normalization",
                location: attribute_location(element, attr), path: path,
                element: element
              )
            end
            effective[name] = normalized
          else
            case adef.default_kind
            when :required
              add_validity(
                "Element '#{element.name}' does not carry attribute '#{name}'",
                location: element_location(element), path: path,
                element: element
              )
            when :fixed, :default
              value = adef.normalized_default
              next if value.nil?

              effective[name] = value
              if standalone_yes? && adef.external
                add_validity(
                  "standalone: attribute '#{name}' on '#{element.name}' " \
                  "defaulted from external subset",
                  location: element_location(element), path: path,
                  element: element
                )
              end
            end
          end
        end

        effective.each do |name, value|
          validate_attribute_value(
            element, attdefs[name], value, explicit[name], path
          )
        end
      end

      def normalized_attribute_values(attr, adef, element)
        location = attribute_location(element, attr)
        basic, normalized = if attr.decoded
                              value = decoded_basic_value(attr.raw)
                              norm = adef.tokenized? ? collapse_spaces(value) : value
                              [value, norm]
                            else
                              value = attribute_basic_value(
                                attr.raw, location: location
                              )
                              return [nil, nil] if value.nil?

                              [value, adef.tokenized? ? collapse_spaces(value) : value]
                            end
        [basic, normalized]
      end

      def decoded_basic_value(value)
        if @version == "1.1"
          value.gsub(Moxml::RactorLocal.regexp(/[\t\r\n\u0085\u2028]/), " ")
        else
          value.gsub(Moxml::RactorLocal.regexp(/[\t\r\n]/), " ")
        end
      end

      def collapse_spaces(value)
        value.squeeze(" ").delete_prefix(" ").delete_suffix(" ")
      end

      # Attribute value normalization (XML 1.0 §3.3.3 step 3) with DTD
      # entity expansion: literal whitespace becomes a space, character
      # references append their character, entity references recurse.
      def attribute_basic_value(raw, location:, stack: [])
        out = +""
        index = 0
        while index < raw.length
          char = raw[index]
          case char
          when "&"
            semi = raw.index(";", index + 1)
            if semi.nil?
              add_validity("Malformed entity reference in attribute value",
                           location: location)
              return nil
            end
            reference = raw[(index + 1)...semi]
            if reference.start_with?("#")
              decoded = decode_charref_value(reference)
              unless decoded
                add_syntax(
                  "Invalid character reference '&#{reference};' in " \
                  "attribute value",
                  location: location,
                )
                return nil
              end
              out << decoded
            elsif (value = PREDEFINED_ENTITIES[reference])
              out << value
            else
              unless NameProduction.name?(reference)
                add_validity(
                  "Malformed entity reference '&#{reference};' in " \
                  "attribute value",
                  location: location,
                )
                return nil
              end
              expanded = expand_entity_in_attribute(
                reference, location, stack
              )
              return nil if expanded.nil?

              out << expanded
            end
            index = semi + 1
          when "<"
            add_syntax("Unescaped '<' in attribute value",
                       location: location)
            return nil
          when "\t", "\n", "\r"
            out << " "
            index += 1
          else
            out << char
            index += 1
          end
        end
        out
      end

      def expand_entity_in_attribute(name, location, stack)
        if stack.include?(name)
          add_syntax("Recursive entity reference '#{name}'",
                     location: location)
          return nil
        end
        if stack.length >= MAX_ENTITY_DEPTH
          add_syntax("Entity expansion depth limit exceeded",
                     location: location)
          return nil
        end
        entity = @model.entities[name]
        unless entity
          add_validity("Entity '#{name}' is not defined", location: location)
          return nil
        end
        if standalone_yes? && entity.origin_external
          add_validity(
            "standalone: reference to entity '#{name}' declared in the " \
            "external subset",
            location: location,
          )
        end
        if entity.unparsed?
          add_syntax("Reference to unparsed entity '#{name}' in attribute value",
                     location: location)
          return nil
        end
        if entity.external_entity
          add_syntax(
            "External entity reference '#{name}' is not allowed in an " \
            "attribute value",
            location: location,
          )
          return nil
        end
        attribute_basic_value(
          entity.value.to_s, location: location, stack: stack + [name]
        )
      end

      def decode_charref_value(reference)
        if reference.start_with?("#x")
          digits = reference[2..]
          return nil unless digits&.match?(Moxml::RactorLocal.regexp(/\A[0-9a-fA-F]+\z/))

          code = digits.to_i(16)
        elsif reference.start_with?("#")
          digits = reference[1..]
          return nil unless digits&.match?(Moxml::RactorLocal.regexp(/\A[0-9]+\z/))

          code = digits.to_i
        else
          return nil
        end
        return nil unless valid_xml_char?(code)

        code.chr(Encoding::UTF_8)
      end

      def valid_xml_char?(code)
        if @version == "1.1"
          return code.between?(0x1, 0xD7FF) ||
              code.between?(0xE000, 0xFFFD) ||
              code.between?(0x10000, 0x10FFFF)
        end

        code == 0x9 || code == 0xA || code == 0xD ||
          code.between?(0x20, 0xD7FF) ||
          code.between?(0xE000, 0xFFFD) ||
          code.between?(0x10000, 0x10FFFF)
      end

      def validate_attribute_value(element, adef, value, attr, path)
        location = attr ? attribute_location(element, attr) : element_location(element)
        case adef.type
        when :cdata
          nil
        when :id
          unless NameProduction.ncname?(value)
            add_attribute_syntax_finding(element, adef, location, path)
            return
          end
          if @ids.key?(value) && !@ids[value].equal?(element)
            add_validity(
              "ID '#{value}' already defined",
              location: location, path: path, element: element,
            )
          else
            @ids[value] ||= element
          end
        when :idref
          unless NameProduction.ncname?(value)
            add_attribute_syntax_finding(element, adef, location, path)
            return
          end
          @idrefs << { value: value, attdef: adef, location: location,
                       path: path, list: false }
        when :idrefs
          tokens = value.split(Moxml::RactorLocal.regexp(/ /), -1)
          valid = !value.empty? && tokens.all? do |token|
            NameProduction.ncname?(token)
          end
          unless valid
            add_attribute_syntax_finding(element, adef, location, path)
            return
          end
          tokens.each do |token|
            @idrefs << { value: token, attdef: adef, location: location,
                         path: path, list: true }
          end
        when :entity
          validate_entity_attribute(element, adef, value, location, path,
                                    list: false)
        when :entities
          tokens = value.split(Moxml::RactorLocal.regexp(/ /), -1)
          valid = !value.empty? && tokens.all? do |token|
            NameProduction.name?(token)
          end
          unless valid
            add_attribute_syntax_finding(element, adef, location, path)
            return
          end
          tokens.each do |token|
            validate_entity_attribute(element, adef, token, location, path,
                                      list: true)
          end
        when :nmtoken
          unless NameProduction.nmtoken?(value)
            add_attribute_syntax_finding(element, adef, location, path)
          end
        when :nmtokens
          unless NameProduction.nmtoken_list?(value)
            add_attribute_syntax_finding(element, adef, location, path)
          end
        when :notation
          unless (adef.enumeration || []).include?(value)
            add_validity(
              "Value '#{value}' for attribute '#{adef.name}' of " \
              "'#{element.name}' is not among the enumerated notations",
              location: location, path: path, element: element,
            )
          end
          unless @model.notations.key?(value)
            add_validity(
              "NOTATION attribute '#{adef.name}' of '#{element.name}' " \
              "references an unknown notation '#{value}'",
              location: location, path: path, element: element,
            )
          end
        when :enumeration
          unless (adef.enumeration || []).include?(value)
            add_validity(
              "Value '#{value}' for attribute '#{adef.name}' of " \
              "'#{element.name}' is not among the enumerated set",
              location: location, path: path, element: element,
            )
          end
        end
      end

      def add_attribute_syntax_finding(element, adef, location, path)
        add_validity(
          "Syntax of value for attribute '#{adef.name}' of " \
          "'#{element.name}' is not valid",
          location: location, path: path, element: element,
        )
      end

      def validate_entity_attribute(element, adef, value, location, path,
                                    list:)
        label = list ? "ENTITIES" : "ENTITY"
        unless NameProduction.name?(value)
          add_attribute_syntax_finding(element, adef, location, path)
          return
        end
        entity = @model.entities[value]
        if entity.nil?
          add_validity(
            "#{label} attribute '#{adef.name}' of '#{element.name}' " \
            "reference an unknown entity '#{value}'",
            location: location, path: path, element: element,
          )
        elsif !entity.external_entity || !entity.unparsed?
          add_validity(
            "#{label} attribute '#{adef.name}' of '#{element.name}' " \
            "reference an entity '#{value}' of wrong type",
            location: location, path: path, element: element,
          )
        end
      end

      def resolve_idrefs
        @idrefs.each do |ref|
          next if @ids.key?(ref[:value])

          label = ref[:list] ? "IDREFS" : "IDREF"
          add_validity(
            "#{label} attribute '#{ref[:attdef].name}' references an " \
            "unknown ID '#{ref[:value]}'",
            location: ref[:location], path: ref[:path],
          )
        end
      end

      # -- content token expansion ----------------------------------------

      def expanded_tokens(tokens, path, stack = [])
        result = []
        tokens.each do |token|
          if token.is_a?(SourceTree::EntityRefToken)
            result.concat(expand_entity_token(token, path, stack))
          else
            result << token
          end
        end
        result
      end

      def expand_entity_token(token, path, stack)
        name = token.name
        location = token_location(token, nil)
        if stack.include?(name)
          add_syntax("Recursive entity reference '#{name}'",
                     location: location, path: path)
          return []
        end
        if stack.length >= MAX_ENTITY_DEPTH
          add_syntax("Entity expansion depth limit exceeded",
                     location: location, path: path)
          return []
        end
        entity = @model.entities[name]
        unless entity
          add_validity("Entity '#{name}' is not defined",
                       location: location, path: path)
          return []
        end
        if standalone_yes? && entity.origin_external
          add_validity(
            "standalone: reference to entity '#{name}' declared in the " \
            "external subset",
            location: location, path: path,
          )
        end
        if entity.unparsed?
          add_syntax("Reference to unparsed entity '#{name}'",
                     location: location, path: path)
          return []
        end

        content = entity_content(entity, location, path)
        return [] if content.nil?

        @entity_chars += content.length
        if @entity_chars > @entity_char_limit
          add_syntax("Entity expansion limit exceeded",
                     location: location, path: path)
          return []
        end

        fragment = SourceTree.parse_content_fragment(
          content, base_location: location, version: @version
        )
        if fragment.nil?
          add_syntax(
            "Entity '#{name}' replacement text is not well-formed content",
            location: location, path: path,
          )
          return []
        end
        expanded_tokens(fragment, path, stack + [name])
      end

      def entity_content(entity, location, path)
        unless entity.external_entity
          return entity.value.to_s
        end

        loaded = Resolver.load(
          entity.system_id, entity.base_uri,
          public_id: entity.public_id, resolver: @options[:resolver]
        )
        unless loaded
          add_syntax(
            "Cannot load external entity '#{entity.name}' " \
            "('#{entity.system_id}')",
            location: location, path: path,
          )
          return nil
        end
        content, = loaded
        SourceTree.strip_text_declaration(content.to_s)
      end

      # -- defaults materialization ---------------------------------------

      def apply_defaults_to_element(dom_element, &block)
        name = dom_element_name(dom_element)
        attdefs = @model.attributes_for(name)
        explicit = dom_attributes_for(dom_element)
        attdefs.each do |attr_name, adef|
          next unless adef.default? && adef.normalized_default
          next if explicit.key?(attr_name)

          dom_element[attr_name] = adef.normalized_default
          yield
        end
        dom_element.children.each do |child|
          next unless child.node_type == :element

          apply_defaults_to_element(child, &block)
        end
      end

      # -- locations and findings -----------------------------------------

      def element_location(element)
        return nil unless element

        Location.new(line: element.line, column: element.column,
                     file: element.file)
      end

      def attribute_location(element, attr)
        if attr.respond_to?(:line) && attr.line
          Location.new(
            line: attr.line, column: attr.column || element&.column,
            file: attr.file || element&.file
          )
        else
          element_location(element)
        end
      end

      def token_location(token, fallback_element)
        if token.respond_to?(:line) && token.line
          Location.new(line: token.line, column: token.column,
                       file: token.file)
        else
          element_location(fallback_element)
        end
      end

      def standalone_yes?
        @standalone == "yes"
      end

      def add_validity(message, location: nil, path: nil, element: nil)
        add_finding(ValidationError::VALIDITY_CODE, message,
                    location: location, path: path, element: element)
      end

      def add_syntax(message, location: nil, path: nil, element: nil)
        add_finding(ValidationError::SYNTAX_CODE, message,
                    location: location, path: path, element: element)
      end

      def add_finding(code, message, location: nil, path: nil, element: nil)
        loc = location
        loc = element_location(element) if loc.nil? && element
        @findings << ValidationError.new(
          code: code, message: message, line: loc&.line,
          column: loc&.column, file: loc&.file, path: path,
          element: element.is_a?(SourceTree::Element) ? element.name : nil
        )
      end
    end
  end
end
