# frozen_string_literal: true

module Moxml
  module DTD
    # Parses a DTD (internal subset + external subset) into a Model.
    #
    # Parameter entities are expanded while parsing, on a frame stack
    # (Reader) that records the entity each character originated in, so
    # the proper-nesting constraints (markup declarations, parenthesised
    # groups, conditional sections) are enforced by comparing frames.
    # Payloads are marked external/internally declared for the standalone
    # document-type constraints.
    class Parser
      MAX_PE_DEPTH = 32
      MAX_PE_CHARS = 1_000_000
      PUBID_CHAR_RE = /\A[a-zA-Z0-9 \n\r'()+,.\/:=?;!*#@$_%-]*\z/
      QUOTE_CHARS = ['"', "'"].freeze
      RECOVERY_STOPS = [")", ">"].freeze
      REFERENCE_STOPS = ["<", "&"].freeze

      attr_reader :model

      def initialize(model, options = {})
        @model = model
        @options = options
        @reader = Reader.new
        @declaration_depth = 0
        @pe_stack = []
        @pe_chars = 0
        @max_pe_depth = options.fetch(:max_parameter_entity_depth,
                                      MAX_PE_DEPTH)
        @max_pe_chars = options.fetch(:max_parameter_entity_expansion,
                                      MAX_PE_CHARS)
      end

      def parse_internal_subset(text, location: nil, base_uri: nil, file: nil)
        loc = location || Location.new(line: 1, column: 1, file: file)
        normalized = text.to_s.gsub(Moxml::RactorLocal.regexp(/\r\n?/), "\n")
        @reader.push(
          normalized, external: false, base_uri: base_uri,
                      file: loc.file || file, line: loc.line || 1,
                      column: loc.column || 1, kind: :internal_subset
        )
        parse_subset
      ensure
        @reader.frames.clear
      end

      def parse_external_subset(text, base_uri: nil, file: nil)
        normalized = text.to_s.gsub(Moxml::RactorLocal.regexp(/\r\n?/), "\n")
        @reader.push(
          normalized, external: true, base_uri: base_uri, file: file,
                      line: 1, column: 1, kind: :external_subset
        )
        parse_subset
      ensure
        @reader.frames.clear
      end

      private

      # -- findings --------------------------------------------------------

      def add_syntax(message, location = nil)
        add_finding(ValidationError::SYNTAX_CODE, message, location)
      end

      def add_validity(message, location = nil)
        add_finding(ValidationError::VALIDITY_CODE, message, location)
      end

      def add_finding(code, message, location)
        loc = location || @reader.location
        @model.add_finding(
          ValidationError.new(
            code: code, message: message, line: loc&.line,
            column: loc&.column, file: loc&.file
          ),
        )
      end

      def location_of(frame)
        return nil unless frame

        Location.new(line: frame.line, column: frame.column, file: frame.file)
      end

      # -- top-level subset loop ------------------------------------------

      def parse_subset(conditional: false)
        loop do
          skip_markup_space
          return nil if @reader.eof?

          if @reader.starts_with_raw?("]]>")
            return :conditional_end if conditional

            add_syntax("Unexpected ']]>' in DTD")
            @reader.consume_raw_chars(3)
            next
          end

          if @reader.starts_with_raw?("<!--")
            skip_comment
          elsif @reader.starts_with_raw?("<?")
            skip_pi
          elsif @reader.starts_with_raw?("<!")
            parse_markup_declaration
          elsif @reader.peek_raw == "%"
            handle_bare_pe_reference
          else
            char, = @reader.read_raw
            add_syntax("Unexpected character #{char.inspect} in DTD")
          end
        end
      end

      def parse_markup_declaration
        lt_char, lt_frame = @reader.read_raw
        return unless lt_char == "<"

        bang_char, = @reader.read_raw
        unless bang_char == "!"
          add_syntax_at_frame(lt_frame, "Malformed markup declaration")
          return
        end

        if @reader.peek_raw == "["
          parse_conditional_section(lt_frame)
          return
        end

        keyword_loc = @reader.location
        keyword = read_raw_name
        case keyword
        when "ELEMENT"
          parse_element_declaration(lt_frame, keyword_loc)
        when "ATTLIST"
          parse_attlist_declaration(lt_frame, keyword_loc)
        when "ENTITY"
          parse_entity_declaration(lt_frame, keyword_loc)
        when "NOTATION"
          parse_notation_declaration(lt_frame, keyword_loc)
        else
          add_syntax("Unknown DTD declaration '<!#{keyword}'", keyword_loc)
          recover_to_declaration_end
        end
      end

      def add_syntax_at_frame(frame, message)
        add_syntax(message, location_of(frame))
      end

      def handle_bare_pe_reference
        match = pe_reference_match
        if match
          expand_pe_reference(match)
        else
          add_syntax("Malformed parameter-entity reference in DTD")
          @reader.read_raw
        end
      end

      # -- PE expansion ----------------------------------------------------

      def pe_reference_match
        frame = @reader.current_frame
        return nil unless frame && frame.text[frame.pos] == "%"

        rest = frame.text[frame.pos, 512] || ""
        Moxml::RactorLocal.regexp(NameProduction::PE_REFERENCE_RE).match(rest)
      end

      def expand_pe_reference(match)
        frame = @reader.current_frame
        name = match[1]
        loc = location_of(frame)
        if @declaration_depth.positive? && frame && !frame.external
          add_syntax(
            "Parameter-entity reference '%#{name};' is not allowed within " \
            "a markup declaration in the internal DTD subset",
            loc,
          )
        end
        @reader.consume_raw_chars(match[0].length)
        expand_parameter_entity(name, frame, loc)
      end

      def expand_parameter_entity(name, from_frame, loc) # rubocop:disable Naming/PredicateMethod
        entity = @model.parameter_entities[name]
        unless entity
          add_syntax("Parameter entity '%#{name};' is not defined", loc)
          return false
        end

        active = active_pe_names
        if active.include?(name)
          add_syntax("Recursive parameter entity reference '%#{name};'", loc)
          return false
        end
        if active.length >= @max_pe_depth
          add_syntax("Parameter entity expansion depth limit exceeded", loc)
          return false
        end

        if entity.external_entity
          loaded = Resolver.load(
            entity.system_id, entity.base_uri || from_frame&.base_uri,
            public_id: entity.public_id, resolver: @options[:resolver]
          )
          unless loaded
            add_syntax(
              "Cannot load external parameter entity '%#{name};' " \
              "('#{entity.system_id}')",
              loc,
            )
            return false
          end
          content, path = loaded
          text = content.to_s
          if @pe_chars + text.length > @max_pe_chars
            add_syntax("Parameter entity expansion limit exceeded", loc)
            return false
          end
          @pe_chars += text.length
          frame_id = @reader.push(
            " #{text} ", external: true,
                         base_uri: path || from_frame&.base_uri, file: path,
                         line: 1, column: 1, kind: :pe_external, name: name
          )
        else
          text = entity.value.to_s
          if @pe_chars + text.length > @max_pe_chars
            add_syntax("Parameter entity expansion limit exceeded", loc)
            return false
          end
          @pe_chars += text.length
          origin_file = entity.location&.file || from_frame&.file
          origin_line = entity.location&.line || 1
          origin_column = entity.location&.column || 1
          frame_id = @reader.push(
            " #{text} ", external: frame_external?(from_frame) ||
              entity.origin_external,
                         base_uri: from_frame&.base_uri || entity.base_uri,
                         file: origin_file, line: origin_line, column: origin_column,
                         kind: :pe_internal, name: name
          )
        end
        @pe_stack << [name, frame_id]
        true
      end

      def frame_external?(frame)
        frame ? frame.external : false
      end

      def active_pe_names
        ids = {}
        @reader.frames.each { |frame| ids[frame.id] = true }
        @pe_stack.select! { |(_name, id)| ids[id] }
        @pe_stack.map(&:first)
      end

      def expand_parameter_entity_value(name, loc, stack)
        entity = @model.parameter_entities[name]
        unless entity
          add_syntax("Parameter entity '%#{name};' is not defined", loc)
          return ""
        end
        if stack.include?(name) || stack.length >= @max_pe_depth
          add_syntax("Recursive parameter entity reference '%#{name};'", loc)
          return ""
        end
        if entity.external_entity
          loaded = Resolver.load(
            entity.system_id, entity.base_uri,
            public_id: entity.public_id, resolver: @options[:resolver]
          )
          unless loaded
            add_syntax(
              "Cannot load external parameter entity '%#{name};' " \
              "('#{entity.system_id}')",
              loc,
            )
            return ""
          end
          content, = loaded
          Moxml::DTD::SourceEncoding.strip_text_declaration(content.to_s)
        else
          entity.value.to_s
        end
      end

      # -- comments / PIs --------------------------------------------------

      def skip_comment # rubocop:disable Naming/PredicateMethod
        return false unless @reader.read_raw_string("<!--")

        until @reader.eof?
          if @reader.starts_with_raw?("-->")
            @reader.consume_raw_chars(3)
            return true
          end
          @reader.read_raw
        end
        add_syntax("Unterminated comment in DTD")
        false
      end

      def skip_pi # rubocop:disable Naming/PredicateMethod
        return false unless @reader.read_raw_string("<?")

        until @reader.eof?
          if @reader.starts_with_raw?("?>")
            @reader.consume_raw_chars(2)
            return true
          end
          @reader.read_raw
        end
        add_syntax("Unterminated processing instruction in DTD")
        false
      end

      # -- conditional sections -------------------------------------------

      def parse_conditional_section(open_frame)
        bracket = @reader.peek_raw
        unless bracket == "["
          add_syntax_at_frame(open_frame, "Malformed conditional section")
          return
        end
        bracket_loc = @reader.location
        @reader.read_raw
        unless open_frame&.external
          add_syntax(
            "Conditional sections are only allowed in the external DTD " \
            "subset",
            location_of(open_frame) || bracket_loc,
          )
        end

        skip_markup_space
        keyword_loc = @reader.location
        keyword = read_raw_name
        unless %w[INCLUDE IGNORE].include?(keyword)
          add_syntax(
            "Conditional section keyword must be INCLUDE or IGNORE",
            keyword_loc,
          )
          skip_conditional_to_end(open_frame)
          return
        end

        skip_markup_space
        unless @reader.peek_raw == "["
          add_syntax(
            "Conditional section keyword must be followed by '['",
            @reader.location,
          )
          skip_conditional_to_end(open_frame)
          return
        end

        body_bracket_loc = @reader.location
        body_bracket_frame = @reader.current_frame
        @reader.read_raw
        if open_frame && body_bracket_frame &&
            body_bracket_frame.id != open_frame.id
          add_syntax(
            "All markup of the conditional section is not in the same entity",
            body_bracket_loc,
          )
        end

        if keyword == "INCLUDE"
          result = parse_subset(conditional: true)
          if result != :conditional_end
            add_syntax(
              "Unterminated conditional section in DTD",
              body_bracket_loc,
            )
            return
          end
          close_loc = @reader.location
          close_frame = @reader.current_frame
          @reader.consume_raw_chars(3)
          if open_frame && close_frame && close_frame.id != open_frame.id
            add_syntax(
              "All markup of the conditional section is not in the same " \
              "entity",
              close_loc,
            )
          end
        else
          close_frame = skip_ignored_conditional
          unless close_frame
            add_syntax(
              "Unterminated IGNORE conditional section in DTD",
              body_bracket_loc,
            )
            return
          end
          if open_frame && close_frame.id != open_frame.id
            add_syntax(
              "All markup of the conditional section is not in the same " \
              "entity",
              location_of(close_frame),
            )
          end
        end
      end

      def skip_conditional_to_end(open_frame)
        depth = 1
        until @reader.eof?
          if @reader.starts_with_raw?("]]>")
            @reader.consume_raw_chars(3)
            depth -= 1
            return if depth.zero?
          elsif @reader.starts_with_raw?("<![")
            @reader.consume_raw_chars(3)
            depth += 1
          else
            @reader.read_raw
          end
        end
        add_syntax_at_frame(open_frame, "Unterminated conditional section in DTD")
      end

      def skip_ignored_conditional
        depth = 0
        until @reader.eof?
          if @reader.starts_with_raw?("]]>")
            loc_frame = @reader.current_frame
            @reader.consume_raw_chars(3)
            if depth.zero?
              return loc_frame
            end

            depth -= 1
          elsif @reader.starts_with_raw?("<![")
            @reader.consume_raw_chars(3)
            depth += 1
          else
            @reader.read_raw
          end
        end
        nil
      end

      # -- ELEMENT declarations -------------------------------------------

      def parse_element_declaration(open_frame, _keyword_loc)
        with_declaration do
          require_markup_space(
            "Expected whitespace after ELEMENT declaration keyword",
          )
          name_loc = @reader.location
          name = read_raw_name
          unless name
            add_syntax("Expected element name in ELEMENT declaration", name_loc)
            recover_to_declaration_end
            return
          end

          require_markup_space(
            "Expected whitespace after element name '#{name}'",
          )
          content_type, node, mixed_names = parse_contentspec(name, name_loc)
          expect_decl_end(open_frame)
          return unless content_type

          if @model.elements.key?(name)
            add_validity("Redefinition of element '#{name}'", name_loc)
            return
          end

          compiled = nil
          if content_type == :children
            compiled = ContentModel::Compiled.new(node)
            unless compiled.deterministic?
              add_validity(
                "Content model of '#{name}' is not deterministic: #{compiled}",
                name_loc,
              )
            end
          end

          @model.elements[name] = ElementDecl.new(
            name: name, content_type: content_type, model: compiled,
            mixed_names: mixed_names || [], location: name_loc,
            external: open_frame&.external == true
          )
        end
      end

      def parse_contentspec(element_name, decl_loc)
        # Leading PE expansion may supply the whole contentspec.
        skip_markup_space
        if @reader.peek_raw == "("
          parse_parenthesized_contentspec(element_name, decl_loc)
        else
          keyword = read_markup_name
          case keyword
          when "EMPTY"
            [:empty, nil, []]
          when "ANY"
            [:any, nil, []]
          when nil
            add_syntax("Expected content specification", @reader.location)
            [nil, nil, []]
          else
            add_syntax(
              "Invalid content specification '#{keyword}'",
              @reader.location,
            )
            [nil, nil, []]
          end
        end
      end

      def parse_parenthesized_contentspec(element_name, _decl_loc)
        open_frame = @reader.current_frame
        open_loc = @reader.location
        @reader.read_raw # '('
        skip_markup_space
        if @reader.peek_raw == "#"
          parse_mixed_content(element_name, open_frame, open_loc)
        else
          node = parse_group_after_open(open_frame, open_loc)
          [:children, node, []]
        end
      end

      def parse_mixed_content(element_name, open_frame, open_loc)
        hash_char, = @reader.read_raw
        unless hash_char == "#"
          add_syntax("Expected '#PCDATA' in mixed content model", open_loc)
          return [nil, nil, []]
        end
        keyword = read_raw_name
        unless keyword == "PCDATA"
          add_syntax(
            "Expected '#PCDATA' in mixed content model",
            @reader.location,
          )
          return [nil, nil, []]
        end
        skip_markup_space
        names = []
        while @reader.peek_raw == "|"
          @reader.read_raw
          skip_markup_space
          name_loc = @reader.location
          name = read_markup_name
          unless name
            add_syntax("Expected element name in mixed content model",
                       name_loc)
            return [nil, nil, []]
          end
          names << [name, name_loc]
          skip_markup_space
        end
        close_loc = @reader.location
        unless @reader.peek_raw == ")"
          add_syntax("Malformed mixed content model: expected ')'", close_loc)
          return [nil, nil, []]
        end
        _close_char, close_frame = @reader.read_raw
        check_group_frames(open_frame, close_frame, close_loc)

        star = false
        if @reader.peek_raw == "*"
          @reader.read_raw
          star = true
        end

        if names.empty?
          return [:mixed, nil, []]
        end

        unless star
          add_syntax(
            "Mixed content declaration with element names must end with ')*'",
            close_loc,
          )
        end

        seen = {}
        names.each do |name, loc|
          if seen[name]
            add_validity(
              "Definition of '#{element_name}' has duplicate references " \
              "to '#{name}'",
              loc,
            )
          else
            seen[name] = true
          end
        end
        [:mixed, nil, names.map(&:first)]
      end

      def parse_group_after_open(open_frame, open_loc)
        first = parse_particle
        unless first
          add_syntax("Expected content particle in content model",
                     @reader.location)
          return ContentModel::Sequence.new([])
        end
        children = [first]
        separator = nil
        loop do
          skip_markup_space
          char = @reader.peek_raw
          case char
          when ")"
            close_loc = @reader.location
            _close_char, close_frame = @reader.read_raw
            check_group_frames(open_frame, close_frame, close_loc)
            node = if separator == "|"
                     ContentModel::Choice.new(children)
                   else
                     ContentModel::Sequence.new(children)
                   end
            return apply_occurrence(node, read_occurrence)
          when ",", "|"
            if separator && separator != char
              add_syntax(
                "Mixed separators in a content model group",
                @reader.location,
              )
            end
            separator ||= char
            @reader.read_raw
            skip_markup_space
            child = parse_particle
            unless child
              add_syntax(
                "Expected content particle after '#{char}'",
                @reader.location,
              )
              return ContentModel::Sequence.new(children)
            end
            children << child
          when nil
            add_syntax("Unterminated content model group", open_loc)
            return ContentModel::Sequence.new(children)
          else
            add_syntax(
              "Unexpected token '#{char}' in content model group",
              @reader.location,
            )
            return ContentModel::Sequence.new(children)
          end
        end
      end

      def check_group_frames(open_frame, close_frame, close_loc)
        return unless open_frame && close_frame
        return if open_frame.id == close_frame.id

        add_syntax(
          "Content-model group does not start and end in the same entity",
          close_loc,
        )
      end

      def parse_particle
        skip_markup_space
        if @reader.peek_raw == "("
          open_loc = @reader.location
          open_frame = @reader.current_frame
          @reader.read_raw
          skip_markup_space
          return parse_group_after_open(open_frame, open_loc)
        end

        name = read_raw_name
        return nil unless name

        node = ContentModel::Element.new(name)
        apply_occurrence(node, read_occurrence)
      end

      def read_occurrence
        char = @reader.peek_raw
        if ContentModel::OCCURRENCES.key?(char)
          @reader.read_raw
          ContentModel::OCCURRENCES[char]
        else
          :once
        end
      end

      def apply_occurrence(node, occurrence)
        return node if occurrence == :once

        case node
        when ContentModel::Element
          ContentModel::Element.new(node.name, occurrence: occurrence)
        when ContentModel::Sequence
          ContentModel::Sequence.new(node.children, occurrence: occurrence)
        when ContentModel::Choice
          ContentModel::Choice.new(node.children, occurrence: occurrence)
        else
          node
        end
      end

      # -- ATTLIST declarations -------------------------------------------

      def parse_attlist_declaration(open_frame, _keyword_loc)
        with_declaration do
          require_markup_space(
            "Expected whitespace after ATTLIST declaration keyword",
          )
          element_loc = @reader.location
          element_name = read_raw_name
          unless element_name
            add_syntax("Expected element name in ATTLIST declaration",
                       element_loc)
            recover_to_declaration_end
            return
          end

          loop do
            spaced = skip_markup_space
            break if @reader.eof?

            if @reader.peek_raw == ">"
              break
            end

            unless spaced
              add_syntax(
                "Expected whitespace before attribute definition",
                @reader.location,
              )
            end

            attr_loc = @reader.location
            attr_name = read_raw_name
            unless attr_name
              add_syntax("Expected attribute name in ATTLIST declaration",
                         attr_loc)
              recover_to_declaration_end
              return
            end

            require_markup_space(
              "Expected whitespace after attribute name '#{attr_name}'",
            )
            type, enumeration = parse_attribute_type(attr_loc)
            require_markup_space(
              "Expected whitespace after attribute type of '#{attr_name}'",
            )
            default_kind, default_value = parse_default_decl(attr_loc)

            attdef = AttDef.new(
              element: element_name, name: attr_name, type: type,
              enumeration: enumeration, default_kind: default_kind,
              default_value: default_value, location: attr_loc,
              external: open_frame&.external == true
            )
            table = (@model.attributes[element_name] ||= {})
            table[attr_name] = attdef unless table.key?(attr_name)
          end

          expect_decl_end(open_frame)
        end
      end

      def parse_attribute_type(attr_loc)
        loc = @reader.location
        word = read_markup_name
        case word
        when "CDATA" then [:cdata, nil]
        when "ID" then [:id, nil]
        when "IDREF" then [:idref, nil]
        when "IDREFS" then [:idrefs, nil]
        when "ENTITY" then [:entity, nil]
        when "ENTITIES" then [:entities, nil]
        when "NMTOKEN" then [:nmtoken, nil]
        when "NMTOKENS" then [:nmtokens, nil]
        when "NOTATION"
          require_markup_space(
            "Expected whitespace after NOTATION in attribute type",
          )
          unless @reader.peek_raw == "("
            add_syntax(
              "NOTATION attribute type requires a parenthesized list",
              @reader.location,
            )
            return [:notation, []]
          end
          tokens = parse_enumeration_list(:notation, attr_loc)
          [:notation, tokens]
        when nil
          if @reader.peek_raw == "("
            tokens = parse_enumeration_list(:enumeration, attr_loc)
            [:enumeration, tokens]
          else
            add_syntax("Expected attribute type", loc)
            [:cdata, nil]
          end
        else
          add_syntax("Unknown attribute type '#{word}'", loc)
          [:cdata, nil]
        end
      end

      def parse_enumeration_list(kind, _attr_loc)
        open_frame = @reader.current_frame
        open_loc = @reader.location
        @reader.read_raw # '('
        skip_markup_space
        tokens = []
        seen = {}
        loop do
          token_loc = @reader.location
          token = read_raw_nmtoken
          unless token
            add_syntax(
              "Expected token in #{kind} attribute declaration",
              token_loc,
            )
            break
          end
          if seen[token]
            label = kind == :notation ? "notation" : "enumeration"
            add_validity(
              "Attribute #{label} value token '#{token}' duplicated",
              token_loc,
            )
          else
            seen[token] = true
            tokens << token
          end
          skip_markup_space
          char = @reader.peek_raw
          if char == "|"
            @reader.read_raw
            skip_markup_space
          elsif char == ")"
            close_loc = @reader.location
            _close_char, close_frame = @reader.read_raw
            check_group_frames(open_frame, close_frame, close_loc)
            return tokens
          else
            add_syntax(
              "Expected '|' or ')' in #{kind} attribute declaration",
              @reader.location,
            )
            recover_to_parenthesis_or_gt
            return tokens
          end
        end
        skip_until_closing_parenthesis(open_frame, open_loc)
        tokens
      end

      def skip_until_closing_parenthesis(open_frame, open_loc)
        until @reader.eof?
          char = @reader.peek_raw
          if char == ")"
            close_loc = @reader.location
            _char, close_frame = @reader.read_raw
            check_group_frames(open_frame, close_frame, close_loc)
            return
          elsif char == ">"
            return
          else
            @reader.read_raw
          end
        end
        add_syntax("Unterminated parenthesized list", open_loc)
      end

      def recover_to_parenthesis_or_gt
        until @reader.eof?
          char = @reader.read_raw&.first
          break if RECOVERY_STOPS.include?(char)

          if QUOTE_CHARS.include?(char)
            until @reader.eof?
              c = @reader.read_raw&.first
              break if c == char
            end
          end
        end
      end

      def parse_default_decl(_attr_loc)
        skip_markup_space
        if @reader.peek_raw == "#"
          @reader.read_raw
          loc = @reader.location
          word = read_raw_name
          case word
          when "REQUIRED" then [:required, nil]
          when "IMPLIED" then [:implied, nil]
          when "FIXED"
            require_markup_space("Expected whitespace after #FIXED")
            value = read_attr_value_literal
            unless value
              add_syntax("Expected attribute value after #FIXED",
                         @reader.location)
              return [:fixed, nil]
            end
            [:fixed, value]
          else
            add_syntax("Unknown attribute default keyword '##{word}'", loc)
            [:implied, nil]
          end
        else
          loc = @reader.location
          value = read_attr_value_literal
          if value.nil?
            add_syntax("Expected attribute default declaration", loc)
            return [:implied, nil]
          end
          [:default, value]
        end
      end

      def read_attr_value_literal
        skip_markup_space
        quote = @reader.peek_raw
        return nil unless QUOTE_CHARS.include?(quote)

        start_loc = @reader.location
        @reader.read_raw
        buffer = +""
        until @reader.eof?
          char = @reader.peek_raw
          if char == quote
            @reader.read_raw
            return buffer
          elsif char == "<"
            add_syntax(
              "Unescaped '<' is not allowed in attribute default values",
              @reader.location,
            )
            @reader.read_raw
            buffer << char
          else
            @reader.read_raw
            buffer << char
          end
        end
        add_syntax("Unterminated attribute default value", start_loc)
        buffer
      end

      # -- ENTITY declarations --------------------------------------------

      def parse_entity_declaration(open_frame, _keyword_loc)
        with_declaration do
          require_markup_space(
            "Expected whitespace after ENTITY declaration keyword",
          )
          parameter = false
          if @reader.peek_raw == "%"
            @reader.read_raw
            parameter = true
            require_markup_space(
              "Expected whitespace after '%' in parameter entity declaration",
            )
          end

          name_loc = @reader.location
          name = read_raw_name
          unless name
            add_syntax("Expected entity name in ENTITY declaration", name_loc)
            recover_to_declaration_end
            return
          end

          require_markup_space(
            "Expected whitespace after entity name '#{name}'",
          )
          quote = @reader.peek_raw
          entity = if QUOTE_CHARS.include?(quote)
                     parse_internal_entity_declaration(
                       open_frame, name, name_loc, parameter, quote
                     )
                   else
                     parse_external_entity_declaration(
                       open_frame, name, name_loc, parameter
                     )
                   end

          if entity
            table = parameter ? @model.parameter_entities : @model.entities
            table[name] = entity unless table.key?(name)
          end
        end
      end

      def parse_internal_entity_declaration(open_frame, name, name_loc,
                                             parameter, quote)
        value = parse_entity_value(quote)
        skip_markup_space
        if %w[NDATA].include?(peek_raw_name)
          add_syntax(
            "NDATA is only allowed on external entity declarations",
            @reader.location,
          )
        end
        expect_decl_end(open_frame)
        EntityDecl.new(
          name: name, parameter: parameter, value: value,
          external_entity: false, location: name_loc,
          origin_external: open_frame&.external == true,
          base_uri: open_frame&.base_uri
        )
      end

      def parse_external_entity_declaration(open_frame, name, name_loc,
                                              parameter)
        keyword = read_markup_name
        unless %w[SYSTEM PUBLIC].include?(keyword)
          add_syntax(
            "Expected SYSTEM, PUBLIC or a quoted entity value in " \
            "ENTITY declaration",
            @reader.location,
          )
          recover_to_declaration_end
          return nil
        end

        public_id, system_id = parse_external_id_for(keyword)
        if system_id.nil? && public_id.nil?
          recover_to_declaration_end
          return nil
        end

        ndata = nil
        unless parameter
          spaced = skip_markup_space
          if peek_raw_name == "NDATA"
            unless spaced
              add_syntax(
                "Expected whitespace before NDATA",
                @reader.location,
              )
            end
            consume_raw_name("NDATA")
            require_markup_space("Expected whitespace after NDATA")
            ndata_loc = @reader.location
            ndata = read_raw_name
            unless ndata
              add_syntax("Expected notation name after NDATA", ndata_loc)
            end
          end
        end

        expect_decl_end(open_frame)
        EntityDecl.new(
          name: name, parameter: parameter, external_entity: true,
          system_id: system_id, public_id: public_id, ndata: ndata,
          location: name_loc, origin_external: open_frame&.external == true,
          base_uri: open_frame&.base_uri
        )
      end

      def parse_external_id_for(keyword)
        require_markup_space("Expected whitespace after #{keyword}")
        if keyword == "SYSTEM"
          system_id = read_system_literal
          unless system_id
            add_syntax("Expected system literal after SYSTEM", @reader.location)
            return [nil, nil]
          end
          [nil, system_id]
        else
          public_id = read_pubid_literal
          unless public_id
            add_syntax(
              "Expected public identifier after PUBLIC", @reader.location
            )
            return [nil, nil]
          end
          require_markup_space(
            "Expected whitespace after public identifier",
          )
          system_id = read_system_literal
          unless system_id
            add_syntax(
              "PUBLIC external identifier requires a system literal",
              @reader.location,
            )
            return [nil, nil]
          end
          [public_id, system_id]
        end
      end

      def read_system_literal
        skip_markup_space
        quote = @reader.peek_raw
        return nil unless QUOTE_CHARS.include?(quote)

        start_loc = @reader.location
        @reader.read_raw
        buffer = +""
        until @reader.eof?
          char = @reader.peek_raw
          @reader.read_raw
          return buffer if char == quote

          buffer << char
        end
        add_syntax("Unterminated system literal", start_loc)
        nil
      end

      def read_pubid_literal
        skip_markup_space
        quote = @reader.peek_raw
        return nil unless QUOTE_CHARS.include?(quote)

        start_loc = @reader.location
        @reader.read_raw
        buffer = +""
        until @reader.eof?
          char = @reader.peek_raw
          @reader.read_raw
          if char == quote
            unless Moxml::RactorLocal.regexp(PUBID_CHAR_RE).match?(buffer)
              add_validity(
                "Public identifier contains an illegal character",
                start_loc,
              )
            end
            return buffer
          end
          buffer << char
        end
        add_syntax("Unterminated public identifier literal", start_loc)
        nil
      end

      def parse_entity_value(quote)
        start_loc = @reader.location
        @reader.read_raw # opening quote
        buffer = +""
        until @reader.eof?
          char = @reader.peek_raw
          if char == quote
            @reader.read_raw
            return buffer
          elsif char == "&"
            @reader.read_raw
            reference = read_reference_body(quote)
            if reference.nil?
              add_syntax("Malformed entity reference in entity value",
                         @reader.location)
            elsif reference.start_with?("#")
              decoded = decode_charref(reference)
              if decoded
                buffer << decoded
              else
                add_syntax(
                  "Invalid character reference '&#{reference};' in entity " \
                  "value",
                  start_loc,
                )
              end
            else
              unless NameProduction.name?(reference)
                add_syntax(
                  "Malformed entity reference '&#{reference};' in entity " \
                  "value",
                  start_loc,
                )
              end
              buffer << "&#{reference};"
            end
          elsif char == "%"
            parse_pe_in_entity_value(buffer, start_loc)
          else
            @reader.read_raw
            buffer << char
          end
        end
        add_syntax("Unterminated entity value literal", start_loc)
        buffer
      end

      def parse_pe_in_entity_value(buffer, _start_loc)
        frame = @reader.current_frame
        rest = frame ? (frame.text[frame.pos, 512] || "") : ""
        match = Moxml::RactorLocal.regexp(NameProduction::PE_REFERENCE_RE)
          .match(rest)
        unless match
          add_syntax(
            "'%' is forbidden in an entity value except for " \
            "parameter-entity references",
            @reader.location,
          )
          @reader.read_raw
          return
        end
        name = match[1]
        loc = location_of(frame)
        unless frame&.external
          add_syntax(
            "Parameter-entity reference '%#{name};' is not allowed within " \
            "a markup declaration in the internal DTD subset",
            loc,
          )
        end
        @reader.consume_raw_chars(match[0].length)
        expanded = expand_parameter_entity_value(name, loc, [])
        buffer << expanded if expanded
      end

      def read_reference_body(quote)
        buffer = +""
        until @reader.eof?
          char = @reader.peek_raw
          return nil if char == quote || REFERENCE_STOPS.include?(char)
          return nil if Moxml::DTD::XML_WHITESPACE.include?(char)

          @reader.read_raw
          return buffer if char == ";"

          buffer << char
          return nil if buffer.length > 256
        end
        nil
      end

      def decode_charref(reference)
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
        code == 0x9 || code == 0xA || code == 0xD ||
          code.between?(0x20, 0xD7FF) ||
          code.between?(0xE000, 0xFFFD) ||
          code.between?(0x10000, 0x10FFFF)
      end

      # -- NOTATION declarations ------------------------------------------

      def parse_notation_declaration(open_frame, _keyword_loc)
        with_declaration do
          require_markup_space(
            "Expected whitespace after NOTATION declaration keyword",
          )
          name_loc = @reader.location
          name = read_raw_name
          unless name
            add_syntax("Expected notation name in NOTATION declaration",
                       name_loc)
            recover_to_declaration_end
            return
          end

          require_markup_space(
            "Expected whitespace after notation name '#{name}'",
          )
          keyword = read_raw_name
          public_id = nil
          system_id = nil
          case keyword
          when "SYSTEM"
            require_markup_space(
              "Expected whitespace after SYSTEM in NOTATION declaration",
            )
            system_id = read_system_literal
            unless system_id
              add_syntax("Expected system literal in NOTATION declaration",
                         @reader.location)
              recover_to_declaration_end
              return
            end
          when "PUBLIC"
            require_markup_space(
              "Expected whitespace after PUBLIC in NOTATION declaration",
            )
            public_id = read_pubid_literal
            unless public_id
              add_syntax(
                "Expected public identifier in NOTATION declaration",
                @reader.location,
              )
              recover_to_declaration_end
              return
            end
            spaced = skip_markup_space
            if QUOTE_CHARS.include?(@reader.peek_raw)
              unless spaced
                add_syntax(
                  "Expected whitespace before system literal in NOTATION " \
                  "declaration",
                  @reader.location,
                )
              end
              system_id = read_system_literal
            end
          else
            add_syntax(
              "Expected SYSTEM or PUBLIC in NOTATION declaration",
              @reader.location,
            )
            recover_to_declaration_end
            return
          end

          expect_decl_end(open_frame)
          if @model.notations.key?(name)
            add_validity("Notation '#{name}' is already declared", name_loc)
          else
            @model.notations[name] = NotationDecl.new(
              name: name, system_id: system_id, public_id: public_id,
              location: name_loc, external: open_frame&.external == true
            )
          end
        end
      end

      # -- shared token helpers -------------------------------------------

      def with_declaration
        @declaration_depth += 1
        yield
      ensure
        @declaration_depth -= 1
      end

      def expect_decl_end(open_frame) # rubocop:disable Naming/PredicateMethod
        skip_markup_space
        if @reader.eof?
          add_syntax("Unterminated DTD declaration (expected '>')",
                     @reader.location)
          return false
        end
        unless @reader.peek_raw == ">"
          add_syntax(
            "Expected '>' to close DTD declaration",
            @reader.location,
          )
          recover_to_declaration_end
          return false
        end

        close_loc = @reader.location
        _char, close_frame = @reader.read_raw
        if open_frame && close_frame && close_frame.id != open_frame.id
          add_syntax(
            "Markup declaration does not start and end in the same entity",
            close_loc,
          )
        end
        true
      end

      def recover_to_declaration_end
        quote = nil
        until @reader.eof?
          char, = @reader.read_raw
          next if char.nil?

          if quote
            quote = nil if char == quote
          elsif QUOTE_CHARS.include?(char)
            quote = char
          elsif char == ">"
            return
          end
        end
      end

      def skip_markup_space
        consumed = false
        loop do
          while (char = @reader.peek_raw) &&
              Moxml::DTD::XML_WHITESPACE.include?(char)
            @reader.read_raw
            consumed = true
          end
          break unless @reader.peek_raw == "%"

          match = pe_reference_match
          break unless match

          expand_pe_reference(match)
          consumed = true
        end
        consumed
      end

      def require_markup_space(message) # rubocop:disable Naming/PredicateMethod
        return true if skip_markup_space

        add_syntax(message, @reader.location)
        false
      end

      # Reads a Name from the current frame (no PE expansion, no leading
      # whitespace skip).
      def read_raw_name
        frame = @reader.current_frame
        return nil unless frame

        first = @reader.peek_raw
        return nil unless first && NameProduction.name_start_char?(first)

        name = +""
        while (current = @reader.current_frame) && current.id == frame.id
          char = @reader.peek_raw
          break unless char && NameProduction.name_char?(char)

          @reader.read_raw
          name << char
        end
        name
      end

      # Reads a Name, expanding any leading parameter-entity references.
      def read_markup_name
        skip_markup_space
        read_raw_name
      end

      def read_raw_nmtoken
        frame = @reader.current_frame
        return nil unless frame

        first = @reader.peek_raw
        return nil unless first && NameProduction.name_char?(first)

        token = +""
        while (current = @reader.current_frame) && current.id == frame.id
          char = @reader.peek_raw
          break unless char && NameProduction.name_char?(char)

          @reader.read_raw
          token << char
        end
        token
      end

      def peek_raw_name
        frame = @reader.current_frame
        return nil unless frame

        rest = frame.text[frame.pos, 512] || ""
        match = Moxml::RactorLocal.regexp(NameProduction::NAME_PREFIX_RE)
          .match(rest)
        match && match[0]
      end

      def consume_raw_name(word) # rubocop:disable Naming/PredicateMethod
        return false unless peek_raw_name == word

        @reader.consume_raw_chars(word.length)
        true
      end
    end
  end
end
