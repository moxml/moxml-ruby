# frozen_string_literal: true

module Moxml
  # Byte-oriented HTML encoding sniffing and decoding (WHATWG HTML
  # §13.2.3.2 "Determining the character encoding").
  #
  # The model's parse_html face takes decoded strings; this module is the
  # byte-level entry point that selects an encoding before decoding, for
  # callers holding response/body bytes:
  #
  #   encoding = Moxml::HtmlEncoding.sniff(bytes)
  #   text     = Moxml::HtmlEncoding.decode(bytes)
  #
  # Precedence: BOM > transport (HTTP Content-Type) > first 1024 bytes
  # meta prescan > default Windows-1252. Labels follow the WHATWG
  # Encoding Standard; UTF-16 declarations in meta fall back to UTF-8
  # (the HTML prescan rule) while a real UTF-16 BOM is honoured.
  module HtmlEncoding
    DEFAULT = "windows-1252"
    PRESCAN_LIMIT = 1024

    # WHATWG Encoding Standard label -> canonical encoding name. Only
    # the labels relevant to HTML byte sniffing are mapped here; unknown
    # labels resolve to nil (and are ignored by the prescan).
    LABELS = {
      "utf-8" => "utf-8",
      "utf8" => "utf-8",
      "unicode-1-1-utf-8" => "utf-8",
      "unicode11utf8" => "utf-8",
      "unicode20utf8" => "utf-8",
      "x-unicode20utf8" => "utf-8",
      "windows-1252" => "windows-1252",
      "ansi_x3.4-1968" => "windows-1252",
      "ascii" => "windows-1252",
      "cp1252" => "windows-1252",
      "cp819" => "windows-1252",
      "csisolatin1" => "windows-1252",
      "ibm819" => "windows-1252",
      "iso-8859-1" => "windows-1252",
      "iso-ir-100" => "windows-1252",
      "iso8859-1" => "windows-1252",
      "iso88591" => "windows-1252",
      "iso_8859-1" => "windows-1252",
      "iso_8859-1:1987" => "windows-1252",
      "l1" => "windows-1252",
      "latin1" => "windows-1252",
      "us-ascii" => "windows-1252",
      "x-cp1252" => "windows-1252",
      "iso-8859-2" => "iso-8859-2",
      "csisolatin2" => "iso-8859-2",
      "iso-ir-101" => "iso-8859-2",
      "iso8859-2" => "iso-8859-2",
      "iso88592" => "iso-8859-2",
      "iso_8859-2" => "iso-8859-2",
      "iso_8859-2:1987" => "iso-8859-2",
      "l2" => "iso-8859-2",
      "latin2" => "iso-8859-2",
      "euc-jp" => "euc-jp",
      "cseucpkdfmtjapanese" => "euc-jp",
      "x-euc-jp" => "euc-jp",
      "utf-16" => "utf-16le",
      "utf-16le" => "utf-16le",
      "utf-16be" => "utf-16be",
      "unicode" => "utf-16le",
      "ucs-2" => "utf-16le",
      "csunicode" => "utf-16le",
      "iso-10646-ucs-2" => "utf-16le",
      "unicodefeff" => "utf-16le",
      "unicodefffe" => "utf-16be",
    }.freeze

    # Ruby Encoding names for canonical WHATWG labels.
    RUBY_ENCODING = {
      "utf-8" => "UTF-8",
      "windows-1252" => "Windows-1252",
      "iso-8859-2" => "ISO-8859-2",
      "euc-jp" => "EUC-JP",
      "utf-16le" => "UTF-16LE",
      "utf-16be" => "UTF-16BE",
      "shift_jis" => "Shift_JIS",
      "iso-2022-jp" => "ISO-2022-JP",
      "gbk" => "GBK",
      "big5" => "Big5",
    }.freeze

    UTF16_META = %w[utf-16le utf-16be].freeze
    SPACE_BYTES = [0x09, 0x0A, 0x0C, 0x0D, 0x20].freeze
    SPACE_ANGLE_BYTES = (SPACE_BYTES + [0x3C, 0x3E]).freeze
    ASCII_UPPER = (0x41..0x5A)
    ASCII_LOWER = (0x61..0x7A)
    OTHER_TAG_PREFIXES = ["<!", "<?"].freeze
    TAG_END_BYTES = [0x2F, 0x3E].freeze

    module_function

    # Returns the WHATWG canonical encoding name (lowercase) for +bytes+.
    def sniff(data, transport_encoding: nil)
      bytes = data.to_s.b
      bom = sniff_bom(bytes)
      return bom if bom

      transport = lookup(transport_encoding)
      return transport if transport

      meta = prescan(bytes.byteslice(0, PRESCAN_LIMIT) || bytes)
      return meta if meta

      DEFAULT
    end

    # Decodes +bytes+ to a UTF-8 String, stripping a matching BOM.
    def decode(data, transport_encoding: nil)
      bytes = data.to_s.b
      label = sniff(bytes, transport_encoding: transport_encoding)
      bytes = strip_bom(bytes, label)
      ruby_name = RUBY_ENCODING.fetch(label) do
        raise ArgumentError, "unsupported HTML encoding #{label.inspect}"
      end
      encoded = bytes.force_encoding(Encoding.find(ruby_name))
      encoded.encode(Encoding::UTF_8)
    end

    # WHATWG label lookup; returns canonical name or nil.
    def lookup(label)
      return nil if label.nil?

      text = label.to_s.b.strip.downcase
      return nil if text.empty?

      LABELS[text]
    end

    def sniff_bom(bytes)
      if bytes.start_with?("\xEF\xBB\xBF".b)
        "utf-8"
      elsif bytes.start_with?("\xFF\xFE".b)
        "utf-16le"
      elsif bytes.start_with?("\xFE\xFF".b)
        "utf-16be"
      end
    end

    def strip_bom(bytes, label)
      case label
      when "utf-8"
        bytes.start_with?("\xEF\xBB\xBF".b) ? bytes.byteslice(3..) : bytes
      when "utf-16le"
        bytes.start_with?("\xFF\xFE".b) ? bytes.byteslice(2..) : bytes
      when "utf-16be"
        bytes.start_with?("\xFE\xFF".b) ? bytes.byteslice(2..) : bytes
      else
        bytes
      end
    end

    # Port of the WHATWG HTML meta prescan (html5lib EncodingParser).
    # Returns a canonical encoding label or nil.
    def prescan(bytes)
      scanner = EncodingScanner.new(bytes)
      scanner.scan
    end

    # Minimal byte scanner matching html5lib's EncodingParser state
    # transitions for comments, <meta>, tags, and attributes.
    class EncodingScanner
      def initialize(bytes)
        @data = bytes.to_s.b.downcase # ASCII-lowercased for tag/attribute keywords
        @encoding = nil
      end

      def scan
        return nil unless @data.include?("<meta")

        pos = 0
        while (idx = @data.index("<", pos))
          pos = idx
          if @data[idx, 4] == "<!--"
            close = @data.index("-->", idx + 4)
            return @encoding unless close

            pos = close + 3
          elsif @data[idx, 5] == "<meta" && meta_followed_by_space?(idx + 5)
            result, after = handle_meta(idx + 5)
            return result if result

            pos = after > idx ? after : idx + 5
          elsif @data[idx, 2] == "</"
            pos = handle_possible_end_tag(idx + 2)
            return @encoding if pos.nil?
          elsif OTHER_TAG_PREFIXES.include?(@data[idx, 2])
            close = @data.index(">", idx + 2)
            return @encoding unless close

            pos = close + 1
          else
            pos = handle_possible_tag(idx + 1)
            return @encoding if pos.nil?
          end
        end
        @encoding
      end

      private

      def meta_followed_by_space?(pos)
        return false if pos >= @data.bytesize

        SPACE_BYTES.include?(@data.getbyte(pos))
      end

      def handle_possible_end_tag(pos)
        byte = @data.getbyte(pos)
        unless byte && ascii_letter?(byte)
          close = @data.index(">", pos)
          return close ? close + 1 : @data.bytesize
        end
        handle_possible_tag(pos)
      end

      def handle_possible_tag(pos)
        # If next byte is not an ASCII letter, ignore the fragment.
        byte = @data.getbyte(pos)
        return pos if byte && !ascii_letter?(byte)

        # Skip until whitespace, <, or >.
        p = pos
        p += 1 while p < @data.bytesize && !SPACE_ANGLE_BYTES.include?(@data.getbyte(p))
        return p if p >= @data.bytesize

        byte = @data.getbyte(p)
        return p if byte == 0x3C       # '<': reprocess from here
        return p + 1 if byte == 0x3E   # '>': plain start tag with no attrs

        # Whitespace: read tag attributes until end of tag.
        loop do
          attr = read_attribute(p)
          break if attr.nil?

          p = attr[:next]
        end
        p
      end

      def handle_meta(pos)
        has_pragma = false
        pending = nil
        p = pos
        loop do
          attr = read_attribute(p)
          return [nil, p] if attr.nil?

          p = attr[:next]
          name = attr[:name]
          value = attr[:value]
          case name
          when "http-equiv"
            has_pragma = (value == "content-type")
            if has_pragma && pending
              @encoding = pending
              return [pending, p]
            end
          when "charset"
            codec = HtmlEncoding.lookup(value)
            if codec
              codec = "utf-8" if UTF16_META.include?(codec)
              @encoding = codec
              return [codec, p]
            end
          when "content"
            tentative = parse_content_attr(value)
            if tentative
              codec = HtmlEncoding.lookup(tentative)
              if codec
                codec = "utf-8" if UTF16_META.include?(codec)
                if has_pragma
                  @encoding = codec
                  return [codec, p]
                else
                  pending = codec
                end
              end
            end
          end
        end
      end

      # Returns {name:, value:, next:} or nil at end of tag/input.
      def read_attribute(pos)
        p = pos
        p += 1 while p < @data.bytesize &&
            (SPACE_BYTES.include?(@data.getbyte(p)) ||
             @data.getbyte(p) == 0x2F) # '/'
        return nil if p >= @data.bytesize

        byte = @data.getbyte(p)
        return nil if byte == 0x3E # '>'

        name = +""
        # Attribute name (up to '=' or whitespace/tag end).
        while p < @data.bytesize
          b = @data.getbyte(p)
          break if b == 0x3D || SPACE_BYTES.include?(b) # '=' or whitespace
          return { name: name, value: "", next: p } if TAG_END_BYTES.include?(b)

          name << b.chr
          p += 1
        end
        return nil if p >= @data.bytesize

        if @data.getbyte(p) == 0x3E
          return { name: name, value: "", next: p }
        end

        # Skip whitespace after name.
        while p < @data.bytesize && SPACE_BYTES.include?(@data.getbyte(p))
          p += 1
        end
        return { name: name, value: "", next: p } if p >= @data.bytesize

        if @data.getbyte(p) != 0x3D # no '='
          return { name: name, value: "", next: p }
        end

        p += 1 # consume '='
        while p < @data.bytesize && SPACE_BYTES.include?(@data.getbyte(p))
          p += 1
        end
        return nil if p >= @data.bytesize

        byte = @data.getbyte(p)
        return { name: name, value: "", next: p } if byte == 0x3E

        value = +""
        if [0x27, 0x22].include?(byte) # quote
          quote = byte
          p += 1
          while p < @data.bytesize
            b = @data.getbyte(p)
            if b == quote
              return { name: name, value: value, next: p + 1 }
            end

            value << b.chr
            p += 1
          end
          return nil
        end

        # Unquoted value (must terminate at whitespace or '>'; a value cut
        # off by EOF is ignored, matching the HTML prescan grammar).
        while p < @data.bytesize
          b = @data.getbyte(p)
          break if SPACE_ANGLE_BYTES.include?(b)

          value << b.chr
          p += 1
        end
        return nil if p >= @data.bytesize

        { name: name, value: value, next: p }
      end

      def parse_content_attr(value)
        # Look for charset=<label> in a content-type attribute.
        idx = value.index("charset")
        return nil unless idx

        p = idx + 7
        p += 1 while p < value.bytesize && SPACE_BYTES.include?(value.getbyte(p))
        return nil unless value.getbyte(p) == 0x3D # '='

        p += 1
        p += 1 while p < value.bytesize && SPACE_BYTES.include?(value.getbyte(p))
        return nil if p >= value.bytesize

        byte = value.getbyte(p)
        if [0x22, 0x27].include?(byte)
          quote = byte.chr
          p += 1
          close = value.index(quote, p)
          return nil unless close

          value[p...close]
        else
          start = p
          p += 1 while p < value.bytesize && !SPACE_BYTES.include?(value.getbyte(p))
          value[start...p]
        end
      end

      def ascii_letter?(byte)
        ASCII_UPPER.cover?(byte) || ASCII_LOWER.cover?(byte)
      end
    end
  end
end
