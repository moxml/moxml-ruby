# frozen_string_literal: true

module Moxml
  module Adapter
    class Leptris
      # Input normalisation for the HTML lanes (issue #915).
      #
      # The WHATWG HTML parsing algorithm preprocesses the input
      # stream before tokenising and the tree builder maps U+0000 NULL
      # differently per insertion context (ignored in HTML content,
      # U+FFFD in foreign content, raw-text and attributes). The
      # libleptris binding rejects NUL bytes at the FFI boundary and
      # the engine does not preprocess CR/CRLF, so moxml prepares the
      # input and restores the NUL semantics on the parsed tree:
      #
      # - CRLF and lone CR normalise to LF (WHATWG §13.2.3.5);
      # - U+0000 is parsed through a private-use sentinel and then
      #   turned into U+FFFD or dropped per element context
      #   (foreign content, raw text and attributes → U+FFFD; HTML
      #   content → ignored);
      # - `scripting: true` emulates the scripting flag for engines
      #   without one by parsing `noscript` as RAWTEXT (a `noframes`
      #   stand-in carrying an internal marker that is renamed back);
      # - adjacent text nodes produced by the engine are coalesced
      #   (WHATWG DOM character insertion merges into the preceding
      #   Text node).
      module HtmlInput
        # The replacement a NUL becomes inside foreign content, raw
        # text, comments and attribute values (WHATWG tokenizer).
        REPLACEMENT = "\uFFFD"

        # ASCII whitespace characters that can stand in for U+0000
        # without disturbing the tree builder wherever the WHATWG
        # treats the two the same way: NUL character tokens are ignored
        # in HTML content and a whitespace token there does not clear
        # the frameset-ok flag, so frameset documents keep their
        # frameset. A character absent from the input is chosen so
        # restoration never collides with real text.
        WHITESPACE_SENTINELS = ["\f", "\t", " ", "\n"].freeze

        # Private-use fallback when the input carries every ASCII
        # whitespace character.
        SENTINEL_RANGE = (0xE000..0xF8FF)

        SVG_NAMESPACE = "http://www.w3.org/2000/svg"
        MATHML_NAMESPACE = "http://www.w3.org/1998/Math/MathML"

        # Elements whose character data is emitted by the tokenizer's
        # RCDATA/RAWTEXT/script data/plaintext states (NUL → U+FFFD).
        RAW_TEXT_ELEMENTS = %w[
          script style title textarea xmp iframe noembed noframes
          plaintext
        ].freeze

        SVG_HTML_INTEGRATION_POINTS = %w[foreignobject desc title].freeze
        MATHML_TEXT_INTEGRATION_POINTS = %w[mi mo mn ms mtext].freeze
        MATHML_HTML_ENCODINGS = %w[text/html application/xhtml+xml].freeze

        # The engine's parse_html accepts collect_errors (and mode):
        # the zero-dep binding lets consumers resolve older versions.
        COLLECT_ERRORS_NATIVE = ::Leptris::XML
          .method(:parse_html).parameters.any? do |_, key|
            key == :collect_errors
          end

        # The prepared input handed to the engine plus the restoration
        # state carried back to the parsed tree.
        class Prepared
          attr_reader :text, :sentinel, :scripting_token

          def initialize(text, sentinel, scripting_token)
            @text = text
            @sentinel = sentinel
            @scripting_token = scripting_token
          end

          def changes?
            !@sentinel.nil? || !@scripting_token.nil?
          end
        end

        module_function

        # Applies the WHATWG input preprocessing and the scripting-flag
        # transform to an HTML source string.
        #
        # @param html [String]
        # @param scripting [Boolean] parse noscript as RAWTEXT
        # @return [HtmlInput::Prepared]
        def prepare(html, scripting: false)
          text = html.to_s
          text = text.gsub(Moxml::RactorLocal.regexp(/\r\n?/), "\n")
          token = nil
          if scripting
            text, token = Moxml::HtmlScripting.transform(text)
          end
          text, sentinel = embed_nuls(text)
          Prepared.new(text.freeze, sentinel, token)
        end

        # Parses prepared HTML through the engine, mapping engine parse
        # errors to the moxml parse error taxonomy.
        def parse_native(text, mode: :whatwg, collect_errors: false)
          if COLLECT_ERRORS_NATIVE && collect_errors
            ::Leptris::XML.parse_html(text, mode: mode, collect_errors: true)
          else
            ::Leptris::XML.parse_html(text, mode: mode)
          end
        rescue ::Leptris::XML::Error => e
          raise Moxml::ParseError.new(e.message)
        end

        # Restores NUL semantics, scripting stand-ins and text coalescing
        # on a freshly parsed native document.
        def restore_document(document, prepared)
          if prepared.changes?
            document.children.each do |child|
              restore_node(child, prepared, :html)
            end
          end
          coalesce_document(document)
          document
        end

        # Coalesces adjacent text nodes in a fragment's top-level node
        # array (character tokens consecutive in the fragment input).
        def coalesce_nodes(nodes)
          merged = []
          nodes.each do |node|
            if text_node?(node) && !merged.empty? && text_node?(merged.last)
              merged.last.content += node.content
            else
              merged << node
            end
          end
          merged
        end

        # --- NUL handling ------------------------------------------------

        def embed_nuls(text)
          return [text, nil] unless text.include?("\u0000")

          sentinel = pick_sentinel(text)
          unless sentinel
            # Every private-use code point occurs in the input: fall
            # back to a plain replacement rather than failing the parse.
            return [text.gsub("\u0000", REPLACEMENT), nil]
          end

          [text.gsub("\u0000", sentinel), sentinel]
        end

        def pick_sentinel(text)
          WHITESPACE_SENTINELS.each do |candidate|
            return candidate unless text.include?(candidate)
          end
          SENTINEL_RANGE.each do |codepoint|
            candidate = codepoint.chr(Encoding::UTF_8)
            return candidate unless text.include?(candidate)
          end
          nil
        end

        def restore_node(node, prepared, mode)
          sentinel = prepared.sentinel
          token = prepared.scripting_token

          case node
          when ::Leptris::XML::Element
            restore_attribute_values(node, sentinel) if sentinel
            child_mode = child_mode_for(node)
            node.children.each do |child|
              restore_node(child, prepared, child_mode)
            end
            Moxml::HtmlScripting.restore_element(node, token) if token
          when ::Leptris::XML::Comment, ::Leptris::XML::CDATA
            restore_content(node, sentinel, true) if sentinel
          when ::Leptris::XML::Text
            restore_content(node, sentinel, mode != :html) if sentinel
          end
        end

        def restore_content(node, sentinel, replacement)
          content = node.content
          return unless content.include?(sentinel)

          if replacement
            node.content = content.gsub(sentinel, REPLACEMENT)
          else
            remaining = content.delete(sentinel)
            if remaining.empty?
              node.remove if node.respond_to?(:remove)
            else
              node.content = remaining
            end
          end
        end

        def restore_attribute_values(element, sentinel)
          element.attributes.each_value do |attr|
            value = attr.value
            next unless value.include?(sentinel)

            attr.value = value.gsub(sentinel, REPLACEMENT)
          end
        end

        # The insertion context governing how a NUL character token in
        # this element's character data is handled.
        def child_mode_for(element)
          namespace = namespace_uri(element)
          name = element.name.to_s.downcase

          if namespace.nil? || namespace == Moxml::HtmlFragmentContext::XHTML_NAMESPACE
            RAW_TEXT_ELEMENTS.include?(name) ? :rawtext : :html
          elsif namespace == SVG_NAMESPACE
            SVG_HTML_INTEGRATION_POINTS.include?(name) ? :html : :foreign
          elsif namespace == MATHML_NAMESPACE
            mathml_child_mode(element, name)
          else
            :html
          end
        end

        def mathml_child_mode(element, name)
          return :html if MATHML_TEXT_INTEGRATION_POINTS.include?(name)

          if name == "annotation-xml"
            encoding = element["encoding"].to_s.strip.downcase
            return :html if MATHML_HTML_ENCODINGS.include?(encoding)
          end
          :foreign
        end

        def namespace_uri(element)
          namespace = element.namespace
          return nil unless namespace

          namespace.respond_to?(:href) ? namespace.href : namespace.to_s
        end

        # --- Text coalescing ---------------------------------------------

        def coalesce_document(document)
          document.children.each { |child| coalesce_element(child) }
        end

        def coalesce_element(element)
          return unless element.is_a?(::Leptris::XML::Element)

          previous_text = nil
          element.children.each do |child|
            if text_node?(child)
              if previous_text
                previous_text.content += child.content
                child.remove
              else
                previous_text = child
              end
            else
              previous_text = nil
              coalesce_element(child)
            end
          end
        end

        def text_node?(node)
          node.is_a?(::Leptris::XML::Text) ||
            (defined?(::Leptris::XML::CDATA) && node.is_a?(::Leptris::XML::CDATA))
        end
      end
    end
  end
end
