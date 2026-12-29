# frozen_string_literal: true

module Moxml
  module Compat
    module Nokogiri
      # Turns Moxml parse outcomes into the shim's Document + errors shape.
      module Parser
        module_function

        # libxml2/Nokogiri-style prefixed diagnostic, e.g.
        # "1:17: FATAL: Opening and ending tag mismatch: a line 1 and root"
        PREFIXED = /\A(\d+):(\d+): (FATAL|ERROR|WARNING): (.*)\z/m
        BYTE_OFFSET = /at byte (\d+)/
        LEVELS = XML::SyntaxError::LEVELS

        def parse_xml(source, parse_options:, url: nil)
          strict = parse_options.strict?
          context = create_context(strict: strict)
          options = {}
          options[:base_uri] = url if url
          options[:noblanks] = true if parse_options.noblanks?
          begin
            moxml_doc = context.parse(source, options)
            XML::Document.new(moxml_doc, errors: collect_errors(moxml_doc))
          rescue Moxml::ParseError => e
            error = syntax_error(e, source: source)
            raise error if strict

            # Nokogiri's recover mode returns an empty document carrying
            # the parse failure on #errors; mirror that when the engine
            # has no recoverable tree at all.
            XML::Document.new(context.create_document, errors: [error])
          end
        end

        def parse_html(source, parse_options:, mode: :html4, url: nil)
          if parse_options.strict?
            raise UnsupportedError,
                  "strict HTML parsing is not supported: Moxml's HTML " \
                  "parser is recover-only; remove config.strict"
          end

          context = create_context(strict: false)
          options = { mode: mode }
          options[:base_uri] = url if url
          begin
            moxml_doc = context.parse_html(source, options)
            moxml_doc.base_uri = url if url
            HTML::Document.new(moxml_doc, errors: collect_errors(moxml_doc))
          rescue Moxml::ParseError => e
            HTML::Document.new(context.create_document,
                               errors: [syntax_error(e, source: source)])
          end
        end

        def create_context(strict:)
          adapter = Moxml::Compat::Nokogiri.adapter
          effective = adapter || Moxml::Config.default.adapter_name
          if effective == :nokogiri && Moxml::Compat::Nokogiri.installed?
            raise UnsupportedError,
                  "the :nokogiri Moxml adapter needs the real nokogiri gem, " \
                  "which cannot load while this shim owns ::Nokogiri; set " \
                  "Moxml::Compat::Nokogiri.adapter to another Moxml adapter or " \
                  "load the real nokogiri gem before requiring the shim"
          end

          Moxml.new(adapter) { |config| config.strict_parsing = strict }
        end

        # Collect every diagnostic the adapter recorded, from both the
        # parse_errors strings and the parse_diagnostics records, and
        # deduplicate the overlap between the two surfaces.
        def collect_errors(moxml_doc)
          errors = []
          seen = {}
          add = lambda do |error|
            key = [error.line, error.column, unprefixed(error.message)]
            next if seen[key]

            seen[key] = true
            errors << error
          end

          moxml_doc.parse_errors.each do |raw|
            add.call(error_from_string(raw.to_s))
          end
          moxml_doc.parse_diagnostics.each do |diagnostic|
            if diagnostic.is_a?(Hash)
              add.call(
                error_from_string(diagnostic[:message].to_s,
                                  line: diagnostic[:line],
                                  column: diagnostic[:column]),
              )
            else
              add.call(error_from_string(diagnostic.to_s))
            end
          end
          errors
        end

        def error_from_string(raw, line: nil, column: nil)
          match = Moxml::RactorLocal.regexp(PREFIXED).match(raw)
          if match
            XML::SyntaxError.new(raw,
                                 line: match[1].to_i,
                                 column: match[2].to_i,
                                 level: LEVELS.fetch(match[3], 2))
          else
            XML::SyntaxError.new(raw, line: line, column: column, level: 2)
          end
        end

        def syntax_error(error, source: nil)
          raw = clean_message(error)
          match = Moxml::RactorLocal.regexp(PREFIXED).match(raw)
          if match
            XML::SyntaxError.new(raw,
                                 line: match[1].to_i,
                                 column: match[2].to_i,
                                 level: LEVELS.fetch(match[3], 2),
                                 source: error.source)
          else
            line = error.line
            column = error.column
            if line.nil? && source.is_a?(String)
              line, column = line_column_for_byte(source, raw)
            end
            XML::SyntaxError.new(raw,
                                 line: line,
                                 column: column,
                                 level: 3,
                                 source: error.source)
          end
        end

        # Engines that report a byte offset ("... at byte 16") rather
        # than line/column: derive the position from the source.
        def line_column_for_byte(source, message)
          match = Moxml::RactorLocal.regexp(BYTE_OFFSET).match(message)
          return [nil, nil] unless match

          offset = match[1].to_i
          prefix = source.byteslice(0, offset) || source
          line = prefix.count("\n") + 1
          last_newline = prefix.rindex("\n")
          column = last_newline ? offset - last_newline : offset + 1
          [line, column]
        end

        # Moxml::ParseError#to_s appends "  Line:/Column:/Source:/Hint:"
        # detail lines; the shim reports those as fields instead.
        def clean_message(error)
          error.message.to_s.gsub(
            Moxml::RactorLocal.regexp(/\n  (?:Line|Column|Source|Hint): .*/),
            "",
          )
        end

        def unprefixed(message)
          match = Moxml::RactorLocal.regexp(PREFIXED).match(message.to_s)
          match ? match[4] : message.to_s
        end
      end
    end
  end
end
