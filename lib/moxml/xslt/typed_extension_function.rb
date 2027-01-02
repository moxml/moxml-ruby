# frozen_string_literal: true

module Moxml
  module XSLT
    # A typed extension function for the native XSLT engine
    # (moxml-rs 0.1.31 TypedExtensionFunctions).
    #
    # Resolution is by namespace URI + local name: a prefixed call
    # +prefix:local(...)+ in the stylesheet resolves +prefix+ through
    # the calling instruction's in-scope namespace bindings and matches
    # +namespace_uri+ and +local_name+. An unprefixed call matches an
    # unqualified declaration.
    #
    #     double = Moxml::XSLT::TypedExtensionFunction.new(
    #       "urn:my", "double",
    #       ->(call) { call.arg_number(0) * 2 },
    #       arity: 1
    #     )
    #
    #     pick = Moxml::XSLT::TypedExtensionFunction.new(
    #       "urn:my", "pick",
    #       ->(call) { [call.arg_nodes(0).last] }
    #     )
    #
    #     counter = Moxml::XSLT::TypedExtensionFunction.new(
    #       "urn:my", "counter",
    #       ->(call, state) { state[:n] += 1; state[:n].to_s },
    #       init: -> { { n: 0 } }
    #     )
    #
    # The callback receives a {Moxml::Native::FunctionCall} exposing
    # +arg_count+, +arg_kind+ (+:string+, +:number+, +:boolean+,
    # +:node_set+, +:sequence+, +:other+), +arg_string+, +arg_number+,
    # +arg_boolean+, +arg_type_name+, +arg_node_count+, +arg_node+,
    # +arg_nodes+, +arg_item_count+, +arg_item_string+, +context_node+,
    # +current_node+, +context_position+, +context_size+ and
    # +namespace_uri(prefix)+. Node arguments are call-scoped
    # {Moxml::Native::FunctionNode} handles (+kind+, +name+, +text+)
    # that are only valid for the duration of that callback.
    #
    # Return values map to moxml-rs FunctionValue:
    #
    # * nil -> Empty (empty string)
    # * String -> String
    # * Numeric -> Number
    # * true/false -> Boolean
    # * FunctionNode or Array of FunctionNode (from the same call) ->
    #   node-set
    #
    # A stateful declaration (+init:+ callable) gets a fresh state
    # object per transform; the callback receives +(call, state)+.
    # Raise {Moxml::XSLT::ExtensionError} to attach an XPath/XSLT error
    # code (for example +FOER0000+); any other Ruby exception fails the
    # transform with the default code.
    class TypedExtensionFunction
      NCNAME = Moxml::RactorLocal.regexp(/\A[_\p{L}][_\p{L}\p{N}.-]*\z/u)

      attr_reader :namespace_uri, :local_name, :arity

      # Accepts:
      # * +new(namespace_uri, local_name, callback = nil, arity:, init:, &block)+
      # * +new(local_name, callback = nil, arity:, init:, &block)+ (unqualified)
      # * +new("{namespace}local", callback = nil, arity:, init:, &block)+
      def initialize(namespace_uri, local_name = nil, callback = nil,
                     arity: nil, init: nil, &block)
        namespace, local, callable = resolve_declaration(
          namespace_uri, local_name, callback, block
        )
        @namespace_uri = namespace.to_s
        @local_name = local.to_s
        @callback = callable
        @init = init
        validate!
        @arity = Moxml::XSLT.normalize_arity(qualified_name, arity)
      end

      # Declares an unqualified typed extension function (empty namespace
      # URI; matches an unprefixed call).
      def self.unqualified(local_name, callback = nil, arity: nil, init: nil,
                           &block)
        new("", local_name, callback, arity: arity, init: init, &block)
      end

      # Builds a typed declaration from a native-style spec Hash.
      # @api private
      def self.from_spec(spec, key: nil)
        hash = spec.transform_keys(&:to_s)
        namespace = hash["namespace_uri"] || hash["namespace"] ||
          hash["namespace_url"] || hash["ns"]
        local = hash["local_name"] || hash["local"] || hash["name"]
        if key
          if (match = key.to_s.match(Moxml::RactorLocal.regexp(/\A\{([^}]*)\}(.+)\z/)))
            namespace = match[1] if namespace.nil? || namespace.to_s.empty?
            local ||= match[2]
          elsif local.nil?
            local = key.to_s
          end
        end
        if local.is_a?(String) &&
            (match = local.match(Moxml::RactorLocal.regexp(/\A\{([^}]*)\}(.+)\z/)))
          namespace ||= match[1]
          local = match[2]
        end
        callback = hash["callback"] || hash["callable"] || hash["call"] ||
          hash["proc"] || hash["fn"]
        init = hash["init"] || hash["state_init"]
        new(namespace.to_s, local, callback, arity: hash["arity"], init: init)
      end

      def qualified_name
        return @local_name if @namespace_uri.empty?

        "{#{@namespace_uri}}#{@local_name}"
      end

      def name
        qualified_name
      end

      def stateful?
        !@init.nil?
      end

      def arity_description
        Moxml::XSLT.describe_arity(@arity)
      end

      # Native-binding spec consumed by moxml-rs TypedExtensionFunction
      # registration.
      def to_h
        spec = {
          namespace_uri: @namespace_uri,
          namespace: @namespace_uri,
          local_name: @local_name,
          callback: @callback,
        }
        spec[:arity] = @arity unless @arity.nil?
        spec[:init] = @init unless @init.nil?
        spec
      end
      alias to_native_spec to_h

      # Invokes the Ruby callback directly (arity/return conversion is
      # enforced by the native bridge during a transform).
      def invoke(call, state = nil)
        stateful? ? @callback.call(call, state) : @callback.call(call)
      end

      def inspect
        state = stateful? ? " stateful" : ""
        "#<Moxml::XSLT::TypedExtensionFunction #{qualified_name.inspect} " \
          "arity=#{arity_description}#{state}>"
      end

      private

      def resolve_declaration(namespace_uri, local_name, callback, block)
        if local_name.is_a?(String) || local_name.is_a?(Symbol)
          namespace = namespace_uri.to_s
          local = local_name.to_s
          callable = callback || block
        elsif local_name.nil? || local_name.respond_to?(:call)
          callable = (local_name.respond_to?(:call) ? local_name : callback) || block
          text = namespace_uri.to_s
          if (match = text.match(Moxml::RactorLocal.regexp(/\A\{([^}]*)\}(.+)\z/)))
            namespace = match[1]
            local = match[2]
          else
            namespace = ""
            local = text
          end
        else
          raise ArgumentError, "local_name must be a String or Symbol"
        end
        [namespace, local, callable]
      end

      def validate!
        unless @namespace_uri.is_a?(String) && !@namespace_uri.include?("\0")
          raise ArgumentError,
                "invalid extension function namespace URI: must be a String " \
                "without NUL bytes"
        end
        unless @local_name.match?(NCNAME)
          raise ArgumentError,
                "invalid extension function local name `#{@local_name}`: " \
                "must be an XML NCName"
        end
        if @namespace_uri.empty? &&
            Moxml::XSLT.standard_function_name?(@local_name)
          raise ArgumentError,
                "extension function `#{@local_name}` collides with a " \
                "standard XPath/XSLT function"
        end
        unless @callback.respond_to?(:call)
          raise ArgumentError, "callback must be callable (or pass a block)"
        end
        return if @init.nil? || @init.respond_to?(:call)

        raise ArgumentError, "init must be callable"
      end
    end
  end
end
