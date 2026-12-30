# frozen_string_literal: true

module Moxml
  module XInclude
    # A bounded XPointer evaluator for the XInclude 1.0 xpointer
    # attribute:
    #
    # * element() — child sequence `element(/1/2)` and ID-rooted
    #   `element(id/1)` (XML/XPointer element() scheme)
    # * xpointer() — XPointer framework full pointers, including
    #   leading xmlns() pointer parts and an XPath expression
    #   (`xpointer(/root/item)`, `xmlns(p=urn:p)xpointer(//p:x)`)
    # * xpath() — the same XPath subset under the xpath() scheme name
    #
    # Evaluation failures raise XPointer::Error, which the XInclude
    # processor reports as a resource error (enabling xi:fallback).
    class XPointer
      class Error < StandardError; end

      ID_FUNCTION_RE = /\Aid\(\s*(['"])(.*?)\1\s*\)\z/
      QUOTE_CHARS = ['"', "'"].freeze
      private_constant :ID_FUNCTION_RE, :QUOTE_CHARS

      def initialize(document)
        @document = document
      end

      # Evaluate +pointer+ and return the selected Moxml nodes.
      def evaluate(pointer)
        text = pointer.to_s
        raise Error, "empty XPointer" if text.strip.empty?

        parts = parse_pointer_parts(text)
        raise Error, "malformed XPointer: #{pointer.inspect}" if parts.empty?

        namespaces = {}
        parts.each do |(scheme, data)|
          next unless scheme == "xmlns"

          prefix, uri = parse_xmlns(data)
          namespaces[prefix] = uri
        end

        results = []
        selected = false
        parts.each do |(scheme, data)|
          next if scheme == "xmlns"

          selected = true
          results.concat(evaluate_part(scheme, data, namespaces))
        end
        raise Error, "XPointer has no pointer part" unless selected

        dedupe(results)
      end

      private

      def evaluate_part(scheme, data, namespaces)
        case scheme
        when "element"
          evaluate_element(data)
        when "xpointer", "xpath"
          evaluate_xpath(data, namespaces)
        else
          raise Error, "unsupported XPointer scheme '#{scheme}'"
        end
      end

      def parse_pointer_parts(text)
        parts = []
        index = 0
        length = text.length
        while index < length
          index += 1 while index < length && whitespace?(text[index])
          break if index >= length

          start = index
          index += 1 while index < length && scheme_char?(text[index])
          scheme = text[start...index]
          raise Error, "malformed XPointer pointer part" if scheme.empty?

          index += 1 while index < length && whitespace?(text[index])
          unless text[index] == "("
            raise Error, "expected '(' after XPointer scheme '#{scheme}'"
          end

          index += 1
          data_start = index
          depth = 1
          quote = nil
          while index < length && depth.positive?
            char = text[index]
            if quote
              quote = nil if char == quote
            elsif QUOTE_CHARS.include?(char)
              quote = char
            elsif char == "("
              depth += 1
            elsif char == ")"
              depth -= 1
              break if depth.zero?
            end
            index += 1
          end
          raise Error, "unterminated XPointer pointer part" unless depth.zero?

          parts << [scheme, text[data_start...index].to_s.strip]
          index += 1
        end
        parts
      end

      def whitespace?(char)
        [" ", "\t", "\r", "\n"].include?(char)
      end

      def scheme_char?(char)
        char.match?(Moxml::RactorLocal.regexp(/[A-Za-z0-9_.-]/))
      end

      def parse_xmlns(data)
        prefix, uri = data.split("=", 2)
        if prefix.nil? || uri.nil? || prefix.strip.empty? || uri.strip.empty?
          raise Error, "malformed xmlns() pointer part"
        end

        [prefix.strip, uri.strip]
      end

      # -- element() scheme ---------------------------------------------

      def evaluate_element(data)
        path = data.strip
        raise Error, "empty element() pointer" if path.empty?
        raise Error, "element() must start with an id or '/'" if path == "/"

        if path.start_with?("/")
          components = path[1..].split("/", -1)
          current = @document
        else
          first, *rest = path.split("/", -1)
          current = find_by_id(first) ||
            raise(Error, "element() id '#{first}' not found")
          components = rest
        end
        components.each do |component|
          index = child_sequence_index(component)
          current = nth_element_child(current, index)
        end
        [current]
      end

      def child_sequence_index(component)
        unless component.match?(Moxml::RactorLocal.regexp(/\A[1-9][0-9]*\z/))
          raise Error, "invalid element() child sequence step #{component.inspect}"
        end

        component.to_i
      end

      def nth_element_child(node, one_based_index)
        elements = node.children.select(&:element?)
        elements[one_based_index - 1] ||
          raise(Error, "element() step #{one_based_index} out of range")
      end

      # -- xpointer()/xpath() scheme ------------------------------------

      def evaluate_xpath(expression, namespaces)
        expr = expression.to_s.strip
        raise Error, "empty XPointer expression" if expr.empty?

        if expr == "/"
          return @document.children.to_a
        end

        if (match = Moxml::RactorLocal.regexp(ID_FUNCTION_RE).match(expr))
          found = find_by_id(match[2])
          raise Error, "id('#{match[2]}') did not match an element" unless found

          return [found]
        end

        result = begin
          ns = namespaces.empty? ? nil : namespaces
          @document.xpath(expr, ns)
        rescue StandardError => e
          raise Error, "XPointer evaluation failed: #{e.message}"
        end

        case result
        when Moxml::NodeSet, Array
          result.to_a
        when Moxml::Node
          [result]
        else
          raise Error,
                "XPointer expression did not select nodes (#{result.class})"
        end
      end

      def find_by_id(id)
        queue = [@document.root].compact
        until queue.empty?
          element = queue.shift
          next unless element.respond_to?(:element?) && element.element?

          return element if element_id(element) == id

          element.children.each do |child|
            queue << child if child.respond_to?(:element?) && child.element?
          end
        end
        nil
      end

      def element_id(element)
        value = begin
          element["xml:id"]
        rescue StandardError
          nil
        end
        return value if value && !value.empty?

        value = begin
          element["id"]
        rescue StandardError
          nil
        end
        return value if value && !value.empty?

        value = begin
          element["ID"]
        rescue StandardError
          nil
        end
        return value if value && !value.empty?

        nil
      end

      def dedupe(nodes)
        seen = {}
        nodes.select do |node|
          key = node.respond_to?(:native) ? node.native.object_id : node.object_id
          next false if seen[key]

          seen[key] = true
        end
      end
    end
  end
end
