# frozen_string_literal: true

module Moxml
  module DTD
    # Byte → UTF-8 decoding for document sources and external DTD
    # entities: BOM detection, XML declaration encoding, line-end
    # normalization (XML 1.0 §2.11).
    module SourceEncoding
      XML_DECL_QUOTES = [0x22, 0x27].freeze
      XML_DECL_SPACES = [0x20, 0x09, 0x0A, 0x0D, 0x0C, 0x0B].freeze

      module_function

      def decode(source, version: nil)
        raw = source.to_s.b
        encoding = detect(raw)
        text = if encoding == ::Encoding::UTF_8
                 raw.dup.force_encoding(::Encoding::UTF_8)
               else
                 raw.dup.force_encoding(encoding)
                   .encode(::Encoding::UTF_8, invalid: :replace,
                                              undef: :replace)
               end
        text = text.scrub unless text.valid_encoding?
        text = text.delete_prefix("\uFEFF")
        text = text.gsub(Moxml::RactorLocal.regexp(/\r\n?/), "\n")
        normalize_xml11_line_ends(text, version)
      end

      # XML 1.1 §2.11 also normalizes literal NEL (#x85) and LSEP
      # (#x2028) to #xA before parsing. Character references stay as
      # referenced characters.
      def normalize_xml11_line_ends(text, version)
        detected = version
        if detected.nil? && text.start_with?("<?xml")
          detected = declaration_info(text)[:version]
        end
        return text unless detected == "1.1"

        text.gsub(Moxml::RactorLocal.regexp(/\u0085|\u2028/), "\n")
      end

      def detect(bytes)
        return ::Encoding::UTF_8 if bytes.start_with?("\xEF\xBB\xBF".b)
        return ::Encoding::UTF_16LE if bytes.start_with?("\xFF\xFE".b)
        return ::Encoding::UTF_16BE if bytes.start_with?("\xFE\xFF".b)

        detect_without_bom(bytes)
      end

      def detect_without_bom(bytes)
        head = bytes[0, 256]
        if head.include?("\x00".b)
          return ::Encoding::UTF_16LE if head.start_with?("<\x00".b)
          return ::Encoding::UTF_16BE if head.start_with?("\x00<".b)
        end
        encoding_name = declared_encoding_in_head(head)
        return ::Encoding::UTF_8 unless encoding_name

        ::Encoding.find(encoding_name)
      rescue ArgumentError
        ::Encoding::UTF_8
      end

      # Linear scan for the encoding pseudo-attribute of an XML
      # declaration prefix (previously a backtracking regexp: CodeQL
      # ReDoS on repeated '<?xml' input).
      def declared_encoding_in_head(head)
        lower_head = head.downcase
        start = lower_head.index("<?xml")
        return nil unless start

        finish = lower_head.index(">", start + 5) || lower_head.bytesize
        segment = head[(start + 5)...finish]
        lower = lower_head[(start + 5)...finish]
        return nil if segment.nil? || lower.nil?

        offset = 0
        while (found = lower.index("encoding", offset))
          offset = found + 8
          absolute = start + 5 + found
          if absolute.positive? &&
              ascii_word_byte?(head.getbyte(absolute - 1))
            next
          end

          index = skip_xml_decl_space(lower, found + 8)
          next unless lower.getbyte(index) == 0x3D # '='

          index = skip_xml_decl_space(lower, index + 1)
          quote = lower.getbyte(index)
          next unless XML_DECL_QUOTES.include?(quote) # '"' or "'"

          name_start = index + 1
          index = name_start
          index += 1 while encoding_name_byte?(lower.getbyte(index))
          next if index == name_start
          next unless lower.getbyte(index) == quote

          return segment.byteslice(name_start, index - name_start)
        end
        nil
      end

      def skip_xml_decl_space(text, index)
        while (byte = text.getbyte(index))
          break unless XML_DECL_SPACES.include?(byte)

          index += 1
        end
        index
      end

      def ascii_word_byte?(byte)
        byte &&
          (byte.between?(0x30, 0x39) ||
            byte.between?(0x41, 0x5A) ||
            byte.between?(0x61, 0x7A) ||
            byte == 0x5F)
      end

      def encoding_name_byte?(byte)
        ascii_word_byte?(byte) || byte == 0x2E || byte == 0x2D
      end

      def strip_text_declaration(text)
        return text unless text.start_with?("<?xml")

        close = text.index("?>")
        return text unless close

        text[(close + 2)..] || ""
      end

      def declaration_info(text)
        return {} unless text.start_with?("<?xml")

        close = text.index("?>")
        return {} unless close

        declaration = text[0...close]
        info = {}
        if (match = declaration.match(Moxml::RactorLocal.regexp(/\bversion\s*=\s*["']([^"']*)["']/)))
          info[:version] = match[1]
        end
        if (match = declaration.match(Moxml::RactorLocal.regexp(/\bencoding\s*=\s*["']([^"']*)["']/)))
          info[:encoding] = match[1]
        end
        if (match = declaration.match(Moxml::RactorLocal.regexp(/\bstandalone\s*=\s*["']([^"']*)["']/)))
          info[:standalone] = match[1]
        end
        info
      end
    end
  end
end
