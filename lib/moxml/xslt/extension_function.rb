# frozen_string_literal: true

module Moxml
  module XSLT
    # A custom extension function for the pure-Ruby XSLT 2.0/3.0 lane.
    #
    # Mirrors the moxml-rs `ExtensionFunction` contract: a string-valued
    # callback callable from select expressions, predicates, AVTs and
    # xsl:if tests; an exact or ranged arity (0-32); an XML NCName or
    # prefix:local QName name that may not shadow a standard XPath/XSLT
    # function; and errors that name the function.
    #
    #     fn = Moxml::XSLT::ExtensionFunction.new(
    #       "shout", ->(args) { args[0].upcase }, arity: 1)
    #     sheet = Moxml::XSLT.compile(stylesheet, functions: { "shout" => fn })
    #
    # Exceptions raised by the callback and non-String returns surface
    # as Moxml::XsltError naming the function (the Ruby analogue of the
    # Rust trampoline's panic containment).
    class ExtensionFunction
      MAX_ARITY = 32

      STANDARD_XSLT_FUNCTION_NAMES = %w[
        current current-group current-grouping-key key document doc
        doc-available regex-group generate-id system-property
        element-available function-available current-match-mode
        unparsed-text unparsed-text-available unparsed-text-lines
      ].freeze

      attr_reader :name, :arity

      def initialize(name, callback = nil, arity: nil, &block)
        callback ||= block
        unless callback.respond_to?(:call)
          raise ArgumentError, "callback must be callable (or pass a block)"
        end

        @name = Moxml::XSLT.validate_function_name(name)
        @arity = Moxml::XSLT.normalize_arity(@name, arity)
        @callback = callback
      end

      # Human-readable arity description used in error messages.
      def arity_description
        Moxml::XSLT.describe_arity(@arity)
      end

      # Invokes the callback with stringified XPath arguments.
      # Validates arity before running, wraps callback exceptions and
      # rejects non-String results with Moxml::XsltError naming the
      # function.
      def invoke(args)
        unless Moxml::XSLT.arity_accepts?(@arity, args.length)
          raise Moxml::XsltError,
                "extension function `#{@name}`: expects #{arity_description}, " \
                "got #{args.length}"
        end

        result = @callback.call(args)
        unless result.is_a?(String)
          raise Moxml::XsltError,
                "extension function `#{@name}` must return a String, " \
                "got #{result.class}"
        end

        result
      rescue Moxml::XsltError
        raise
      rescue StandardError => e
        raise Moxml::XsltError, "extension function `#{@name}`: #{e.message}"
      end

      # Alias of #invoke.
      def call(args)
        invoke(args)
      end

      def inspect
        "#<Moxml::XSLT::ExtensionFunction #{@name.inspect} arity=#{arity_description}>"
      end
    end
  end
end
