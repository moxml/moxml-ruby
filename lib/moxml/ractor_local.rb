# frozen_string_literal: true

module Moxml
  # Per-Ractor storage for state that cannot be shared across
  # Ractors (mutable configs, attachment registries, Method objects).
  # Falls back to nil/no-op storage on runtimes without Ractor-local
  # storage, where callers keep their existing class-level state.
  module RactorLocal
    AVAILABLE = begin
      defined?(::Ractor) && ::Ractor.respond_to?(:current) &&
        (current = ::Ractor.current) &&
        current.respond_to?(:[]) && current.respond_to?(:[]=)
    rescue StandardError
      false
    end

    module_function

    def available?
      AVAILABLE
    end

    def get(key)
      return nil unless AVAILABLE

      ::Ractor.current[key]
    end

    def store(key, value)
      return nil unless AVAILABLE

      ::Ractor.current[key] = value
    end

    def fetch(key)
      return nil unless AVAILABLE

      current = ::Ractor.current
      value = current[key]
      return value unless value.nil?

      value = yield
      current[key] = value unless value.nil?
      value
    end

    REGEXP_CACHE_KEY = :__moxml_regexp_copies__

    def worker?
      available? && !main?
    end

    # A Regexp body is re-prepared per string encoding, and Ruby
    # 3.3/3.4 corrupt the heap when concurrent Ractors share one
    # (#781). Give each worker Ractor its own copy; the main Ractor
    # keeps the shared literal.
    def regexp(regexp)
      return regexp unless worker? && regexp.is_a?(::Regexp)

      cache = fetch(REGEXP_CACHE_KEY) { {}.compare_by_identity }
      cache[regexp] ||= regexp.dup
    end

    # Deep-freeze + mark shareable when the runtime supports it, so
    # loaded global content (conformance datasets, entity tables) can
    # be read by every Ractor. No-op where Ractors are unavailable.
    def shareable(value)
      if defined?(::Ractor) && ::Ractor.respond_to?(:make_shareable)
        ::Ractor.make_shareable(value)
      else
        value
      end
    end

    def main?
      return true unless available?
      return ::Ractor.main? if ::Ractor.respond_to?(:main?)
      return ::Ractor.current.equal?(::Ractor.main) if ::Ractor.respond_to?(:main)

      true
    rescue StandardError
      true
    end

    # Shareable stand-in for an UnboundMethod constant: binds the
    # method on demand and caches it in the current Ractor's local
    # storage, since Method/UnboundMethod objects are not shareable.
    class MethodProxy
      def self.for(klass, name)
        proxy = new(klass, name)
        if defined?(::Ractor) && ::Ractor.respond_to?(:make_shareable)
          ::Ractor.make_shareable(proxy)
        else
          proxy
        end
      end

      def initialize(klass, name)
        @klass = klass
        @name = name
        @cache_key =
          :"__moxml_method_#{klass.name.to_s.gsub('::', '_')}_#{name}"
        freeze
      end

      def bind_call(receiver, ...)
        method = RactorLocal.fetch(@cache_key) do
          @klass.instance_method(@name)
        end
        method ||= @klass.instance_method(@name)
        method.bind_call(receiver, ...)
      end
    end
  end
end
