# frozen_string_literal: true

module Moxml
  # Ruby 3.3/3.4 re-prepare a Regexp body per string encoding and
  # corrupt the heap when concurrent Ractors share one (#781). Every
  # Moxml file that matches regexes activates this refinement, so a
  # worker Ractor matches against its own copy while the main Ractor
  # keeps the shared literal.
  module RactorRegexp
    refine String do
      def match?(pattern, ...)
        super(Moxml::RactorLocal.regexp(pattern), ...)
      end

      def match(pattern, ...)
        super(Moxml::RactorLocal.regexp(pattern), ...)
      end

      def =~(pattern)
        super(Moxml::RactorLocal.regexp(pattern))
      end

      def gsub(pattern, ...)
        super(Moxml::RactorLocal.regexp(pattern), ...)
      end

      def gsub!(pattern, ...)
        super(Moxml::RactorLocal.regexp(pattern), ...)
      end

      def sub(pattern, ...)
        super(Moxml::RactorLocal.regexp(pattern), ...)
      end

      def sub!(pattern, ...)
        super(Moxml::RactorLocal.regexp(pattern), ...)
      end

      def scan(pattern, ...)
        super(Moxml::RactorLocal.regexp(pattern), ...)
      end

      def split(pattern, ...)
        super(Moxml::RactorLocal.regexp(pattern), ...)
      end

      def index(pattern, ...)
        super(Moxml::RactorLocal.regexp(pattern), ...)
      end

      def rindex(pattern, ...)
        super(Moxml::RactorLocal.regexp(pattern), ...)
      end

      def slice(pattern, ...)
        super(Moxml::RactorLocal.regexp(pattern), ...)
      end

      def partition(pattern)
        super(Moxml::RactorLocal.regexp(pattern))
      end

      def rpartition(pattern)
        super(Moxml::RactorLocal.regexp(pattern))
      end
    end
  end
end
