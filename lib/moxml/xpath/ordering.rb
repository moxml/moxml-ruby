# frozen_string_literal: true

module Moxml
  module XPath
    # Document ordering for node-set results (TODO.sota/02, M3).
    #
    # XPath defines node-sets as unordered, but path-expression
    # results are conventionally in document order (and consumers
    # rely on it). Multi-step paths are evaluated by batching step N
    # over every step-(N-1) node, which concatenates subtree results
    # after sibling results — results must therefore be re-ordered.
    #
    # Every node's key is its ancestry path of child slots, with the
    # slot a node occupies in its parent: a child (element, text,
    # comment, PI) takes slot CHILD_SLOT_BASE + SLOT_STRIDE * index,
    # and the parent's namespace and attribute nodes take the slots
    # ahead of its children — document order is the element, then its
    # namespace nodes, then its attributes, then its children
    # (libxml2's node-set order; C14N §2.2 sorts the axes the same
    # way). Two lanes produce the base path: a one-pass position
    # index per document for wide results (native identity keyed),
    # and the ancestry walk below it — the walk is quadratic on wide
    # documents (every node compares its way through its siblings'
    # structural equality) and stays the answer only for natives the
    # index does not know (unstable identities).
    module Ordering
      module_function

      INDEXED_ELEMENT_RANK = 1
      FALLBACK_RANK = 2
      CHILD_SLOT_BASE = 3
      SLOT_STRIDE = 4
      NAMESPACE_SLOT = 1
      ATTRIBUTE_SLOT = 2
      UNPLACEABLE = 2_000_000

      # Below this result size a whole-document traverse to index the
      # document is not worth one sort: the result takes the document's
      # index only when it is already current for this tree state, and
      # the ancestry walk otherwise. Raised from 16 to 64 (moxml-ruby#970):
      # selective results after frequent DOM mutations must not trigger a
      # whole-document position-index rebuild.
      INDEX_THRESHOLD = 64

      # Sorts wrappers into document order. Nodes neither lane can
      # place keep their relative position at the end (stable sort).
      def document_order(nodes)
        return nodes if nodes.size < 2

        document_order_indices(nodes).map { |i| nodes[i] }
      end

      # NodeSet applies the same permutation to its wrappers and natives.
      def document_order_indices(nodes)
        doc = document_of(nodes.first)
        ctx = doc&.context
        positions =
          if nodes.size < INDEX_THRESHOLD || ctx&.stale_position_index_selective?(nodes.size)
            ctx&.fresh_position_index
          else
            position_index(nodes.first)
          end
        nodes.each_index.sort_by { |i| [key_for(nodes[i], positions), i] }
      end

      # The document a node belongs to, or nil for a detached subtree.
      def document_of(node)
        doc = node
        doc = doc.parent while doc && !doc.is_a?(Moxml::Document)
        doc.is_a?(Moxml::Document) ? doc : nil
      end

      # native => [rank, position] for every traversed node in
      # document order. compare_by_identity: the natives are the
      # engine's own objects, and native equality may be structural.
      # The document's context memoizes it per tree state; a detached
      # subtree has no document to index and takes the walk.
      def position_index(node)
        doc = document_of(node)
        return {}.compare_by_identity unless doc

        doc.context.document_position_index(doc)
      end

      def key_for(node, positions)
        owner = axis_owner(node)
        base = positions && positions[(owner || node).native]
        return fallback_key(node) unless base

        owner ? base + axis_slot(node) : base
      end

      # The ancestry-walk key: the child-slot path from the document,
      # plus the node's own axis slot.
      def fallback_key(node)
        [FALLBACK_RANK] +
          ancestry_path(node).map { |idx| CHILD_SLOT_BASE + (SLOT_STRIDE * idx) } +
          axis_slot(node)
      end

      def axis_slot(node)
        return [NAMESPACE_SLOT] if node.is_a?(Moxml::Namespace)
        return [ATTRIBUTE_SLOT] if node.is_a?(Moxml::Attribute)

        []
      end

      # Namespace and attribute nodes hang off their element, not its
      # children: their document position is the owner's plus the
      # axis slot.
      def axis_owner(node)
        return nil unless node.is_a?(Moxml::Attribute) || node.is_a?(Moxml::Namespace)

        node.parent
      end

      # Child indices from the document down to the node (its owner
      # for axis nodes). An axis node with no owner stays unplaceable.
      # Each slot is counted on the engine's previous-sibling chain:
      # materializing the parent's child list instead made every level
      # cost a wrapper per sibling — a paragraph holding hundreds of
      # formulas, walked once per node of a small result, was where the
      # presentation stage's last gigabytes went.
      def ancestry_path(node)
        axis_node = node.is_a?(Moxml::Attribute) || node.is_a?(Moxml::Namespace)
        return [UNPLACEABLE] if axis_node && node.parent.nil?

        current = axis_owner(node) || node
        path = []
        while current && !current.is_a?(Moxml::Document)
          parent = current.parent
          break unless parent

          path.unshift(sibling_index(current))
          current = parent
        end
        path
      end

      # The slot +node+ occupies among its siblings: the length of its
      # previous-sibling chain in the engine.
      def sibling_index(node)
        adapter = node.context.config.adapter
        native = node.native
        index = 0
        while (previous = adapter.previous_sibling(native))
          index += 1
          native = previous
        end
        index
      end
    end
  end
end
