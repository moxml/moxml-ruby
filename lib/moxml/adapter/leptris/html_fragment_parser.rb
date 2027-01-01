# frozen_string_literal: true

module Moxml
  module Adapter
    class Leptris
      # WHATWG fragment parsing with a context element (issue #915).
      #
      # libleptris has no fragment-context parse entry: the engine's
      # WHATWG tree builder only runs in document mode. This module
      # composes the fragment parse over the document lane by wrapping
      # the fragment source in the context element (plus its structural
      # ancestors for table-context elements and the namespace root for
      # foreign contexts), then extracting the nodes the fragment
      # algorithm would have appended to the fragment root:
      #
      # - HTML body-like contexts use a body wrapper, which keeps the
      #   parser in "in body" and suppresses frameset replacement;
      # - table contexts whose element is not on the fragment stack in
      #   the WHATWG algorithm (caption, td, tbody, ...) also use the
      #   body wrapper; row context lifts cells that the document lane
      #   wrapped in implied rows; table/colgroup use their ancestor
      #   chain (in-table insertion rules) and collect foster-parented
      #   siblings;
      # - html/head/frameset/template/raw-text/RCDATA contexts wrap in
      #   the context element itself; the html context flattens the
      #   document root;
      # - foreign (svg/math) contexts wrap in the namespace root plus
      #   the context element, including SVG and MathML integration
      #   points, and lift breakout nodes that escaped the wrapper.
      #
      # Wrapper elements carry an internal marker attribute so their
      # identity is tracked regardless of parser restructuring.
      module HtmlFragmentParser
        MARKER_ATTR = "data-moxml-fctx"

        TABLE_CHAINS = {
          "table" => %w[table].freeze,
          "tbody" => %w[table tbody].freeze,
          "thead" => %w[table thead].freeze,
          "tfoot" => %w[table tfoot].freeze,
          "tr" => %w[table tbody tr].freeze,
          "td" => %w[table tbody tr td].freeze,
          "th" => %w[table tbody tr th].freeze,
          "caption" => %w[table caption].freeze,
          "colgroup" => %w[table colgroup].freeze,
        }.freeze

        # Contexts whose WHATWG insertion rules behave like "in body"
        # once the context element is off the stack: the fragment
        # algorithm does not push the context element itself, so a
        # body wrapper reproduces the scope checks (no table/select in
        # scope). These contexts also avoid the wrapper element being
        # closed by the fragment's own end tags.
        BODY_WRAPPER_CONTEXTS = %w[
          caption td th tbody thead tfoot select
        ].freeze

        RAW_TEXT_TAGS = %w[
          style xmp iframe noembed noframes script plaintext
        ].freeze
        RCDATA_TAGS = %w[title textarea].freeze
        TABLE_CONTEXT_TAGS = %w[caption col colgroup tbody thead tfoot].freeze
        TABLE_SECTION_TAGS = %w[tbody thead tfoot].freeze

        # Contexts wrapped in the context element itself.
        ELEMENT_WRAPPERS = (
          %w[html head frameset template] + RAW_TEXT_TAGS + RCDATA_TAGS
        ).freeze

        HTML_SCAFFOLDING = %w[html head body].freeze

        # Foreign elements that are HTML integration points: their tag
        # name changes tokenizer/tree-builder behaviour, so the wrapper
        # must use the real context tag. Other foreign contexts get a
        # synthetic tag so content end tags matching the context (for
        # example </path>) do not close the wrapper.
        FOREIGN_INTEGRATION_POINTS = {
          "svg" => %w[desc title foreignobject].freeze,
          "math" => %w[annotation-xml mi mo mn ms mtext].freeze,
        }.freeze
        SYNTHETIC_FOREIGN_CONTEXT = "x-moxml-context"

        TOKEN_RE = /<!--.*?-->|<!\[CDATA\[.*?\]\]>|<![^>]*>|<\/?[A-Za-z][^>]*>|[^<]+/m

        # The native fragment face HtmlFragment wraps: the top-level
        # nodes in tree order plus the HTML-method serialization of
        # their children joined.
        class NativeFragment
          attr_reader :children

          def initialize(children)
            @children = children
          end

          def to_html
            @children.map do |child|
              if child.is_a?(::Leptris::XML::Text)
                child.content
              elsif child.respond_to?(:to_html)
                child.to_html
              else
                child.to_s
              end
            end.join
          end
        end

        # The wrapper plan for one fragment context.
        class Plan
          attr_reader :context, :kind, :chain

          def initialize(context, data = nil)
            @context = context
            @data = data.to_s
            @kind, @chain = select_plan
          end

          def row_group?
            @context.html? && @context.tag == "tbody" &&
              @data.match?(RactorLocal.regexp(/<(?:tr|td|th)(?=[\s>\/])/i))
          end

          def wrapper(data, token)
            opening = @chain.each_with_index.map do |tag, index|
              extra = if @kind == :foreign && @chain.length == 1 && index.zero?
                        ' data-moxml-fctx-root="1"'
                      else
                        ""
                      end
              %(<#{tag} #{MARKER_ATTR}="#{token}-#{index}"#{extra}>)
            end
            prefix = @kind == :foreign ? "<body>" : ""
            "#{prefix}#{opening.join}#{data}"
          end

          private

          def select_plan
            unless @context.html?
              root = @context.svg? ? "svg" : "math"
              chain = if @context.tag.casecmp(root).zero?
                        [root]
                      elsif FOREIGN_INTEGRATION_POINTS.fetch(root, [])
                          .include?(@context.tag.downcase)
                        [root, @context.tag]
                      else
                        [root, SYNTHETIC_FOREIGN_CONTEXT]
                      end
              return [:foreign, chain.freeze]
            end

            tag = @context.tag
            if row_group?
              return [:row_group, ["table", tag].freeze]
            end
            # Script-context fragments tokenize as script data with no
            # appropriate end tag (the context element is not a start
            # tag), so a closing </script> is text. A <plaintext>
            # wrapper consumes to EOF as raw text and reproduces that
            # shape without the wrapper setting the last-start-tag.
            if tag == "script"
              return [:context, ["plaintext"].freeze]
            end

            if tag == "html"
              [:html, ["html"].freeze]
            elsif ELEMENT_WRAPPERS.include?(tag)
              [:context, [tag].freeze]
            elsif TABLE_CHAINS.key?(tag) &&
                !BODY_WRAPPER_CONTEXTS.include?(tag)
              [:table, TABLE_CHAINS.fetch(tag)]
            else
              [:context, ["body"].freeze]
            end
          end
        end

        module_function

        # Parses an HTML fragment under the given context.
        #
        # @param html [String]
        # @param context_tag [String, Symbol] tag name, optionally
        #   prefixed with `svg`/`math` (html5lib format)
        # @param scripting [Boolean] parse noscript as RAWTEXT
        # @return [NativeFragment]
        def parse(html, context_tag, scripting: false)
          context = Moxml::HtmlFragmentContext.parse(
            context_tag, adapter: "Leptris"
          )
          raw_data = html.to_s
          plan = Plan.new(context, raw_data)
          data = filter_fragment_data(context, raw_data, plan)
          token = marker_token(html.to_s)
          prepared = HtmlInput.prepare(
            plan.wrapper(data, token), scripting: scripting
          )
          document = HtmlInput.parse_native(prepared.text, mode: :whatwg)
          HtmlInput.restore_document(document, prepared)
          nodes = extract(plan, document, token)
          NativeFragment.new(HtmlInput.coalesce_nodes(nodes))
        end

        # Context-specific token filtering that reproduces the
        # fragment algorithm's "context element is not on the stack"
        # rule for tokens that would otherwise close or mutate the
        # wrapper element.
        def filter_fragment_data(context, data, plan = nil)
          return data unless context.html?
          return filter_tbody_rows(data) if plan&.kind == :row_group

          case context.tag
          when "colgroup"
            filter_colgroup(data)
          when "table"
            filter_table_context(data)
          when "tr"
            filter_tr_context(data)
          when "frameset"
            filter_frameset_context(data)
          when "select"
            filter_select_context(data)
          else
            data
          end
        end

        def tokens(data)
          data.scan(RactorLocal.regexp(TOKEN_RE))
        end

        def tag_parts(token)
          m = token.match(RactorLocal.regexp(/\A<(\/?)([A-Za-z][A-Za-z0-9:-]*)/))
          return nil unless m && token.end_with?(">")

          [m[1] == "/", m[2].downcase]
        end

        def filter_tbody_rows(data)
          depth = 0
          out = []
          tokens(data).each do |tok|
            closing, name = tag_parts(tok)
            if name == "table"
              if closing
                next if depth.zero?

                depth -= 1
              else
                depth += 1
              end
            elsif !closing &&
                TABLE_CONTEXT_TAGS.include?(name)
              next
            end
            out << tok
          end
          out.join
        end

        def filter_colgroup(data)
          tokens(data).select do |tok|
            next true if tok.start_with?("<!--", "<![CDATA[", "<!")

            if (parts = tag_parts(tok))
              !parts[0] && parts[1] == "col"
            else
              tok.match?(RactorLocal.regexp(/\A[\t\n\f\r ]*\z/))
            end
          end.join
        end

        def filter_table_context(data)
          depth = 0
          out = []
          tokens(data).each do |tok|
            closing, name = tag_parts(tok)
            if name == "table"
              if closing
                if depth.zero?
                  next
                else
                  depth -= 1
                end
              elsif depth.zero?
                next
              else
                depth += 1
              end
            end
            out << tok
          end
          out.join
        end

        def filter_tr_context(data)
          depth = 0
          out = []
          tokens(data).each do |tok|
            closing, name = tag_parts(tok)
            if name == "table"
              if closing
                next if depth.zero?

                depth -= 1
              else
                depth += 1
              end
            end
            out << tok
          end
          out.join
        end

        def filter_frameset_context(data)
          depth = 0
          out = []
          tokens(data).each do |tok|
            closing, name = tag_parts(tok)
            if name == "frameset"
              if closing
                next if depth.zero?

                depth -= 1
              else
                depth += 1
              end
            end
            out << tok
          end
          out.join
        end

        def filter_select_context(data)
          tokens(data).reject do |tok|
            closing, name = tag_parts(tok)
            !closing && name == "input"
          end.join
        end

        def marker_token(data)
          "m#{data.hash.abs.to_s(16)}"
        end

        def extract(plan, document, token)
          case plan.kind
          when :html
            extract_html_root(document, "#{token}-0")
          when :table
            extract_table(plan, document, token)
          when :foreign
            extract_foreign(plan, document, token)
          when :row_group
            extract_row_group(plan, document, token)
          else
            context_element = find_marker(
              document, "#{token}-#{plan.chain.length - 1}"
            )
            context_element ? context_element.children : []
          end
        end

        def extract_row_group(_plan, document, token)
          outer = find_marker(document, "#{token}-0")
          context_element = find_marker(document, "#{token}-1")
          return [] unless outer && context_element

          sections = outer.children.select do |child|
            element_node?(child) && html_element?(child) &&
              TABLE_SECTION_TAGS.include?(child.name.to_s.downcase)
          end
          rows = sections.flat_map(&:children)
          foster_siblings(outer) + rows
        end

        def extract_html_root(document, marker)
          root = find_marker(document, marker)
          return [] unless root

          nodes = []
          document.children.each do |child|
            if same_node?(child, root)
              nodes.concat(root.children)
            else
              nodes << child
            end
          end
          nodes
        end

        def extract_table(plan, document, token)
          outer = find_marker(document, "#{token}-0")
          context_element = find_marker(
            document, "#{token}-#{plan.chain.length - 1}"
          )
          return [] unless outer && context_element

          result = foster_siblings(outer) + context_element.children
          if plan.context.tag == "tr"
            result += lifted_cells(outer, context_element)
          end
          result
        end

        # Nodes the tree builder inserted next to the table wrapper
        # (foster parenting inserts before the table in its parent).
        def foster_siblings(outer)
          parent = outer.parent
          return [] unless parent

          parent.children.reject { |child| same_node?(child, outer) }
        end

        # In the fragment algorithm a row context is not on the stack:
        # cell tokens insert into the fragment root, while the document
        # wrapper nests them in an implied row/table-body. Lift HTML
        # cells outside the context element to the fragment top level.
        def lifted_cells(outer, context_element)
          cells = []
          each_descendant(outer) do |node|
            next unless html_element?(node)
            next unless %w[td th].include?(node.name.to_s.downcase)
            next if descendant_of?(node, context_element)

            cells << node
          end
          prune_nested(cells)
        end

        def extract_foreign(plan, document, token)
          outer = find_marker(document, "#{token}-0")
          return [] unless outer

          children = if plan.chain.length == 1
                       outer.children
                     else
                       context_element = find_marker(document, "#{token}-1")
                       return [] unless context_element

                       replace_in_list(
                         outer.children, context_element,
                         context_element.children
                       )
                     end
          replace_outer(outer, children)
        end

        def replace_in_list(list, target, replacement)
          nodes = []
          list.each do |child|
            if same_node?(child, target)
              nodes.concat(replacement)
            else
              nodes << child
            end
          end
          nodes
        end

        # Replaces the outer namespace wrapper by its children in the
        # document tree, so breakout nodes that escaped the foreign
        # wrapper stay as fragment siblings and the wrapper scaffolding
        # (html/head/body) is dropped.
        def replace_outer(outer, children)
          parent = outer.parent
          nodes = if parent
                    replace_in_list(parent.children, outer, children)
                  else
                    children
                  end
          nodes.reject { |node| html_scaffolding?(node) }
        end

        def html_scaffolding?(node)
          html_element?(node) &&
            HTML_SCAFFOLDING.include?(node.name.to_s.downcase)
        end

        def find_marker(node, marker)
          if element_node?(node) && node[MARKER_ATTR] == marker
            return node
          end
          return nil unless node.is_a?(::Leptris::XML::Element) ||
            node.is_a?(::Leptris::XML::Document)

          node.children.each do |child|
            found = find_marker(child, marker)
            return found if found
          end
          nil
        end

        def each_descendant(node, &block)
          node.children.each do |child|
            next unless element_node?(child)

            yield child
            each_descendant(child, &block)
          end
        end

        def prune_nested(nodes)
          result = []
          nodes.each do |node|
            next if result.any? { |kept| descendant_of?(node, kept) }

            result << node
          end
          result
        end

        def descendant_of?(node, ancestor)
          ancestor.children.each do |child|
            return true if same_node?(child, node)
            return true if descendant_of?(node, child)
          end
          false
        end

        def html_element?(node)
          element_node?(node) &&
            HtmlInput.namespace_uri(node).nil?
        end

        def element_node?(node)
          node.is_a?(::Leptris::XML::Element)
        end

        def same_node?(left, right)
          node_identity(left) == node_identity(right)
        end

        def node_identity(node)
          if node.respond_to?(:c_address)
            node.c_address
          else
            node.object_id
          end
        end
      end
    end
  end
end
