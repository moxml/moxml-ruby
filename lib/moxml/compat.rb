# frozen_string_literal: true

module Moxml
  # Opt-in compatibility shims for other XML libraries. Nothing here is
  # loaded by `require "moxml"`; each shim has its own entry point (for
  # the Nokogiri shim: `require "moxml/compat/nokogiri"`). See
  # docs/compat/nokogiri.md.
  module Compat
    autoload :Nokogiri, "moxml/compat/nokogiri"
  end
end
