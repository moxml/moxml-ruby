# frozen_string_literal: true

module Moxml
  # DTD validation (issue #917): a pure-Ruby XML 1.0 DTD parser and
  # validating engine with xmllint --valid parity for the xmlts invalid
  # corpus.
  #
  #     doc = Moxml.parse(xml, base_uri: path)
  #     doc.dtd_valid?               # => true/false
  #     doc.dtd_errors               # => [Moxml::DTD::ValidationError]
  #     doc.validate_dtd!            # raises Moxml::DTD::ValidationError
  #     Moxml::DTD.valid?(doc)       # module-level equivalents
  #     Moxml::DTD.validate(doc)
  #
  # Documents are validated against their DOCTYPE's internal subset and
  # external SYSTEM/PUBLIC subset (resolved relative to the document's
  # base URI). A document with no DTD fails with "no DTD found", matching
  # `xmllint --valid`.
  module DTD
    XML_WHITESPACE = [" ", "\t", "\n", "\r"].freeze
    PREDEFINED_ENTITIES = {
      "amp" => "&", "lt" => "<", "gt" => ">",
      "quot" => '"', "apos" => "'"
    }.freeze

    autoload :ValidationError, "moxml/dtd/error"
    autoload :NameProduction, "moxml/dtd/name"
    autoload :ContentModel, "moxml/dtd/content_model"
    autoload :Model, "moxml/dtd/model"
    autoload :Reader, "moxml/dtd/reader"
    autoload :Resolver, "moxml/dtd/resolver"
    autoload :SourceEncoding, "moxml/dtd/encoding"
    autoload :SourceTree, "moxml/dtd/source_tree"
    autoload :Parser, "moxml/dtd/parser"
    autoload :Validator, "moxml/dtd/validator"
    autoload :Location, "moxml/dtd/model"
    autoload :ElementDecl, "moxml/dtd/model"
    autoload :AttDef, "moxml/dtd/model"
    autoload :EntityDecl, "moxml/dtd/model"
    autoload :NotationDecl, "moxml/dtd/model"

    class << self
      # Returns every finding for +document+ (empty when valid).
      def validate(document, **options)
        if options[:materialize_defaults] || options[:apply_defaults]
          apply_defaults(
            document,
            **options.slice(:base_uri, :source, :resolver),
          )
        end
        Validator.new(document, options).validate
      end

      # True when the document is DTD-valid.
      def valid?(document, **options)
        validate(document, **options).empty?
      end

      # Materialize declared attribute defaults (#FIXED values included)
      # onto the document's DOM elements. Returns the number of attributes
      # added.
      def apply_defaults(document, **options)
        Validator.new(document, options).apply_defaults
      end

      # Compile a standalone DTD source (internal-subset markup) into a
      # declarations model. Returns [model, findings].
      def parse(source, **options)
        model = Model.new
        parser = Parser.new(model, options)
        parser.parse_internal_subset(source.to_s, base_uri: options[:base_uri])
        [model, model.findings.dup]
      end
    end
  end
end
