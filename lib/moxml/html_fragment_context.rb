# frozen_string_literal: true

module Moxml
  # A WHATWG fragment parsing context: the context element's tag name
  # and namespace. Built from the html5lib test format (`"body"`,
  # `"td"`, `"svg path"`, `"math mtext"`) or a tag name/symbol in the
  # HTML namespace (`:body`, :"svg path").
  #
  # The context element governs tokenizer state, insertion mode and
  # foreign-content integration points in the WHATWG fragment parsing
  # algorithm (issue #915).
  class HtmlFragmentContext
    SVG_NAMESPACE = "http://www.w3.org/2000/svg"
    MATHML_NAMESPACE = "http://www.w3.org/1998/Math/MathML"
    XHTML_NAMESPACE = "http://www.w3.org/1999/xhtml"

    NAMESPACE_PREFIXES = {
      "html" => nil,
      "svg" => SVG_NAMESPACE,
      "math" => MATHML_NAMESPACE,
    }.freeze

    TAG_NAME_RE = /\A[A-Za-z][A-Za-z0-9_-]*\z/

    attr_reader :tag, :namespace_uri

    # Parses a fragment context specification.
    #
    # @param context_tag [String, Symbol] a tag name in the HTML
    #   namespace, or "<prefix> <tag>" with prefix `html`, `svg`, or
    #   `math` (html5lib's `#document-fragment` format)
    # @param adapter [String, Symbol, nil] adapter name for errors
    # @return [Moxml::HtmlFragmentContext]
    # @raise [Moxml::AdapterError] when the namespace prefix is
    #   unknown or the tag name is malformed
    def self.parse(context_tag, adapter: nil)
      source = context_tag.to_s.strip
      prefix, tag = split_context(source, adapter)
      namespace_uri = resolve_namespace(prefix, source, adapter)
      validate_tag!(tag, source, adapter)
      tag = tag.downcase if namespace_uri.nil?
      new(tag, namespace_uri)
    end

    def self.split_context(source, adapter)
      parts = source.split(Moxml::RactorLocal.regexp(/\s+/), 2)
      if parts.empty? || parts.first.empty?
        raise invalid_context(source, adapter)
      end

      if parts.length == 1
        [nil, parts.first]
      else
        [parts.first.downcase, parts.last]
      end
    end
    private_class_method :split_context

    def self.resolve_namespace(prefix, source, adapter)
      return nil if prefix.nil?

      NAMESPACE_PREFIXES.fetch(prefix) do
        raise Moxml::AdapterError.new(
          "unknown HTML fragment context namespace #{prefix.inspect} " \
          "(supported: #{NAMESPACE_PREFIXES.keys.join(', ')}; got #{source.inspect})",
          adapter: adapter, operation: "parse_html_fragment",
        )
      end
    end
    private_class_method :resolve_namespace

    def self.validate_tag!(tag, source, adapter)
      return if tag&.match?(Moxml::RactorLocal.regexp(TAG_NAME_RE))

      raise invalid_context(source, adapter)
    end
    private_class_method :validate_tag!

    def self.invalid_context(source, adapter)
      Moxml::AdapterError.new(
        "invalid HTML fragment context #{source.inspect} " \
        "(expected a tag name, optionally prefixed with html, svg, or math)",
        adapter: adapter, operation: "parse_html_fragment",
      )
    end
    private_class_method :invalid_context

    def initialize(tag, namespace_uri)
      @tag = tag
      @namespace_uri = namespace_uri
    end

    def html?
      namespace_uri.nil? || namespace_uri == XHTML_NAMESPACE
    end

    def foreign?
      !html?
    end

    def svg?
      namespace_uri == SVG_NAMESPACE
    end

    def mathml?
      namespace_uri == MATHML_NAMESPACE
    end

    # The html5lib `#document-fragment` spelling of this context.
    def to_s
      case namespace_uri
      when SVG_NAMESPACE then "svg #{tag}"
      when MATHML_NAMESPACE then "math #{tag}"
      else tag
      end
    end
  end
end
