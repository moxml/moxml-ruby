# frozen_string_literal: true

module Moxml
  module XPath
    # Per-context compiled XPath cache (structural performance).
    #
    # The leptris adapter evaluates queries through the native engine
    # and gates each expression before doing so (expression support
    # verdict, reverse-axis routing, parent-axis guard, compiled
    # handle). Those verdicts depend only on the expression string,
    # so they are cached once per Context: a single plain Hash lookup
    # answers a repeat query, instead of the shared Ractor-LRU caches
    # (Mutex + LRU bookkeeping per lookup) the adapter used before.
    #
    # Compiled handles are document-independent, so entries need no
    # invalidation while the context lives. The cache is per Context
    # (no shared mutable state across Ractors).
    #
    # Namespace bindings: the native eval seam takes a namespace-set
    # pointer. The binding allocates and caches those sets by value
    # per Ractor; this cache keeps the last normalized binding value
    # so a repeated query with an equal binding hash does not rebuild
    # the pairs/key string.
    class ContextCache
      # Entry layout:
      #   [0] compiled handle (nil when compilation failed)
      #   [1] native_ok       (expression supported by the native engine)
      #   [2] reverse_blocked (reverse axis needing reference-engine order)
      #   [3] parent_axis     (expression uses the parent axis)
      ENTRY_COMPILED = 0
      ENTRY_NATIVE_OK = 1
      ENTRY_REVERSE_BLOCKED = 2
      ENTRY_PARENT_AXIS = 3

      MAX_ENTRIES = 4096

      attr_reader :entries

      def initialize
        @entries = {}
        @lock = Mutex.new
        @last_ns_hash = nil
        @last_ns_set = nil
      end

      # Returns the cached entry for +expression+, building it with the
      # block on the first sight in this context. The block runs
      # outside the lock on a hit-free path check; a concurrent miss
      # may build twice (the values are equivalent, last write wins).
      def fetch(expression)
        entry = @entries[expression]
        return entry if entry

        built = yield
        @lock.synchronize do
          current = @entries[expression]
          return current if current

          @entries.shift while @entries.size >= MAX_ENTRIES
          @entries[expression] = built
        end
      end

      def size
        @entries.size
      end

      def clear
        @lock.synchronize { @entries.clear }
      end

      # Namespace-set pointer for +namespaces+ (a normalized String-keyed
      # Hash). The last binding's value is compared by equality (a fresh
      # equal hash per query hits without allocating a key); a miss
      # delegates to the binding's per-Ractor cached set builder and
      # remembers a private frozen copy of the binding.
      def ns_set_for(namespaces)
        last = @last_ns_hash
        return @last_ns_set if last && last == namespaces

        set = ::Leptris::XML::FFI.ns_set_for(namespaces)
        @last_ns_hash = namespaces.dup.freeze
        @last_ns_set = set
        set
      end
    end
  end
end
