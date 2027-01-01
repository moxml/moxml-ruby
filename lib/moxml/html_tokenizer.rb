# frozen_string_literal: true

require "json"

module Moxml
  # WHATWG HTML tokenizer reference surface (html5lib tokenizer tests).
  #
  # Emits the neutral html5lib token shapes:
  #   ["Character", data]
  #   ["StartTag", name, attrs_hash]            (plus true when self-closing)
  #   ["EndTag", name]
  #   ["Comment", data]
  #   ["DOCTYPE", name, public_id, system_id, force_quirks]
  #
  # The engine's parse_html face performs tokenization and tree construction
  # together; this module is the standalone tokenizer event API used by the
  # conformance harness.
  class HtmlTokenizer
    STATE_ALIASES = {
      "data" => :data,
      "Data state" => :data,
      "RCDATA state" => :rcdata,
      "RAWTEXT state" => :rawtext,
      "Script data state" => :script_data,
      "PLAINTEXT state" => :plaintext,
      "CDATA section state" => :cdata_section,
    }.freeze

    WHITESPACE = ["\t", "\n", "\f", " "].freeze
    ASCII_UPPER = ("A".."Z")
    ASCII_LOWER = ("a".."z")
    HEX_DIGITS = /[0-9A-Fa-f]/
    DEC_DIGITS = /[0-9]/

    XML_COERCION_NONCHARACTERS = ["\uFFFE", "\uFFFF"].freeze

    WINDOWS_1252 = {
      0x80 => 0x20AC, 0x82 => 0x201A, 0x83 => 0x0192, 0x84 => 0x201E,
      0x85 => 0x2026, 0x86 => 0x2020, 0x87 => 0x2021, 0x88 => 0x02C6,
      0x89 => 0x2030, 0x8A => 0x0160, 0x8B => 0x2039, 0x8C => 0x0152,
      0x8E => 0x017D, 0x91 => 0x2018, 0x92 => 0x2019, 0x93 => 0x201C,
      0x94 => 0x201D, 0x95 => 0x2022, 0x96 => 0x2013, 0x97 => 0x2014,
      0x98 => 0x02DC, 0x99 => 0x2122, 0x9A => 0x0161, 0x9B => 0x203A,
      0x9C => 0x0153, 0x9E => 0x017E, 0x9F => 0x0178
    }.freeze

    class << self
      def tokenize(input, state: "data", last_start_tag: nil, xml_coercion: false)
        new(input, state: state, last_start_tag: last_start_tag,
                   xml_coercion: xml_coercion).tokenize
      end

      ENTITY_CACHE_KEY = :__moxml_html_tokenizer_entities__

      def entity_tables
        if Moxml::RactorLocal.available? && !Moxml::RactorLocal.main?
          return Moxml::RactorLocal.fetch(ENTITY_CACHE_KEY) { build_entity_tables }
        end

        cached = @entity_tables
        return cached if cached

        data = build_entity_tables
        if Moxml::RactorLocal.available?
          data = Moxml::RactorLocal.shareable(data)
          @entity_tables = data
          Moxml::RactorLocal.store(ENTITY_CACHE_KEY, data)
        else
          @entity_tables = data
        end
        data
      end

      def build_entity_tables
        path = File.expand_path("../../data/w3c_entities.json", __dir__)
        raw = JSON.parse(File.read(path))
        chars = raw.fetch("characters")
        optional = raw.fetch("optional-;")
        map = {}
        max = 0
        normalize = lambda do |value|
          # W3C entity JSON prefixes combining marks with a space; the
          # WHATWG named reference value omits that separator.
          value = value[1..] if value.start_with?(" ") && value.length > 1
          value.freeze
        end
        chars.each do |name, value|
          key = "#{name};".freeze
          map[key] = normalize.call(value)
          max = key.length if key.length > max
        end
        optional.each do |name|
          next unless chars.key?(name)

          key = name.freeze
          map[key] = normalize.call(chars.fetch(name))
          max = key.length if key.length > max
        end
        # W3C optional-; list omits two WHATWG legacy names.
        %w[brvbar cent].each do |name|
          next unless chars.key?(name)

          key = name.freeze
          map[key] = normalize.call(chars.fetch(name))
          max = key.length if key.length > max
        end
        [map.freeze, max].freeze
      end
    end

    def initialize(input, state: "data", last_start_tag: nil, xml_coercion: false)
      @xml_coercion = xml_coercion
      text = input.to_s
      text = text.dup.force_encoding(Encoding::UTF_8) if text.encoding == Encoding::BINARY
      raw_chars = text.chars
      # Preprocessing: normalize CRLF/CR to LF without regexes so invalid
      # UTF-8 (lone surrogate test strings) passes through byte-preserving.
      @chars = []
      idx = 0
      while idx < raw_chars.length
        ch = raw_chars[idx]
        if ch == "\r"
          idx += 1 if raw_chars[idx + 1] == "\n"
          @chars << "\n"
        elsif xml_coercion && ch == "\f"
          @chars << " "
        elsif xml_coercion && XML_COERCION_NONCHARACTERS.include?(ch)
          @chars << "\uFFFD"
        else
          @chars << ch
        end
        idx += 1
      end
      @len = @chars.length
      @pos = 0
      @state = STATE_ALIASES.fetch(state.to_s) do
        raise ArgumentError, "unknown tokenizer state #{state.inspect}"
      end
      @last_start_tag = last_start_tag&.downcase
      @tokens = []
      @entity_map, @entity_max = self.class.entity_tables
      reset_tag
      reset_comment
      reset_doctype
      reset_attr
      @temp = +""
      @return_state = nil
    end

    def tokenize
      while @pos < @len
        c = @chars[@pos]
        step(c)
      end
      finish_eof
      @tokens
    end

    private

    def step(char)
      case @state
      when :data, :rcdata, :rawtext, :script_data, :plaintext,
           :cdata_section, :cdata_section_bracket, :cdata_section_end
        step_core(char)
      when :tag_open, :end_tag_open, :tag_name, :before_attribute_name,
           :attribute_name, :after_attribute_name, :before_attribute_value,
           :attribute_value_double_quoted, :attribute_value_single_quoted,
           :attribute_value_unquoted, :after_attribute_value_quoted,
           :self_closing_start_tag
        step_tag(char)
      when :bogus_comment, :markup_declaration_open, :comment_start,
           :comment_start_dash, :comment, :comment_less_than_sign,
           :comment_less_than_sign_bang, :comment_less_than_sign_bang_dash,
           :comment_less_than_sign_bang_dash_dash, :comment_end_dash,
           :comment_end, :comment_end_bang
        step_comment(char)
      when :doctype, :before_doctype_name, :doctype_name, :after_doctype_name
        step_doctype_basic(char)
      when :after_doctype_public_keyword, :before_doctype_public_identifier,
           :doctype_public_identifier_double_quoted,
           :doctype_public_identifier_single_quoted,
           :after_doctype_public_identifier,
           :between_doctype_public_and_system_identifiers,
           :after_doctype_system_keyword, :before_doctype_system_identifier,
           :doctype_system_identifier_double_quoted,
           :doctype_system_identifier_single_quoted,
           :after_doctype_system_identifier, :bogus_doctype
        step_doctype_ids(char)
      when :rcdata_less_than_sign, :rcdata_end_tag_open, :rcdata_end_tag_name,
           :rawtext_less_than_sign, :rawtext_end_tag_open, :rawtext_end_tag_name
        step_script_raw(char)
      else
        step_script(char)
      end
    end

    def step_core(char)
      c = char
      case @state
      when :data
        @pos += 1
        if c == "&"
          emit_raw(consume_char_reference(:data, false))
        elsif c == "<"
          @state = :tag_open
        else
          emit_char(c)
        end
      when :rcdata
        @pos += 1
        case c
        when "&"
          emit_raw(consume_char_reference(:rcdata, false))
        when "<"
          @state = :rcdata_less_than_sign
        when "\u0000"
          emit_char("\uFFFD")
        else
          emit_char(c)
        end
      when :rawtext
        @pos += 1
        case c
        when "<"
          @state = :rawtext_less_than_sign
        when "\u0000"
          emit_char("\uFFFD")
        else
          emit_char(c)
        end
      when :script_data
        @pos += 1
        case c
        when "<"
          @state = :script_data_less_than_sign
        when "\u0000"
          emit_char("\uFFFD")
        else
          emit_char(c)
        end
      when :plaintext
        @pos += 1
        emit_char(c == "\u0000" ? "\uFFFD" : c)
      when :cdata_section
        @pos += 1
        if c == "]"
          @state = :cdata_section_bracket
        else
          emit_char(c)
        end
      when :cdata_section_bracket
        if c == "]"
          @pos += 1
          @state = :cdata_section_end
        else
          emit_char("]")
          @state = :cdata_section
        end
      when :cdata_section_end
        if c == "]"
          @pos += 1
          emit_char("]")
        elsif c == ">"
          @pos += 1
          @state = :data
        else
          emit_char("]")
          emit_char("]")
          @state = :cdata_section
        end
      end
    end

    def step_tag(char)
      c = char
      case @state
      when :tag_open
        if c == "!"
          @pos += 1
          @state = :markup_declaration_open
        elsif c == "/"
          @pos += 1
          @state = :end_tag_open
        elsif alpha?(c)
          start_tag(false)
          @state = :tag_name
        elsif c == "?"
          start_comment
          @state = :bogus_comment
        else
          emit_char("<")
          @state = :data
        end
      when :end_tag_open
        if alpha?(c)
          start_tag(true)
          @state = :tag_name
        elsif c == ">"
          @pos += 1
          @state = :data
        elsif eof?(c)
          emit_char("<")
          emit_char("/")
          @state = :data
        else
          start_comment
          @state = :bogus_comment
        end
      when :tag_name
        if ws?(c)
          @pos += 1
          @state = :before_attribute_name
        elsif c == "/"
          @pos += 1
          @state = :self_closing_start_tag
        elsif c == ">"
          @pos += 1
          emit_current_tag
        elsif c == "\u0000"
          @pos += 1
          @tag_name << "\uFFFD"
        elsif eof?(c)
          @state = :data
        else
          @pos += 1
          @tag_name << (upper?(c) ? c.downcase : c)
        end
      when :before_attribute_name
        if ws?(c)
          @pos += 1
        elsif c == "/" || c == ">" || eof?(c)
          @state = :after_attribute_name
        elsif c == "="
          @pos += 1
          commit_attr
          start_attr("=")
          @state = :attribute_name
        else
          commit_attr
          start_attr("")
          @state = :attribute_name
        end
      when :attribute_name
        if ws?(c) || c == "/" || c == ">" || eof?(c)
          @state = :after_attribute_name
        elsif c == "="
          @pos += 1
          @state = :before_attribute_value
        elsif c == "\u0000"
          @pos += 1
          @cur_attr_name << "\uFFFD"
        else
          @pos += 1
          @cur_attr_name << (upper?(c) ? c.downcase : c)
        end
      when :after_attribute_name
        if ws?(c)
          @pos += 1
        elsif c == "/"
          @pos += 1
          @state = :self_closing_start_tag
        elsif c == "="
          @pos += 1
          @state = :before_attribute_value
        elsif c == ">"
          @pos += 1
          emit_current_tag
        else
          commit_attr
          start_attr("")
          @state = :attribute_name
          @state = :after_attribute_name if eof?(c)
        end
      when :before_attribute_value
        if ws?(c)
          @pos += 1
        elsif c == '"'
          @pos += 1
          @state = :attribute_value_double_quoted
        elsif c == "'"
          @pos += 1
          @state = :attribute_value_single_quoted
        elsif c == ">"
          @pos += 1
          emit_current_tag
        else
          @state = :attribute_value_unquoted
        end
      when :attribute_value_double_quoted
        if c == '"'
          @pos += 1
          @state = :after_attribute_value_quoted
        elsif c == "&"
          @pos += 1
          @cur_attr_value << consume_char_reference(:attribute_value_double_quoted, true)
        elsif c == "\u0000"
          @pos += 1
          @cur_attr_value << "\uFFFD"
        elsif eof?(c)
          @state = :data
        else
          @pos += 1
          @cur_attr_value << c
        end
      when :attribute_value_single_quoted
        if c == "'"
          @pos += 1
          @state = :after_attribute_value_quoted
        elsif c == "&"
          @pos += 1
          @cur_attr_value << consume_char_reference(:attribute_value_single_quoted, true)
        elsif c == "\u0000"
          @pos += 1
          @cur_attr_value << "\uFFFD"
        elsif eof?(c)
          @state = :data
        else
          @pos += 1
          @cur_attr_value << c
        end
      when :attribute_value_unquoted
        if ws?(c)
          @pos += 1
          commit_attr
          @state = :before_attribute_name
        elsif c == "&"
          @pos += 1
          @cur_attr_value << consume_char_reference(:attribute_value_unquoted, true)
        elsif c == ">"
          @pos += 1
          commit_attr
          emit_current_tag
        elsif c == "\u0000"
          @pos += 1
          @cur_attr_value << "\uFFFD"
        elsif eof?(c)
          @state = :data
        else
          @pos += 1
          @cur_attr_value << c
        end
      when :after_attribute_value_quoted
        if ws?(c)
          @pos += 1
          @state = :before_attribute_name
        elsif c == "/"
          @pos += 1
          @state = :self_closing_start_tag
        elsif c == ">"
          @pos += 1
          emit_current_tag
        elsif eof?(c)
          @state = :data
        else
          @state = :before_attribute_name
        end
      when :self_closing_start_tag
        if c == ">"
          @pos += 1
          @self_closing = true
          emit_current_tag
        elsif eof?(c)
          @state = :data
        else
          @state = :before_attribute_name
        end
      end
    end

    def step_comment(char)
      c = char
      case @state
      when :bogus_comment
        if c == ">"
          @pos += 1
          emit_current_comment
          @state = :data
        elsif eof?(c)
          emit_current_comment
          @state = :data
        elsif c == "\u0000"
          @pos += 1
          @comment << "\uFFFD"
        else
          @pos += 1
          @comment << c
        end
      when :markup_declaration_open
        if starts_with?("--")
          @pos += 2
          start_comment
          @state = :comment_start
        elsif starts_with_ci?("DOCTYPE")
          @pos += 7
          reset_doctype
          @state = :doctype
        elsif starts_with?("[CDATA[")
          @pos += 7
          start_comment
          @comment << "[CDATA["
          @state = :bogus_comment
        else
          start_comment
          @state = :bogus_comment
        end
      when :comment_start
        if c == "-"
          @pos += 1
          @state = :comment_start_dash
        elsif c == ">"
          @pos += 1
          emit_current_comment
          @state = :data
        else
          @state = :comment
        end
      when :comment_start_dash
        if c == "-"
          @pos += 1
          @state = :comment_end
        elsif c == ">"
          @pos += 1
          emit_current_comment
          @state = :data
        elsif eof?(c)
          emit_current_comment
          @state = :data
        else
          @comment << "-"
          @state = :comment
        end
      when :comment
        if c == "<"
          @pos += 1
          @comment << "<"
          @state = :comment_less_than_sign
        elsif c == "-"
          @pos += 1
          @state = :comment_end_dash
        elsif c == "\u0000"
          @pos += 1
          @comment << "\uFFFD"
        elsif eof?(c)
          emit_current_comment
          @state = :data
        else
          @pos += 1
          @comment << c
        end
      when :comment_less_than_sign
        if c == "!"
          @pos += 1
          @comment << "!"
          @state = :comment_less_than_sign_bang
        elsif c == "<"
          @pos += 1
          @comment << "<"
        else
          @state = :comment
        end
      when :comment_less_than_sign_bang
        if c == "-"
          @pos += 1
          @state = :comment_less_than_sign_bang_dash
        else
          @state = :comment
        end
      when :comment_less_than_sign_bang_dash
        if c == "-"
          @pos += 1
          @state = :comment_less_than_sign_bang_dash_dash
        else
          @state = :comment_end_dash
        end
      when :comment_less_than_sign_bang_dash_dash
        @state = :comment_end
      when :comment_end_dash
        if c == "-"
          @pos += 1
          @state = :comment_end
        elsif eof?(c)
          emit_current_comment
          @state = :data
        else
          @comment << "-"
          @state = :comment
        end
      when :comment_end
        if c == ">"
          @pos += 1
          emit_current_comment
          @state = :data
        elsif c == "!"
          @pos += 1
          @state = :comment_end_bang
        elsif c == "-"
          @pos += 1
          @comment << "-"
        elsif eof?(c)
          emit_current_comment
          @state = :data
        else
          @comment << "--"
          @state = :comment
        end
      when :comment_end_bang
        if c == "-"
          @pos += 1
          @comment << "--!"
          @state = :comment_end_dash
        elsif c == ">"
          @pos += 1
          emit_current_comment
          @state = :data
        elsif eof?(c)
          emit_current_comment
          @state = :data
        else
          @comment << "--!"
          @state = :comment
        end
      end
    end

    def step_doctype_basic(char)
      c = char
      case @state
      when :doctype
        if ws?(c)
          @pos += 1
          @state = :before_doctype_name
        elsif eof?(c)
          @doctype_force_quirks = true
          emit_current_doctype
          @state = :data
        else
          @state = :before_doctype_name
        end
      when :before_doctype_name
        if ws?(c)
          @pos += 1
        elsif c == "\u0000"
          @pos += 1
          @doctype_name = "\uFFFD"
          @state = :doctype_name
        elsif c == ">"
          @pos += 1
          @doctype_force_quirks = true
          emit_current_doctype
          @state = :data
        elsif eof?(c)
          @doctype_force_quirks = true
          emit_current_doctype
          @state = :data
        else
          @pos += 1
          @doctype_name = upper?(c) ? c.downcase : c
          @state = :doctype_name
        end
      when :doctype_name
        if ws?(c)
          @pos += 1
          @state = :after_doctype_name
        elsif c == ">"
          @pos += 1
          emit_current_doctype
          @state = :data
        elsif c == "\u0000"
          @pos += 1
          @doctype_name << "\uFFFD"
        elsif eof?(c)
          @doctype_force_quirks = true
          emit_current_doctype
          @state = :data
        else
          @pos += 1
          @doctype_name << (upper?(c) ? c.downcase : c)
        end
      when :after_doctype_name
        if ws?(c)
          @pos += 1
        elsif c == ">"
          @pos += 1
          emit_current_doctype
          @state = :data
        elsif eof?(c)
          @doctype_force_quirks = true
          emit_current_doctype
          @state = :data
        elsif starts_with_ci?("PUBLIC")
          @pos += 6
          @state = :after_doctype_public_keyword
        elsif starts_with_ci?("SYSTEM")
          @pos += 6
          @state = :after_doctype_system_keyword
        else
          @doctype_force_quirks = true
          @state = :bogus_doctype
        end
      end
    end

    def step_doctype_ids(char)
      c = char
      case @state
      when :after_doctype_public_keyword
        if ws?(c)
          @pos += 1
          @state = :before_doctype_public_identifier
        elsif c == '"'
          @pos += 1
          @doctype_public_id = +""
          @state = :doctype_public_identifier_double_quoted
        elsif c == "'"
          @pos += 1
          @doctype_public_id = +""
          @state = :doctype_public_identifier_single_quoted
        elsif c == ">"
          @pos += 1
          @doctype_force_quirks = true
          emit_current_doctype
          @state = :data
        elsif eof?(c)
          @doctype_force_quirks = true
          emit_current_doctype
          @state = :data
        else
          @doctype_force_quirks = true
          @state = :bogus_doctype
        end
      when :before_doctype_public_identifier
        if ws?(c)
          @pos += 1
        elsif c == '"'
          @pos += 1
          @doctype_public_id = +""
          @state = :doctype_public_identifier_double_quoted
        elsif c == "'"
          @pos += 1
          @doctype_public_id = +""
          @state = :doctype_public_identifier_single_quoted
        elsif c == ">"
          @pos += 1
          @doctype_force_quirks = true
          emit_current_doctype
          @state = :data
        elsif eof?(c)
          @doctype_force_quirks = true
          emit_current_doctype
          @state = :data
        else
          @doctype_force_quirks = true
          @state = :bogus_doctype
        end
      when :doctype_public_identifier_double_quoted
        if c == '"'
          @pos += 1
          @state = :after_doctype_public_identifier
        elsif c == "\u0000"
          @pos += 1
          @doctype_public_id << "\uFFFD"
        elsif c == ">"
          @pos += 1
          @doctype_force_quirks = true
          emit_current_doctype
          @state = :data
        elsif eof?(c)
          @doctype_force_quirks = true
          emit_current_doctype
          @state = :data
        else
          @pos += 1
          @doctype_public_id << c
        end
      when :doctype_public_identifier_single_quoted
        if c == "'"
          @pos += 1
          @state = :after_doctype_public_identifier
        elsif c == "\u0000"
          @pos += 1
          @doctype_public_id << "\uFFFD"
        elsif c == ">"
          @pos += 1
          @doctype_force_quirks = true
          emit_current_doctype
          @state = :data
        elsif eof?(c)
          @doctype_force_quirks = true
          emit_current_doctype
          @state = :data
        else
          @pos += 1
          @doctype_public_id << c
        end
      when :after_doctype_public_identifier
        if ws?(c)
          @pos += 1
          @state = :between_doctype_public_and_system_identifiers
        elsif c == ">"
          @pos += 1
          emit_current_doctype
          @state = :data
        elsif c == '"'
          @pos += 1
          @doctype_system_id = +""
          @state = :doctype_system_identifier_double_quoted
        elsif c == "'"
          @pos += 1
          @doctype_system_id = +""
          @state = :doctype_system_identifier_single_quoted
        elsif eof?(c)
          @doctype_force_quirks = true
          emit_current_doctype
          @state = :data
        else
          @doctype_force_quirks = true
          @state = :bogus_doctype
        end
      when :between_doctype_public_and_system_identifiers
        if ws?(c)
          @pos += 1
        elsif c == ">"
          @pos += 1
          emit_current_doctype
          @state = :data
        elsif c == '"'
          @pos += 1
          @doctype_system_id = +""
          @state = :doctype_system_identifier_double_quoted
        elsif c == "'"
          @pos += 1
          @doctype_system_id = +""
          @state = :doctype_system_identifier_single_quoted
        elsif eof?(c)
          @doctype_force_quirks = true
          emit_current_doctype
          @state = :data
        else
          @doctype_force_quirks = true
          @state = :bogus_doctype
        end
      when :after_doctype_system_keyword
        if ws?(c)
          @pos += 1
          @state = :before_doctype_system_identifier
        elsif c == '"'
          @pos += 1
          @doctype_system_id = +""
          @state = :doctype_system_identifier_double_quoted
        elsif c == "'"
          @pos += 1
          @doctype_system_id = +""
          @state = :doctype_system_identifier_single_quoted
        elsif c == ">"
          @pos += 1
          @doctype_force_quirks = true
          emit_current_doctype
          @state = :data
        elsif eof?(c)
          @doctype_force_quirks = true
          emit_current_doctype
          @state = :data
        else
          @doctype_force_quirks = true
          @state = :bogus_doctype
        end
      when :before_doctype_system_identifier
        if ws?(c)
          @pos += 1
        elsif c == '"'
          @pos += 1
          @doctype_system_id = +""
          @state = :doctype_system_identifier_double_quoted
        elsif c == "'"
          @pos += 1
          @doctype_system_id = +""
          @state = :doctype_system_identifier_single_quoted
        elsif c == ">"
          @pos += 1
          @doctype_force_quirks = true
          emit_current_doctype
          @state = :data
        elsif eof?(c)
          @doctype_force_quirks = true
          emit_current_doctype
          @state = :data
        else
          @doctype_force_quirks = true
          @state = :bogus_doctype
        end
      when :doctype_system_identifier_double_quoted
        if c == '"'
          @pos += 1
          @state = :after_doctype_system_identifier
        elsif c == "\u0000"
          @pos += 1
          @doctype_system_id << "\uFFFD"
        elsif c == ">"
          @pos += 1
          @doctype_force_quirks = true
          emit_current_doctype
          @state = :data
        elsif eof?(c)
          @doctype_force_quirks = true
          emit_current_doctype
          @state = :data
        else
          @pos += 1
          @doctype_system_id << c
        end
      when :doctype_system_identifier_single_quoted
        if c == "'"
          @pos += 1
          @state = :after_doctype_system_identifier
        elsif c == "\u0000"
          @pos += 1
          @doctype_system_id << "\uFFFD"
        elsif c == ">"
          @pos += 1
          @doctype_force_quirks = true
          emit_current_doctype
          @state = :data
        elsif eof?(c)
          @doctype_force_quirks = true
          emit_current_doctype
          @state = :data
        else
          @pos += 1
          @doctype_system_id << c
        end
      when :after_doctype_system_identifier
        if ws?(c)
          @pos += 1
        elsif c == ">"
          @pos += 1
          emit_current_doctype
          @state = :data
        elsif eof?(c)
          @doctype_force_quirks = true
          emit_current_doctype
          @state = :data
        else
          @state = :bogus_doctype
        end
      when :bogus_doctype
        if c == ">"
          @pos += 1
          emit_current_doctype
          @state = :data
        elsif eof?(c)
          emit_current_doctype
          @state = :data
        else
          @pos += 1
        end
      end
    end

    def step_script_raw(char)
      c = char
      case @state
      when :rcdata_less_than_sign
        if c == "/"
          @pos += 1
          @temp = +""
          @state = :rcdata_end_tag_open
        else
          emit_char("<")
          @state = :rcdata
        end

      when :rcdata_end_tag_open
        if alpha?(c)
          start_tag(true)
          @state = :rcdata_end_tag_name
        else
          emit_char("<")
          emit_char("/")
          @state = :rcdata
        end

      when :rcdata_end_tag_name
        if ws?(c) && appropriate_end_tag?
          @pos += 1
          @state = :before_attribute_name
        elsif c == "/" && appropriate_end_tag?
          @pos += 1
          @state = :self_closing_start_tag
        elsif c == ">" && appropriate_end_tag?
          @pos += 1
          emit_current_tag
        elsif alpha?(c)
          @pos += 1
          @tag_name << c.downcase
          @temp << c.downcase
        else
          emit_char("<")
          emit_char("/")
          emit_raw(@temp)
          @state = :rcdata
        end

      when :rawtext_less_than_sign
        if c == "/"
          @pos += 1
          @temp = +""
          @state = :rawtext_end_tag_open
        else
          emit_char("<")
          @state = :rawtext
        end

      when :rawtext_end_tag_open
        if alpha?(c)
          start_tag(true)
          @state = :rawtext_end_tag_name
        else
          emit_char("<")
          emit_char("/")
          @state = :rawtext
        end

      when :rawtext_end_tag_name
        if ws?(c) && appropriate_end_tag?
          @pos += 1
          @state = :before_attribute_name
        elsif c == "/" && appropriate_end_tag?
          @pos += 1
          @state = :self_closing_start_tag
        elsif c == ">" && appropriate_end_tag?
          @pos += 1
          emit_current_tag
        elsif alpha?(c)
          @pos += 1
          @tag_name << c.downcase
          @temp << c.downcase
        else
          emit_char("<")
          emit_char("/")
          emit_raw(@temp)
          @state = :rawtext
        end

      end
    end

    def step_script(char)
      c = char
      case @state
      when :script_data_less_than_sign
        if c == "/"
          @pos += 1
          @temp = +""
          @state = :script_data_end_tag_open
        elsif c == "!"
          @pos += 1
          emit_char("<")
          emit_char("!")
          @state = :script_data_escape_start
        else
          emit_char("<")
          @state = :script_data
        end

      when :script_data_end_tag_open
        if alpha?(c)
          start_tag(true)
          @state = :script_data_end_tag_name
        else
          emit_char("<")
          emit_char("/")
          @state = :script_data
        end

      when :script_data_end_tag_name
        if ws?(c) && appropriate_end_tag?
          @pos += 1
          @state = :before_attribute_name
        elsif c == "/" && appropriate_end_tag?
          @pos += 1
          @state = :self_closing_start_tag
        elsif c == ">" && appropriate_end_tag?
          @pos += 1
          emit_current_tag
        elsif alpha?(c)
          @pos += 1
          @tag_name << c.downcase
          @temp << c.downcase
        else
          emit_char("<")
          emit_char("/")
          emit_raw(@temp)
          @state = :script_data
        end

      when :script_data_escape_start
        if c == "-"
          @pos += 1
          emit_char("-")
          @state = :script_data_escape_start_dash
        else
          @state = :script_data
        end

      when :script_data_escape_start_dash
        if c == "-"
          @pos += 1
          emit_char("-")
          @state = :script_data_escaped_dash_dash
        else
          @state = :script_data
        end

      when :script_data_escaped
        @pos += 1
        case c
        when "-"
          emit_char("-")
          @state = :script_data_escaped_dash
        when "<"
          @state = :script_data_escaped_less_than_sign
        when "\u0000"
          emit_char("\uFFFD")
        else
          emit_char(c)
        end

      when :script_data_escaped_dash
        @pos += 1
        case c
        when "-"
          emit_char("-")
          @state = :script_data_escaped_dash_dash
        when "<"
          @state = :script_data_escaped_less_than_sign
        when "\u0000"
          emit_char("\uFFFD")
          @state = :script_data_escaped
        else
          emit_char(c)
          @state = :script_data_escaped
        end

      when :script_data_escaped_dash_dash
        @pos += 1
        case c
        when "-"
          emit_char("-")
        when "<"
          @state = :script_data_escaped_less_than_sign
        when ">"
          emit_char(">")
          @state = :script_data
        when "\u0000"
          emit_char("\uFFFD")
          @state = :script_data_escaped
        else
          emit_char(c)
          @state = :script_data_escaped
        end

      when :script_data_escaped_less_than_sign
        if c == "/"
          @pos += 1
          @temp = +""
          @state = :script_data_escaped_end_tag_open
        elsif alpha?(c)
          @temp = +""
          emit_char("<")
          @state = :script_data_double_escape_start
        else
          emit_char("<")
          @state = :script_data_escaped
        end

      when :script_data_escaped_end_tag_open
        if alpha?(c)
          start_tag(true)
          @state = :script_data_escaped_end_tag_name
        else
          emit_char("<")
          emit_char("/")
          @state = :script_data_escaped
        end

      when :script_data_escaped_end_tag_name
        if ws?(c) && appropriate_end_tag?
          @pos += 1
          @state = :before_attribute_name
        elsif c == "/" && appropriate_end_tag?
          @pos += 1
          @state = :self_closing_start_tag
        elsif c == ">" && appropriate_end_tag?
          @pos += 1
          emit_current_tag
        elsif alpha?(c)
          @pos += 1
          @tag_name << c.downcase
          @temp << c.downcase
        else
          emit_char("<")
          emit_char("/")
          emit_raw(@temp)
          @state = :script_data_escaped
        end

      when :script_data_double_escape_start
        if ws?(c) || c == "/" || c == ">"
          @pos += 1
          emit_char(c)
          @state = @temp == "script" ? :script_data_double_escaped : :script_data_escaped
        elsif alpha?(c)
          @pos += 1
          @temp << c.downcase
          emit_char(c)
        else
          @state = :script_data_escaped
        end

      when :script_data_double_escaped
        @pos += 1
        case c
        when "-"
          emit_char("-")
          @state = :script_data_double_escaped_dash
        when "<"
          emit_char("<")
          @state = :script_data_double_escaped_less_than_sign
        when "\u0000"
          emit_char("\uFFFD")
        else
          emit_char(c)
        end

      when :script_data_double_escaped_dash
        @pos += 1
        case c
        when "-"
          emit_char("-")
          @state = :script_data_double_escaped_dash_dash
        when "<"
          emit_char("<")
          @state = :script_data_double_escaped_less_than_sign
        when "\u0000"
          emit_char("\uFFFD")
          @state = :script_data_double_escaped
        else
          emit_char(c)
          @state = :script_data_double_escaped
        end

      when :script_data_double_escaped_dash_dash
        @pos += 1
        case c
        when "-"
          emit_char("-")
        when "<"
          emit_char("<")
          @state = :script_data_double_escaped_less_than_sign
        when ">"
          emit_char(">")
          @state = :script_data
        when "\u0000"
          emit_char("\uFFFD")
          @state = :script_data_double_escaped
        else
          emit_char(c)
          @state = :script_data_double_escaped
        end

      when :script_data_double_escaped_less_than_sign
        if c == "/"
          @pos += 1
          emit_char("/")
          @temp = +""
          @state = :script_data_double_escape_end
        else
          @state = :script_data_double_escaped
        end

      when :script_data_double_escape_end
        if ws?(c) || c == "/" || c == ">"
          @pos += 1
          emit_char(c)
          @state = @temp == "script" ? :script_data_escaped : :script_data_double_escaped
        elsif alpha?(c)
          @pos += 1
          @temp << c.downcase
          emit_char(c)
        else
          @state = :script_data_double_escaped
        end
      else
        raise "unhandled tokenizer state #{@state}"

      end
    end

    def finish_eof
      # States with pending constructs at EOF.
      case @state
      when :tag_open, :rcdata_less_than_sign, :rawtext_less_than_sign,
           :script_data_less_than_sign
        emit_char("<")
      when :script_data_escape_start
        # nothing pending
      when :cdata_section_bracket
        emit_char("]")
      when :cdata_section_end
        emit_char("]")
        emit_char("]")
      when :markup_declaration_open
        start_comment
        emit_current_comment
      when :end_tag_open, :rcdata_end_tag_open, :rawtext_end_tag_open,
           :script_data_end_tag_open, :script_data_escaped_end_tag_open
        emit_char("<")
        emit_char("/")
      when :rcdata_end_tag_name, :rawtext_end_tag_name, :script_data_end_tag_name,
           :script_data_escaped_end_tag_name
        emit_char("<")
        emit_char("/")
        emit_raw(@temp)
      when :comment_start, :comment_start_dash, :comment, :comment_less_than_sign,
           :comment_less_than_sign_bang, :comment_less_than_sign_bang_dash,
           :comment_less_than_sign_bang_dash_dash, :comment_end_dash,
           :comment_end, :comment_end_bang, :bogus_comment
        emit_current_comment if @comment
      when :doctype, :before_doctype_name, :doctype_name, :after_doctype_name,
           :after_doctype_public_keyword, :before_doctype_public_identifier,
           :doctype_public_identifier_double_quoted,
           :doctype_public_identifier_single_quoted,
           :after_doctype_public_identifier,
           :between_doctype_public_and_system_identifiers,
           :after_doctype_system_keyword, :before_doctype_system_identifier,
           :doctype_system_identifier_double_quoted,
           :doctype_system_identifier_single_quoted,
           :after_doctype_system_identifier
        @doctype_force_quirks = true
        emit_current_doctype
      when :bogus_doctype
        emit_current_doctype
      when :tag_name, :before_attribute_name, :attribute_name, :after_attribute_name,
           :before_attribute_value, :attribute_value_double_quoted,
           :attribute_value_single_quoted, :attribute_value_unquoted,
           :after_attribute_value_quoted, :self_closing_start_tag
        # parse error eof-in-tag; the incomplete tag is dropped (only the
        # already-emitted character data before '<' survives).
        nil
      end
    end

    # --- token emission -------------------------------------------------

    def reset_tag
      @tag_name = +""
      @is_end_tag = false
      @self_closing = false
      @attrs = []
      @attr_seen = {}
    end

    def reset_attr
      @cur_attr_name = +""
      @cur_attr_value = +""
      @attr_active = false
    end

    def reset_comment
      @comment = nil
    end

    def reset_doctype
      @doctype_name = nil
      @doctype_public_id = nil
      @doctype_system_id = nil
      @doctype_force_quirks = false
    end

    def start_tag(is_end)
      reset_tag
      @is_end_tag = is_end
      reset_attr
    end

    def start_attr(initial)
      reset_attr
      @attr_active = true
      @cur_attr_name = +initial
    end

    def commit_attr
      return unless @attr_active

      name = @cur_attr_name
      value = @cur_attr_value
      if name.empty?
        @attr_active = false
        return
      end
      unless @attr_seen.key?(name)
        @attr_seen[name] = true
        @attrs << [name, value]
      end
      @attr_active = false
    end

    def emit_current_tag
      commit_attr
      if @is_end_tag
        @tokens << ["EndTag", @tag_name]
      else
        @last_start_tag = @tag_name.dup
        attrs = {}
        @attrs.each { |k, v| attrs[k] = v }
        token = ["StartTag", @tag_name, attrs]
        token << true if @self_closing
        @tokens << token
      end
      @state = :data
      reset_tag
    end

    def start_comment
      @comment = +""
    end

    def emit_current_comment
      data = @comment.to_s
      data = data.gsub("--", "- -") if @xml_coercion
      @tokens << ["Comment", data]
      @comment = nil
    end

    def emit_current_doctype
      @tokens << [
        "DOCTYPE",
        @doctype_name,
        @doctype_public_id,
        @doctype_system_id,
        !@doctype_force_quirks,
      ]
      @doctype_name = nil
      @doctype_public_id = nil
      @doctype_system_id = nil
      @doctype_force_quirks = false
      @state = :data
    end

    def emit_char(char)
      return if char.nil? || char.empty?

      last = @tokens.last
      if last && last[0] == "Character"
        last[1] << char
      else
        @tokens << ["Character", char.dup]
      end
    end

    def emit_raw(text)
      return if text.nil? || text.empty?

      emit_char(text)
    end

    def appropriate_end_tag?
      @tag_name == @last_start_tag
    end

    # --- character references -------------------------------------------

    def consume_char_reference(_return_state, in_attr)
      start = @pos
      if current == "#"
        @pos += 1
        return numeric_character_reference(start)
      end

      matched_key = nil
      matched_value = nil
      maxlen = [@entity_max, @len - @pos].min
      (1..maxlen).each do |len|
        key = @chars[@pos, len].join
        if @entity_map.key?(key)
          matched_key = key
          matched_value = @entity_map.fetch(key)
        end
      end

      if matched_key
        next_char = @pos + matched_key.length < @len ? @chars[@pos + matched_key.length] : nil
        if in_attr && !matched_key.end_with?(";") &&
            next_char && (next_char == "=" || alnum?(next_char))
          @pos = start
          return "&"
        end
        @pos += matched_key.length
        return matched_value
      end

      @pos = start
      "&"
    end

    def numeric_character_reference(start)
      hex = false
      if current && ["x", "X"].include?(current)
        hex = true
        @pos += 1
      end
      digits_start = @pos
      value = 0
      overflow = false
      while (c = current)
        digit = if hex
                  hex_value(c)
                else
                  c.match?(Moxml::RactorLocal.regexp(DEC_DIGITS)) ? c.to_i : nil
                end
        break unless digit

        @pos += 1
        if value > 0x110000
          overflow = true
        else
          value = (value * (hex ? 16 : 10)) + digit
        end
      end
      if @pos == digits_start
        @pos = start
        return "&"
      end
      @pos += 1 if current == ";"
      cp = overflow ? 0xFFFD : value
      cp = 0xFFFD if cp.zero? || cp > 0x10FFFF || (0xD800..0xDFFF).cover?(cp)
      cp = WINDOWS_1252.fetch(cp, cp)
      begin
        cp.chr(Encoding::UTF_8)
      rescue RangeError
        "\uFFFD"
      end
    end

    def hex_value(char)
      return char.to_i if char.match?(Moxml::RactorLocal.regexp(DEC_DIGITS))
      return 10 + (char.ord - "a".ord) if char.between?("a", "f")
      return 10 + (char.ord - "A".ord) if char.between?("A", "F")

      nil
    end

    # --- helpers --------------------------------------------------------

    def current
      @chars[@pos]
    end

    def eof?(char)
      char.nil?
    end

    def ws?(char)
      ["\t", "\n", "\f", " "].include?(char)
    end

    def alpha?(char)
      return false if char.nil?

      char.between?("a", "z") || char.between?("A", "Z")
    end

    def upper?(char)
      char.between?("A", "Z")
    end

    def alnum?(char)
      alpha?(char) || char.between?("0", "9")
    end

    def starts_with?(text)
      return false if @pos + text.length > @len

      @chars[@pos, text.length].join == text
    end

    def starts_with_ci?(text)
      return false if @pos + text.length > @len

      @chars[@pos, text.length].join.casecmp?(text)
    end
  end
end
