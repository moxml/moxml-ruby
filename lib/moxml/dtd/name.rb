# frozen_string_literal: true

module Moxml
  module DTD
    # XML 1.0 (5th ed.) Name productions shared by the DTD parser and the
    # validator's attribute-value checks. NCName excludes ":" (Namespaces
    # in XML ID/IDREF values); Name and Nmtoken admit it.
    module NameProduction
      NCNAME_START_CLASS =
        "A-Z_a-z\u{C0}-\u{D6}\u{D8}-\u{F6}\u{F8}-\u{2FF}\u{370}-\u{37D}" \
        "\u{37F}-\u{1FFF}\u{200C}-\u{200D}\u{2070}-\u{218F}\u{2C00}-\u{2FEF}" \
        "\u{3001}-\u{D7FF}\u{F900}-\u{FDCF}\u{FDF0}-\u{FFFD}"
      NCNAME_CHAR_CLASS =
        "#{NCNAME_START_CLASS}0-9.\\-\u{B7}\u{300}-\u{36F}\u{203F}-\u{2040}".freeze

      NAME_START_CLASS = ":#{NCNAME_START_CLASS}".freeze
      NAME_CHAR_CLASS = ":#{NCNAME_CHAR_CLASS}".freeze

      NAME_RE = /\A[#{NAME_START_CLASS}][#{NAME_CHAR_CLASS}]*\z/
      NCNAME_RE = /\A[#{NCNAME_START_CLASS}][#{NCNAME_CHAR_CLASS}]*\z/
      NMTOKEN_RE = /\A[#{NAME_CHAR_CLASS}]+\z/
      NAME_START_RE = /[#{NAME_START_CLASS}]/
      NAME_CHAR_RE = /[#{NAME_CHAR_CLASS}]/
      NAME_PREFIX_RE = /\A[#{NAME_START_CLASS}][#{NAME_CHAR_CLASS}]*/
      PE_REFERENCE_RE = /\A%([#{NAME_START_CLASS}][#{NAME_CHAR_CLASS}]*);/

      module_function

      def name?(value)
        value.is_a?(String) &&
          Moxml::RactorLocal.regexp(NAME_RE).match?(value)
      end

      def ncname?(value)
        value.is_a?(String) &&
          Moxml::RactorLocal.regexp(NCNAME_RE).match?(value)
      end

      def nmtoken?(value)
        value.is_a?(String) &&
          Moxml::RactorLocal.regexp(NMTOKEN_RE).match?(value)
      end

      def name_start_char?(char)
        Moxml::RactorLocal.regexp(NAME_START_RE).match?(char)
      end

      def name_char?(char)
        Moxml::RactorLocal.regexp(NAME_CHAR_RE).match?(char)
      end

      # "Name (S Name)*" after whitespace collapse: tokens separated by a
      # single space, at least one.
      def name_list?(value, single: false)
        return false if value.empty?
        return false if value.start_with?(" ") || value.end_with?(" ")
        return false if value.include?("  ")

        tokens = value.split(Moxml::RactorLocal.regexp(/ /), -1)
        !tokens.empty? && tokens.all? do |token|
          single ? ncname?(token) : name?(token)
        end
      end

      def nmtoken_list?(value)
        return false if value.empty?
        return false if value.start_with?(" ") || value.end_with?(" ")
        return false if value.include?("  ")

        tokens = value.split(Moxml::RactorLocal.regexp(/ /), -1)
        !tokens.empty? && tokens.all? { |token| nmtoken?(token) }
      end
    end
  end
end
