# frozen_string_literal: true

module Moxml
  module DTD
    # A lightweight source-level view of a parsed document: DOCTYPE,
    # start-tag attributes in raw form, and content tokens that preserve
    # character-reference provenance (needed for the VCs on element-content
    # whitespace and attribute-value normalization). The scanner assumes
    # the document is well-formed (the engine already parsed it); it returns
    # nil when the source no longer matches the DOM's element/attribute
    # skeleton, letting the validator fall back to the DOM.
    module SourceTree
      QUOTE_CHARS = ['"', "'"].freeze
      NON_ELEMENT_START = ["/", "!", "?"].freeze

      class TextToken
        attr_reader :content, :line, :column, :file

        def initialize(content:, line: nil, column: nil, file: nil,
                       charref_whitespace: false)
          @content = content
          @line = line
          @column = column
          @file = file
          @charref_whitespace = charref_whitespace
        end

        def non_whitespace?
          return @non_whitespace if defined?(@non_whitespace)

          @non_whitespace = content.each_char.any? do |char|
            !Moxml::DTD::XML_WHITESPACE.include?(char)
          end
        end

        def charref_whitespace?
          @charref_whitespace
        end

        def contains_whitespace?
          content.each_char.any? do |char|
            Moxml::DTD::XML_WHITESPACE.include?(char)
          end
        end
      end

      EntityRefToken = Struct.new(:name, :line, :column, :file,
                                  keyword_init: true)
      CdataToken = Struct.new(:content, :line, :column, :file,
                              keyword_init: true)
      CommentToken = Struct.new(:content, :line, :column, :file,
                                keyword_init: true)
      PiToken = Struct.new(:target, :content, :line, :column, :file,
                           keyword_init: true)

      Attribute = Struct.new(:name, :raw, :line, :column, :file, :decoded,
                             keyword_init: true)

      class Element
        attr_reader :name, :attributes, :children, :line, :column, :file,
                    :offset

        def initialize(name:, attributes: [], children: [], line: nil,
                       column: nil, file: nil, offset: 0)
          @name = name
          @attributes = attributes
          @children = children
          @line = line
          @column = column
          @file = file
          @offset = offset
        end
      end

      DoctypeInfo = Struct.new(
        :name, :public_id, :system_id, :internal_subset, :line, :column,
        :subset_line, :subset_column, :file,
        keyword_init: true
      )

      Result = Struct.new(:version, :encoding, :standalone, :doctype, :root,
                          keyword_init: true)

      class << self
        def parse(source, file: nil, version: nil)
          decoded = Moxml::DTD::SourceEncoding.decode(source, version: version)
          Scanner.new(decoded, file: file, version: version).parse_document
        rescue StandardError
          nil
        end

        def parse_content_fragment(text, base_location: nil, version: nil)
          Scanner.new(
            text.to_s, base_location: base_location, version: version
          ).parse_content_fragment
        rescue StandardError
          nil
        end

        def strip_text_declaration(text)
          Moxml::DTD::SourceEncoding.strip_text_declaration(text)
        end
      end

      # Line/column lookup for a normalized (LF-only) source string.
      class LineMap
        def initialize(source)
          @newlines = []
          index = -1
          while (index = source.index("\n", index + 1))
            @newlines << index
          end
        end

        def location(offset, file: nil)
          before = @newlines.bsearch_index { |nl| nl >= offset } ||
            @newlines.size
          line = before + 1
          previous = before.zero? ? -1 : @newlines[before - 1]
          Location.new(line: line, column: offset - previous, file: file)
        end
      end

      # The XML source scanner. Well-formedness is the engine's job; this
      # scanner only needs to walk markup without losing raw text or
      # attribute values.
      class Scanner
        def initialize(source, file: nil, base_location: nil, version: nil)
          @src = source
          @pos = 0
          @len = source.length
          @file = file
          @base_location = base_location
          @version = version
          @line_map = LineMap.new(source)
        end

        def parse_document
          info = declaration_info
          @version ||= info[:version]
          skip_document_start
          doctype = nil
          root = nil

          loop do
            skip_space
            break if @pos >= @len

            if @src[@pos, 4] == "<!--"
              return nil unless skip_comment
            elsif @src[@pos, 2] == "<?"
              return nil unless skip_pi
            elsif @src[@pos, 9] == "<!DOCTYPE"
              return nil if doctype

              doctype = parse_doctype
              return nil unless doctype
            elsif @src[@pos] == "<" && root.nil? &&
                !NON_ELEMENT_START.include?(@src[@pos + 1])
              root = parse_element
              return nil unless root
            else
              return nil
            end
          end

          return nil unless root

          loop do
            skip_space
            break if @pos >= @len

            if @src[@pos, 4] == "<!--"
              return nil unless skip_comment
            elsif @src[@pos, 2] == "<?"
              return nil unless skip_pi
            else
              return nil
            end
          end

          Result.new(version: info[:version], encoding: info[:encoding],
                     standalone: info[:standalone], doctype: doctype,
                     root: root)
        end

        def parse_content_fragment
          tokens = []
          loop do
            break if @pos >= @len

            if @src[@pos] == "<"
              return nil if @src[@pos, 2] == "</"

              top = top_level_markup
              return nil unless top

              tokens.concat(top)
            else
              stop = @src.index("<", @pos) || @len
              raw = @src[@pos...stop]
              parsed = parse_text_segment(raw, @pos)
              return nil unless parsed

              tokens.concat(parsed)
              @pos = stop
            end
          end
          tokens
        end

        private

        def declaration_info
          Moxml::DTD::SourceEncoding.declaration_info(@src)
        end

        def skip_document_start
          return unless @src.start_with?("<?xml")

          close = @src.index("?>")
          @pos = close ? close + 2 : @len
        end

        def top_level_markup
          if @src[@pos, 4] == "<!--"
            start = @pos
            @pos += 4
            close = @src.index("-->", @pos)
            return nil unless close

            content = @src[@pos...close]
            @pos = close + 3
            loc = location(start)
            return [CommentToken.new(content: content, line: loc.line,
                                     column: loc.column, file: loc.file)]
          end
          if @src[@pos, 2] == "<?"
            start = @pos
            @pos += 2
            close = @src.index("?>", @pos)
            return nil unless close

            content = @src[@pos...close]
            @pos = close + 2
            loc = location(start)
            return [PiToken.new(target: content.to_s.split(Moxml::RactorLocal.regexp(/\s/), 2).first,
                                content: content, line: loc.line,
                                column: loc.column, file: loc.file)]
          end
          if @src[@pos, 9] == "<![CDATA["
            start = @pos
            @pos += 9
            close = @src.index("]]>", @pos)
            return nil unless close

            content = @src[@pos...close]
            @pos = close + 3
            loc = location(start)
            return [CdataToken.new(content: content, line: loc.line,
                                   column: loc.column, file: loc.file)]
          end

          return nil if @src[@pos, 2] == "<!"

          element = parse_element
          element ? [element] : nil
        end

        def parse_element
          start = @pos
          return nil unless @src[@pos] == "<"

          @pos += 1
          name = read_element_name
          return nil if name.nil? || name.empty?

          attributes = parse_attributes
          return nil if attributes.nil?

          self_closing = @src[@pos] == "/"
          @pos += 1 if self_closing
          return nil unless @src[@pos] == ">"

          @pos += 1

          children = []
          unless self_closing
            loop do
              return nil if @pos >= @len

              if @src[@pos] == "<"
                if @src[@pos, 2] == "</"
                  @pos += 2
                  end_name = read_element_name
                  skip_space
                  return nil unless @src[@pos] == ">"

                  @pos += 1
                  return nil unless end_name == name

                  break
                end
                markup = top_level_markup
                return nil unless markup

                children.concat(markup)
              else
                stop = @src.index("<", @pos) || @len
                raw = @src[@pos...stop]
                parsed = parse_text_segment(raw, @pos)
                return nil unless parsed

                children.concat(parsed)
                @pos = stop
              end
            end
          end

          loc = location(start)
          Element.new(name: name, attributes: attributes, children: children,
                      line: loc.line, column: loc.column, file: loc.file,
                      offset: start)
        end

        def parse_attributes
          attributes = []
          loop do
            skip_space
            return nil if @pos >= @len

            case @src[@pos]
            when ">", "/"
              break
            else
              attr_start = @pos
              attr_name = read_attribute_name
              return nil if attr_name.nil? || attr_name.empty?

              skip_space
              return nil unless @src[@pos] == "="

              @pos += 1
              skip_space
              quote = @src[@pos]
              return nil unless QUOTE_CHARS.include?(quote)

              @pos += 1
              close = @src.index(quote, @pos)
              return nil unless close

              raw = @src[@pos...close]
              @pos = close + 1
              loc = location(attr_start)
              attributes << Attribute.new(
                name: attr_name, raw: raw, line: loc.line,
                column: loc.column, file: loc.file, decoded: false
              )
            end
          end
          attributes
        end

        def parse_doctype
          start = @pos
          @pos += 9
          skip_space_required
          name = read_element_name
          return nil if name.nil? || name.empty?

          skip_space
          public_id = nil
          system_id = nil
          if @src[@pos, 6] == "SYSTEM" && delimiter_at?(@pos + 6)
            @pos += 6
            skip_space_required
            system_id = read_quoted
            return nil if system_id.nil?

            skip_space
          elsif @src[@pos, 6] == "PUBLIC" && delimiter_at?(@pos + 6)
            @pos += 6
            skip_space_required
            public_id = read_quoted
            return nil if public_id.nil?

            skip_space
            if ['"', "'"].include?(@src[@pos])
              system_id = read_quoted
              return nil if system_id.nil?

              skip_space
            end
          end

          internal_subset = nil
          subset_loc = nil
          if @src[@pos] == "["
            @pos += 1
            subset_start = @pos
            subset_loc = location(subset_start)
            loop do
              return nil if @pos >= @len

              char = @src[@pos]
              if QUOTE_CHARS.include?(char)
                close = @src.index(char, @pos + 1)
                return nil unless close

                @pos = close + 1
              elsif @src[@pos, 4] == "<!--"
                close = @src.index("-->", @pos + 4)
                return nil unless close

                @pos = close + 3
              elsif @src[@pos, 2] == "<?"
                close = @src.index("?>", @pos + 2)
                return nil unless close

                @pos = close + 2
              elsif char == "]"
                internal_subset = @src[subset_start...@pos]
                @pos += 1
                break
              else
                @pos += 1
              end
            end
            skip_space
          end
          return nil unless @src[@pos] == ">"

          @pos += 1
          loc = location(start)
          DoctypeInfo.new(
            name: name, public_id: public_id, system_id: system_id,
            internal_subset: internal_subset, line: loc.line,
            column: loc.column, subset_line: subset_loc&.line,
            subset_column: subset_loc&.column, file: loc.file
          )
        end

        def parse_text_segment(raw, offset)
          tokens = []
          buffer = +""
          buffer_offset = nil
          charref_whitespace = false

          flush = lambda do
            next if buffer.empty?

            loc = location(offset + buffer_offset)
            tokens << TextToken.new(
              content: buffer.dup, line: loc.line, column: loc.column,
              file: loc.file, charref_whitespace: charref_whitespace
            )
            buffer = +""
            buffer_offset = nil
            charref_whitespace = false
          end

          index = 0
          length = raw.length
          while index < length
            char = raw[index]
            if char != "&"
              buffer_offset = index if buffer_offset.nil?
              buffer << char
              index += 1
              next
            end

            semi = raw.index(";", index + 1)
            return nil unless semi

            reference = raw[(index + 1)...semi]
            decoded, kind = decode_reference(reference)
            if kind == :entity
              flush.call
              loc = location(offset + index)
              tokens << EntityRefToken.new(
                name: reference, line: loc.line, column: loc.column,
                file: loc.file
              )
            elsif decoded.nil?
              return nil
            else
              buffer_offset = index if buffer_offset.nil?
              buffer << decoded
              charref_whitespace ||= Moxml::DTD::XML_WHITESPACE.include?(decoded) &&
                kind == :charref
            end
            index = semi + 1
          end
          flush.call
          tokens
        end

        def decode_reference(reference)
          if reference.start_with?("#x")
            digits = reference[2..]
            return [nil, nil] unless digits&.match?(Moxml::RactorLocal.regexp(/\A[0-9a-fA-F]+\z/))

            code = digits.to_i(16)
            decode_codepoint(code, :charref)
          elsif reference.start_with?("#")
            digits = reference[1..]
            return [nil, nil] unless digits&.match?(Moxml::RactorLocal.regexp(/\A[0-9]+\z/))

            code = digits.to_i
            decode_codepoint(code, :charref)
          elsif (value = Moxml::DTD::PREDEFINED_ENTITIES[reference])
            [value, :charref]
          elsif Moxml::DTD::NameProduction.name?(reference)
            [nil, :entity]
          else
            [nil, nil]
          end
        end

        def decode_codepoint(code, kind)
          return [nil, nil] unless valid_xml_char?(code)

          [code.chr(Encoding::UTF_8), kind]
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

        def read_element_name
          start = @pos
          while @pos < @len
            char = @src[@pos]
            break if Moxml::DTD::XML_WHITESPACE.include?(char) ||
              char == "/" || char == ">"

            @pos += 1
          end
          return "" if start == @pos

          @src[start...@pos]
        end

        def read_attribute_name
          start = @pos
          while @pos < @len
            char = @src[@pos]
            break if Moxml::DTD::XML_WHITESPACE.include?(char) ||
              char == "=" || char == "/" || char == ">"

            @pos += 1
          end
          @src[start...@pos]
        end

        def read_quoted
          quote = @src[@pos]
          return nil unless ['"', "'"].include?(quote)

          close = @src.index(quote, @pos + 1)
          return nil unless close

          value = @src[(@pos + 1)...close]
          @pos = close + 1
          value
        end

        def delimiter_at?(pos)
          char = @src[pos]
          char.nil? || Moxml::DTD::XML_WHITESPACE.include?(char)
        end

        def skip_comment # rubocop:disable Naming/PredicateMethod
          close = @src.index("-->", @pos + 4)
          return false unless close

          @pos = close + 3
          true
        end

        def skip_pi # rubocop:disable Naming/PredicateMethod
          close = @src.index("?>", @pos + 2)
          return false unless close

          @pos = close + 2
          true
        end

        def skip_space
          while @pos < @len &&
              Moxml::DTD::XML_WHITESPACE.include?(@src[@pos])
            @pos += 1
          end
        end

        def skip_space_required
          skip_space
        end

        def location(offset)
          return @base_location if @base_location

          @line_map.location(offset, file: @file)
        end
      end
    end
  end
end
