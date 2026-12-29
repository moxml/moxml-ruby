# frozen_string_literal: true

module Moxml
  module Compat
    module Nokogiri
      # CSS selector translation for the shim.
      #
      # Nokogiri matches unprefixed CSS type selectors by local name even
      # on namespaced XML (doc.css("entry") finds
      # <entry xmlns="http://www.w3.org/2005/Atom"/>); Moxml's own
      # Node#css keeps the strict XPath namespace semantics by default,
      # so the shim asks Moxml::Css for local-name() matching.
      module Selector
        QUOTES = ["'", '"'].freeze

        module_function

        # Translate a CSS selector to XPath in Nokogiri's CSS dialect.
        #
        # @raise [UnsupportedError] for selectors the shared Moxml
        #   translator cannot express faithfully (namespace prefixes,
        #   unsupported pseudo-classes)
        def css_to_xpath(selector, absolute:)
          selector = selector.to_s
          reject_namespace_prefix!(selector)
          Moxml::Css.to_xpath(selector, absolute: absolute, local_names: true)
        rescue Moxml::Css::Error => e
          raise UnsupportedError,
                "unsupported CSS selector #{selector.inspect}: #{e.message}"
        end

        # Moxml::Css silently drops a namespace prefix (`atom|entry`
        # becomes *[local-name()='atom']), so the shim refuses those
        # selectors instead of returning the wrong nodes. Bracket depth
        # and quoting keep attribute operators (`[lang|="en"]`) out.
        def reject_namespace_prefix!(selector)
          depth = 0
          quote = nil
          index = 0
          while index < selector.length
            char = selector[index]
            if quote
              quote = nil if char == quote
            elsif QUOTES.include?(char)
              quote = char
            elsif char == "["
              depth += 1
            elsif char == "]" && depth.positive?
              depth -= 1
            elsif char == "|" && depth.zero? && !namespace_pipe_operator?(selector, index)
              raise UnsupportedError,
                    "namespace-prefixed CSS selector #{selector.inspect} is " \
                    "not supported; use #xpath with a namespace hash"
            end
            index += 1
          end
        end

        def namespace_pipe_operator?(selector, index)
          following = selector[index + 1]
          ["=", "|"].include?(following)
        end
      end
    end
  end
end
