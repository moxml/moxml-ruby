# frozen_string_literal: true

module Moxml
  module C14n
    # Internal-DTD general entity expansion for canonicalization.
    #
    # Canonical XML (REC-xml-c14n11 §2.3) replaces entity references
    # with their replacement text. Moxml's adapters preserve entity
    # references as in-band markers (Moxml::Entity::MARKER, keyed tag
    # and name) or as EntityReference nodes, so C14N resolves both
    # from the document's DOCTYPE internal subset declarations.
    #
    # A text node, attribute value or namespace URI is scanned for
    # *verified* markers only: markers minted for another document (or
    # forged data) stay literal, the same guarantee serialization
    # relies on. Literal `&name;` text is never re-expanded. Values of
    # entity declarations resolve recursively with a nesting bound and
    # a document-wide expansion budget, matching the parser's limits.
    class Entities
      Declaration = Struct.new(:raw, :external, keyword_init: true)
      private_constant :Declaration

      PREDEFINED = {
        "amp" => "&",
        "lt" => "<",
        "gt" => ">",
        "quot" => '"',
        "apos" => "'",
      }.freeze
      MAX_NESTING = 16
      MAX_EXPANSION = 1 << 20
      ENTITY_DECL_OPEN = "<!ENTITY"
      EXTERNAL_KEYWORDS = %w[SYSTEM PUBLIC].freeze
      QUOTES = ['"', "'"].freeze
      WHITESPACE = [" ", "\t", "\r", "\n"].freeze
      ENTITY_REFERENCE_RE = /&(#[xX][0-9a-fA-F]+|#[0-9]+|[A-Za-z_][\w.:-]*);/
      private_constant :ENTITY_DECL_OPEN, :EXTERNAL_KEYWORDS, :QUOTES,
                       :WHITESPACE, :ENTITY_REFERENCE_RE

      class << self
        # Expansion context for the document owning +node+.
        def for_node(node)
          document = document_of(node)
          return new if document.nil?

          new(
            declarations: declarations_for(document),
            marker_keys: Array(document.entity_marker_key),
          )
        end

        # True when the document owns an internal DTD subset declaring
        # at least one general entity.
        def declarations_present?(node)
          document = document_of(node)
          return false if document.nil?

          !declarations_for(document).empty?
        end

        # True when canonicalization has to resolve entity references:
        # the document declares internal-subset entities, or its parse
        # recorded entity markers / kept entity-reference nodes.
        def present?(node)
          return true if declarations_present?(node)

          document = document_of(node)
          return false if document.nil?

          document.adapter.entity_markers?(document.native) == true
        rescue StandardError
          true
        end

        def declarations_for(document)
          doctype = doctype_of(document)
          subset = doctype&.internal_subset
          return {} if subset.nil? || subset.empty?

          parse_declarations(subset)
        end

        def document_of(node)
          return nil if node.nil?
          return node if node.is_a?(::Moxml::Document)

          node.document
        rescue StandardError
          nil
        end

        def doctype_of(document)
          document.children.find { |child| child.is_a?(::Moxml::Doctype) }
        rescue StandardError
          nil
        end

        # Parses the general-entity declarations of an internal subset.
        # Single quote-aware linear scan: comments, PIs and other
        # markup declarations are skipped, external entities are
        # recorded as unresolvable (an external reference is an
        # error), and parameter entities are ignored.
        def parse_declarations(subset)
          text = subset.to_s
          text = text.dup.force_encoding(Encoding::UTF_8) unless text.encoding == Encoding::UTF_8
          declarations = {}
          index = 0
          length = text.length
          while index < length
            if text[index, 4] == "<!--"
              close = text.index("-->", index + 4)
              index = close ? close + 3 : length
            elsif text[index, 2] == "<?"
              close = text.index("?>", index + 2)
              index = close ? close + 2 : length
            elsif text[index, 8] == "<!ENTITY" &&
                whitespace?(text[index + 8])
              index, name, declaration = parse_entity_declaration(text, index)
              declarations[name] ||= declaration if name
            elsif text[index, 2] == "<!"
              index = skip_declaration(text, index + 2)
            else
              index += 1
            end
          end
          declarations
        end

        def parse_entity_declaration(text, start)
          index = start + ENTITY_DECL_OPEN.length
          index += 1 while whitespace?(text[index])
          if text[index] == "%"
            return [skip_declaration(text, index + 1), nil, nil]
          end

          name_start = index
          index += 1 while index < text.length &&
              !whitespace?(text[index]) && text[index] != ">"
          name = text[name_start...index]
          index += 1 while whitespace?(text[index])

          if EXTERNAL_KEYWORDS.include?(text[index, 6])
            return [skip_declaration(text, index),
                    name, Declaration.new(raw: nil, external: true)]
          end

          quote = text[index]
          unless QUOTES.include?(quote)
            return [skip_declaration(text, index), nil, nil]
          end

          value_start = index + 1
          close = text.index(quote, value_start)
          return [text.length, nil, nil] unless close

          raw = text[value_start...close]
          [skip_declaration(text, close + 1),
           name, Declaration.new(raw: raw, external: false)]
        end

        def skip_declaration(text, index)
          quote = nil
          while index < text.length
            char = text[index]
            if quote
              quote = nil if char == quote
            elsif QUOTES.include?(char)
              quote = char
            elsif char == ">"
              return index + 1
            end
            index += 1
          end
          index
        end

        def whitespace?(char)
          WHITESPACE.include?(char)
        end
      end

      def initialize(declarations: {}, marker_keys: [], limit: MAX_EXPANSION)
        @declarations = declarations
        keys = marker_keys.compact
        @marker_keys = keys.empty? ? nil : keys
        @budget = limit
      end

      # Replaces verified entity markers in raw text (character data,
      # attribute value or namespace URI). Literal characters and
      # unverified markers stay as data; the caller escapes the result.
      def expand(raw)
        return "" if raw.nil?
        return raw unless raw.include?("\u{FFFC}")

        marker_re = Moxml::RactorLocal.regexp(Moxml::Entity::MARKER_RE)
        result = +""
        index = 0
        while (match = marker_re.match(raw, index))
          result << raw[index...match.begin(0)]
          result << if marker_verified?(match[2], match[1])
                      expand_reference(match[2])
                    else
                      match[0]
                    end
          index = match.end(0)
        end
        result << raw[index..]
        result
      end

      # Replacement character data for the entity reference +name+.
      def expand_reference(name, depth = 0)
        name = name.to_s
        if (predefined = PREDEFINED[name])
          charge(predefined.bytesize)
          return predefined
        end

        declaration = @declarations[name]
        raise ::Moxml::Error, "undefined entity &#{name};" if declaration.nil?
        if declaration.external
          raise ::Moxml::Error, "external entity &#{name}; cannot be expanded"
        end
        if depth >= MAX_NESTING
          raise ::Moxml::Error, "entity expansion limit exceeded"
        end

        expand_declaration_value(declaration.raw, depth)
      end

      private

      def marker_verified?(name, tag)
        Moxml::Entity.tag_match?(name, tag, @marker_keys)
      end

      def expand_declaration_value(raw, depth)
        marker_re = Moxml::RactorLocal.regexp(Moxml::Entity::MARKER_RE)
        reference_re = Moxml::RactorLocal.regexp(ENTITY_REFERENCE_RE)
        result = +""
        index = 0
        length = raw.length
        while index < length
          marker = marker_re.match(raw, index)
          amp = raw.index("&", index)
          if marker && (amp.nil? || marker.begin(0) < amp)
            emit_literal(result, raw[index...marker.begin(0)])
            if marker_verified?(marker[2], marker[1])
              result << expand_reference(marker[2], depth + 1)
            else
              emit_literal(result, marker[0])
            end
            index = marker.end(0)
          elsif amp
            emit_literal(result, raw[index...amp])
            match = reference_re.match(raw, amp)
            if match && match.begin(0) == amp
              result << expand_reference_body(match[1], depth + 1)
              index = match.end(0)
            else
              emit_literal(result, "&")
              index = amp + 1
            end
          else
            emit_literal(result, raw[index..])
            break
          end
        end
        result
      end

      def emit_literal(result, text)
        return if text.empty?

        charge(text.bytesize)
        result << text
      end

      def expand_reference_body(body, depth)
        return expand_reference(body, depth) unless body.start_with?("#")

        text = decode_character_reference(body)
        charge(text.bytesize)
        text
      end

      def decode_character_reference(body)
        digits = body[1..]
        code = if digits.start_with?("x", "X")
                 digits[1..].to_i(16)
               else
                 digits.to_i
               end
        unless valid_xml_codepoint?(code)
          raise ::Moxml::Error,
                "invalid character reference &#{body}; in entity replacement text"
        end
        code.chr(Encoding::UTF_8)
      end

      def valid_xml_codepoint?(code)
        code == 0x9 || code == 0xA || code == 0xD ||
          code.between?(0x20, 0xD7FF) ||
          code.between?(0xE000, 0xFFFD) ||
          code.between?(0x10000, 0x10FFFF)
      end

      def charge(bytes)
        @budget -= bytes
        raise ::Moxml::Error, "entity expansion limit exceeded" if @budget.negative?
      end
    end
  end
end
