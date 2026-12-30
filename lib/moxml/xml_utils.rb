# frozen_string_literal: true

require "uri" unless defined?(URI)

module Moxml
  module XmlUtils
    autoload :Encoder, "moxml/xml_utils/encoder"
    DOCTYPE_OPEN = "<!DOCTYPE"
    DOCTYPE_OPEN_SIZE = DOCTYPE_OPEN.length
    DOCTYPE_QUOTES = ['"', "'"].freeze
    private_constant :DOCTYPE_OPEN, :DOCTYPE_OPEN_SIZE, :DOCTYPE_QUOTES
    def encode_entities(text, mode = nil)
      Encoder.new(text, mode).call
    end

    def validate_declaration_version(version)
      return if ::Moxml::Declaration::ALLOWED_VERSIONS.include?(version)

      raise ValidationError, "Invalid XML version: #{version}"
    end

    def validate_declaration_encoding(encoding)
      return if encoding.nil?

      begin
        Encoding.find(encoding)
      rescue ArgumentError
        raise ValidationError, "Invalid encoding: #{encoding}"
      end
    end

    def validate_declaration_standalone(standalone)
      return if standalone.nil?
      return if ::Moxml::Declaration::ALLOWED_STANDALONE.include?(standalone)

      raise ValidationError, "Invalid standalone value: #{standalone}"
    end

    def validate_comment_content(text)
      if text.start_with?("-") || text.end_with?("-")
        raise ValidationError, "XML comment cannot start or end with a hyphen"
      end

      return unless text.include?("--")

      raise ValidationError, "XML comment cannot contain double hyphens (--)"
    end

    # Real documents reuse a handful of distinct element names; the
    # memo turns the per-create regex into a hash probe after the
    # first sight of a name. Capped — hostile vocabularies fall back
    # to the regex. Ractor-capable runtimes keep the memo in
    # Ractor-local storage; the constant exists only where that
    # storage is unavailable (a mutable Hash constant is unshareable).
    VALID_ELEMENT_NAMES = {}.compare_by_identity unless RactorLocal.available?

    def valid_element_names_cache
      if RactorLocal.available?
        # Main Ractor: a module ivar memo (one Ractor.main? probe)
        # instead of a Ractor-local storage fetch on every name.
        return main_valid_element_names_cache if RactorLocal.main?

        RactorLocal.fetch(:__moxml_valid_element_names__) do
          {}.compare_by_identity
        end
      else
        VALID_ELEMENT_NAMES
      end
    end

    # Main-Ractor-only memo (workers take the Ractor-local branch and
    # never touch it, so the unshareable Hash stays on the main
    # Ractor).
    def main_valid_element_names_cache
      @main_valid_element_names_cache ||= {}.compare_by_identity
    end

    def validate_element_name(name)
      cache = valid_element_names_cache
      return if name.is_a?(String) && cache.key?(name)

      if name.is_a?(String) && name.match?(Moxml::RactorLocal.regexp(/^[a-zA-Z_][\w\-.:]*$/))
        cache[name] = true if cache.size < 1024
        return
      end

      raise ValidationError, "Invalid XML element name: #{name}"
    end

    def validate_pi_target(target)
      return if target.is_a?(String) && target.match?(Moxml::RactorLocal.regexp(/^[a-zA-Z_][\w\-.]*$/))

      raise ValidationError,
            "Invalid XML processing instruction target: #{target}"
    end

    def validate_uri(uri, mode: :strict)
      # Empty strings are allowed for default namespace undeclaration (xmlns="").
      return if uri.empty?

      # In lenient mode, accept any string as a namespace URI.
      # Only reject strings containing XML-invalid characters (control characters).
      if mode == :lenient
        if uri.match?(Moxml::RactorLocal.regexp(/[\x00-\x08\x0B\x0C\x0E-\x1F]/))
          raise ValidationError, "Invalid URI: #{uri}"
        end

        return
      end

      # Namespace names must be valid URI-references per RFC 3986
      # (W3C Namespaces in XML, https://www.w3.org/TR/xml-names/).
      # Use split instead of parse to avoid scheme-specific validation
      # that rejects valid opaque URIs like "mailto:bar".
      if defined?(URI::RFC3986_PARSER)
        URI::RFC3986_PARSER.split(uri)
      elsif uri.match?(Moxml::RactorLocal.regexp(/\A[a-zA-Z][a-zA-Z0-9+\-.]*:[^\x00-\x20]*\z/))
        # Minimal validation where URI::RFC3986_PARSER is unavailable
      else
        # Accept relative references and bare paths
        return unless uri.match?(Moxml::RactorLocal.regexp(/[\x00-\x08\x0B\x0C\x0E-\x1F]/))

        raise ValidationError, "Invalid URI: #{uri}"
      end
    rescue URI::InvalidURIError
      raise ValidationError, "Invalid URI: #{uri}"
    end

    def validate_prefix(prefix)
      return if prefix.match?(Moxml::RactorLocal.regexp(/\A[a-zA-Z_][\w.-]*\z/))

      raise ValidationError, "Invalid namespace prefix: #{prefix}"
    end

    def normalize_xml_value(value)
      case value
      when nil then ""
      when true then "true"
      when false then "false"
      else value.to_s
      end
    end

    def validate_entity_reference_name(name)
      # Entity names follow the same pattern as element names
      # They must start with a letter or underscore, followed by letters, digits, hyphens, underscores, periods, or colons
      return if name.is_a?(String) && name.match?(Moxml::RactorLocal.regexp(/^[a-zA-Z_][\w\-.:]*$/))

      raise ValidationError, "Invalid entity reference name: #{name}"
    end

    # Internal subset source text (without the enclosing brackets) of
    # a DOCTYPE declaration (a full DOCTYPE string or a document
    # carrying one); nil when the declaration has no subset or is
    # unterminated. Single quote-aware pass that also skips internal
    # subset comments and PIs (whose bodies may hold brackets); linear,
    # so hostile prolog text cannot make it backtrack.
    def doctype_internal_subset_from_source(source)
      return nil unless source.is_a?(String)

      start = source.index(DOCTYPE_OPEN)
      return nil unless start

      index = start + DOCTYPE_OPEN_SIZE
      quote = nil
      open_index = nil
      while index < source.length
        char = source[index]
        if quote
          quote = nil if char == quote
        elsif DOCTYPE_QUOTES.include?(char)
          quote = char
        elsif char == "["
          open_index = index
          break
        elsif char == ">"
          return nil
        end
        index += 1
      end
      return nil unless open_index

      index = open_index + 1
      while index < source.length
        char = source[index]
        if quote
          quote = nil if char == quote
          index += 1
        elsif DOCTYPE_QUOTES.include?(char)
          quote = char
          index += 1
        elsif source[index, 4] == "<!--"
          close = source.index("-->", index + 4)
          return nil unless close

          index = close + 3
        elsif source[index, 2] == "<?"
          close = source.index("?>", index + 2)
          return nil unless close

          index = close + 2
        elsif char == "]"
          return source[(open_index + 1)...index]
        else
          index += 1
        end
      end
      nil
    end
  end
end
