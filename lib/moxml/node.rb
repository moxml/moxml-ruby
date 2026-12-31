# frozen_string_literal: true

module Moxml
  # Instance behavior for Moxml::Node, extracted so the leptris
  # adapter can extend natives with it in place (issue #230); the
  # class remains the consumer-facing contract and the wrap factory.
  module NodeBehavior
    include XmlUtils
    include Enumerable

    TYPES = %i[
      element text cdata comment processing_instruction document
      declaration doctype namespace attribute unknown entity_reference
    ].freeze

    RESERVED_NAMESPACE_PREFIXES = %w[xml xmlns].freeze

    # Shared default namespace map: a fresh `{}` default argument
    # allocated a Hash on every xpath/at_xpath call on the query hot
    # path. Callers never mutate it (adapters normalize copies when
    # needed).
    EMPTY_NAMESPACES = {}.freeze

    # Readers as methods (not attr_reader): the leptris Identity
    # wrapper classes store the contract state in embedded native
    # slots (leptris-ruby#808) and override these readers, so the
    # shared behavior below reaches the slot through the method.
    def native
      @native
    end

    # Writer paired with #native: the leptris Identity classes override
    # it with the embedded native slot (leptris-ruby#808).
    def native=(new_native)
      @native = new_native
    end

    def context
      @context
    end

    # True once the contract state is primed (the leptris Identity
    # classes override this with their embedded-slot check).
    def primed?
      instance_variable_defined?(:@context)
    end

    # adapter/node_type are primed by Node.wrap, which resolves both
    # before choosing the wrapper class — a fresh wrapper would
    # otherwise pay the context hop and the type probe again on its
    # first access.
    def initialize(native, context, adapter = nil, node_type = nil)
      prime_contract(native, context, adapter, node_type)
    end

    # True for a wrapper whose native IS the wrapper itself (the
    # leptris C-mint identity classes). Such a wrapper is a canonical
    # contract node even before its @context/@native ivars are written
    # — the identity classes derive those lazily — so NodeSet can hand
    # the row out without a priming pass. Plain shells and value
    # wrappers answer false.
    def identity_native?
      false
    end

    # Update native reference after identity-changing operations
    # (e.g., LibXML doc.root= creates a new Ruby wrapper)
    # Contract priming shared by the constructor and the extend-in-place
    # mint (#230): an extended native IS its own @native.
    def prime_contract(native, context, adapter = nil, node_type = nil)
      @context = context
      @native = native
      # @parent_node and @node_type_cached stay UNSET when empty —
      # every reader is nil-tolerant, and a nil write materializes the
      # ivar (object-shape transition) on every created node.
      @adapter = adapter unless adapter.nil?
      @node_type_cached = node_type unless node_type.nil?
      self
    end

    # Document-derived wrapper state (the entity-marker verdict) flows
    # parent -> child during prewrapped traversal; adapters that keep
    # no per-wrapper document state carry nothing. The optional stamp
    # is the parent's resolved state, hoisted by the traversal so a
    # child does not re-resolve it per node.
    def inherit_document_state(_parent, _stamp = nil); end

    # The stamp a prewrapped child copies from its parent during
    # adoption. Adapters that cache the verdict on their own nodes
    # answer from that cache; a plain wrapper can also be a parent
    # (elements/children pass self as the set's parent) and derives
    # the same stamp from the adapter generation and verdict.
    def doc_entity_stamp
      (adapter.serialize_generation << 1) | (entity_bearing? ? 1 : 0)
    end

    def refresh_native!(new_native)
      unless new_native.equal?(native)
        # Cache-stable binding nodes carry the wrapper in an ivar
        # (see Node.wrap_with) — re-point it there; other natives
        # ride the context map.
        old = native
        if old.instance_variable_defined?(:@moxml_wrapper)
          old.instance_variable_set(:@moxml_wrapper, nil)
        else
          context.unregister_wrapper(old)
        end
        self.native = new_native
        if new_native.instance_variable_defined?(:@c_address)
          new_native.instance_variable_set(:@moxml_wrapper, self)
        else
          context.register_wrapper(new_native, self)
        end
        clear_native_memo!
      end
      self
    end

    # Wrapper-local memos derived from the native (name, attribute
    # reads) die with the native they were computed from. Guarded
    # writes: a nil write on an unset ivar materializes the table
    # (an allocation on embedded-slot wrappers that carry no ivars).
    def clear_native_memo!
      @name = nil unless @name.nil?
      @attribute_cache = nil unless @attribute_cache.nil?
      @entity_bearing_gen = nil if defined?(@entity_bearing_gen)
      @entity_bearing = nil if defined?(@entity_bearing)
      @parent = nil if defined?(@parent)
      @parent_gen = nil if defined?(@parent_gen)
      @next_sibling = nil if defined?(@next_sibling)
      @next_sibling_gen = nil if defined?(@next_sibling_gen)
      @previous_sibling = nil if defined?(@previous_sibling)
      @previous_sibling_gen = nil if defined?(@previous_sibling_gen)
      @text = nil if defined?(@text)
      @text_gen = nil if defined?(@text_gen)
    end

    def document
      Moxml::Node.wrap(adapter.document(native), context)
    end

    def parent
      # Generation-checked memo, like children: parentage changes only
      # through attach/remove/replace, and all of those bump the
      # context clock (Document#add_child / #root= included). The memo
      # is nil-inclusive — a detached node's nil must not re-walk per
      # read, and an attach retires it through the same clock.
      gen = context.children_generation
      if @parent_gen != gen
        @parent_gen = gen
        parent_native = adapter.parent(native)
        @parent = parent_native && Moxml::Node.wrap(parent_native, context)
      end
      @parent
    end

    # Children-memo accessors: plain wrappers keep the memo in ivars;
    # the leptris Identity classes override these with embedded native
    # slots so the cold walk allocates no ivar table (leptris-ruby#808).
    def children_memo
      @children
    end

    def children_memo=(value)
      @children = value
    end

    def children_memo_clear
      @children = nil unless @children.nil?
    end

    def children_gen
      @children_gen
    end

    def children_gen=(value)
      @children_gen = value
    end

    # The generic adapter-crossing children resolution: every wrapper
    # kind (and the entity-bearing / non-Identity fallback of the
    # leptris hot children face, leptris-ruby#808) reaches it.
    def __generic_children
      # Generation-checked memo: mutations bump the context counter, so
      # this self-invalidates even when the same logical node is served
      # by multiple wrapper representations (native vs binding duality).
      gen = context.children_generation
      if children_gen != gen
        children_memo_clear
        self.children_gen = gen
      end
      memo = children_memo
      return memo if memo

      # The wrapper's entity memo picks the adapter read: the plain
      # one-positional-argument #children for marker-free nodes, or
      # the companion #children_with_entity_bearing for marker-bearing
      # ones. Both adapter entry points take exactly one positional
      # argument, so downstream one-argument #children overrides
      # keep working whatever the entity state (issue #218,
      # metanorma/metanorma#1828).
      natives = if entity_bearing?
                  adapter.children_with_entity_bearing(native)
                else
                  adapter.children(native)
                end
      natives = natives.map { adapter.patch_node(_1, native) } if adapter.patches_children?
      self.children_memo = NodeSet.new(natives, context, self)
    end

    alias_method :children, :__generic_children

    def next_sibling
      # Same clock as parent: sibling links are the parent's child
      # list, so the children generation is exactly their invalidator.
      gen = context.children_generation
      if @next_sibling_gen != gen
        @next_sibling_gen = gen
        sibling_native = adapter.next_sibling(native)
        @next_sibling = sibling_native && Moxml::Node.wrap(sibling_native, context)
      end
      @next_sibling
    end

    def previous_sibling
      gen = context.children_generation
      if @previous_sibling_gen != gen
        @previous_sibling_gen = gen
        sibling_native = adapter.previous_sibling(native)
        @previous_sibling = sibling_native && Moxml::Node.wrap(sibling_native, context)
      end
      @previous_sibling
    end

    # Nokogiri-compatible reader spellings.
    alias next next_sibling
    alias previous previous_sibling

    # Nokogiri-compatible: nearest sibling elements, skipping text and
    # comment nodes.
    def next_element
      s = next_sibling
      s = s.next_sibling while s && !s.is_a?(Moxml::Element)
      s
    end

    def previous_element
      s = previous_sibling
      s = s.previous_sibling while s && !s.is_a?(Moxml::Element)
      s
    end

    # Nokogiri-compatible append sugar: node << appends. Strings
    # parse as fragments (markup, not literal text).
    def <<(node)
      add_child(node)
      self
    end

    # Nokogiri-compatible: reparent — node.parent = new_parent moves
    # this node (removing it from its current tree) under the target.
    def parent=(new_parent)
      remove
      new_parent.add_child(self)
    end

    # Insert ahead of the current first child (nokogiri-monkeypatch
    # convention used across metanorma). Strings parse as fragments
    # (the sibling_operand convention).
    def add_first_child(node)
      if first_child
        first_child.add_previous_sibling(node)
      else
        add_child(node)
      end
      self
    end

    # Nokogiri-compatible: insert ahead of the current first child and
    # return the inserted node (NodeSet for String/NodeSet operands,
    # matching #add_child's markup convention).
    def prepend_child(node)
      operands = case node
                 when String then parse_markup_fragment(node)
                 when NodeSet then node.to_a
                 else [node]
                 end
      first = first_child
      operands.each do |child|
        first ? first.add_previous_sibling(child) : attach_child(child)
      end
      return node unless node.is_a?(String) || node.is_a?(NodeSet)

      NodeSet.new(operands.map(&:native), context)
    end

    def add_child(node)
      # Nokogiri semantics: a String operand is MARKUP, parsed and
      # appended (cleanup code inserts "<bibliography/>" style
      # strings); the adapter path would mint a literal text node.
      # Metanorma's Nokogiri returns the new children as a NodeSet
      # for markup (misc.add_child("<UnitsML/>").first idiom), self
      # for nodes.
      if node.is_a?(String)
        nodes = parse_markup_fragment(node)
        nodes.each { |child| attach_child(child) }
        return NodeSet.new(nodes.map(&:native), context)
      end
      # Nokogiri semantics: appending a NodeSet appends each node
      return add_child_nodeset(node) if node.is_a?(NodeSet)

      attach_child(node)
      self
    end

    def add_previous_sibling(node)
      # String operands insert every fragment root; returns the new
      # nodes as a NodeSet (metanorma idiom: sect.add_next_sibling(
      # "<bibliography/>").first).
      if node.is_a?(String)
        nodes = parse_markup_fragment(node)
        nodes.each { |n| attach_previous_sibling(n) }
        return NodeSet.new(nodes.map(&:native), context)
      end
      return insert_nodeset(node) { |n| attach_previous_sibling(n) } if node.is_a?(NodeSet)

      attach_previous_sibling(node)
      self
    end

    # Nokogiri-compatible assignment forms: node.next = / node.previous =.
    # String operands are parsed as XML fragments, like Nokogiri.
    def next=(node)
      add_next_sibling(node)
    end

    def previous=(node)
      add_previous_sibling(node)
    end

    def add_next_sibling(node)
      if node.is_a?(String)
        nodes = parse_markup_fragment(node)
        anchor = self
        nodes.each do |n|
          attach_next_sibling_to(anchor, n)
          anchor = n
        end
        return NodeSet.new(nodes.map(&:native), context)
      end
      if node.is_a?(NodeSet)
        anchor = self
        nodes = node.to_a.map { |n| adopt(n) }
        nodes.each do |n|
          attach_next_sibling_to(anchor, n)
          anchor = n
        end
        return NodeSet.new(nodes.map(&:native), context)
      end

      attach_next_sibling_to(self, node)
      self
    end

    # Parse +markup+ as an XML fragment in this node's namespace
    # context, matching Nokogiri's in-context fragment parse:
    # unprefixed elements inherit the in-scope default namespace and
    # prefixed elements resolve against the in-scope declarations.
    def parse_markup_fragment(markup)
      declarations = in_scope_namespace_declarations
      # Parsed into this node's own document where there is one: the
      # fragment is born in the host's pool, so attaching it is a
      # same-document move instead of a cross-document adoption that
      # retains the source document for the host's life.
      host = adapter.document(native)
      return context.parse_fragment(markup, host: host).to_a if declarations.empty?

      wrapper = context.parse_fragment(
        "<__moxml_fragment_context__ #{declarations}>#{markup}" \
        "</__moxml_fragment_context__>",
        host: host,
      ).first
      return [] unless wrapper

      wrapper.children.to_a
    end

    def in_scope_namespace_declarations
      namespaces.filter_map do |ns|
        prefix = ns.prefix.to_s
        href = ns.href.to_s
        next if RESERVED_NAMESPACE_PREFIXES.include?(prefix)
        next if prefix.empty? && href.empty?

        name = prefix.empty? ? "xmlns" : "xmlns:#{prefix}"
        %(#{name}="#{escape_namespace_uri(href)}")
      end.join(" ")
    end

    def escape_namespace_uri(uri)
      uri.gsub("&", "&amp;").gsub('"', "&quot;").gsub("<", "&lt;")
    end
    private :in_scope_namespace_declarations, :escape_namespace_uri

    def attach_child(node)
      context.bump_children_generation
      # Inlined prepare_node: the per-attach dispatch frame measured
      # ~4.4% on the builder hot path (deletion experiment). Same
      # contract — String operands mint literal text nodes, foreign
      # types raise.
      node = case node
             when Node then node
             when String
               Moxml::Node.wrap(adapter.create_text(node, owner_doc: text_owner_document),
                                context)
             else
               raise Moxml::DocumentStructureError.new(
                 "Invalid node type: #{node.class}. Expected String or Moxml::Node",
                 operation: "attach_child",
                 state: "node_type: #{node.class}",
               )
             end
      oc = node.context
      if !oc.nil? && !oc.equal?(context)
        oc.bump_children_generation
        context.mark_namespaces_active! if oc.namespace_scopes_active?
      end
      adopt_moved_marker_keys(node)
      a = adapter
      inserted = a.add_child(native, node.native)
      if a.add_child_returns_native? && inserted &&
          !inserted.equal?(node.native)
        node.refresh_native!(inserted)
      end
      # Refresh native in case adapter changed identity (e.g., LibXML
      # doc.root=); stable-identity adapters skip the round trip.
      unless a.native_identity_stable?
        refreshed = adapter.actual_native(node.native, native)
        node.refresh_native!(refreshed) if refreshed && refreshed != node.native
      end
      # The wrapper-side parent link rides the adapter's capability
      # gate: adapters whose natives cannot resolve a parent through
      # the adapter layer need it for remove/replace to find the tree;
      # identity-stable adapters skip the write, which otherwise
      # materializes a fourth ivar on every attached node
      # (object-shape transition per attach).
      # Wrappers that need the link anyway get it where they are
      # minted with one — NodeSet#each re-points them.
      node.parent_node = self if a.attach_sets_parent_link?
      # The adopted subtree's in-scope namespaces changed
      node.invalidate_namespace_cache!
      invalidate_children_cache!
      self
    end

    def attach_previous_sibling(node)
      context.bump_children_generation
      node = prepare_node(node)
      absorb_namespace_activity(node)
      inserted = adapter.add_previous_sibling(native, node.native)
      refresh_inserted_native(node, inserted)
      # Invalidate the parent's memoized children list. The wrapper-side
      # @parent_node link is only set when this node was yielded through a
      # parent-aware NodeSet; nodes obtained via at()/xpath() carry no such
      # link, so resolve the parent wrapper from the adapter instead.
      parent&.invalidate_children_cache!
      invalidate_parent_children_cache!
      self
    end

    def attach_next_sibling_to(anchor, node)
      context.bump_children_generation
      node = prepare_node(node)
      absorb_namespace_activity(node)
      inserted = adapter.add_next_sibling(anchor.native, node.native)
      refresh_inserted_native(node, inserted)
      anchor.parent&.invalidate_children_cache!
      anchor.invalidate_parent_children_cache!
      self
    end

    # A node adopted from ANOTHER context can carry namespaces this
    # context's own faces (parse, xmlns writes) never saw; import the
    # source context's activity flag so the gated scope-generation
    # bump stays armed here too.
    def absorb_namespace_activity(node)
      oc = node.context
      return if oc.nil? || oc.equal?(context)

      oc.bump_children_generation
      context.mark_namespaces_active! if oc.namespace_scopes_active?
    end

    def refresh_inserted_native(node, inserted)
      return unless adapter.add_sibling_returns_inserted?
      return if inserted.nil? || inserted.equal?(node.native)

      node.refresh_native!(inserted)
    end

    def remove
      # Nokogiri parity: unlinking an already-detached node is a
      # no-op returning self. Re-attach idioms like
      # `t << n.replace(x).remove` (standoc term cleanup) detach with
      # #replace and rely on this; leptris would raise "Not found".
      # The wrapper-side @parent_node link decides when present
      # (add_child sets it); the adapter resolution covers
      # link-less wrappers (at()-resolved nodes), whose parents are
      # canonical since #313.
      return self if parent_node.nil? && parent.nil?

      context.bump_children_generation
      invalidate_parent_children_cache!
      adapter.remove(native)
      # The wrapper-side parent link dies with the attach — leaving it
      # stale makes a later #remove's guard trust a parent that no
      # longer exists and push an already-detached node into the
      # engine (leptris: "Not found").
      self.parent_node = nil
      @parent = nil if defined?(@parent)
      @next_sibling = nil if defined?(@next_sibling)
      @previous_sibling = nil if defined?(@previous_sibling)
      invalidate_children_cache!
      # The detached subtree left its declaring ancestors behind
      invalidate_namespace_cache!
      self
    end

    alias_method :unlink, :remove

    # Namespace-scope caches live on Element; the base no-op lets tree
    # mutations invalidate uniformly without type checks.
    def invalidate_namespace_cache!; end

    # Nokogiri semantics (#716, #719): a String operand is parsed as
    # markup and the resulting nodes replace the receiver, returned as
    # a NodeSet; a NodeSet operand replaces with its nodes in order
    # (returned as a NodeSet); a Node operand is replaced in place and
    # the replacement node is returned.
    def replace(node)
      context.bump_children_generation
      if node.is_a?(String) || node.is_a?(NodeSet)
        nodes = node.is_a?(String) ? parse_markup_fragment(node) : node.to_a
        inserted = []
        nodes.each do |n|
          add_previous_sibling(adopt(n))
          live = previous_sibling
          inserted << live if live
        end
        remove
        return NodeSet.new(inserted.map(&:native), context)
      end
      node = prepare_node(node)
      absorb_namespace_activity(node)
      invalidate_parent_children_cache!
      adapter.replace(native, node.native)
      # Self is detached by the replace — drop the stale parent link
      # (see #remove).
      self.parent_node = nil
      @parent = nil if defined?(@parent)
      @next_sibling = nil if defined?(@next_sibling)
      @previous_sibling = nil if defined?(@previous_sibling)
      invalidate_children_cache!
      node
    end

    # Nokogiri parity (#732): swap is replace returning the receiver.
    def swap(node)
      replace(node)
      self
    end

    # Nokogiri parity (#720): wrap the receiver in +markup+ (or a
    # Node) — the first parsed node takes the receiver's place and
    # adopts it as its last child. Returns the receiver.
    def wrap(markup)
      new_parent = case markup
                   when String
                     parse_markup_fragment(markup).first ||
                       raise(ArgumentError,
                             "Failed to parse #{markup.inspect}")
                   when Moxml::Node
                     markup.dup
                   else
                     raise ArgumentError,
                           "Requires a String or Node argument, and cannot accept a #{markup.class}"
                   end
      new_parent = adopt(new_parent)
      if parent
        add_next_sibling(new_parent)
        new_parent = next_sibling || new_parent
      end
      new_parent.add_child(self)
      self
    end

    def to_xml(options = {})
      # Element-level indentation is a declared capability: engines
      # that ignore it must not answer unindented output silently
      # (D-09). indent: 0 and the no-option path stay common.
      indent = options[:indent]
      if !is_a?(Document) && indent.is_a?(Integer) && indent.positive? &&
          !adapter.element_indent_supported?
        raise Moxml::AdapterError.new(
          "element-level indentation is not supported by the " \
          "#{adapter.name.split('::').last} adapter; serialize the " \
          "document or use indent: 0",
          adapter: adapter.name,
          operation: "serialize",
        )
      end

      # Determine if we should include XML declaration
      # For Document nodes: check native then wrapper, unless explicitly overridden
      # For other nodes: default to no declaration unless explicitly set
      serialize_options = if options.empty? && !is_a?(Document)
                            context.default_element_serialize_options
                          else
                            merged = context.default_serialize_options.merge(options)
                            merged[:no_declaration] = !should_include_declaration?(options)
                            merged
                          end

      result = adapter.serialize(native, serialize_options)
      result = apply_line_ending(result, serialize_options[:line_ending])

      # Restore entity markers to named entity references; skipped
      # when the adapter knows the document carries no markers.
      result = adapter.restore_entities(result, entity_marker_key) if entity_bearing?
      apply_serialization_encoding(result, serialize_options[:encoding])
    end

    # Nokogiri-compatible: string interpolation of a node serializes
    # it ("#{node}" in cleanup code), not Object#to_s.
    def to_s
      to_xml
    end

    # Nokogiri-compatible: to_str yields the text content (their C
    # node_to_str; standoc does x.content = x.to_str on <script>).
    def to_str
      text
    end

    # Memoized against the adapter's serialize generation — the
    # entity-marker flag flips at parse and entity-reference mint,
    # both adapter-level, and the generation bump is the invalidation
    # signal. Adapters with static answers (base class) never bump.
    # The adapter resolves the owning document itself (doc_for is a
    # single C read on the native layer); wrappers no longer climb.
    def entity_bearing?
      gen = adapter.serialize_generation
      if @entity_bearing_gen == gen
        @entity_bearing
      else
        @entity_bearing_gen = gen
        @entity_bearing = adapter.entity_bearing?(native)
      end
    end

    def xpath(expression, namespaces = EMPTY_NAMESPACES)
      result = adapter.xpath(native, expression, namespaces,
                             context: context)
      # Adapter contract: Array<native> | LazyNodeSet | scalar.
      # Scalars (count(), string-length(), booleans) pass through
      # unwrapped; the set forms wrap lazily, in document order — the
      # predicate-path guarantee rests on leptris >= 1.10.22 (engine fix
      # e40826ac, leptris#2512; moxml#866, #856).
      result.is_a?(Array) || result.is_a?(LazyNodeSet) ? NodeSet.new(result, context, ordered: true) : result
    end

    # Evaluate on the reference engine with THIS wrapper as the
    # context node — the lane for context kinds whose natives are
    # incomplete (an attribute's or namespace node's owner lives on
    # the wrapper, and the adapter entries take natives, so they
    # would evaluate an owner-less shell). The engine's answer keeps
    # the NodeSet contract of #xpath.
    def reference_xpath(expression, namespaces = EMPTY_NAMESPACES)
      result = Moxml::XPath.evaluate(self, expression, namespaces || {})
      case result
      when Array
        result.each_with_object(NodeSet.new([], context)) { |node, set| set << node }
              .mark_document_ordered!
      when Node
        (NodeSet.new([], context) << result).mark_document_ordered!
      else
        result
      end
    end

    # Flattened post-order records for this subtree without
    # allocating wrappers — see Moxml::Materializer (issue #132).
    # Returns an Enumerator when no block is given.
    def materialize(&block)
      Materializer.materialize(self, &block)
    end

    # Zero-allocation streaming form — flat reused buffers valid only
    # inside the block (issue #143). See Moxml::Materializer.
    def materialize_fields(&block)
      raise ArgumentError, "materialize_fields requires a block" unless block

      Materializer.materialize_fields(self, &block)
    end

    # The first node of a node-set; scalar results (count(), string(),
    # boolean()) pass through unwrapped and uniform across adapters.
    # Adapters with a native first-only face use it (see
    # Document#at_xpath).
    def at_xpath(expression, namespaces = EMPTY_NAMESPACES)
      if adapter.native_at_xpath?
        result = adapter.at_xpath(native, expression, namespaces,
                                  context: context)
        return result if scalar_result?(result)

        return Moxml::Node.wrap(result, context)
      end
      result = xpath(expression, namespaces)
      result.is_a?(NodeSet) ? result.first : result
    end

    def scalar_result?(result)
      result.is_a?(Numeric) || result.is_a?(String) ||
        result == true || result == false || result.nil?
    end

    # Nokogiri-compatible sugar: at/search/at_css/css. Nokogiri's
    # at/search auto-detect XPath vs CSS; the XPath-first fallback
    # covers the dominant caller shape (XPath expression strings)
    # while css/at_css serve stylesheet-style selectors.
    def at(expression, namespaces = EMPTY_NAMESPACES)
      at_css_or_xpath(expression, namespaces)
    end

    def search(expression, namespaces = EMPTY_NAMESPACES)
      xpath(expression, namespaces)
    end

    # CSS through the shared Moxml::Css translator (#362.1): the
    # SAME selector semantics on every adapter — the translation
    # happens once, inside Moxml, so engines cannot diverge.
    # NodeSet results document-order (the engines' native order).
    # Nokogiri-compatible: any number of selectors (doc.css("p", "b") is
    # doc.css("p, b")); the comma list is one XPath union (moxml#861).
    def css(*expressions)
      NodeSet.new(
        adapter.xpath(native, Css.to_xpath(expressions.join(", "),
                                           absolute: document?),
                      context: context),
        context,
      )
    end

    def at_css(*expressions)
      Node.wrap(
        adapter.at_xpath(native,
                         Css.to_xpath(expressions.join(", "),
                                      absolute: document?),
                         context: context),
        context,
      )
    end

    def at_css_or_xpath(expression, namespaces = EMPTY_NAMESPACES)
      at_xpath(expression, namespaces)
    end

    # Nokogiri-compatible depth-first traversal: yields self, then
    # children recursively (document-order visitor). Document-level
    # parts (Declaration, Doctype) are state, not nodes: they are
    # never yielded, and their (adapter-specific, sometimes missing)
    # child faces are never consulted (issue-free by the model's
    # object-model rule; found by the taxonomy differential).
    def traverse(&block)
      return to_enum(:traverse) unless block

      return self if is_a?(Moxml::Declaration) || is_a?(Moxml::Doctype)

      yield self
      children.each { |child| child.traverse(&block) }
      self
    end

    # Convenience find methods (aliases for xpath methods)
    def find(xpath_expression, namespaces = EMPTY_NAMESPACES)
      at_xpath(xpath_expression, namespaces)
    end

    def find_all(xpath_expression, namespaces = EMPTY_NAMESPACES)
      xpath(xpath_expression, namespaces).to_a
    end

    # Check if node has any children
    def has_children?
      !children.empty?
    end

    # Get first/last child
    def first_child
      children.first
    end

    def last_child
      children.last
    end

    # Returns the text content of this node
    # Subclasses should override this method
    # Element and Text have their own implementations
    def text
      ""
    end

    # Returns the content/value of this node as a string.
    # Each subclass overrides this with type-specific semantics:
    # - Text, Comment, Cdata: raw text content
    # - ProcessingInstruction: instruction content
    # - Attribute: attribute value
    # - Element: delegates to text (descendant text concatenation)
    def content
      ""
    end

    # Nokogiri-compatible attribute helpers (#714): attr is the
    # bracket-read shorthand; keys/values list attribute names and
    # values; attribute_nodes returns the Attribute wrappers. The
    # non-element node answers nil / [].
    def attr(name)
      element? ? self[name] : nil
    end

    def keys
      element? ? attributes.map(&:name) : []
    end

    def values
      element? ? attributes.map(&:value) : []
    end

    def attribute_nodes
      element? ? attributes : []
    end

    # Nokogiri-compatible (#732): the attribute node whose local name
    # and namespace URI match, or nil. Non-elements answer nil.
    def attribute_with_ns(name, namespace_uri)
      return nil unless element?

      name = name.to_s
      attributes.find do |attribute|
        attribute.name == name && attribute.namespace&.uri == namespace_uri
      end
    end

    # Returns the namespace of this node
    # Only applicable to Element nodes, returns nil for others
    def namespace
      return nil unless element?

      ns = adapter.namespace(native)
      ns && owned_namespace(ns)
    end

    # Returns all namespace definitions on this node
    # Only applicable to Element nodes, returns empty array for others
    def namespaces
      return [] unless element?

      adapter.namespace_definitions(native).map { |ns| owned_namespace(ns) }
    end

    # Nokogiri parity: every node answers #attributes — an empty
    # NodeSet for non-elements (Element#attributes overrides). The
    # native lane's Text nodes already answer one; the FFI-only lane's
    # Moxml::Wrappers::Text did not (#843).
    def attributes
      NodeSet.new([], context, self)
    end

    # Nokogiri parity (#717): strip every namespace declaration and
    # the prefixes from element/attribute names so bare-name XPath
    # queries work. Document-level on every adapter; the nokogiri
    # adapter delegates to the engine's native document face (its
    # element-level declaration removal is unavailable — #653).
    def remove_namespaces!
      if adapter.native_remove_namespaces(native)
        traverse do |node|
          node.invalidate_namespace_cache! if node.element?
        end
        context.bump_namespace_scope_generation
        context.bump_children_generation
        return self
      end

      traverse do |node|
        next unless node.element?

        node.declared_namespaces.each do |pair|
          node.remove_namespace(pair.first)
        end
      end
      traverse do |node|
        next unless node.element?

        node.namespace = nil
        node.attributes.to_a.each { |attribute| attribute.namespace = nil }
      end
      traverse do |node|
        next unless node.element?

        node.declared_namespaces.each do |pair|
          node.remove_namespace(pair.first)
        end
      end
      context.bump_children_generation
      self
    end

    # Recursively yield all descendant nodes
    # Used by XPath descendant-or-self and descendant axes
    def each_node(&block)
      unless block
        # Eager materialization: the leptris C-side walk rb_yields
        # from the C callback and segfaults across fiber-suspended
        # enumerator frames, so the no-block form never enters it.
        nodes = []
        each_node { |node| nodes << node }
        return nodes.each
      end

      # Adapters with a C-side subtree walk take it in one
      # dispatch; the recursive children walk stays the fallback.
      return if adapter.walk_descendants(native, context, &block)

      children.each do |child|
        yield child
        child.each_node(&block)
      end
    end

    # Yield direct children, enabling Enumerable on the node.
    def each(&block)
      return to_enum(:each) unless block

      children.each(&block)
    end

    # Returns all ancestor nodes from the parent up to and including
    # the document node.
    #
    # @return [NodeSet] ancestors ordered nearest-first
    # Nokogiri-compatible: a selector — an element name, a CSS
    # selector list ("clause, annex"), or an XPath expression —
    # filters the set. Nokogiri searches from the topmost parent and
    # keeps the ancestors among the hits.
    def ancestors(selector = nil)
      all = _ancestors_all
      return all unless selector
      return all if all.empty?

      selector = selector.to_s
      if (names = Moxml::Css.simple_type_names(selector))
        # A type-name list on the hot path (a formula's ancestors checked
        # once per <mn>): filter the chain in Ruby instead of evaluating a
        # translated selector over the whole document.
        return all.select { |a| names.include?(a.name) }
      end

      matched = if Moxml::RactorLocal.regexp(/\A(\.\/|\/|\.\.|\.\z)/).match?(selector)
                  all.last.xpath(selector)
                else
                  all.last.xpath(Moxml::Css.to_xpath(selector,
                                                     local_names: true))
                end
      all.select { |a| matched.include?(a) }
    end

    def _ancestors_all
      return NodeSet.new([], context) if document?

      natives = []
      current = parent
      while current
        natives << current.native
        break if current.document?

        current = current.parent
      end
      NodeSet.new(natives, context)
    end

    # Returns all descendant nodes (children, grandchildren, and so on),
    # excluding the node itself.
    #
    # @return [NodeSet] descendants in document order
    def descendants
      natives = []
      each_node { |node| natives << node.native }
      NodeSet.new(natives, context)
    end

    # Returns the siblings after this node, in document order.
    #
    # @return [NodeSet]
    def following_siblings
      parent = self.parent
      return NodeSet.new([], context) unless parent

      siblings = parent.children.to_a
      # same_node? (not native.equal?): one engine can hand out two
      # wrapper classes over the same node (native layer + binding —
      # moxml#863), so the identity is the adapter's.
      index = siblings.index { |child| adapter.same_node?(child.native, native) }
      return NodeSet.new([], context) if index.nil?

      NodeSet.new(siblings[(index + 1)..].map(&:native), context)
    end

    # Returns the siblings before this node, in document order.
    #
    # @return [NodeSet]
    def preceding_siblings
      parent = self.parent
      return NodeSet.new([], context) unless parent

      siblings = parent.children.to_a
      index = siblings.index { |child| adapter.same_node?(child.native, native) }
      return NodeSet.new([], context) if index.nil?

      NodeSet.new(siblings[0...index].map(&:native), context)
    end

    # Returns all nodes on the XPath following axis: nodes after this
    # node in document order, excluding its descendants.
    #
    # @return [NodeSet]
    def following_nodes
      nodes = []
      current = self
      until current.nil? || current.document?
        current.following_siblings.each do |sibling|
          nodes << sibling
          nodes.concat(sibling.descendants.to_a)
        end
        current = current.parent
      end
      NodeSet.new(nodes.map(&:native), context)
    end

    # Returns all nodes on the XPath preceding axis in reverse document
    # order (nearest first, the reverse-axis order predicates index),
    # excluding this node's ancestors.
    #
    # @return [NodeSet]
    def preceding_nodes
      nodes = []
      current = self
      until current.nil? || current.document?
        current.preceding_siblings.to_a.reverse_each do |sibling|
          sibling.descendants.to_a.reverse_each { |d| nodes << d }
          nodes << sibling
        end
        current = current.parent
      end
      NodeSet.new(nodes.map(&:native), context)
    end

    # Deep copy of the node (both dup and clone create deep copies for XML nodes)
    def dup
      Moxml::Node.wrap(adapter.duplicate_node(native), context)
    end

    # Deliberately identical to #dup: a deep structural copy is the
    # only sensible semantics for XML nodes, and a wrapper carries no
    # frozen state or singleton methods to preserve — so the Ruby
    # clone/dup distinction has nothing to differ on (see
    # TODO.refactor/07, accepted alternative).
    alias clone dup

    # Returns an XPath expression that uniquely locates this node within
    # its document. Positional predicates are emitted only when sibling
    # elements share the same qualified name, keeping paths minimal.
    #
    # @return [String] XPath expression
    def path
      return "/" if document?

      segments = []
      current = self
      while current && !current.document?
        segments.unshift(path_segment_for(current))
        current = current.parent
      end
      "/#{segments.join('/')}"
    end

    # The XPath node-test spelling for this non-element node.
    def path_type_test
      if text? || cdata?
        "text()"
      elsif comment?
        "comment()"
      elsif processing_instruction?
        "processing-instruction()"
      else
        name.to_s
      end
    end

    # Returns the 1-based line number where this node appears in the
    # source XML, or nil when the underlying adapter does not track
    # source positions.
    #
    # @return [Integer, nil]
    def line_number
      adapter.line_number(native)
    end

    # {line, col_start, col_end} where the engine exposes source
    # positions (leptris 1.9.181+); nil elsewhere. Created nodes
    # answer zeros upstream — distinguishable from nil by callers
    # that care.
    def source_position
      adapter.source_position(native)
    end

    # Source byte offset of this node's markup (`<` of its start tag)
    # in the parse source, where the engine exposes it (leptris), or nil
    # (other adapters, created nodes, documents >= 2 GiB).
    #
    # @return [Integer, nil]
    def byte_offset
      adapter.byte_offset(native)
    end

    # Complete source byte span of this node as { start:, end: } when
    # the adapter can answer both ends, or nil. No current adapter
    # exposes a full byte span (the capability report's :source_spans
    # answers false), so this is a documented capability gate: nil
    # means "not available", never an approximated span.
    #
    # @return [Hash, nil]
    def source_span
      adapter.source_span(native)
    end

    # Content-defined Merkle digest of this subtree (issue #173,
    # companion to leptris#869): a u64 Integer where the backend
    # computes one, nil everywhere else. Consumers gate on nil and
    # fall back to walking. Equal digests imply subtree equivalence
    # under the flag set; unequal digests imply nothing (descend).
    # +drop_ws_text+ skips whitespace-only text nodes.
    #
    # @return [Integer, nil]
    def digest(drop_ws_text: false)
      adapter.digest(native, drop_ws_text: drop_ws_text)
    end

    def outer_xml
      to_xml
    end

    def before(node)
      add_previous_sibling(node)
      self
    end

    def after(node)
      add_next_sibling(node)
      self
    end

    # All sibling nodes excluding self, in document order.
    def siblings
      return NodeSet.new([], context) unless parent

      NodeSet.new(
        parent.children.reject { |c| c.equal?(self) }.map(&:native),
        context,
      )
    end

    def blank?
      text.strip.empty?
    end

    def ==(other)
      # Native equality goes through the adapter: engines with a
      # native read layer hand out two wrapper classes over one C
      # node, and raw native == is false across that seam.
      other.is_a?(Moxml::Node) &&
        adapter.same_node?(native, other.native)
    end

    def element?; node_type_cached == :element; end
    def text?; node_type_cached == :text; end
    def cdata?; node_type_cached == :cdata; end
    def comment?; node_type_cached == :comment; end
    def processing_instruction?; node_type_cached == :processing_instruction; end
    def document?; node_type_cached == :document; end
    def xml?; document?; end
    def declaration?; node_type_cached == :declaration; end
    def doctype?; node_type_cached == :doctype; end
    def namespace?; node_type_cached == :namespace; end
    def attribute?; node_type_cached == :attribute; end
    def unknown?; node_type_cached == :unknown; end
    def entity_reference?; node_type_cached == :entity_reference; end

    # The node's kind (the model's Kind face): :document, :element,
    # :text, :comment, :cdata, :processing_instruction, :doctype,
    # :declaration, :entity_reference, :namespace, :attribute. The
    # adapter's type probe is an FFI call per invocation; the type is
    # fixed for a node's lifetime, so the first answer is memoized on
    # the wrapper.
    def node_type
      node_type_cached
    end

    def node_type_cached
      @node_type_cached ||= adapter.node_type(native)
    end
    private :node_type_cached

    # Returns the primary identifier for this node type
    # For Element: the tag name
    # For Attribute: the attribute name
    # For ProcessingInstruction: the target
    # For content nodes (Text, Comment, Cdata, Declaration): nil (no identifier)
    # For Doctype: nil (not fully implemented across adapters)
    #
    # @return [String, nil] the node's primary identifier or nil
    def identifier
      nil
    end

    # Internal: Set the parent node for cache invalidation tracking.
    # Called by NodeSet, Document, Element when establishing parent-child
    # relationships. Public to allow cross-class usage within Moxml internals.
    # Readers as methods: the leptris Identity classes carry the link in
    # an embedded native slot (leptris-ruby#808).
    def parent_node
      @parent_node
    end

    def parent_node=(node)
      @parent_node = node
    end

    # A namespace wrapper owned by this node. The XPath data model
    # gives each element its own namespace nodes while adapters share
    # one native per declaration, so the owner cannot live on the
    # native — it rides the wrapper-side parent link.
    def owned_namespace(ns_native)
      Wrappers::Namespace.new(ns_native, context).tap do |wrapper|
        wrapper.parent_node = self
      end
    end

    def adapter
      # A context's adapter object is fixed for its lifetime; the
      # chain deref ran on every node access.
      @adapter ||= context.config.adapter
    end

    # The key this node's document signs its entity markers with (#835):
    # the per-document secret attached to the native document at parse
    # (plus keys adopted from documents whose content moved here). A
    # document without one answers nil — Entity falls back to the
    # process key.
    def entity_marker_key
      # A parsed document without entity markers carries no key; a later
      # entity-bearing fragment parse attaches one, so nil is not memoised.
      return @entity_marker_key if defined?(@entity_marker_key) &&
        @entity_marker_key

      native_doc = begin
        document.native
      rescue StandardError
        nil
      end
      @entity_marker_key = adapter.entity_marker_key(native_doc)
    end

    # A node arriving from another document carries the entity markers
    # of its source document (#835): adopt the source document's marker
    # keys here, so the moved text still restores in this document.
    # Documents are compared by native identity — one context can hold
    # several documents (parses and created documents alike).
    def adopt_moved_marker_keys(node)
      dest_doc = begin
        adapter.document(native)
      rescue StandardError
        nil
      end
      src_doc = begin
        node.adapter.document(node.native)
      rescue StandardError
        nil
      end
      return if dest_doc.nil? || dest_doc.equal?(src_doc)

      adapter.adopt_marker_keys(dest_doc, node.entity_marker_key)
    end

    protected

    def invalidate_children_cache!
      # Only nil an EXISTING memo: nil-assignment materializes an
      # unset ivar (object-shape transition), and the builder hot
      # path invalidates parents whose children memo was never read.
      children_memo_clear
    end

    # Invalidate parent's cached children when this node
    # is removed/replaced from its parent's child list.
    def invalidate_parent_children_cache!
      parent_node&.invalidate_children_cache!
    end

    private

    # XPath segment for a node: elements use their qualified name,
    # other node kinds their XPath type test (text(), comment(), ...).
    # A positional predicate is emitted only when same-kind siblings
    # make the segment ambiguous.
    def path_segment_for(node)
      name = node.element? ? node.name : node.path_type_test
      parent = node.parent
      return name unless parent

      same_kind = parent.children.select do |child|
        if node.element?
          child.element? && child.name == name
        else
          !child.element? && child.path_type_test == name
        end
      end
      return name if same_kind.size == 1

      "#{name}[#{same_kind.find_index(node) + 1}]"
    end

    # Nodes from another document must be adopted before attachment:
    # the leptris C layer faults on serializing cross-document
    # pointers. Re-parsing into this document is the adoption.
    def adopt(node)
      return node if node.document == document

      context.parse_fragment(node.to_xml).to_a.first || node
    end

    def add_child_nodeset(node_set)
      node_set.each { |n| attach_child(adopt(n)) }
      node_set
    end

    def insert_nodeset(node_set)
      node_set.each { |n| yield adopt(n) }
      node_set
    end

    def prepare_node(node)
      case node
      when String
        Moxml::Node.wrap(adapter.create_text(node, owner_doc: text_owner_document), context)
      when Node
        # A node from another document carries its entity markers
        # (#835): this document adopts the source's marker keys.
        adopt_moved_marker_keys(node)
        node
      else
        raise Moxml::DocumentStructureError.new(
          "Invalid node type: #{node.class}. Expected String or Moxml::Node",
          operation: "prepare_node",
          state: "node_type: #{node.class}",
        )
      end
    end

    # The native document a literal String operand's text node is born
    # in: this node's own document. An owner-less mint allocates a
    # scratch document per text and hands the attach a cross-document
    # move. Nil for a detached node.
    def text_owner_document
      adapter.document(native)
    rescue StandardError
      nil
    end
    protected :text_owner_document

    def should_include_declaration?(options)
      return options[:declaration] if options.key?(:declaration)
      return options.fetch(:declaration, false) unless is_a?(Document)

      # For Document nodes, delegate to adapter for native state check
      adapter.has_declaration?(native, self)
    end

    def apply_line_ending(xml, line_ending)
      return xml if line_ending == Config::LINE_ENDING_LF || !xml.include?("\n")

      xml.gsub(Moxml::RactorLocal.regexp(/\r?\n/), line_ending)
    end

    # Nokogiri parity (#733): to_xml(encoding:) returns a string in
    # the requested encoding, with unrepresentable characters written
    # as decimal numeric references. Engines that already transcode
    # (Nokogiri/libxml2) only need their result tagged back to the
    # target encoding; the others serialize UTF-8 and are transcoded
    # here.
    def apply_serialization_encoding(xml, encoding)
      return xml if encoding.nil?

      target = encoding.is_a?(Encoding) ? encoding : Encoding.find(encoding.to_s)
      return xml if target == Encoding::UTF_8

      if adapter.serialization_applies_encoding?
        tagged = xml.dup.force_encoding(target)
        return tagged if tagged.valid_encoding?
      end
      source = serialization_utf8_source(xml)
      if RactorLocal.available? && !RactorLocal.main?
        # Ruby 3.3's transcoder table is not Ractor-safe: concurrent
        # first uses raise ConverterNotFoundError/ThreadError. Build
        # ASCII and ISO-8859-1 output without String#encode; other
        # targets fail loudly instead of racing the transcoder.
        if [Encoding::US_ASCII, Encoding::ISO_8859_1].include?(target)
          return ractor_safe_serialize(source, target)
        end
        unless target == Encoding::UTF_8
          raise Moxml::Error,
                "serialization to #{target} in a non-main Ractor is not " \
                "supported (Ruby's transcoder is not Ractor-safe); use " \
                "UTF-8, US-ASCII, or ISO-8859-1, or serialize on the main Ractor"
        end
      end
      source.encode(target, fallback: ->(char) { "&##{char.ord};" })
    end

    def ractor_safe_serialize(source, target)
      out = +""
      out.force_encoding(target)
      source.each_char do |char|
        cp = char.ord
        out << if cp <= 0x7F ||
            (target == Encoding::ISO_8859_1 && cp <= 0xFF)
                 cp
               else
                 "&##{cp};"
               end
      end
      out
    end

    def serialization_utf8_source(xml)
      if xml.encoding == Encoding::UTF_8 && xml.valid_encoding?
        return xml
      end

      utf8 = xml.dup.force_encoding(Encoding::UTF_8)
      return utf8 if utf8.valid_encoding?
      return xml.encode(Encoding::UTF_8) if xml.valid_encoding?

      utf8
    end
  end

  module Node
    include NodeBehavior

    # Wrappers memoize on first read (names, children, text), so
    # freezing the tree makes every later read raise FrozenError —
    # and Ractor.make_shareable freezes first, leaving a half-shareable
    # document. Refuse loudly: the serialized XML string is the
    # shareable artifact; the tree is per-Context mutable state.
    def freeze
      raise Moxml::Error,
            "Moxml documents and nodes are mutable Context state and " \
            "cannot be frozen; share the serialized XML string instead"
    end

    # Instantiation shells per type — the contract constants
    # (Element, Text, ...) are modules since issue #230, so wrappers
    # mint through Wrappers::*. Built lazily: the literal references
    # Wrappers constants that autoload this file.
    def self.node_type_map
      map = @node_type_map
      return map if map

      if RactorLocal.available? && !RactorLocal.main?
        return RactorLocal.fetch(:__moxml_node_type_map__) { build_node_type_map }
      end

      @node_type_map = RactorLocal.shareable(build_node_type_map)
    end

    def self.build_node_type_map
      {
        element: Wrappers::Element,
        text: Wrappers::Text,
        cdata: Wrappers::Cdata,
        comment: Wrappers::Comment,
        processing_instruction: Wrappers::ProcessingInstruction,
        document: Wrappers::Document,
        declaration: Wrappers::Declaration,
        doctype: Wrappers::Doctype,
        attribute: Wrappers::Attribute,
        entity_reference: Wrappers::EntityReference,
        namespace: Wrappers::Namespace,
      }.freeze
    end

    # The contract module for a type — what an in-place extended
    # native carries instead of a wrapper shell.
    def self.contract_module(type)
      contract_modules[type]
    end

    def self.contract_modules
      modules = @contract_modules
      return modules if modules

      if RactorLocal.available? && !RactorLocal.main?
        return RactorLocal.fetch(:__moxml_contract_modules__) do
          build_contract_modules
        end
      end

      @contract_modules = RactorLocal.shareable(build_contract_modules)
    end

    def self.build_contract_modules
      {
        element: Element,
        text: Text,
        cdata: Cdata,
        comment: Comment,
        processing_instruction: ProcessingInstruction,
        document: Document,
        declaration: Declaration,
        doctype: Doctype,
        attribute: Attribute,
        entity_reference: EntityReference,
        namespace: Namespace,
      }.freeze
    end

    def self.wrap(node, context)
      wrap_with(node, context, adapter(context))
    end

    # The wrap path with the adapter already resolved — walk entry
    # points know the adapter (it is self); one config-chain hop
    # saved per wrapped node.
    def self.wrap_with(node, context, adapter)
      return nil if node.nil?

      # Identity natives ARE the canonical wrapper (leptris C-mint):
      # native is self, so canonicalization, the cache probes and
      # the re-mint below all answer the receiver. One method call
      # decides; shells (native != self) take the full path.
      # The C mint leaves the node un-primed (@context unset) — prime
      # on first wrap. Conditionally: an already-primed identity (a
      # walked node) must not lose @parent_node to a re-prime.
      if node.is_a?(Node) && node.native.equal?(node)
        node.prime_contract(node, context, adapter) unless node.primed?
        return node
      end

      # One C node may have several Ruby representations (leptris
      # native/binding duality, moxml#311); every wrap resolves to
      # the canonical one so memo holders share one invalidation
      # chain. A hit-only lookup: a memoized holder implies a prior
      # walk, which is what populates the canonical map.
      node = adapter.canonical_native(node)

      # Cache-stable binding nodes carry their wrapper directly
      # (#312): the binding's document-owned cache hands the SAME
      # node object for the engine node's whole lifetime, so an
      # ivar is the identity map — one ivar read beats the WeakMap
      # round trip, and the wrapper dies with the node (document
      # scope) exactly like the binding's own wrappers.
      cached = if node.instance_variable_defined?(:@moxml_wrapper)
                 node.instance_variable_get(:@moxml_wrapper)
               else
                 context.wrapper_for(node)
               end
      return cached if cached

      type = adapter.node_type(node)

      # Extend-in-place (issue #230): adapters whose natives can
      # carry the contract modules directly (leptris TypedData) mint
      # the native itself as the wrapper — @native is self. The
      # minted wrapper primes with ITSELF (not the input native):
      # adapter calls then receive the contract-bearing receiver,
      # which klass-propagating reads (#246) dispatch on — and the
      # input native keeps its registration so later wraps of the
      # same base object hit the cache instead of re-minting.
      if (extended = adapter.wrap_native(node, type, context))
        # A native that already carries the contract IS the wrapper
        # (leptris C mint): prime it in place and skip the WeakMap
        # round trip — the primed @native-identity answers every
        # later wrap through the fast path above.
        if extended.equal?(node) && extended.is_a?(Node)
          extended.prime_contract(extended, context, adapter, type) unless
            extended.primed?
          return extended
        end

        extended.prime_contract(extended, context, adapter, type)
        context.register_wrapper(node, extended)
        context.register_wrapper(extended, extended) unless extended.equal?(node)
        return extended
      end

      klass = node_type_map[type] || Wrappers::Node
      wrapper = klass.new(node, context, adapter, type)
      if node.instance_variable_defined?(:@c_address)
        node.instance_variable_set(:@moxml_wrapper, wrapper)
      else
        context.register_wrapper(node, wrapper)
      end
      wrapper
    end

    def self.adapter(context)
      context.config.adapter
    end

    # Invalidate cached children. Called by mutation methods
    # and by Element attribute/namespace caches.
  end
end
