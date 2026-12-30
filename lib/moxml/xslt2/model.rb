# frozen_string_literal: true

module Moxml
  module XSLT2
    XSLT_NAMESPACE = "http://www.w3.org/1999/XSL/Transform"
    XML_NAMESPACE = "http://www.w3.org/XML/1998/namespace"
    TEMP_TREE_NAMESPACE = "urn:moxml:xslt2:temporary-tree"
    TEMP_TREE_ELEMENT = "temporary-tree"
    TEMP_TREE_PREFIX = "moxml-xslt-tmp"

    # A compiled instruction: static attributes/facts live in +attrs+
    # and +meta+, nested sequence constructors in +children+.
    Instruction = Struct.new(:kind, :attrs, :children, :meta, keyword_init: true)

    # A compiled match pattern: one or more alternatives, each a
    # selection expression evaluated from the document root.
    class Pattern
      Alternative = Struct.new(:expression_ast, :priority, :source,
                               keyword_init: true)

      attr_reader :alternatives, :source

      def initialize(alternatives, source: nil)
        @alternatives = alternatives
        @source = source
      end

      def priority
        alternatives.map(&:priority).max
      end
    end

    # A compiled attribute value template: an array of [:text, string]
    # and [:expr, ast] segments.
    AVT = Struct.new(:segments, :source, keyword_init: true) do
      def literal?
        segments.all? { |kind, _| kind == :text }
      end

      def literal
        segments.map { |_, text| text }.join
      end
    end

    SortSpec = Struct.new(:select_ast, :order_avt, :data_type_avt,
                          :collation_avt, :lang_avt, :stable_avt,
                          keyword_init: true)

    WithParam = Struct.new(:name, :select_ast, :content, :as_type, :tunnel,
                           keyword_init: true)

    LiteralAttribute = Struct.new(:name, :prefix, :namespace_uri, :avt,
                                  keyword_init: true)

    TemplateRule = Struct.new(:patterns, :name, :modes, :priority, :params,
                              :body, :import_precedence, :order,
                              keyword_init: true)

    FunctionParam = Struct.new(:name, :as_type, :select_ast, :content,
                               keyword_init: true)

    FunctionDef = Struct.new(:name, :lexical_name, :params, :as_type, :body,
                             :import_precedence, :order, keyword_init: true)

    AttributeSetDef = Struct.new(:name, :use_attribute_sets, :instructions,
                                 :import_precedence, :order,
                                 keyword_init: true)

    KeyDef = Struct.new(:name, :match_pattern, :use_ast, :collation,
                        :import_precedence, :order, keyword_init: true)

    GlobalDecl = Struct.new(:kind, :name, :select_ast, :content, :as_type,
                            :import_precedence, :order, keyword_init: true)

    StripSpaceRule = Struct.new(:kind, :prefix, :local, :precedence, :order,
                                keyword_init: true)

    TransformResult = Struct.new(
      :output, :output_method, :documents, keyword_init: true
    )
    MatchInfo = Struct.new(:rule, :priority, :precedence, :order, keyword_init: true)
  end
end
