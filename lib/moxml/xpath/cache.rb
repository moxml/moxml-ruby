# frozen_string_literal: true

module Moxml
  module XPath
    # Simple LRU (Least Recently Used) cache for compiled XPath expressions.
    #
    # @private
    class Cache
      DEFAULT_SIZE = 1000

      # Returns a shareable cache reference whose storage is per
      # Ractor. Constants holding a plain Cache cannot be read from
      # non-main Ractors.
      def self.shared(key, max_size = DEFAULT_SIZE)
        return new(max_size) unless RactorLocal.available?

        proxy = Shared.new(:"__moxml_cache_#{key}", max_size)
        ::Ractor.make_shareable(proxy)
      end

      # Per-Ractor storage behind a shared cache constant.
      class Shared
        def initialize(key, max_size)
          @key = key
          @max_size = max_size
          freeze
        end

        def get_or_set(key, &block)
          cache.get_or_set(key, &block)
        end

        def set(key, value)
          cache.set(key, value)
        end

        def get(key)
          cache.get(key)
        end

        def clear
          cache.clear
        end

        def size
          cache.size
        end

        def key?(key)
          cache.key?(key)
        end

        private

        def cache
          RactorLocal.fetch(@key) { Cache.new(@max_size) }
        end
      end

      # @param [Integer] max_size Maximum number of entries to cache
      def initialize(max_size = DEFAULT_SIZE)
        @max_size = max_size
        # One insertion-ordered hash: re-inserting a key on access
        # makes the first entry the least-recently-used. An
        # Array-backed order list cost ~600ns per hit in O(n)
        # deletes — the adapter's xpath path hits three caches per
        # call.
        @entries = {}
        # Threads in a Ractor share the cache, and every operation
        # mutates the hash (a hit re-inserts its key); key hashing can
        # run Ruby code and switch threads mid-operation (#788).
        @lock = Mutex.new
      end

      # Gets a value from the cache or sets it using the provided block.
      # The block runs outside the lock, so a concurrent miss may compute
      # the same value twice; the values are equal and the last set wins.
      #
      # @param [Object] key Cache key
      # @yield Block to execute if key is not in cache
      # @return [Object] Cached or newly computed value
      def get_or_set(key)
        hit = false
        value = @lock.synchronize do
          next unless @entries.key?(key)

          hit = true
          touch(key)
        end
        return value if hit

        value = yield
        set(key, value)
        value
      end

      # Sets a value in the cache.
      #
      # @param [Object] key
      # @param [Object] value
      # @return [Object] The value
      def set(key, value)
        @lock.synchronize do
          @entries.delete(key)
          @entries[key] = value
          @entries.shift if @entries.size > @max_size
        end
        value
      end

      # Gets a value from the cache.
      #
      # @param [Object] key
      # @return [Object, nil]
      def get(key)
        @lock.synchronize do
          next unless @entries.key?(key)

          touch(key)
        end
      end

      # Clears the cache.
      #
      # @return [void]
      def clear
        @lock.synchronize { @entries.clear }
      end

      # Returns the current size of the cache.
      #
      # @return [Integer]
      def size
        @lock.synchronize { @entries.size }
      end

      # Checks if a key exists in the cache.
      #
      # @param [Object] key
      # @return [Boolean]
      def key?(key)
        @lock.synchronize { @entries.key?(key) }
      end

      private

      # Moves a key to the most-recently-used position. Callers hold
      # the lock.
      def touch(key)
        value = @entries.delete(key)
        @entries[key] = value
      end
    end
  end
end
