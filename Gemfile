# frozen_string_literal: true

source "https://rubygems.org"

# Specify your gem's dependencies in moxml.gemspec
gemspec

# base64 is a bundled gem on Ruby 3.4+; only the signature specs'
# fixtures encode with it (the library itself does not require it, #802).
gem "base64"
# Provides iteration per second benchmarking for Ruby
gem "benchmark"
gem "benchmark-ips"
gem "get_process_mem"
gem "leptris", "~> 1.10.11"
# The Windows platform gem ships only a Ruby 4.0 native build (no 3.3/4.1),
# so the Windows CI legs compile it against MSYS2 UCRT64 libxml2 instead.
gem "libxml-ruby", ">= 5.0", force_ruby_platform: true
gem "nokogiri", "~> 1.18"
gem "openssl", "~> 3.0"
gem "rake"
gem "rexml"
# teptris is optional at runtime (the TOML face loads it lazily); the
# test suite exercises the TOML face, so the dev bundle carries it.
gem "teptris"

gem "rspec"
gem "rubocop"
gem "rubocop-performance"
gem "rubocop-rake"
gem "rubocop-rspec"
gem "simplecov", require: false
# stackprof relies on POSIX signals (SIGPROF/sigaction) unavailable on Windows
gem "stackprof" unless Gem.win_platform?
gem "tempfile"

# Needed by get_process_mem on Windows
gem "sys-proctable" if Gem.win_platform?
# sys-proctable requires win32ole, a bundled gem since Ruby 4.0
gem "win32ole" if Gem.win_platform?
