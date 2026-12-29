# frozen_string_literal: true

module Moxml
  class ParsePolicy
    # Single-pass, Ruby-layer enforcement of a ParsePolicy over raw XML.
    #
    # The guard walks the markup structure without building a tree:
    #   - DOCTYPE: forbidden unless allow_doctype; external subsets,
    #     external entities and parameter entities are rejected whatever
    #     allow_doctype says
    #   - entity references: declared internal general entities are
    #     budgeted against max_entity_expansion (with a nesting cap and
    #     cycle detection); undefined references are rejected
    #   - element nesting is counted against max_depth
    #   - namespace declarations, prefixes and attribute expanded names
    #     are checked (unbound prefix, duplicate attribute, reserved
    #     xml/xmlns binding rules)
    #
    # Comments, CDATA sections and processing instructions are skipped
    # verbatim, so markup-looking text inside them never triggers a policy
    # decision. Malformed XML without a policy violation is left for the
    # adapter to reject with its own ParseError.
    class Guard
      XML_NS = "http://www.w3.org/XML/1998/namespace"
      XMLNS_NS = "http://www.w3.org/2000/xmlns/"
      MAX_ENTITY_NESTING = 16
      BUILTIN_ENTITIES = %w[amp lt gt quot apos].freeze
      ENTITY_NAME_RE = /\A[A-Za-z_:][A-Za-z0-9_.:-]*\z/
      WHITESPACE_BYTES = [0x20, 0x09, 0x0A, 0x0D].freeze

      LT = 0x3C
      GT = 0x3E
      SLASH = 0x2F
      BANG = 0x21
      QUESTION = 0x3F
      LBRACKET = 0x5B
      RBRACKET = 0x5D
      EQUALS = 0x3D
      AMP = 0x26
      SEMI = 0x3B
      PERCENT = 0x25
      HASH = 0x23
      DQUOTE = 0x22
      SQUOTE = 0x27

      Scope = Struct.new(:parent, :bindings) do
        def lookup(prefix)
          scope = self
          while scope
            return scope.bindings[prefix] if scope.bindings.key?(prefix)

            scope = scope.parent
          end
          nil
        end
      end
      private_constant :Scope

      def initialize(policy)
        @policy = policy
        @source = ""
        @bytes = "".b
        @length = 0
        @pos = 0
        @entities = {}
        @entity_sizes = {}
        @resolving = []
        @expanded = 0
        @frames = []
        @scope = Scope.new(nil, { "xml" => XML_NS, "xmlns" => XMLNS_NS })
      end

      def check!(source)
        @source = source
        @bytes = source.b
        @length = @bytes.bytesize
        @pos = 0
        scan_document
        self
      end

      private

      def scan_document
        while @pos < @length
          lt = @bytes.index("<", @pos)
          unless lt
            scan_entities(@pos, @length)
            break
          end
          scan_entities(@pos, lt)
          @pos = lt
          if @bytes.byteslice(@pos, 4) == "<!--"
            skip_until("-->", 4)
          elsif @bytes.byteslice(@pos, 9) == "<![CDATA["
            skip_until("]]>", 9)
          elsif @bytes.byteslice(@pos, 2) == "<?"
            skip_until("?>", 2)
          elsif @bytes.byteslice(@pos, 9) == "<!DOCTYPE"
            parse_doctype
          elsif @bytes.byteslice(@pos, 2) == "<!"
            skip_declaration(2)
          elsif @bytes.byteslice(@pos, 2) == "</"
            parse_end_tag
          else
            parse_start_tag
          end
        end
      end

      # -- entity references ---------------------------------------------

      def scan_entities(from, stop)
        return if from >= stop

        amp = @bytes.index("&", from)
        return unless amp && amp < stop

        scan_entities_in_string(@source.byteslice(from, stop - from))
      end

      def scan_entities_in_string(segment)
        offset = 0
        while (amp = segment.index("&", offset))
          semi = segment.index(";", amp + 1)
          break unless semi

          ref = segment[(amp + 1)...semi]
          handle_entity_reference(ref) if entity_reference_name?(ref)
          offset = semi + 1
        end
      end

      def entity_reference_name?(ref)
        return false if ref.empty?
        return false if ref.start_with?("#")

        Moxml::RactorLocal.regexp(ENTITY_NAME_RE).match?(ref)
      end

      def handle_entity_reference(ref)
        return if BUILTIN_ENTITIES.include?(ref)

        unless @entities.key?(ref)
          raise UndefinedEntityError.new(
            "entity &#{ref}; is not declared",
            detail: ref,
          )
        end
        limit = @policy.max_entity_expansion
        return if limit.nil?

        @expanded += entity_expansion_size(ref, 0)
        return unless @expanded > limit

        raise EntityLimitError.new(
          "entity expansion limit exceeded (max_entity_expansion #{limit})",
          limit: limit,
        )
      end

      def entity_expansion_size(name, depth)
        if depth >= MAX_ENTITY_NESTING
          raise EntityLimitError.new(
            "entity expansion nesting limit exceeded " \
            "(depth #{MAX_ENTITY_NESTING})",
            limit: MAX_ENTITY_NESTING,
            detail: name,
          )
        end
        return @entity_sizes[name] if @entity_sizes.key?(name)

        if @resolving.include?(name)
          raise EntityLimitError.new(
            "recursive entity reference &#{name};",
            detail: name,
          )
        end

        value = @entities[name]
        unless value
          raise UndefinedEntityError.new(
            "entity &#{name}; is not declared",
            detail: name,
          )
        end

        @resolving.push(name)
        size = expanded_value_size(value, depth + 1)
        @resolving.pop
        @entity_sizes[name] = size
        size
      end

      def expanded_value_size(value, depth)
        limit = @policy.max_entity_expansion
        size = 0
        cursor = 0
        while (amp = value.index("&", cursor))
          semi = value.index(";", amp + 1)
          break unless semi

          ref = value[(amp + 1)...semi]
          size += value[cursor...amp].to_s.bytesize
          size += if ref.start_with?("#")
                    char_ref_size(ref)
                  elsif BUILTIN_ENTITIES.include?(ref)
                    1
                  elsif Moxml::RactorLocal.regexp(ENTITY_NAME_RE).match?(ref)
                    entity_expansion_size(ref, depth)
                  else
                    ref.bytesize + 2
                  end
          if limit && size > limit
            raise EntityLimitError.new(
              "entity expansion limit exceeded " \
              "(max_entity_expansion #{limit})",
              limit: limit,
              detail: value[0, 40],
            )
          end
          cursor = semi + 1
        end
        size + value[cursor..].to_s.bytesize
      end

      def char_ref_size(ref)
        body = ref[1..].to_s
        code = if body.start_with?("x", "X")
                 parse_integer(body[1..], 16)
               else
                 parse_integer(body, 10)
               end
        return ref.bytesize + 2 unless valid_codepoint?(code)

        [code].pack("U").bytesize
      rescue RangeError
        ref.bytesize + 2
      end

      def parse_integer(text, base)
        return nil if text.nil? || text.empty?

        Integer(text, base)
      rescue ArgumentError
        nil
      end

      def valid_codepoint?(code)
        code&.between?(1, 0x10FFFF) && !(0xD800..0xDFFF).cover?(code)
      end

      # -- DOCTYPE -------------------------------------------------------

      def parse_doctype
        unless @policy.allow_doctype
          raise DoctypeForbiddenError.new(
            "DOCTYPE is forbidden by the parse policy",
            detail: "allow_doctype=false",
          )
        end

        @pos += 9
        skip_whitespace
        @pos += 1 while @pos < @length && !doctype_delimiter?(@bytes.getbyte(@pos))
        skip_whitespace

        if keyword_at?("SYSTEM") || keyword_at?("PUBLIC")
          raise ExternalEntityError.new(
            "external DTD subsets are never resolved",
            detail: "external subset",
          )
        end

        if @bytes.getbyte(@pos) == LBRACKET
          @pos += 1
          parse_internal_subset
        end

        skip_whitespace
        if @bytes.getbyte(@pos) == GT
          @pos += 1
        else
          skip_declaration(0)
        end
      end

      def doctype_delimiter?(byte)
        byte.nil? || WHITESPACE_BYTES.include?(byte) ||
          byte == LBRACKET || byte == GT
      end

      def parse_internal_subset
        while @pos < @length
          skip_whitespace
          break if @pos >= @length

          byte = @bytes.getbyte(@pos)
          if byte == RBRACKET
            @pos += 1
            return
          elsif @bytes.byteslice(@pos, 4) == "<!--"
            skip_until("-->", 4)
          elsif @bytes.byteslice(@pos, 2) == "<?"
            skip_until("?>", 2)
          elsif entity_declaration_at?
            parse_entity_declaration
          elsif @bytes.byteslice(@pos, 2) == "<!"
            skip_declaration(2)
          elsif byte == PERCENT
            raise ExternalEntityError.new(
              "parameter entities are never resolved",
              detail: "parameter entity reference",
            )
          else
            @pos += 1
          end
        end
      end

      def entity_declaration_at?
        return false unless @bytes.byteslice(@pos, 8) == "<!ENTITY"

        nxt = @bytes.getbyte(@pos + 8)
        !nxt.nil? && WHITESPACE_BYTES.include?(nxt)
      end

      def parse_entity_declaration
        @pos += 8
        skip_whitespace
        if @bytes.getbyte(@pos) == PERCENT
          raise ExternalEntityError.new(
            "parameter entities are never resolved",
            detail: "parameter entity declaration",
          )
        end

        name_start = @pos
        while @pos < @length &&
            (byte = @bytes.getbyte(@pos)) &&
            !WHITESPACE_BYTES.include?(byte) && byte != GT && byte != PERCENT
          @pos += 1
        end
        name = slice_utf8(name_start, @pos)
        skip_whitespace

        if keyword_at?("SYSTEM") || keyword_at?("PUBLIC")
          raise ExternalEntityError.new(
            "external entity '#{name}' is never resolved",
            detail: "external entity #{name}",
          )
        end

        skip_whitespace
        value = nil
        quote = @bytes.getbyte(@pos)
        if [DQUOTE, SQUOTE].include?(quote)
          @pos += 1
          value_start = @pos
          @pos += 1 while @pos < @length && @bytes.getbyte(@pos) != quote
          value = slice_utf8(value_start, @pos)
          @pos += 1 if @bytes.getbyte(@pos) == quote
        end

        skip_whitespace
        @pos += 1 while @pos < @length && @bytes.getbyte(@pos) != GT
        @pos += 1 if @pos < @length && @bytes.getbyte(@pos) == GT

        if !name.empty? && value && !@entities.key?(name)
          @entities[name] = value
        end
      end

      # -- tags ----------------------------------------------------------

      def parse_end_tag
        @pos += 2
        gt = @bytes.index(">", @pos)
        @pos = gt ? gt + 1 : @length
        return if @frames.empty?

        @scope = @frames.pop
      end

      def parse_start_tag
        start = @pos
        @pos += 1
        name_start = @pos
        while @pos < @length
          byte = @bytes.getbyte(@pos)
          break if tag_name_delimiter?(byte)

          @pos += 1
        end
        name = slice_utf8(name_start, @pos)

        attrs = []
        self_closing = false
        loop do
          skip_whitespace
          break if @pos >= @length

          byte = @bytes.getbyte(@pos)
          if byte == GT
            @pos += 1
            break
          elsif byte == SLASH
            self_closing = true
            @pos += 1
            skip_whitespace
            @pos += 1 if @bytes.getbyte(@pos) == GT
            break
          end

          attr_start = @pos
          while @pos < @length
            byte = @bytes.getbyte(@pos)
            break if tag_name_delimiter?(byte) || byte == EQUALS

            @pos += 1
          end
          attr_name = slice_utf8(attr_start, @pos)
          skip_whitespace

          value = nil
          if @bytes.getbyte(@pos) == EQUALS
            @pos += 1
            skip_whitespace
            quote = @bytes.getbyte(@pos)
            if [DQUOTE, SQUOTE].include?(quote)
              @pos += 1
              value_start = @pos
              @pos += 1 while @pos < @length && @bytes.getbyte(@pos) != quote
              value = slice_utf8(value_start, @pos)
              @pos += 1 if @bytes.getbyte(@pos) == quote
            else
              value_start = @pos
              while @pos < @length
                byte = @bytes.getbyte(@pos)
                break if WHITESPACE_BYTES.include?(byte) || byte == GT

                @pos += 1
              end
              value = slice_utf8(value_start, @pos)
            end
          end

          attrs << [attr_name, value] unless attr_name.empty?
          @pos += 1 if @pos == attr_start
        end

        @pos = start + 1 if @pos == start
        process_element(name, attrs, self_closing)
      end

      def tag_name_delimiter?(byte)
        byte.nil? || WHITESPACE_BYTES.include?(byte) ||
          byte == GT || byte == SLASH
      end

      def process_element(name, attrs, self_closing)
        new_scope = validate_namespaces(name, attrs)

        depth = @frames.length + 1
        max_depth = @policy.max_depth
        if max_depth && depth > max_depth
          raise DepthLimitError.new(
            "element nesting depth limit exceeded (max_depth #{max_depth})",
            limit: max_depth,
            detail: name,
          )
        end

        return if self_closing

        @frames.push(@scope)
        @scope = new_scope
      end

      # -- namespaces ----------------------------------------------------

      def validate_namespaces(name, attrs)
        declarations = {}
        attrs.each do |(attr_name, value)|
          next unless attr_name == "xmlns" || attr_name.start_with?("xmlns:")

          prefix = attr_name == "xmlns" ? "" : attr_name.split(":", 2)[1].to_s
          if declarations.key?(prefix)
            raise DuplicateAttributeError.new(
              "duplicate namespace declaration '#{attr_name}'",
              detail: attr_name,
            )
          end
          declarations[prefix] = value.to_s
        end

        declarations.each do |prefix, uri|
          validate_namespace_declaration(prefix, uri)
        end

        scope = declarations.empty? ? @scope : Scope.new(@scope, declarations)
        check_element_prefix(name, scope)

        seen = {}
        attrs.each do |(attr_name, value)|
          next if attr_name == "xmlns" || attr_name.start_with?("xmlns:")

          prefix, local = split_qname(attr_name)
          expanded = if prefix
                       [resolve_attribute_prefix(prefix, scope, attr_name), local]
                     else
                       [nil, local]
                     end
          if seen.key?(expanded)
            raise DuplicateAttributeError.new(
              "duplicate attribute '#{attr_name}'",
              detail: attr_name,
            )
          end
          seen[expanded] = true
          scan_entities_in_string(value) if value
        end
        scope
      end

      def check_element_prefix(name, scope)
        return if name.empty?

        prefix, = split_qname(name)
        return unless prefix

        if prefix == "xmlns"
          raise NamespaceViolationError.new(
            "the xmlns prefix cannot be used on an element name",
            detail: name,
          )
        end

        resolve_attribute_prefix(prefix, scope, name)
      end

      def resolve_attribute_prefix(prefix, scope, qname)
        if prefix == "xmlns"
          raise NamespaceViolationError.new(
            "the xmlns prefix cannot be used on an attribute name",
            detail: qname,
          )
        end

        uri = scope.lookup(prefix)
        if uri.nil? || uri.empty?
          raise UnboundPrefixError.new(
            "unbound namespace prefix '#{prefix}'",
            detail: qname,
          )
        end
        uri
      end

      def validate_namespace_declaration(prefix, uri)
        if prefix == "xmlns"
          raise NamespaceViolationError.new(
            "the xmlns prefix cannot be declared",
            detail: "xmlns:xmlns",
          )
        end
        if prefix == "xml"
          unless uri == XML_NS
            raise NamespaceViolationError.new(
              "the xml prefix must be bound to #{XML_NS}",
              detail: uri,
            )
          end
          return
        end
        if uri == XML_NS
          raise NamespaceViolationError.new(
            "the xml namespace may only be bound to the xml prefix",
            detail: uri,
          )
        end
        if uri == XMLNS_NS
          raise NamespaceViolationError.new(
            "the xmlns namespace cannot be bound",
            detail: uri,
          )
        end
        if !prefix.empty? && uri.empty?
          raise NamespaceViolationError.new(
            "namespace prefix '#{prefix}' cannot be undeclared",
            detail: prefix,
          )
        end
      end

      def split_qname(name)
        idx = name.index(":")
        return [nil, name] unless idx

        [name[0...idx], name[(idx + 1)..].to_s]
      end

      # -- low-level helpers ---------------------------------------------

      def skip_whitespace
        @pos += 1 while @pos < @length &&
            WHITESPACE_BYTES.include?(@bytes.getbyte(@pos))
      end

      def skip_until(terminator, prefix_len)
        idx = @bytes.index(terminator, @pos + prefix_len)
        @pos = idx ? idx + terminator.bytesize : @length
      end

      def skip_declaration(prefix_len)
        @pos += prefix_len
        quote = nil
        while @pos < @length
          byte = @bytes.getbyte(@pos)
          @pos += 1
          if quote
            quote = nil if byte == quote
          elsif [DQUOTE, SQUOTE].include?(byte)
            quote = byte
          elsif byte == GT
            return
          end
        end
      end

      def keyword_at?(word)
        return false unless @bytes.byteslice(@pos, word.bytesize) == word

        nxt = @bytes.getbyte(@pos + word.bytesize)
        nxt.nil? || WHITESPACE_BYTES.include?(nxt) ||
          nxt == DQUOTE || nxt == SQUOTE
      end

      def slice_utf8(from, to)
        return "" if to <= from

        @source.byteslice(from, to - from).to_s
      end
    end
  end
end
