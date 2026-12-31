# frozen_string_literal: true

require "rbconfig"

# Shared helper for the Ractor specs.
#
# A Ractor example cannot run in the spec process: a worker that aborts
# on a Ruby-level defect (#781) takes the whole run with it, and the
# crash is the signal the spec is looking for. Every Ractor example
# therefore runs its script in a subprocess and asserts on the output.
module RactorScriptHelper
  def ractor_supported?
    defined?(Ractor) && Ractor.respond_to?(:new)
  end

  # Runs `script` in a fresh Ruby with the bundle loaded and returns its
  # combined stdout/stderr. The script signals success by printing
  # "RACTOR_OK"; anything else (an abort, a Ruby bug, a failed check)
  # shows up in the returned output for the example to report.
  #
  # Ruby 3.3 on Windows intermittently aborts the child with "[BUG]
  # Segmentation fault" before the script prints anything (moxml-ruby#910).
  # A child that died without result is retried once; a crash that
  # repeats still surfaces its output.
  def run_ractor_script(script)
    # Non-main Ractors cannot trigger autoload: worker scripts preload
    # the autoloaded library files on the main Ractor right after the
    # require (the opt-in contract documented on
    # Moxml.preload_for_ractors!). Scripts that assert lazy require
    # behaviour do not spawn Ractors and are not rewritten.
    if script.include?("Ractor.new")
      script = script.sub(
        /^(\s*)require "moxml"\s*$/,
        "\\1require \"moxml\"\n\\1Moxml.preload_for_ractors!",
      )
    end
    2.times do |attempt|
      out = IO.popen(
        [RbConfig.ruby, "-e", script],
        err: %i[child out],
        "RUBYOPT" => "-rbundler/setup",
        &:read
      )
      return out unless attempt.zero? && ruby_crash?(out)
    end
  end

  def ruby_crash?(out)
    out.include?("[BUG]") && !out.include?("RACTOR_OK")
  end
end
