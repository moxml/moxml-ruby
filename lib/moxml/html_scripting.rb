# frozen_string_literal: true

module Moxml
  # Scripting-flag emulation for HTML parsers that only implement
  # scripting-disabled parsing (issue #915).
  #
  # The WHATWG scripting flag changes `noscript` elements: with
  # scripting enabled they are parsed as RAWTEXT in head and body.
  # `transform` rewrites HTML-namespace `noscript` start tags into a
  # `noframes` stand-in (same RAWTEXT tokenizer semantics in both
  # insertion modes) carrying an internal marker attribute, and
  # `restore` renames those stand-ins back to `noscript`. Tokens inside
  # comments, CDATA, attributes and raw-text elements are left alone.
  module HtmlScripting
    MARKER_ATTR = "data-moxml-scripting-noscript"

    SKIP_TAGS = %w[
      script style title textarea xmp iframe noembed noframes plaintext
    ].freeze

    module_function

    # Rewrites `noscript` start tags (and their terminating end tags)
    # for an engine with no scripting flag.
    #
    # @param html [String]
    # @return [Array(String, String | nil)] transformed source and the
    #   marker token to restore on the parsed tree (nil when the
    #   source has no noscript token)
    def transform(html)
      return [html, nil] unless html.match?(Moxml::RactorLocal.regexp(/<noscript/i))

      token = "moxml-#{html.hash.abs}"
      output = +""
      pos = 0
      length = html.length
      while pos < length
        lt = html.index("<", pos)
        unless lt
          output << html[pos..]
          break
        end
        output << html[pos...lt] if lt > pos
        pos = lt
        rest = html[lt..]

        pos = if rest.start_with?("<!--")
                copy_through(output, html, lt, lt + 4, "-->")
              elsif rest.start_with?("<![CDATA[")
                copy_through(output, html, lt, lt + 9, "]]>")
              elsif rest.start_with?("<!", "<?", "</")
                copy_tag(output, html, lt)
              else
                handle_start_tag(output, html, lt, token)
              end
        break unless pos
      end
      [output, token]
    end

    # Renames marker-carrying `noframes` elements back to `noscript`
    # and removes the marker attribute. Works on native engine nodes
    # and moxml wrapper nodes alike.
    def restore(root, token)
      return root if token.nil?

      restore_tree(root, token)
      root
    end

    def restore_tree(node, token)
      restore_element(node, token)
      return unless node.respond_to?(:children)

      node.children.each { |child| restore_tree(child, token) }
    end

    def restore_element(node, token)
      return unless node.respond_to?(:remove_attribute) &&
        node.respond_to?(:name=)
      return unless node.name.to_s.casecmp("noframes").zero?
      return unless node[MARKER_ATTR] == token

      node.remove_attribute(MARKER_ATTR)
      node.name = "noscript"
    end

    def copy_through(output, html, start, from, terminator)
      close = html.index(terminator, from)
      unless close
        output << html[start..]
        return nil
      end
      output << html[start...(close + terminator.length)]
      close + terminator.length
    end

    def copy_tag(output, html, offset)
      finish = start_tag_end(html, offset)
      unless finish
        output << html[offset..]
        return nil
      end
      output << html[offset...finish]
      finish
    end

    def handle_start_tag(output, html, offset, token)
      rest = html[offset..]
      name_match =
        Moxml::RactorLocal.regexp(/\A<([A-Za-z][A-Za-z0-9-]*)/).match(rest)
      unless name_match
        output << "<"
        return offset + 1
      end

      finish = start_tag_end(html, offset)
      unless finish
        output << rest
        return nil
      end

      name = name_match[1].downcase
      if name == "noscript"
        rewrite_noscript(output, html, offset, finish, token)
      else
        output << html[offset...finish]
        skip_raw_text(output, html, finish, name)
      end
    end

    def rewrite_noscript(output, html, offset, finish, token)
      output << rewrite_start_tag(html[offset...finish], token)
      terminator = html.index(
        Moxml::RactorLocal.regexp(/<\/noscript(?=[\t\n\f\r \/>])/i),
        finish,
      )
      unless terminator
        output << html[finish..]
        return nil
      end

      output << html[finish...terminator]
      end_finish = start_tag_end(html, terminator)
      unless end_finish
        output << html[terminator..].sub(
          Moxml::RactorLocal.regexp(/\A<\/noscript/i), "</noframes"
        )
        return nil
      end
      output << html[terminator...end_finish].sub(
        Moxml::RactorLocal.regexp(/\A<\/noscript/i), "</noframes"
      )
      end_finish
    end

    def rewrite_start_tag(tag_text, token)
      rewritten = tag_text.sub(
        Moxml::RactorLocal.regexp(/\A<noscript/i), "<noframes"
      )
      marker = %(#{MARKER_ATTR}="#{token}")
      if rewritten.end_with?("/>")
        "#{rewritten[0...-2]} #{marker}/>"
      else
        "#{rewritten[0...-1]} #{marker}>"
      end
    end

    # Skips past a raw-text/rcdata element's content so a `noscript`
    # token inside it is never rewritten. Returns the position after
    # the matching end tag (or nil at EOF).
    def skip_raw_text(output, html, pos, name)
      return pos unless SKIP_TAGS.include?(name)

      terminator = html.index(
        Moxml::RactorLocal.regexp(/<\/#{Regexp.escape(name)}(?=[\t\n\f\r \/>])/i),
        pos,
      )
      unless terminator
        output << html[pos..]
        return nil
      end

      output << html[pos...terminator]
      end_finish = start_tag_end(html, terminator)
      unless end_finish
        output << html[terminator..]
        return nil
      end
      output << html[terminator...end_finish]
      end_finish
    end

    # Index just past the `>` closing the tag starting at `lt`,
    # honouring quoted attribute values.
    QUOTE_CHARS = ['"', "'"].freeze

    def start_tag_end(html, offset)
      quote = nil
      index = offset + 1
      length = html.length
      while index < length
        char = html[index]
        if quote
          quote = nil if char == quote
        elsif QUOTE_CHARS.include?(char)
          quote = char
        elsif char == ">"
          return index + 1
        end
        index += 1
      end
      nil
    end
  end
end
