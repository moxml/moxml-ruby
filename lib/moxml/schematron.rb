# frozen_string_literal: true

module Moxml
  # ISO/IEC 19757-3 (Schematron) validation over the moxml model.
  #
  # Schematron rules are XPath expressions over the document tree.
  # This pure-Ruby validator evaluates them through the XPath 2.0/3.1
  # reference engine (Moxml::XPath2), so it runs on every adapter and
  # supports the XSLT 2.0 query bindings (xslt2/xpath2) used by
  # EN 16931, Peppol, XRechnung and Factur-X schemas. No Saxon or
  # external XSLT processor is required.
  #
  # @example
  #   ctx = Moxml.new(:leptris)
  #   schema = ctx.schematron(<<~SCH)
  #     <schema xmlns="http://purl.oclc.org/dsdl/schematron">
  #       <pattern>
  #         <rule context="item">
  #           <assert id="id-present" test="@id">item needs an id</assert>
  #         </rule>
  #       </pattern>
  #     </schema>
  #   SCH
  #   doc = ctx.parse("<root><item/></root>")
  #   schema.valid?(doc)          # => false
  #   schema.validate(doc).first.message
  module Schematron
    SCHEMATRON_NS = "http://purl.oclc.org/dsdl/schematron"
    XPATH_FUNCTIONS_NS = "http://www.w3.org/2005/xpath-functions"
    XML_SCHEMA_NS = "http://www.w3.org/2001/XMLSchema"

    autoload :Compiler, "moxml/schematron/compiler"
    autoload :Evaluator, "moxml/schematron/evaluator"
    autoload :Schema, "moxml/schematron/schema"

    # Raised when a Schematron schema cannot be parsed or compiled.
    class CompileError < Moxml::Error; end

    # One validation finding. Failed assert findings make a document
    # invalid; successful report findings are informational.
    Finding = Struct.new(
      :kind, :id, :role, :flag, :test, :message, :pattern, :rule,
      :path, :line, :column, keyword_init: true
    )

    module_function

    # Compiles a Schematron schema from an XML string or Moxml::Document.
    #
    # @param source [String, Moxml::Document]
    # @param context [Moxml::Context, nil]
    # @param base_uri [String, nil] base for relative local includes and
    #   document() references (a file path or file:// URI)
    # @param resolver [#call, nil] optional ->(href, base) { content }
    # @param phase [String, nil] default phase override (#DEFAULT/#ALL)
    # @return [Moxml::Schematron::Schema]
    def compile(source, context: nil, base_uri: nil, resolver: nil, phase: nil)
      context ||= Moxml.new
      document = if source.is_a?(Moxml::Document)
                   source
                 else
                   context.parse(source.to_s)
                 end
      Schema.new(
        document,
        context: context,
        base_uri: base_uri,
        resolver: resolver,
        phase: phase,
      )
    end

    # Compiles a Schematron schema from a file path.
    def compile_file(path, context: nil, phase: nil, resolver: nil)
      expanded = File.expand_path(path.to_s)
      compile(
        File.read(expanded),
        context: context,
        base_uri: expanded,
        phase: phase,
        resolver: resolver,
      )
    end
  end
end
