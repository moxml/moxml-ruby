# frozen_string_literal: true

module Moxml
  class NodeSet
    include Enumerable

    attr_reader :context

    # Nokogiri-compatible set difference: nodes in this set absent
    # from the other, identity-compared on natives.
    def -(other)
      excluded = {}.compare_by_identity
      other.native_nodes.each { |n| excluded[n] = true }
      remaining = native_nodes.reject { |n| excluded.key?(n) }
      self.class.new(remaining, @context, @parent_node)
    end

    # Nokogiri-compatible set intersection: nodes present in both
    # sets, identity-compared on natives, in this set's order.
    def &(other)
      included = {}.compare_by_identity
      other.native_nodes.each { |n| included[n] = true }
      common = native_nodes.select { |n| included.key?(n) }
      self.class.new(common, @context, @parent_node)
    end

    # Nokogiri-compatible set union: this set's nodes followed by the
    # other's, duplicates removed by native identity.
    def |(other)
      seen = {}.compare_by_identity
      merged = (native_nodes + other.native_nodes).select do |n|
        next false if seen.key?(n)

        seen[n] = true
      end
      self.class.new(merged, @context, @parent_node)
    end

    # nodes: Array of natives, or an adapter's LazyNodeSet — the
    # native set is held unmaterialized until an operation needs an
    # Array (#+, #<<, #delete, Range slices).
    #
    # wrapped: existing wrappers in the same order as the native nodes.
    # prewrapped: the adapter vouches the entries are already
    # contract-carrying wrappers (the leptris C-mint children face),
    # so the walk path skips the wrapped-buffer allocation and the
    # per-child wrap dispatch.
    # ordered: the producer vouches the entries are already in document
    # order (the adapter's xpath results: the native engine answers in
    # document order — predicate paths included since leptris 1.10.22,
    # engine fix e40826ac, leptris#2512, moxml#866/#856 — and the
    # reference compiler orders every path result). document_order on
    # such a set is the identity — a consumer that normalises defensively
    # (relaton prepends document_order to every Node#xpath result)
    # otherwise pays a whole-document position index rebuild after every
    # tree mutation.
    # identity_rows: the entries are lazy-contract identity rows (the
    # leptris C mint / children_read faces) whose document state is
    # read by reference — no per-row adoption or priming is needed on
    # any traversal, so #each/#to_a serve the rows directly. Pushing a
    # wrapper retires the flag (the set becomes buffer-aware).
    def initialize(nodes, context, parent_node = nil, prewrapped: false,
                   ordered: false, wrapped: nil, identity_rows: false)
      @nodes = nodes.is_a?(Array) ? nodes : nil
      @lazy = @nodes ? nil : nodes
      @context = context
      @wrapped = wrapped
      @parent_node = parent_node
      @prewrapped = prewrapped
      @identity_rows = identity_rows
      @document_ordered = ordered
      # Generation at which every element of @nodes was observed as an
      # in-place adopted Moxml::Node (no shell wrappers, full pass
      # completed without mutation). When equal to
      # @context.children_generation, #each/#to_a/#[] serve @nodes
      # directly without per-element adoption probes; any tree mutation
      # or #<< retires it automatically.
      @adopted_gen = nil
    end

    # The raw native nodes — adapter-internal work only (issue #26).
    # The public surface is wrapper-only: every Enumerable access
    # goes through #each/#[]/#to_a, which wrap.
    def native_nodes
      return @nodes unless @nodes.nil?

      @nodes = @lazy.to_a
    end

    def each(&block)
      return to_enum(:each) unless block

      if @identity_rows && @wrapped.nil?
        (@nodes || @lazy).each(&block)
        return self
      end

      if @prewrapped || identity_prewrapped?
        gen = @context.children_generation
        if @nodes && @adopted_gen == gen
          @nodes.each(&block)
          return self
        end
        rows = @nodes || @lazy
        if @parent_node.nil? && identity_rows?(rows)
          # Born-primed identity rows: @context/@adapter are set in C
          # and @native is self, so adoption is a no-op — yield the
          # rows directly (#808). Promote the deferred bulk mint once
          # so repeat iterations skip the lazy holder.
          if @lazy && !@prewrapped
            rows = @nodes = rows.to_a
            @lazy = nil
          end
          rows.each(&block)
          return self
        end
        parent_stamp = hoisted_parent_stamp
        adapter = Moxml::Node.adapter(@context)
        len = @nodes&.length
        all_direct = !@nodes.nil?
        rows.each do |node|
          adopted = adopt_prewrapped(node, adapter, parent_stamp)
          all_direct = false unless adopted.equal?(node)
          yield adopted
        end
        if all_direct && @nodes.length == len && @context.children_generation == gen
          @adopted_gen = gen
        end
        return self
      end

      wrapped = wrapped_buffer
      index = 0
      (@nodes || @lazy).each do |node|
        wrapper = wrapped[index]
        unless wrapper
          wrapper = wrap_with_parent(node)
          wrapped[index] = wrapper
        end
        yield wrapper
        index += 1
      end
      self
    end

    # Ruby contract preserved for the C fast-path `each` installed by
    # the leptris adapter (leptris-ruby#808): every non-fast shape
    # forwards here with the caller's block intact.
    alias_method :__each_ruby, :each

    def [](index)
      case index
      when Integer
        actual = index.negative? ? native_size + index : index
        return nil unless actual >= 0 && actual < native_size

        if @identity_rows && @wrapped.nil?
          return (@nodes || @lazy)[actual]
        end

        if @prewrapped || identity_prewrapped?
          node = (@nodes || @lazy)[actual]
          if @nodes && @adopted_gen == @context.children_generation
            return node
          end

          return node if @parent_node.nil? && identity_rows?(@nodes || @lazy)

          return adopt_prewrapped(node)
        end

        wrapped_buffer[actual] ||= wrap_with_parent((@nodes || @lazy)[actual])
      when Range
        self.class.new(native_nodes[index], @context)
      when String
        # Nokogiri parity for the attributes surface (#582 bug 2):
        # lookup by qualified name first, then by local name, so
        # `node.attributes["xmi:idref"]` finds its attribute instead
        # of tripping the Integer-only index.
        find do |n|
          n.name == index ||
            (n.is_a?(Moxml::Attribute) && n.qualified_name == index)
        end
      end
    end

    # Array parity: the attributes surface used to be a bare Array,
    # and consumers (c14n's path keys) call #index on it (#582).
    def index(...)
      to_a.index(...)
    end

    def first(n = nil)
      if n.nil?
        native_size.zero? ? nil : self[0]
      else
        n.times.filter_map { |i| self[i] }
      end
    end

    def last
      native_size.zero? ? nil : self[native_size - 1]
    end

    def empty?
      native_size.zero?
    end

    def size
      native_size
    end
    alias length size

    # Nokogiri-compatible: serialize the set's members in order.
    def to_xml(options = {})
      map { |n| n.to_xml(options) }.join
    end

    # Nokogiri-compatible: string interpolation of a NodeSet
    # serializes it ("#{nodes}" in cleanup code), not Object#to_s.
    def to_s
      to_xml
    end

    # Nokogiri NodeSet query helpers (#713): the expression is
    # evaluated over every node in the set and the results are merged
    # in set order.
    def xpath(expression, namespaces = {})
      merged = NodeSet.new([], @context)
      each do |node|
        found = node.xpath(expression, namespaces)
        unless found.is_a?(NodeSet)
          raise ArgumentError,
                "NodeSet#xpath expects a node-set expression, got #{found.class}"
        end

        found.each { |child| merged << child }
      end
      merged
    end
    alias search xpath

    def at(expression, namespaces = nil)
      return self[expression] if namespaces.nil? && expression.is_a?(Numeric)

      xpath(expression, namespaces || {}).first
    end

    def css(*selectors)
      merged = NodeSet.new([], @context)
      each do |node|
        node.css(*selectors).each { |child| merged << child }
      end
      merged
    end

    def at_css(*selectors)
      css(*selectors).first
    end

    # Every node's children, concatenated in set order.
    def children
      merged = NodeSet.new([], @context)
      each do |node|
        node.children.each { |child| merged << child }
      end
      merged
    end

    def document
      first&.document
    end

    def reverse
      reversed = NodeSet.new([], @context, @parent_node)
      to_a.reverse_each { |node| reversed << node }
      reversed
    end

    # Keep each wrapper paired with its original native. An adopted
    # wrapper can be its own #native even when the set holds a binding
    # node, and re-wrapping would lose attribute and namespace owners.
    def document_order
      return self if @document_ordered || memoized_children_set? ||
        native_nodes.size < 2

      if @identity_rows && @wrapped.nil?
        rows = @nodes || @lazy
        wrappers = rows.to_a
        indices = Moxml::XPath::Ordering.document_order_indices(wrappers)
        return self.class.new(
          indices.map { |i| rows[i] }, @context, @parent_node,
          prewrapped: true, ordered: true, identity_rows: true
        )
      end

      wrappers = to_a
      indices = Moxml::XPath::Ordering.document_order_indices(wrappers)
      self.class.new(indices.map { |i| @nodes[i] }, @context, @parent_node,
                     wrapped: indices.map { |i| wrappers[i] }, ordered: true)
    end

    # Marks a set known to be in document order (reference-engine path
    # results and adapter arrays) so #document_order is the identity and
    # never triggers a whole-document position-index rebuild after a
    # mutation (moxml-ruby#970).
    def mark_document_ordered!
      @document_ordered = true
      self
    end

    # Nokogiri-compatible: Array#flatten and multiple-assignment
    # treat a NodeSet as its wrapped-element array via to_ary.
    def to_ary
      to_a
    end

    def to_a
      if @identity_rows && @wrapped.nil?
        return (@nodes || @lazy).to_a.dup
      end

      if @prewrapped || identity_prewrapped?
        gen = @context.children_generation
        return @nodes.dup if @nodes && @adopted_gen == gen

        rows = @nodes || @lazy
        if @parent_node.nil? && identity_rows?(rows)
          if @lazy && !@prewrapped
            rows = @nodes = rows.to_a
            @lazy = nil
          end
          return rows.to_a.dup
        end

        parent_stamp = hoisted_parent_stamp
        adapter = Moxml::Node.adapter(@context)
        len = @nodes&.length
        all_direct = !@nodes.nil?
        result = Array.new(native_size)
        i = 0
        rows.each do |node|
          adopted = adopt_prewrapped(node, adapter, parent_stamp)
          all_direct = false unless adopted.equal?(node)
          result[i] = adopted
          i += 1
        end
        if all_direct && @nodes.length == len && @context.children_generation == gen
          @adopted_gen = gen
        end
        return result
      end

      i = 0
      wrapped = wrapped_buffer
      (@nodes || @lazy).each do |node|
        wrapped[i] ||= wrap_with_parent(node)
        i += 1
      end
      wrapped.compact
    end

    def +(other)
      self.class.new(native_nodes + other.native_nodes, @context, @parent_node)
    end

    def <<(node)
      native_node = node.is_a?(Node) ? node.native : node
      detach_produced_nodes!
      # Materialize the buffer first so it allocates at the pre-append
      # size and stays in lockstep with the natives.
      # A pushed wrapper is kept: stripping it to the native and
      # re-wrapping on iteration loses wrapper state — an attribute
      # step's results carry their owner wiring (@parent_node), and
      # the fresh wrap answers nil for it, so a following parent step
      # (`./@id/..`) lost the owner element (#474).
      wrapped_buffer << (node.is_a?(Node) ? node : nil)
      native_nodes << native_node
      @prewrapped = false
      @identity_rows = false
      @adopted_gen = nil
      @document_ordered = false
      self
    end
    alias push <<

    # Deduplicate nodes based on native object identity
    # This is crucial for XPath operations like descendant-or-self
    # which may yield the same native node multiple times. The first
    # wrapper survives: a fresh wrap of the native would drop the
    # wrapper-side state (an attribute's or namespace node's owner).
    # A namespace node's identity is its native PLUS its owner —
    # adapters share one native per declaration while the data model
    # gives each element its own node.
    def uniq_by_native
      if @identity_rows && @wrapped.nil?
        seen = {}.compare_by_identity
        unique = (@nodes || @lazy).select do |row|
          next false if seen.key?(row)

          seen[row] = true
          true
        end
        return self.class.new(
          unique, @context, @parent_node,
          prewrapped: true, ordered: @document_ordered, identity_rows: true
        )
      end

      # A set that carries no wrapper state (never wrapped, not a
      # prewrapped C-mint face) holds bare natives under one parent:
      # a namespace native adopted at wrap time always takes that
      # same owner, so native identity is node identity and the
      # dedup needs no wrappers — count() over a wide result stays
      # wrap-free.
      unless @wrapped || @prewrapped
        seen = {}.compare_by_identity
        unique = native_nodes.select do |native|
          next false if seen.key?(native)

          seen[native] = true
          true
        end
        return self.class.new(unique, @context, @parent_node)
      end

      seen = {}.compare_by_identity
      unique = to_a.select do |wrapper|
        native = wrapper.native
        if wrapper.is_a?(Moxml::Namespace)
          owners = (seen[native] ||= {}.compare_by_identity)
          owner = wrapper.parent&.native
          next false if owners.key?(owner)

          owners[owner] = true
        else
          next false if seen.key?(native)

          seen[native] = true
        end
        true
      end
      self.class.new([], @context, @parent_node).tap do |set|
        unique.each { |wrapper| set << wrapper }
      end
    end

    def ==(other)
      self.class == other.class &&
        length == other.length &&
        native_nodes.each_with_index.all? do |_node, index|
          self[index] == other[index]
        end
    end

    def text
      map(&:text).join
    end

    def remove
      each(&:remove)
      self
    end

    # Delete a node from the set
    # Accepts both wrapped Moxml nodes and native nodes
    def delete(node)
      detach_produced_nodes!
      native_node = node.is_a?(Node) ? node.native : node
      idx = native_nodes.index(native_node)
      if idx
        native_nodes.delete_at(idx)
        wrapped_buffer.delete_at(idx) if @wrapped
      else
        native_nodes.delete(native_node)
      end
      self
    end

    # Lazy identity-row set (leptris structural-perf): the C mint and
    # children_read faces hand out lazy-contract identity rows whose
    # document state is read by reference, so the set carries only
    # the row array, context and traversal parent — no wrapper
    # buffer, adoption clock or ordering flag — and every traversal
    # serves the rows directly. Mutation (push/delete) materializes
    # the generic NodeSet state on first use.
    class IdentityRowSet < NodeSet
      # The producer vouches document order (children_read and
      # element_children answer in tree order).
      def initialize(nodes, context, parent_node = nil) # rubocop:disable Lint/MissingSuper
        @nodes = nodes
        @context = context
        @parent_node = parent_node
        @fast = true
        @document_ordered = true
      end

      def each(&block)
        return super unless @fast
        return to_enum(:each) unless block

        @nodes.each(&block)
        self
      end

      def to_a
        @fast ? @nodes.dup : super
      end

      def [](index)
        if @fast && index.is_a?(Integer)
          actual = index.negative? ? @nodes.size + index : index
          return nil unless actual >= 0 && actual < @nodes.size

          return @nodes[actual]
        end

        super
      end

      def document_order
        return self if @document_ordered

        rows = to_a
        indices = Moxml::XPath::Ordering.document_order_indices(rows)
        NodeSet.new(indices.map { |i| @nodes[i] }, @context, @parent_node,
                    wrapped: indices.map { |i| rows[i] })
      end

      def uniq_by_native
        return super unless @fast

        seen = {}.compare_by_identity
        unique = @nodes.select do |row|
          next false if seen.key?(row)

          seen[row] = true
          true
        end
        self.class.new(unique, @context, @parent_node)
      end

      # Set algebra can mix rows from several producers: answer a
      # plain NodeSet (the generic wrap path).
      def -(other)
        excluded = {}.compare_by_identity
        other.native_nodes.each { |n| excluded[n] = true }
        remaining = native_nodes.reject { |n| excluded.key?(n) }
        NodeSet.new(remaining, @context, @parent_node)
      end

      def &(other)
        included = {}.compare_by_identity
        other.native_nodes.each { |n| included[n] = true }
        common = native_nodes.select { |n| included.key?(n) }
        NodeSet.new(common, @context, @parent_node)
      end

      def |(other)
        seen = {}.compare_by_identity
        merged = (native_nodes + other.native_nodes).select do |n|
          next false if seen.key?(n)

          seen[n] = true
        end
        NodeSet.new(merged, @context, @parent_node)
      end

      def +(other)
        NodeSet.new(native_nodes + other.native_nodes, @context, @parent_node)
      end

      def <<(node)
        # The C faces hand out their cached child arrays: copy before
        # a NodeSet mutation touches it.
        nodes = @nodes.dup
        @nodes = nodes
        @fast = false
        super
      end

      def delete(node)
        # Copy-on-write: the engine owns the produced array.
        @nodes = @nodes.dup
        super
      end
    end

    private

    # A prewrapped set can hand out an engine-owned row array (the C
    # hot children face builds its NodeSet over the binding's cached
    # child list) and the parent's children memo can be that very set.
    # Mutating it copies the rows and retires the parent's memo, so
    # the engine's cache and later #children reads stay untouched.
    def detach_produced_nodes!
      return unless @prewrapped

      @nodes = @nodes.dup unless @nodes.nil?
      parent = @parent_node
      return unless parent && parent.children_memo.equal?(self)

      parent.children_memo_clear
    end

    # The parent's live children memo is the binding's own ordered
    # children set (leptris C hot children): document_order is the
    # identity.
    def memoized_children_set?
      @prewrapped && @parent_node &&
        @parent_node.children_memo.equal?(self)
    end

    # Allocated on first wrapped access — .size/.empty? consumers of
    # large result sets never pay for the slot array.
    def wrapped_buffer
      return @wrapped unless @wrapped.nil?

      @wrapped = Array.new(native_size)
    end

    def native_size
      @nodes ? @nodes.size : @lazy.length
    end

    # The born-primed row fast path (leptris-ruby#808): a result set
    # whose rows carry the BulkIdentityRows certificate (the leptris
    # bulk XPath mint's all-identity result) needs no per-row wrap:
    # each row is already a contract-carrying Moxml::Node, so the
    # prewrapped adoption path serves it. Only the never-wrapped
    # state qualifies — a set with a wrapper buffer (a pushed wrapper
    # via #<<, a wrapped: reorder) keeps the buffer-aware path.
    def identity_prewrapped?
      return false unless @wrapped.nil?

      identity_rows?(@nodes || @lazy)
    end

    def identity_rows?(rows)
      rows.respond_to?(:bulk_identity_rows?) && rows.bulk_identity_rows?
    end

    def wrap_with_parent(native_node)
      wrapped = Moxml::Node.wrap(native_node, @context)
      if @parent_node && wrapped
        wrapped.parent_node = @parent_node
      end
      wrapped
    end

    # The prewrapped entry path: prime a not-yet-primed C-minted
    # wrapper in place (one ivar check), attach the traversal parent,
    # and hand the document's marker verdict down the tree.
    #
    # Both attachments are first-touch-only: a children-memo hit
    # implies the generation has not advanced since the set was
    # primed, so a row whose parent backlink already matches carries
    # a current verdict too — re-writing the backlink and re-copying
    # the stamp per visit was two ivar writes per node per walk
    # (the warm-walk profile's dominant frames). A generation
    # advance drops the memo, and the re-primed rows adopt fresh.
    # The parent's resolved document-state stamp, hoisted out of the
    # per-child adoption loop: every child of a prewrapped set shares
    # the same parent document, so the parent's stamp is resolved
    # once per traversal instead of once per node (leptris-ruby#808).
    # nil when there is no parent or the parent is a plain wrapper
    # (no leptris Identity stamp protocol): the child then resolves
    # its own state.
    def hoisted_parent_stamp
      parent = @parent_node
      return nil unless parent

      parent.respond_to?(:doc_state_stamp) ? parent.doc_state_stamp : nil
    end

    def adopt_prewrapped(node, adapter = nil, parent_stamp = nil)
      unless node.is_a?(Moxml::Node)
        node = Moxml::Node.wrap(node, @context)
      end
      unless node.primed?
        adapter ||= Moxml::Node.adapter(@context)
        node.prime_contract(node, @context, adapter)
      end
      if @parent_node && !node.parent_node.equal?(@parent_node)
        node.parent_node = @parent_node
        node.inherit_document_state(@parent_node, parent_stamp)
      end
      node
    end
  end
end
