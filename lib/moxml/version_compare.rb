# frozen_string_literal: true

using Moxml::RactorRegexp

module Moxml
  # Gem::Version is not Ractor-safe (it mutates class-level state), so
  # runtime version gates compare numeric dot segments directly.
  module VersionCompare
    module_function

    def at_least?(version, minimum)
      compare(version, minimum) >= 0
    end

    def compare(left, right)
      l = numeric_segments(left)
      r = numeric_segments(right)
      length = [l.length, r.length].max
      l.fill(0, l.length...length)
      r.fill(0, r.length...length)
      l <=> r
    end

    def numeric_segments(version)
      version.to_s.split(".").map { |part| part[/\A\d+/].to_i }
    end
  end
end
