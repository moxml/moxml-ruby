# frozen_string_literal: true

module Moxml
  # The untrusted-document profile (processing model §Security: the
  # untrusted-document profile): a parse-time policy over the XML document
  # face. The option names and limits mirror moxml-rs `ParserPolicy` and
  # moxml-py `parse(..., allow_doctype=, max_entity_expansion=, max_depth=)`.
  #
  #   Moxml.parse(xml, policy: :untrusted)
  #   Moxml.parse(xml, policy: Moxml::ParsePolicy::UNTRUSTED)
  #   Moxml.parse(xml, allow_doctype: false, max_depth: 128)
  #   Moxml::ParsePolicy.untrusted(max_entity_expansion: 65_536)
  #
  # The policy is opt-in in moxml-ruby: a parse with none of the policy
  # options (`policy:`, `allow_doctype:`, `max_entity_expansion:`,
  # `max_depth:`) keeps the facade's existing default behaviour, including
  # DOCTYPE-bearing documents. Passing any policy option enables the
  # profile with the safe defaults below and applies the explicit
  # overrides on top.
  #
  # Enforcement is a Ruby-layer pre-scan (ParsePolicy::Guard) over the raw
  # input, identical for every adapter: DOCTYPE and external/parameter
  # entities, the entity-expansion budget, element depth, undefined
  # entities, encoding validity and namespace well-formedness. The
  # untrusted profile also parses strictly, never recovers, and never
  # materializes DTD ATTLIST defaults.
  class ParsePolicy
    autoload :Guard, "moxml/parse_policy/guard"

    ALLOW_DOCTYPE_DEFAULT = false
    MAX_ENTITY_EXPANSION_DEFAULT = 1_048_576
    MAX_DEPTH_DEFAULT = 256
    OPTION_KEYS = %i[policy allow_doctype max_entity_expansion max_depth].freeze
    POLICY_KEYS = %i[allow_doctype max_entity_expansion max_depth].freeze

    attr_reader :allow_doctype, :max_entity_expansion, :max_depth

    class << self
      # A named profile. `:untrusted` is the untrusted-document profile.
      def resolve(value)
        case value
        when nil then nil
        when ParsePolicy then value
        when Symbol, String
          key = value.to_sym
          return UNTRUSTED if key == :untrusted

          raise ArgumentError,
                "Unknown parse policy profile: #{value.inspect} " \
                "(known: :untrusted)"
        when Hash
          untrusted(**normalize_hash(value))
        else
          raise ArgumentError,
                "Invalid parse policy: #{value.inspect} (expected " \
                ":untrusted, a Moxml::ParsePolicy or a Hash)"
        end
      end

      # The untrusted profile with optional limit overrides.
      def untrusted(**overrides)
        UNTRUSTED.merge(**overrides)
      end

      # Resolves the policy requested by Context#parse options, or nil
      # when none of the policy keys is present (legacy behaviour).
      def from_options(options)
        return nil unless options

        policy_given = options.key?(:policy)
        policy_value = options[:policy]
        overrides = {}
        POLICY_KEYS.each do |key|
          overrides[key] = options[key] if options.key?(key)
        end

        if policy_given && policy_value.nil? && overrides.empty?
          return nil
        end
        return nil unless policy_given || !overrides.empty?

        base = policy_given ? resolve(policy_value) : nil
        base ||= UNTRUSTED
        overrides.empty? ? base : base.merge(**overrides)
      end

      private

      def normalize_hash(hash)
        hash.each_with_object({}) do |(key, value), out|
          symbol = key.respond_to?(:to_sym) ? key.to_sym : key
          out[symbol] = value
        end
      end
    end

    def initialize(allow_doctype: ALLOW_DOCTYPE_DEFAULT,
                   max_entity_expansion: MAX_ENTITY_EXPANSION_DEFAULT,
                   max_depth: MAX_DEPTH_DEFAULT)
      unless [true, false].include?(allow_doctype)
        raise ArgumentError,
              "Invalid allow_doctype: #{allow_doctype.inspect} " \
              "(expected true or false)"
      end

      unless max_entity_expansion.nil? ||
          (max_entity_expansion.is_a?(Integer) && max_entity_expansion >= 0)
        raise ArgumentError,
              "Invalid max_entity_expansion: #{max_entity_expansion.inspect} " \
              "(expected a non-negative Integer or nil)"
      end
      unless max_depth.nil? || (max_depth.is_a?(Integer) && max_depth >= 0)
        raise ArgumentError,
              "Invalid max_depth: #{max_depth.inspect} " \
              "(expected a non-negative Integer or nil)"
      end

      @allow_doctype = allow_doctype
      @max_entity_expansion = max_entity_expansion
      @max_depth = max_depth
      freeze
    end

    # A new policy with the given limits overridden.
    def merge(**overrides)
      overrides.each_key do |key|
        next if POLICY_KEYS.include?(key)

        raise ArgumentError,
              "Unknown parse policy option: #{key.inspect} " \
              "(known: #{POLICY_KEYS.join(', ')})"
      end
      return self if overrides.empty?

      self.class.new(
        allow_doctype: overrides.fetch(:allow_doctype, @allow_doctype),
        max_entity_expansion: overrides.fetch(:max_entity_expansion,
                                              @max_entity_expansion),
        max_depth: overrides.fetch(:max_depth, @max_depth),
      )
    end

    # Checks the raw XML against this policy, raising the typed
    # ParsePolicyError subclass on the first violation.
    def enforce!(xml)
      source = normalize_source(xml)
      Guard.new(self).check!(source)
      self
    end

    def ==(other)
      other.is_a?(ParsePolicy) &&
        allow_doctype == other.allow_doctype &&
        max_entity_expansion == other.max_entity_expansion &&
        max_depth == other.max_depth
    end
    alias eql? ==

    def hash
      [allow_doctype, max_entity_expansion, max_depth].hash
    end

    def inspect
      "#<Moxml::ParsePolicy allow_doctype=#{allow_doctype} " \
        "max_entity_expansion=#{max_entity_expansion.inspect} " \
        "max_depth=#{max_depth.inspect}>"
    end

    # The untrusted-document profile: the defaults moxml-rs ParserPolicy
    # and moxml-py's safe parse face ship.
    UNTRUSTED = new.freeze

    private

    DECLARED_ENCODING_RE =
      /\A\s*<\?xml[^>]*\bencoding\s*=\s*["']([^"']+)["']/i
    private_constant :DECLARED_ENCODING_RE

    # Validates the input bytes and returns a UTF-8 copy for the guard's
    # scan; the adapter still receives the caller's original string.
    def normalize_source(xml)
      str = xml.to_s
      if str.encoding == Encoding::BINARY
        utf8 = str.dup.force_encoding(Encoding::UTF_8)
        return utf8 if utf8.valid_encoding?

        declared = declared_encoding_name(str)
        if declared && !declared.casecmp?("UTF-8")
          return transcode_declared(str, declared)
        end

        raise InvalidEncodingError.new(
          "input is not valid UTF-8",
          detail: declared || "ASCII-8BIT",
        )
      end
      unless str.valid_encoding?
        raise InvalidEncodingError.new(
          "input is not valid #{str.encoding.name}",
          detail: str.encoding.name,
        )
      end
      return str if str.encoding == Encoding::UTF_8

      begin
        str.encode(Encoding::UTF_8)
      rescue EncodingError => e
        raise InvalidEncodingError.new(
          "input cannot be transcoded from #{str.encoding.name}: #{e.message}",
          detail: str.encoding.name,
        )
      end
    end

    def declared_encoding_name(str)
      head = str.byteslice(0, 256) || str
      match = head.match(Moxml::RactorLocal.regexp(DECLARED_ENCODING_RE))
      match && match[1]
    end

    def transcode_declared(str, declared)
      encoding = Encoding.find(declared)
      candidate = str.dup.force_encoding(encoding)
      unless candidate.valid_encoding?
        raise InvalidEncodingError.new(
          "input is not valid in its declared encoding #{declared}",
          detail: declared,
        )
      end
      candidate.encode(Encoding::UTF_8)
    rescue ArgumentError, EncodingError => e
      raise InvalidEncodingError.new(
        "input is not valid in its declared encoding #{declared}: #{e.message}",
        detail: declared,
      )
    end
  end
end
