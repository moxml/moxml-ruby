# frozen_string_literal: true

require "monitor"

module Moxml
  class NativeAttachment
    # Stores Moxml-specific state associated with native adapter objects
    # without polluting their internals.
    #
    # Uses object_id as key with GC finalizer cleanup to prevent memory leaks.
    # Non-main Ractors key by the native itself through WeakKeyMap:
    # define_finalizer is main-Ractor-only state (it corrupts the heap
    # from a worker).
    # Thread-safe via Monitor (reentrant-safe).
    #
    # Replaces the anti-pattern of using instance_variable_set/get on
    # foreign library objects (Nokogiri, REXML, LibXML, Leptris nodes).
    #
    # @example
    #   attachments = NativeAttachment.new
    #   attachments.set(native_element, :entity_refs, [])
    #   refs = attachments.get(native_element, :entity_refs)
    #   attachments.key?(native_element, :doctype) #=> false
    class Native
      def initialize
        @weak_keyed = ractor_worker? && defined?(::ObjectSpace::WeakKeyMap)
        @data = @weak_keyed ? ::ObjectSpace::WeakKeyMap.new : {}
        @finalizer_registered = {} unless @weak_keyed
        @monitor = Monitor.new
      end

      # Reads are lock-free: MRI Hash#[] is atomic under the GVL, and
      # the only mid-write race (set assigns the inner hash before its
      # key) resolves to a miss — the same answer as "not set yet",
      # which every reader treats conservatively. This method sits on
      # per-element hot paths (entity_bearing? on every serialize).
      def get(native, key)
        entry(native)&.[](key)
      end

      def set(native, key, value)
        @monitor.synchronize do
          if @weak_keyed
            (@data[native] ||= {})[key] = value
          else
            id = native.object_id
            @data[id] ||= {}
            @data[id][key] = value
            register_finalizer(native, id) unless @finalizer_registered[id]
          end
        end
      end

      def none_set?(native, keys)
        h = entry(native)
        return true if h.nil?

        keys.none? { |key| h.key?(key) }
      end

      def key?(native, key)
        h = entry(native)
        !h.nil? && h.key?(key)
      end

      def delete(native, key)
        @monitor.synchronize { entry(native)&.delete(key) }
      end

      private

      def entry(native)
        @weak_keyed ? @data[native] : @data[native.object_id]
      end

      # Detected per instance, not at load time: the same backend class
      # serves the main Ractor and workers that loaded it later.
      def ractor_worker?
        return false unless defined?(::Ractor)

        if ::Ractor.respond_to?(:main?)
          !::Ractor.main?
        else
          !::Ractor.current.equal?(::Ractor.main)
        end
      rescue StandardError
        false
      end

      def register_finalizer(native, id)
        @finalizer_registered[id] = true
        ObjectSpace.define_finalizer(native, finalizer_for(id))
      end

      def finalizer_for(id)
        data = @data
        registered = @finalizer_registered
        # Finalizers must NOT use Mutex/Monitor (can't be called from trap context).
        # Direct Hash operations are safe here since finalizers run sequentially
        # and the GC'd object's id won't be accessed by any other thread.
        proc do
          data.delete(id)
          registered.delete(id)
        end
      end
    end
  end
end
