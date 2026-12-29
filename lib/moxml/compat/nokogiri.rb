# frozen_string_literal: true

require "moxml"

module Moxml
  module Compat
    # Opt-in Nokogiri compatibility layer over Moxml.
    #
    #   require "moxml/compat/nokogiri"
    #   doc = Nokogiri::XML("<feed/>")
    #
    # Requiring the file installs this module as ::Nokogiri only when
    # ::Nokogiri is not already defined, so the real nokogiri gem keeps
    # working in the same process. Use Moxml::Compat::Nokogiri::XML
    # directly (or install! in a process where Nokogiri is not loaded)
    # when both libraries are present.
    #
    # See docs/compat/nokogiri.md for the covered API and differences.
    module Nokogiri
      autoload :Parser, "moxml/compat/nokogiri/parser"
      autoload :Selector, "moxml/compat/nokogiri/selector"
      autoload :UnsupportedError, "moxml/compat/nokogiri/errors"
      autoload :HTML, "moxml/compat/nokogiri/html"
      autoload :XML, "moxml/compat/nokogiri/xml"

      class << self
        # Moxml adapter used by the shim; nil means Moxml's configured
        # default adapter.
        attr_accessor :adapter

        # Parse XML with Nokogiri's recovery-by-default semantics.
        def XML(source = nil, url = nil, encoding = nil, options = nil, # rubocop:disable Naming/MethodName
                **kwargs, &block)
          url, kwargs = split_hash_argument(url, kwargs)
          options, kwargs = split_hash_argument(options, kwargs)
          validate_source!(source)
          validate_encoding!(encoding)
          parse_options = XML::ParseOptions.coerce(options, kwargs)
          yield parse_options if block
          Parser.parse_xml(source, url: url, parse_options: parse_options)
        end

        # Parse HTML (Nokogiri::HTML is the HTML4/libxml2-shaped parser;
        # Moxml's :html4 mode mirrors it). Pass mode: :whatwg to opt into
        # Moxml's WHATWG HTML5 tree builder instead.
        def HTML(source = nil, url = nil, encoding = nil, options = nil, # rubocop:disable Naming/MethodName
                 **kwargs, &block)
          url, kwargs = split_hash_argument(url, kwargs)
          options, kwargs = split_hash_argument(options, kwargs)
          mode = kwargs.delete(:mode) || :html4
          unless %i[html4 whatwg].include?(mode)
            raise UnsupportedError,
                  "unsupported HTML mode #{mode.inspect}; expected :html4 " \
                  "or :whatwg"
          end
          validate_source!(source)
          validate_encoding!(encoding)
          parse_options = XML::ParseOptions.coerce(
            options, kwargs, XML::ParseOptions::DEFAULT_HTML
          )
          yield parse_options if block
          Parser.parse_html(source, url: url, parse_options: parse_options,
                                    mode: mode)
        end

        # Install this module as the top-level ::Nokogiri constant when
        # no other Nokogiri is loaded. Returns true when the shim is
        # installed, false when a different ::Nokogiri (the real gem)
        # already owns the constant — the shim never clobbers it.
        def install! # rubocop:disable Naming/PredicateMethod
          if defined?(::Nokogiri)
            return ::Nokogiri.equal?(self)
          end

          Object.const_set(:Nokogiri, self)
          true
        end

        def installed?
          defined?(::Nokogiri) && ::Nokogiri.equal?(self)
        end

        private

        # Nokogiri's own signature is (source, url, encoding, options);
        # accept the options hash in either positional slot for
        # convenience.
        def split_hash_argument(value, kwargs)
          return [value, kwargs] unless value.is_a?(Hash)

          [nil, value.merge(kwargs)]
        end

        def validate_source!(source)
          return unless source.nil?

          raise ArgumentError, "source must be a String or IO"
        end

        # Moxml honours the XML declaration and UTF-8 input; it does not
        # transcode arbitrary encodings at parse time. Accept the common
        # UTF-8 spellings and refuse the rest rather than decode wrongly.
        def validate_encoding!(encoding)
          return if encoding.nil?

          normalized = encoding.to_s.downcase.delete("-_")
          return if %w[utf8 ascii usascii].include?(normalized)

          raise UnsupportedError,
                "explicit encoding #{encoding.inspect} is not supported; " \
                "encode the source to UTF-8 (or declare the encoding in " \
                "the XML declaration) before parsing"
        end
      end

      # Auto-install when ::Nokogiri is free; a loaded real nokogiri gem
      # is left untouched.
      install!
    end
  end
end
