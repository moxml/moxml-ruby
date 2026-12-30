# frozen_string_literal: true

module Moxml
  # Pure-Ruby XSLT 2.0/3.0 execution lane over the XPath 2.0/3.1
  # reference engine ({Moxml::XPath2}).
  #
  # The lane compiles an XSLT 2.0 stylesheet into an instruction tree
  # and runs it without any native XSLT processor: template rules with
  # match patterns, priorities and modes, sequence constructors,
  # grouping, user-defined functions, keys, xsl:analyze-string,
  # xsl:number, xsl:result-document, character maps and XML/HTML/text
  # serialization. Use {Moxml::XSLT.compile} (or `context.xslt` with
  # `version="2.0"`+ stylesheets) to enter this lane.
  module XSLT2
    autoload :XSLT_NAMESPACE, "moxml/xslt2/model"
    autoload :XML_NAMESPACE, "moxml/xslt2/model"
    autoload :TEMP_TREE_NAMESPACE, "moxml/xslt2/model"
    autoload :TEMP_TREE_ELEMENT, "moxml/xslt2/model"
    autoload :TEMP_TREE_PREFIX, "moxml/xslt2/model"
    autoload :Instruction, "moxml/xslt2/model"
    autoload :Pattern, "moxml/xslt2/model"
    autoload :AVT, "moxml/xslt2/model"
    autoload :SortSpec, "moxml/xslt2/model"
    autoload :WithParam, "moxml/xslt2/model"
    autoload :LiteralAttribute, "moxml/xslt2/model"
    autoload :TemplateRule, "moxml/xslt2/model"
    autoload :FunctionParam, "moxml/xslt2/model"
    autoload :FunctionDef, "moxml/xslt2/model"
    autoload :AttributeSetDef, "moxml/xslt2/model"
    autoload :KeyDef, "moxml/xslt2/model"
    autoload :GlobalDecl, "moxml/xslt2/model"
    autoload :StripSpaceRule, "moxml/xslt2/model"
    autoload :TransformResult, "moxml/xslt2/model"
    autoload :MatchInfo, "moxml/xslt2/model"
    autoload :Compiler, "moxml/xslt2/compiler"
    autoload :CompiledStylesheet, "moxml/xslt2/compiler"
    autoload :Runtime, "moxml/xslt2/runtime"
    autoload :Numbering, "moxml/xslt2/numbering"
    autoload :Result, "moxml/xslt2/result_tree"
    autoload :Serializer, "moxml/xslt2/serializer"
    autoload :OutputProperties, "moxml/xslt2/serializer"

    module_function

    # Compile a stylesheet with the Ruby lane.
    #
    # @param stylesheet [String, Moxml::Document] stylesheet XML
    # @param context [Moxml::Context, nil] context used to parse the
    #   stylesheet and included modules (defaults to the default adapter)
    # @param base_uri [String, nil] base URI resolving xsl:import /
    #   xsl:include hrefs and document() relative references
    # @param resolver [#call, nil] callable `(href, base_uri) -> String`
    #   returning module/document content (overrides the filesystem)
    # @return [CompiledStylesheet]
    def compile(stylesheet, context: nil, base_uri: nil, resolver: nil)
      Compiler.new(context: context, base_uri: base_uri,
                   resolver: resolver).compile(stylesheet)
    end
  end
end
