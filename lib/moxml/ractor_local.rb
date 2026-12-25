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

    # "This Ractor is not the main one", memoized in the Ractor's own
    # storage: the answer never changes for a Ractor's lifetime, and
    # the routed Regexp sites ask on every call — the XPath lexer asks
    # once per character.
    WORKER_FLAG_KEY = :__moxml_worker__

    def worker?
      return false unless AVAILABLE

      worker = ::Ractor.current[WORKER_FLAG_KEY]
      return worker unless worker.nil?

      worker = !main?
      ::Ractor.current[WORKER_FLAG_KEY] = worker
      worker
    end

    # Per-Ractor Regexp copies, keyed by the Regexp object itself.
    REGEXP_CACHE_KEY = :__moxml_regexp_copies__

    # Per-Ractor copies of a pattern handed over as a String (plus
    # options): keyed by value, since the same pattern text arrives as
    # a different String object on every call.
    REGEXP_PATTERN_CACHE_KEY = :__moxml_regexp_patterns__

    # A Regexp body is re-prepared per string encoding, and Ruby
    # 3.3/3.4 corrupt the heap when concurrent Ractors share one
    # (#781): rb_reg_prepare_re frees the body (onig_free_body) while
    # another Ractor still reads it. Ruby 4.0 does not reproduce, so
    # only older runtimes take a copy.
    SHARED_REGEXP_UNSAFE = RUBY_ENGINE == "ruby" &&
      (RUBY_VERSION.split(".").map(&:to_i) <=> [4, 0]).negative?

    # Answers the calling Ractor's own Regexp for `pattern_or_regexp`
    # — a Regexp (a frozen literal, or a constant holding one) or a
    # String pattern plus `options` (ignored for a Regexp, which keeps
    # its own flags, as with Regexp.new).
    #
    # For a Regexp the main Ractor answers the object it was handed:
    # every literal and constant is already a per-ISeq singleton
    # there, so hot paths keep their object and allocate nothing. A
    # worker on Ruby < 4.0 answers a copy of its own, memoized per
    # Ractor, because a Regexp OBJECT created by another Ractor may
    # not be run on those runtimes (#781). Ruby 4.0+ shares the object
    # untouched. A String pattern is compiled and memoized per Ractor,
    # on the main Ractor too — there is no literal to reuse.
    def regexp(pattern_or_regexp, options = 0)
      case pattern_or_regexp
      when ::Regexp
        return pattern_or_regexp unless SHARED_REGEXP_UNSAFE && worker?

        # Identity-keyed: the same literal object is the same entry,
        # and no source String is allocated to build the key.
        copies = fetch(REGEXP_CACHE_KEY) { {}.compare_by_identity }
        copies[pattern_or_regexp] ||= pattern_or_regexp.dup
      when ::String
        # A String pattern has no literal to reuse: compile it once per
        # Ractor — on the main Ractor too — keyed by pattern and options.
        patterns = fetch(REGEXP_PATTERN_CACHE_KEY) { {} }
        by_options = (patterns[pattern_or_regexp] ||= {})
        by_options[options] ||= ::Regexp.new(pattern_or_regexp, options)
      else
        pattern_or_regexp
      end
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

    # Resolved once at load: which Ractor API answers "is this the
    # main Ractor", so the per-call probe is a single method call
    # instead of two respond_to? checks.
    MAIN_QUERY =
      if !defined?(::Ractor) then nil
      elsif ::Ractor.respond_to?(:main?) then :main?
      elsif ::Ractor.respond_to?(:main) then :main
      end

    def main?
      return true unless AVAILABLE

      case MAIN_QUERY
      when :main? then ::Ractor.main?
      when :main then ::Ractor.current.equal?(::Ractor.main)
      else true
      end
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
