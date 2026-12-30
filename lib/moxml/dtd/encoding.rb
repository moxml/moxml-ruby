# frozen_string_literal: true

module Moxml
  module DTD
    # Byte → UTF-8 decoding for document sources and external DTD
    # entities: BOM detection, XML declaration encoding, line-end
    # normalization (XML 1.0 §2.11).
    module SourceEncoding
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
        text = text.gsub(/\r\n?/, "\n")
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

        text.gsub(/\u0085|\u2028/, "\n")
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
        match = head.match(
          /<\?xml[^>]*\bencoding\s*=\s*["']([A-Za-z0-9._-]+)["']/ni,
        )
        return ::Encoding::UTF_8 unless match

        ::Encoding.find(match[1])
      rescue ArgumentError
        ::Encoding::UTF_8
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
        if (match = declaration.match(/\bversion\s*=\s*["']([^"']*)["']/))
          info[:version] = match[1]
        end
        if (match = declaration.match(/\bencoding\s*=\s*["']([^"']*)["']/))
          info[:encoding] = match[1]
        end
        if (match = declaration.match(/\bstandalone\s*=\s*["']([^"']*)["']/))
          info[:standalone] = match[1]
        end
        info
      end
    end
  end
end
