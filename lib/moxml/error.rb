# frozen_string_literal: true

module Moxml
  # Base error class for all Moxml errors
  class Error < StandardError; end

  # Error raised when parsing XML fails
  class ParseError < Error
    attr_reader :line, :column, :source, :offset

    # +line+ and +column+ are 1-based positions where the engine reports
    # them; +offset+ is the byte offset of the failure in the parsed
    # source where the engine reports it. Each is nil when unavailable.
    def initialize(message, line: nil, column: nil, source: nil, offset: nil)
      @line = line
      @column = column
      @source = source
      @offset = offset
      super(message)
    end

    def to_s
      msg = super
      msg += "\n  Line: #{@line}" if @line
      msg += "\n  Column: #{@column}" if @column
      msg += "\n  Source: #{@source.inspect}" if @source
      msg += "\n  Hint: #{hint}"
      msg
    end

    # The guidance #to_s appends; format faces override it to name
    # their own syntax.
    def hint
      "Check XML syntax and ensure all tags are properly closed"
    end
  end

  # Error raised when parsing a data format (YAML, JSON or TOML)
  # fails (moxml#941, moxml#942). A ParseError, so one rescue covers
  # XML and the format faces; +format+ names the face (:yaml, :json,
  # :toml) and the position fields carry the engine's report where the
  # engine has one: YAML reports line/column, JSON reports the byte
  # offset (line/column are derived from it), TOML reports
  # line/column plus the byte span's start as offset.
  #
  # +reason+ is the stable machine-readable class of the failure
  # (moxml#1002): :duplicate_key (strict JSON duplicate object key),
  # :depth_limit (nesting depth bound), :invalid_utf8 (input is not
  # valid UTF-8) or :syntax (any other grammar failure). nil when the
  # engine reports a failure the model does not classify.
  class FormatParseError < ParseError
    attr_reader :format, :reason

    def initialize(message, format:, line: nil, column: nil,
                   source: nil, offset: nil, reason: nil)
      @format = format
      @reason = reason
      super(message, line: line, column: column, source: source,
                     offset: offset)
    end

    def hint
      "Check #{@format.to_s.upcase} syntax and ensure the document " \
        "is well formed"
    end
  end

  # Error raised when serializing a value to YAML, JSON or TOML fails:
  # an unsupported value, a cycle, a non-table TOML root, or an
  # encoding the engine refuses. +format+ names the face; +path+ is
  # the JSONPath-style location the model refused, when known
  # (moxml#1002: a non-finite number refused by the JSON face).
  class FormatSerializationError < Error
    attr_reader :format, :path

    def initialize(message, format: nil, path: nil)
      @format = format
      @path = path
      super(message)
    end

    def to_s
      msg = super
      msg += "\n  Format: #{@format.to_s.upcase}" if @format
      msg += "\n  Path: #{@path}" if @path
      msg
    end
  end

  # Error raised when XPath expression evaluation fails
  class XPathError < Error
    attr_reader :expression, :adapter, :node

    def initialize(message, expression: nil, adapter: nil, node: nil)
      @expression = expression
      @adapter = adapter
      @node = node
      super(message)
    end

    def to_s
      msg = super
      msg += "\n  Expression: #{@expression}" if @expression
      msg += "\n  Adapter: #{@adapter}" if @adapter
      msg += "\n  Node: <#{@node.name}>" if @node.is_a?(Element) || @node.is_a?(Attribute)
      msg += "\n  Hint: Verify XPath syntax and ensure the adapter supports the expression"
      msg
    end
  end

  # Error raised when XML validation fails
  class ValidationError < Error
    attr_reader :node, :constraint, :value

    def initialize(message, node: nil, constraint: nil, value: nil)
      @node = node
      @constraint = constraint
      @value = value
      super(message)
    end

    def to_s
      msg = super
      # Only add extra details if any were provided
      has_details = (@node.is_a?(Element) || @node.is_a?(Attribute)) || @constraint || @value
      if has_details
        msg += "\n  Node: <#{@node.name}>" if @node.is_a?(Element) || @node.is_a?(Attribute)
        msg += "\n  Constraint: #{@constraint}" if @constraint
        msg += "\n  Value: #{@value.inspect}" if @value
        msg += "\n  Hint: Ensure the value meets XML specification requirements"
      end
      msg
    end
  end

  # Error raised when namespace operations fail
  class NamespaceError < Error
    attr_reader :prefix, :uri, :element

    def initialize(message, prefix: nil, uri: nil, element: nil)
      @prefix = prefix
      @uri = uri
      @element = element
      super(message)
    end
  end

  # Error raised when adapter operations fail
  class AdapterError < Error
    attr_reader :adapter_name, :operation, :native_error

    def initialize(message, adapter: nil, operation: nil, native_error: nil)
      @adapter_name = adapter
      @operation = operation
      @native_error = native_error
      super(message)
    end

    def to_s
      msg = super
      msg += "\n  Adapter: #{@adapter_name}" if @adapter_name
      msg += "\n  Operation: #{@operation}" if @operation
      if @native_error
        msg += "\n  Native Error: #{@native_error.class.name}: #{@native_error.message}"
      end
      msg += "\n  Hint: Ensure the adapter gem is properly installed and compatible"
      msg
    end
  end

  # Error raised when document structure is invalid
  class DocumentStructureError < Error
    attr_reader :attempted_operation, :current_state

    def initialize(message, operation: nil, state: nil)
      @attempted_operation = operation
      @current_state = state
      super(message)
    end

    def to_s
      msg = super
      msg += "\n  Operation: #{@attempted_operation}" if @attempted_operation
      msg += "\n  Current State: #{@current_state}" if @current_state
      msg += "\n  Hint: Ensure the document structure follows XML specifications"
      msg
    end
  end

  # Error raised when a feature is not implemented by an adapter
  class NotImplementedError < Error
    attr_reader :feature, :adapter

    def initialize(message = nil, feature: nil, adapter: nil)
      @feature = feature
      @adapter = adapter
      message ||= "Feature not implemented"
      super(message)
    end

    def to_s
      msg = super
      msg += "\n  Feature: #{@feature}" if @feature
      msg += "\n  Adapter: #{@adapter}" if @adapter
      msg += "\n  Hint: This feature may not be supported by the current adapter"
      msg
    end
  end

  # Error raised when XSLT compilation or transformation fails
  class XsltError < Error; end

  # Base error for a parse-policy violation (the untrusted-document
  # profile, processing model §Security: the untrusted-document profile).
  # The typed subclasses name each refusal; #reason is the stable
  # snake_case code shared with the attack corpus and the other runtimes.
  class ParsePolicyError < Error
    attr_reader :reason, :limit, :detail

    def initialize(message, reason: nil, limit: nil, detail: nil)
      @reason = reason
      @limit = limit
      @detail = detail
      super(message)
    end

    def to_s
      msg = super
      msg += "\n  Reason: #{@reason}" if @reason
      msg += "\n  Limit: #{@limit}" if @limit
      msg += "\n  Detail: #{@detail}" if @detail
      msg
    end
  end

  # DOCTYPE declaration under allow_doctype: false.
  class DoctypeForbiddenError < ParsePolicyError
    def initialize(message = "DOCTYPE is forbidden by the parse policy",
                   reason: :doctype_forbidden, **extra)
      super
    end
  end

  # External entity, parameter entity or external DTD subset — never resolved.
  class ExternalEntityError < ParsePolicyError
    def initialize(message = "external entities are never resolved",
                   reason: :external_entity, **extra)
      super
    end
  end

  # Entity expansion exceeded max_entity_expansion (or nested too deeply / cycled).
  class EntityLimitError < ParsePolicyError
    def initialize(message = "entity expansion limit exceeded",
                   reason: :entity_limit, **extra)
      super
    end
  end

  # Element nesting exceeded max_depth.
  class DepthLimitError < ParsePolicyError
    def initialize(message = "element nesting depth limit exceeded",
                   reason: :depth_limit, **extra)
      super
    end
  end

  # Input bytes are not valid in their declared encoding.
  class InvalidEncodingError < ParsePolicyError
    def initialize(message = "input is not valid in its declared encoding",
                   reason: :invalid_encoding, **extra)
      super
    end
  end

  # A reference to an entity that is not declared (or not predefined).
  class UndefinedEntityError < ParsePolicyError
    def initialize(message = "undefined entity reference",
                   reason: :undefined_entity, **extra)
      super
    end
  end

  # A namespace prefix is used but not bound in scope.
  class UnboundPrefixError < ParsePolicyError
    def initialize(message = "unbound namespace prefix",
                   reason: :unbound_prefix, **extra)
      super
    end
  end

  # Two attributes on one element share the same expanded name.
  class DuplicateAttributeError < ParsePolicyError
    def initialize(message = "duplicate attribute",
                   reason: :duplicate_attribute, **extra)
      super
    end
  end

  # Reserved-prefix or namespace-binding rule violated.
  class NamespaceViolationError < ParsePolicyError
    def initialize(message = "invalid namespace binding",
                   reason: :namespace_violation, **extra)
      super
    end
  end

  # Raised when a catalog resolution or an external resource load fails
  # under Moxml::Catalog (moxml#918). +uri+ names the location that
  # could not be resolved or read; +reason+ is a stable code
  # (:resource_error, :network_disabled, :local_file_disabled,
  # :unresolved_dtd, :unsupported_scheme).
  class CatalogError < Error
    attr_reader :uri, :reason

    def initialize(message, uri: nil, reason: nil)
      @uri = uri
      @reason = reason
      super(message)
    end

    def to_s
      msg = super
      msg += "\n  URI: #{@uri}" if @uri
      msg += "\n  Reason: #{@reason}" if @reason
      msg
    end
  end

  # Raised when XInclude processing encounters a fatal error
  # (moxml#918): an inclusion loop, a malformed xi:include or
  # xi:fallback element, or an unhandled resource error. #reason names
  # the class (:resource_error, :malformed_include, :inclusion_loop,
  # :fatal_error); #href is the include's href when known.
  class XIncludeError < Error
    attr_reader :reason, :href

    def initialize(message, reason: nil, href: nil)
      @reason = reason
      @href = href
      super(message)
    end

    def to_s
      msg = super
      msg += "\n  Reason: #{@reason}" if @reason
      msg += "\n  Href: #{@href}" if @href
      msg
    end
  end

  # Raised when a schema cannot be compiled (moxml#1004): the JSON
  # Schema face's schema source, the TOML-mapped schema, or a schema
  # face's engine refusal. +format+ names the schema dialect or face
  # (:json, :toml); +line+ / +column+ / +offset+ carry the engine's
  # position where it reports one and stay nil where it does not.
  class SchemaError < Error
    attr_reader :format, :line, :column, :offset, :reason

    def initialize(message, format: nil, line: nil, column: nil,
                   offset: nil, reason: nil)
      @format = format
      @line = line
      @column = column
      @offset = offset
      @reason = reason
      super(message)
    end

    def to_s
      msg = super
      msg += "\n  Format: #{@format.to_s.upcase}" if @format
      msg += "\n  Line: #{@line}" if @line
      msg += "\n  Column: #{@column}" if @column
      msg += "\n  Offset: #{@offset}" if @offset
      msg += "\n  Reason: #{@reason}" if @reason
      msg
    end
  end

  # Raised by the engine registry (moxml#1005) for a manifest or
  # selection failure. +engine+ names the engine involved and +reason+
  # is the stable code (:invalid_manifest, :manifest_version,
  # :manifest_unreadable, :unknown_engine, :spi_version,
  # :unavailable, :override_not_a_candidate, :missing_feature,
  # :no_engine).
  class EngineError < Error
    attr_reader :engine, :reason

    def initialize(message = nil, engine: nil, reason: nil)
      @engine = engine
      @reason = reason
      super(message || "engine error")
    end

    def to_s
      msg = super
      msg += "\n  Engine: #{@engine}" if @engine
      msg += "\n  Reason: #{@reason}" if @reason
      msg
    end
  end

  # Raised when no eligible backend serves a format (or a feature).
  class EngineSelectionError < EngineError; end

  # Raised when an engine's capability manifest speaks an SPI version
  # this moxml does not support.
  class EngineCompatibilityError < EngineError; end
end
