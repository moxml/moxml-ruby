# frozen_string_literal: true

require "set"

module Moxml
  # HTML token-stream serializer (html5lib serializer semantics).
  #
  # Accepts the neutral html5lib token-stream shape:
  #   ["StartTag", namespace, name, attrs]
  #   ["EmptyTag", name, attrs]
  #   ["EndTag", namespace, name]
  #   ["Characters", text]
  #   ["SpaceCharacters", text]
  #   ["Comment", text]
  #   ["Doctype", name, public_id, system_id]
  # where attrs is an Array of { "namespace" => ..., "name" => ..., "value" => ... }
  # (or an empty Hash). Options mirror the html5lib serializer:
  # quote_attr_values ("legacy"/"spec"/"always"), quote_char, use_best_quote_char,
  # omit_optional_tags, minimize_boolean_attributes, use_trailing_solidus,
  # space_before_trailing_solidus, escape_lt_in_attrs, escape_rcdata,
  # alphabetical_attributes, inject_meta_charset, strip_whitespace, encoding.
  class HtmlSerializer
    VOID_ELEMENTS = Set.new(%w[
                              area base br col command embed event-source hr img input link meta
                              param source track
                            ]).freeze

    RCDATA_ELEMENTS = Set.new(%w[
                                iframe noembed noframes noscript script style xmp
                              ]).freeze

    BOOLEAN_ATTRIBUTES = Moxml::RactorLocal.shareable({
      "" => %w[irrelevant itemscope],
      "style" => %w[scoped],
      "img" => %w[ismap],
      "audio" => %w[autoplay controls],
      "video" => %w[autoplay controls],
      "script" => %w[async defer],
      "details" => %w[open],
      "datagrid" => %w[disabled multiple],
      "command" => %w[checked default disabled hidden],
      "hr" => %w[noshade],
      "menu" => %w[autosubmit],
      "fieldset" => %w[disabled readonly],
      "option" => %w[disabled readonly selected],
      "optgroup" => %w[disabled readonly],
      "button" => %w[autofocus disabled],
      "input" => %w[autofocus checked disabled ismap readonly required],
      "select" => %w[autofocus disabled multiple readonly],
      "output" => %w[disabled readonly],
      "iframe" => %w[seamless],
    }.transform_values { |list| Set.new(list) }.freeze)

    DEFAULTS = {
      quote_attr_values: "legacy",
      quote_char: '"',
      use_best_quote_char: true,
      omit_optional_tags: true,
      minimize_boolean_attributes: true,
      use_trailing_solidus: false,
      space_before_trailing_solidus: true,
      escape_lt_in_attrs: false,
      escape_rcdata: false,
      alphabetical_attributes: true,
      inject_meta_charset: true,
      strip_whitespace: false,
      encoding: nil,
    }.freeze

    OPTIONS = DEFAULTS.keys.freeze

    # Attribute values that require quoting (legacy rule; vertical tab is
    # deliberately accepted unquoted, per the html5lib serializer vectors).
    QUOTE_REQUIRED = /[\x00-\x0A\x0C-\x20"'=`>]/

    SPACE_CHARS = "\t\n\f\r "
    TAG_TOKENS = %w[StartTag EmptyTag].freeze

    def self.serialize(tokens, **options)
      new(**options).serialize(tokens)
    end

    def initialize(**options)
      unknown = options.keys - OPTIONS
      raise ArgumentError, "unknown serializer option(s): #{unknown.join(', ')}" unless unknown.empty?

      @options = DEFAULTS.merge(options)
      @use_best_quote_char = @options[:use_best_quote_char]
      @use_best_quote_char = false unless @options[:use_best_quote_char].nil? || !options.key?(:quote_char)
    end

    def serialize(tokens)
      list = tokens.map { |token| normalize_token(token) }
      list = inject_meta_charset(list) if @options[:encoding] && @options[:inject_meta_charset]
      list = alphabetical_attributes(list) if @options[:alphabetical_attributes]
      list = strip_whitespace(list) if @options[:strip_whitespace]
      list = omit_optional_tags(list) if @options[:omit_optional_tags]
      render(list)
    end

    private

    def normalize_token(token)
      type = token[0].to_s
      case type
      when "StartTag"
        {
          "type" => "StartTag", "name" => token[2].to_s,
          "data" => normalize_attrs(token[3])
        }
      when "EmptyTag"
        {
          "type" => "EmptyTag", "name" => token[1].to_s,
          "data" => normalize_attrs(token[2])
        }
      when "EndTag"
        { "type" => "EndTag", "name" => (token[2] || token[1]).to_s }
      when "Characters"
        data = token[1].to_s
        normalized = data.match?(Moxml::RactorLocal.regexp(/\A[\t\n\f\r ]+\z/)) ? "SpaceCharacters" : "Characters"
        { "type" => normalized, "data" => data, "name" => data }
      when "SpaceCharacters", "Comment", "Entity"
        { "type" => type, "data" => token[1].to_s, "name" => token[1].to_s }
      when "Doctype"
        {
          "type" => "Doctype", "name" => token[1].to_s,
          "publicId" => token[2], "systemId" => token[3]
        }
      else
        { "type" => type, "data" => token[1].to_s }
      end
    end

    def normalize_attrs(attrs)
      case attrs
      when Array
        attrs.map do |attr|
          {
            "namespace" => attr["namespace"] || attr[:namespace],
            "name" => (attr["name"] || attr[:name]).to_s,
            "value" => (attr["value"] || attr[:value]).to_s,
          }
        end
      when Hash
        attrs.map do |name, value|
          { "namespace" => nil, "name" => name.to_s, "value" => value.to_s }
        end
      else
        []
      end
    end

    def dup_token(token)
      copy = token.dup
      copy["data"] = token["data"].map(&:dup) if token["data"].is_a?(Array)
      copy
    end

    # --- filters ---------------------------------------------------------

    def inject_meta_charset(tokens)
      out = []
      state = "pre_head"
      meta_found = @options[:encoding].nil?
      pending = []
      encoding = @options[:encoding].to_s
      tokens.each do |original|
        token = dup_token(original)
        type = token["type"]
        case type
        when "StartTag"
          state = "in_head" if token["name"].downcase == "head"
        when "EmptyTag"
          if token["name"].downcase == "meta"
            has_http_equiv_content_type = false
            charset_found = false
            token["data"].each do |attr|
              next unless attr["namespace"].nil?

              lname = attr["name"].downcase
              if lname == "charset"
                attr["value"] = encoding
                meta_found = true
                charset_found = true
                break
              elsif attr["name"] == "http-equiv" && attr["value"].downcase == "content-type"
                has_http_equiv_content_type = true
              end
            end
            unless charset_found
              content = token["data"].find do |attr|
                attr["namespace"].nil? && attr["name"] == "content"
              end
              if has_http_equiv_content_type && content
                content["value"] = "text/html; charset=#{encoding}"
                meta_found = true
              end
            end
          elsif token["name"].downcase == "head" && !meta_found
            out << token
            out << {
              "type" => "EmptyTag", "name" => "meta",
              "data" => [{ "namespace" => nil, "name" => "charset", "value" => encoding }]
            }
            out << { "type" => "EndTag", "name" => "head" }
            meta_found = true
            next
          end
        when "EndTag"
          if token["name"].downcase == "head" && !pending.empty?
            out << pending.shift
            unless meta_found
              out << {
                "type" => "EmptyTag", "name" => "meta",
                "data" => [{ "namespace" => nil, "name" => "charset", "value" => encoding }]
              }
            end
            out.concat(pending)
            pending = []
            meta_found = true
            state = "post_head"
          end
        end
        if state == "in_head"
          pending << token
        else
          out << token
        end
      end
      out
    end

    def alphabetical_attributes(tokens)
      tokens.map do |token|
        next token unless TAG_TOKENS.include?(token["type"]) &&
          token["data"].is_a?(Array)

        copy = dup_token(token)
        copy["data"] = copy["data"].sort_by { |a| a["name"] }
        copy
      end
    end

    def strip_whitespace(tokens)
      preserve = 0
      tokens.map do |original|
        token = dup_token(original)
        type = token["type"]
        if type == "StartTag" &&
            (preserve.positive? || token["name"] == "pre" || token["name"] == "textarea" ||
              RCDATA_ELEMENTS.include?(token["name"]))
          preserve += 1
        elsif type == "EndTag" && preserve.positive?
          preserve -= 1
        elsif preserve.zero? && type == "SpaceCharacters" && !token["data"].empty?
          token["data"] = " "
        elsif preserve.zero? && type == "Characters"
          token["data"] = token["data"].gsub(/[#{SPACE_CHARS}]+/o, " ")
        end
        token
      end
    end

    def omit_optional_tags(tokens)
      keep = []
      tokens.each_with_index do |token, index|
        previous = index.positive? ? tokens[index - 1] : nil
        following = tokens[index + 1]
        type = token["type"]
        if type == "StartTag"
          keep << token if !token["data"].empty? ||
            !optional_start?(token["name"], previous, following)
        elsif type == "EndTag"
          keep << token unless optional_end?(token["name"], following)
        else
          keep << token
        end
      end
      keep
    end

    def space_like?(token)
      return false unless token

      token["type"] == "SpaceCharacters" ||
        (token["type"] == "Characters" &&
          token["data"].match?(Moxml::RactorLocal.regexp(/\A[\t\n\f\r ]/)))
    end

    def comment_like?(token)
      token && token["type"] == "Comment"
    end

    def optional_start?(tagname, previous, following)
      next_type = following && following["type"]
      case tagname
      when "html"
        !comment_like?(following) && !space_like?(following)
      when "head"
        return true if %w[StartTag EmptyTag].include?(next_type)
        return following["name"] == "head" if next_type == "EndTag"

        false
      when "body"
        return false if comment_like?(following) || space_like?(following)
        return !%w[script style].include?(following["name"]) if next_type == "StartTag"

        true
      when "colgroup"
        return following["name"] == "col" if %w[StartTag EmptyTag].include?(next_type)

        false
      when "tbody"
        return false unless next_type == "StartTag"
        if previous && previous["type"] == "EndTag" &&
            %w[tbody thead tfoot].include?(previous["name"])
          return false
        end

        following["name"] == "tr"
      else
        false
      end
    end

    def optional_end?(tagname, following)
      next_type = following && following["type"]
      case tagname
      when "html", "head", "body"
        following.nil? || (!comment_like?(following) && !space_like?(following))
      when "li", "optgroup", "tr"
        if next_type == "StartTag"
          following["name"] == tagname
        else
          next_type == "EndTag" || next_type.nil?
        end
      when "dt", "dd"
        if next_type == "StartTag"
          %w[dt dd].include?(following["name"])
        elsif tagname == "dd"
          next_type == "EndTag" || next_type.nil?
        else
          false
        end
      when "p"
        if %w[StartTag EmptyTag].include?(next_type)
          %w[address article aside blockquote datagrid dialog dir div dl
             fieldset footer form h1 h2 h3 h4 h5 h6 header hr menu nav ol
             p pre section table ul].include?(following["name"])
        else
          next_type == "EndTag" || next_type.nil?
        end
      when "option"
        if next_type == "StartTag"
          %w[option optgroup].include?(following["name"])
        else
          next_type == "EndTag" || next_type.nil?
        end
      when "rt", "rp"
        if next_type == "StartTag"
          %w[rt rp].include?(following["name"])
        else
          next_type == "EndTag" || next_type.nil?
        end
      when "colgroup"
        if comment_like?(following) || space_like?(following)
          false
        elsif next_type == "StartTag"
          following["name"] != "colgroup"
        else
          true
        end
      when "thead", "tbody"
        if next_type == "StartTag"
          %w[tbody tfoot].include?(following["name"])
        elsif tagname == "tbody"
          next_type == "EndTag" || next_type.nil?
        else
          false
        end
      when "tfoot"
        if next_type == "StartTag"
          following["name"] == "tbody"
        else
          next_type == "EndTag" || next_type.nil?
        end
      when "td", "th"
        if next_type == "StartTag"
          %w[td th].include?(following["name"])
        else
          next_type == "EndTag" || next_type.nil?
        end
      else
        false
      end
    end

    # --- rendering -------------------------------------------------------

    def render(tokens)
      out = +""
      in_cdata = false
      tokens.each do |token|
        case token["type"]
        when "Doctype"
          out << render_doctype(token)
        when "Characters", "SpaceCharacters"
          out << if token["type"] == "SpaceCharacters" || in_cdata
                   token["data"]
                 else
                   escape_text(token["data"])
                 end
        when "StartTag", "EmptyTag"
          name = token["name"]
          out << "<#{name}"
          if RCDATA_ELEMENTS.include?(name) && !@options[:escape_rcdata]
            in_cdata = true
          end
          token["data"].each do |attr|
            out << " " << attr["name"]
            next if @options[:minimize_boolean_attributes] &&
              (BOOLEAN_ATTRIBUTES[name]&.include?(attr["name"]) ||
               BOOLEAN_ATTRIBUTES[""].include?(attr["name"]))

            out << "=" << render_attr_value(attr["value"])
          end
          if VOID_ELEMENTS.include?(name) && @options[:use_trailing_solidus]
            out << (@options[:space_before_trailing_solidus] ? " /" : "/")
          end
          out << ">"
        when "EndTag"
          name = token["name"]
          in_cdata = false if RCDATA_ELEMENTS.include?(name)
          out << "</#{name}>"
        when "Comment"
          out << "<!--#{token['data']}-->"
        when "Entity"
          out << "&#{token['name']};"
        end
      end
      out
    end

    def render_doctype(token)
      doctype = "<!DOCTYPE #{token['name']}"
      if token["publicId"] && !token["publicId"].empty?
        doctype += %( PUBLIC "#{token['publicId']}")
      elsif token["systemId"] && !token["systemId"].empty?
        doctype += " SYSTEM"
      end
      if token["systemId"] && !token["systemId"].empty?
        quote = '"'
        quote = "'" if token["systemId"].include?('"') && !token["systemId"].include?("'")
        doctype += " #{quote}#{token['systemId']}#{quote}"
      end
      "#{doctype}>"
    end

    def render_attr_value(value)
      quote = false
      case @options[:quote_attr_values]
      when "always"
        quote = true
      when "spec"
        quote = value.empty? ||
          value.match?(Moxml::RactorLocal.regexp(/[\t\n\f\r "'=<>`]/))
      when "legacy"
        quote = value.empty? ||
          value.match?(Moxml::RactorLocal.regexp(QUOTE_REQUIRED))
      else
        raise ArgumentError, "quote_attr_values must be always, spec or legacy"
      end
      escaped = value.gsub("&", "&amp;")
      escaped = escaped.gsub("<", "&lt;")
      escaped = escaped.gsub(">", "&gt;") if quote
      return escaped unless quote

      quote_char = @options[:quote_char]
      if @use_best_quote_char
        quote_char = '"' if escaped.include?("'") && !escaped.include?('"')
        quote_char = "'" if escaped.include?('"') && !escaped.include?("'")
      end
      escaped = if quote_char == "'"
                  escaped.gsub("'", "&#39;")
                else
                  escaped.gsub('"', "&quot;")
                end
      "#{quote_char}#{escaped}#{quote_char}"
    end

    def escape_text(text)
      text.gsub("&", "&amp;").gsub("<", "&lt;").gsub(">", "&gt;")
    end
  end
end
