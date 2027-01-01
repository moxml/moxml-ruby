# frozen_string_literal: true

# The schema-component checker walks the XSD vocabulary with literal
# member lists in loops and tracks visited schema nodes by identity;
# both idioms are intentional and local to this file.
# rubocop:disable Performance/CollectionLiteralInLoop, Lint/HashCompareByIdentity, Style/CombinableLoops

module Moxml
  module XSD
    # Pure-Ruby XSD schema document checker: the facade's own reading of
    # the Schema Component Constraints (XML Schema Part 1) and the
    # built-in datatype facet constraints (Part 2), over the parsed
    # schema source — no engine involvement.
    #
    # The engine's schema-compile face (leptris) accepts schemas whose
    # component constraints it does not model; the facade re-checks the
    # source and rejects what violates a constraint. The checker is
    # deliberately conservative on engine-unreliable classes (see
    # ManagedError): a valid schema never produces a finding in the
    # conformance suite (the suite pins valid schemas as the false-
    # positive oracle).
    module SchemaCheck
      XSD_NS = "http://www.w3.org/2001/XMLSchema"
      XSI_NS = "http://www.w3.org/2001/XMLSchema-instance"
      XML_NS = "http://www.w3.org/XML/1998/namespace"
      VC_NS = "http://www.w3.org/2007/XMLSchema-versioning"

      NCNAME_START =
        "A-Z_a-z\u{C0}-\u{D6}\u{D8}-\u{F6}\u{F8}-\u{2FF}\u{370}-\u{37D}" \
        "\u{37F}-\u{1FFF}\u{200C}-\u{200D}\u{2070}-\u{218F}\u{2C00}-\u{2FEF}" \
        "\u{3001}-\u{D7FF}\u{F900}-\u{FDCF}\u{FDF0}-\u{FFFD}\u{10000}-\u{EFFFF}"
      NCNAME_CHAR =
        "#{NCNAME_START}0-9.\\-\u{B7}\u{300}-\u{36F}\u{203F}-\u{2040}".freeze
      NCNAME = Regexp.new("\\A[#{NCNAME_START}][#{NCNAME_CHAR}]*\\z").freeze
      QNAME = Regexp.new(
        "\\A(?:[#{NCNAME_START}][#{NCNAME_CHAR}]*:)?[#{NCNAME_START}][#{NCNAME_CHAR}]*\\z",
      ).freeze
      NONNEGATIVE_INTEGER = /\A[0-9]+\z/
      POSITIVE_INTEGER = /\A0*[1-9][0-9]*\z/

      BUILTIN_TYPES = RactorLocal.shareable(%w[
                                              anyType anySimpleType anyAtomicType
                                              string normalizedString token language NMTOKEN NMTOKENS Name NCName
                                              ID IDREF IDREFS ENTITY ENTITIES boolean decimal integer
                                              nonPositiveInteger negativeInteger long int short byte
                                              nonNegativeInteger unsignedLong unsignedInt unsignedShort unsignedByte
                                              positiveInteger float double duration dateTime dateTimeStamp time date
                                              gYearMonth gYear gMonthDay gDay gMonth hexBinary base64Binary anyURI
                                              QName NOTATION error dayTimeDuration yearMonthDuration
                                              precisionDecimal
                                            ]).freeze

      # Built-in derivation chain: derived type => direct base type.
      BUILTIN_BASE = {
        "anyAtomicType" => "anySimpleType",
        "string" => "anyAtomicType",
        "normalizedString" => "string",
        "token" => "normalizedString",
        "language" => "token",
        "NMTOKEN" => "token",
        "Name" => "token",
        "NCName" => "Name",
        "ID" => "NCName",
        "IDREF" => "NCName",
        "ENTITY" => "NCName",
        "NMTOKENS" => "anySimpleType",
        "IDREFS" => "anySimpleType",
        "ENTITIES" => "anySimpleType",
        "boolean" => "anyAtomicType",
        "decimal" => "anyAtomicType",
        "integer" => "decimal",
        "nonPositiveInteger" => "integer",
        "negativeInteger" => "nonPositiveInteger",
        "long" => "integer",
        "int" => "long",
        "short" => "int",
        "byte" => "short",
        "nonNegativeInteger" => "integer",
        "unsignedLong" => "nonNegativeInteger",
        "unsignedInt" => "unsignedLong",
        "unsignedShort" => "unsignedInt",
        "unsignedByte" => "unsignedShort",
        "positiveInteger" => "nonNegativeInteger",
        "float" => "anyAtomicType",
        "double" => "anyAtomicType",
        "duration" => "anyAtomicType",
        "dateTime" => "anyAtomicType",
        "dateTimeStamp" => "dateTime",
        "time" => "anyAtomicType",
        "date" => "anyAtomicType",
        "gYearMonth" => "anyAtomicType",
        "gYear" => "anyAtomicType",
        "gMonthDay" => "anyAtomicType",
        "gDay" => "anyAtomicType",
        "gMonth" => "anyAtomicType",
        "hexBinary" => "anyAtomicType",
        "base64Binary" => "anyAtomicType",
        "anyURI" => "anyAtomicType",
        "QName" => "anyAtomicType",
        "NOTATION" => "anyAtomicType",
        "error" => "anySimpleType",
        "dayTimeDuration" => "duration",
        "yearMonthDuration" => "duration",
        "precisionDecimal" => "anyAtomicType",
      }.freeze

      STRING_FAMILY = %w[
        string normalizedString token language NMTOKEN Name NCName ID IDREF
        ENTITY
      ].freeze
      LIST_BUILTINS = %w[NMTOKENS IDREFS ENTITIES].freeze
      LENGTH_FACET_TYPES = %w[
        string normalizedString token language NMTOKEN Name NCName ID IDREF
        ENTITY anyURI QName NOTATION hexBinary base64Binary
        NMTOKENS IDREFS ENTITIES
      ].freeze
      ORDERED_TYPES = %w[
        decimal integer nonPositiveInteger negativeInteger long int short byte
        nonNegativeInteger unsignedLong unsignedInt unsignedShort unsignedByte
        positiveInteger float double duration dayTimeDuration yearMonthDuration
        dateTime dateTimeStamp time date gYearMonth gYear gMonthDay gDay gMonth
      ].freeze
      DIGITS_TYPES = %w[
        decimal integer nonPositiveInteger negativeInteger long int short byte
        nonNegativeInteger unsignedLong unsignedInt unsignedShort unsignedByte
        positiveInteger
      ].freeze
      PRIMITIVE_TYPES = %w[
        string boolean decimal float double duration dateTime time date
        gYearMonth gYear gMonthDay gDay gMonth hexBinary base64Binary
        anyURI QName NOTATION
      ].freeze
      WHITESPACE_ORDER = { "preserve" => 0, "replace" => 1, "collapse" => 2 }.freeze

      FACET_ELEMENTS = %w[
        minExclusive minInclusive maxExclusive maxInclusive totalDigits
        fractionDigits length minLength maxLength enumeration whiteSpace
        pattern
      ].freeze
      ASSERTION_FACET_ELEMENTS = %w[
        assertion explicitTimezone minScale maxScale
      ].freeze

      VC_FACET_NAMES = %w[length minLength maxLength pattern enumeration
                          whiteSpace maxInclusive maxExclusive minInclusive
                          minExclusive totalDigits fractionDigits
                          explicitTimezone assertion minScale maxScale]
        .freeze

      BOOLEAN_VALUES = %w[true false 1 0].freeze
      PROCESS_CONTENTS = %w[strict lax skip].freeze
      FORM_VALUES = %w[qualified unqualified].freeze
      USE_VALUES = %w[optional required prohibited].freeze
      DERIVATION_TOKENS = %w[extension restriction].freeze
      SIMPLE_DERIVATION_TOKENS = %w[restriction list union].freeze

      DECLARATION_ELEMENTS = %w[
        element attribute complexType simpleType group attributeGroup notation
      ].freeze
      DIRECTIVE_ELEMENTS = %w[include import redefine override].freeze

      ALLOWED_ATTRIBUTES = RactorLocal.shareable({
                                                   "schema" => %w[targetNamespace version finalDefault blockDefault
                                                                  attributeFormDefault elementFormDefault],
                                                   "include" => %w[schemaLocation],
                                                   "import" => %w[namespace schemaLocation],
                                                   "redefine" => %w[schemaLocation],
                                                   "override" => %w[schemaLocation],
                                                   "annotation" => [],
                                                   "appinfo" => %w[source],
                                                   "documentation" => %w[source xml:lang],
                                                   "element" => %w[name ref type substitutionGroup minOccurs maxOccurs
                                                                   default fixed nillable abstract final block form],
                                                   "attribute" => %w[name ref type use default fixed form],
                                                   "complexType" => %w[name mixed abstract final block],
                                                   "simpleType" => %w[name final],
                                                   "group" => %w[name ref minOccurs maxOccurs],
                                                   "attributeGroup" => %w[name ref],
                                                   "sequence" => %w[minOccurs maxOccurs],
                                                   "choice" => %w[minOccurs maxOccurs],
                                                   "all" => %w[minOccurs maxOccurs],
                                                   "any" => %w[minOccurs maxOccurs namespace processContents
                                                               notNamespace notQName],
                                                   "anyAttribute" => %w[namespace processContents notNamespace
                                                                        notQName],
                                                   "simpleContent" => [],
                                                   "complexContent" => %w[mixed],
                                                   "restriction" => %w[base],
                                                   "extension" => %w[base],
                                                   "list" => %w[itemType],
                                                   "union" => %w[memberTypes],
                                                   "unique" => %w[name],
                                                   "key" => %w[name],
                                                   "keyref" => %w[name refer],
                                                   "selector" => %w[xpath],
                                                   "field" => %w[xpath],
                                                   "notation" => %w[name public system],
                                                   "assert" => %w[test xpathDefaultNamespace],
                                                   "assertion" => %w[test xpathDefaultNamespace],
                                                   "alternative" => %w[test type xpathDefaultNamespace],
                                                   "openContent" => %w[mode appliesToEmpty],
                                                   "defaultOpenContent" => %w[mode appliesToEmpty],
                                                   "explicitTimezone" => %w[value],
                                                 })
      FACET_ATTRIBUTES = %w[value fixed].freeze
      # XSD 1.1-only attributes, accepted when the effective schema
      # version is 1.1 (schemaVersion override or @version/vc:minVersion).
      XSD11_ATTRIBUTES = Moxml::RactorLocal.shareable({
        "schema" => %w[defaultAttributes xpathDefaultNamespace],
        "complexType" => %w[defaultAttributesApply],
        "selector" => %w[xpathDefaultNamespace],
        "field" => %w[xpathDefaultNamespace],
        "element" => %w[xpathDefaultNamespace targetNamespace],
        "attribute" => %w[xpathDefaultNamespace inheritable targetNamespace],
        "key" => %w[ref],
        "unique" => %w[ref],
        "keyref" => %w[ref],
      }.freeze)

      ASSERT_NS = "http://www.w3.org/2001/XMLSchema-versioning"

      # One finding.
      Finding = Struct.new(:rule, :message)

      module_function

      # Findings for a schema source (string) and/or path-based
      # composition. +paths+ wins when given (xsd_set/xsd_file).
      def findings(source, context, path: nil, paths: nil, version: nil)
        Checker.new(context, version: version).check(
          source, path: path, paths: paths
        )
      rescue Moxml::ParseError
        []
      end

      def valid?(source, context, path: nil, paths: nil, version: nil)
        findings(source, context, path: path, paths: paths,
                                  version: version).empty?
      end

      # --- XSD regex syntax (W3C XML Schema Part 2, App. F) ---------
      #
      # A recursive-descent validator over the XML Schema regular
      # expression dialect. Answers true when the pattern is a legal
      # XSD 1.0 regex (normal chars, char classes with ranges and
      # subtraction, multidigit escapes, \p{..} categories and
      # \p{IsBlock} names, quantifiers {n}/{n,}/{n,m}). Anchors, inline
      # flags, backreferences, \u/\x escapes are not part of the
      # dialect and answer false.
      module RegexSyntax
        module_function

        UNICODE_CATEGORIES = %w[
          L Lu Ll Lt Lm Lo M Mn Mc Me N Nd Nl No P Pc Pd Ps Pe Pi Pf Po
          S Sm Sc Sk So Z Zs Zl Zp C Cc Cf Cs Co Cn
        ].freeze

        BLOCK_NAMES = %w[
          BasicLatin Latin-1Supplement LatinExtended-A LatinExtended-B
          IPAExtensions SpacingModifierLetters CombiningDiacriticalMarks
          Greek GreekandCoptic Cyrillic CyrillicSupplement Armenian Hebrew
          Arabic Syriac Thaana Devanagari Bengali Gurmukhi Gujarati Oriya
          Tamil Telugu Kannada Malayalam Sinhala Thai Lao Tibetan Myanmar
          Georgian HangulJamo Ethiopic Cherokee UnifiedCanadianAboriginalSyllabics
          Ogham Runic Khmer Mongolian Limbu TaiLe NewTaiLue KhmerSymbols
          Buginese TaiTham Balinese Sundanese Batak Lepcha OlChiki
          PhoneticExtensions PhoneticExtensionsSupplement
          CombiningDiacriticalMarksSupplement LatinExtendedAdditional
          GreekExtended GeneralPunctuation SuperscriptsandSubscripts
          CurrencySymbols CombiningDiacriticalMarksforSymbols
          LetterlikeSymbols NumberForms Arrows MathematicalOperators
          MiscellaneousTechnical ControlPictures OpticalCharacterRecognition
          EnclosedAlphanumerics BoxDrawing BlockElements GeometricShapes
          MiscellaneousSymbols Dingbats MiscellaneousMathematicalSymbols-A
          SupplementalArrows-A BraillePatterns SupplementalArrows-B
          MiscellaneousMathematicalSymbols-B SupplementalMathematicalOperators
          MiscellaneousSymbolsandArrows CJKRadicalsSupplement
          KangxiRadicals IdeographicDescriptionCharacters CJKSymbolsandPunctuation
          Hiragana Katakana Bopomofo HangulCompatibilityJamo Kanbun
          BopomofoExtended KatakanaPhoneticExtensions EnclosedCJKLettersandMonths
          CJKCompatibility CJKUnifiedIdeographsExtensionA CJKUnifiedIdeographs
          Yi YiRadicals YiSyllables HangulSyllables HighSurrogates
          HighPrivateUseSurrogates LowSurrogates PrivateUse CJKCompatibilityIdeographs
          AlphabeticPresentationForms ArabicPresentationForms-A
          VariationSelectors CombiningHalfMarks CJKCompatibilityForms
          SmallFormVariants ArabicPresentationForms-B Specials HalfwidthandFullwidthForms
          OldItalic Gothic Deseret ByzantineMusicalSymbols MusicalSymbols
          MathematicalAlphanumericSymbols CJKUnifiedIdeographsExtensionB
          CJKCompatibilityIdeographsSupplement Tags MathematicalOperators
          SupplementalPunctuationSupplement CJKStrokes
          Glagolitic Coptic GeorgianSupplement Tifinagh EthiopicExtended
          CyrillicExtended-A SupplementalPunctuation
          CJKUnifiedIdeographsExtensionC VedicExtensions
          DevanagariExtended KayahLi Rejang ThaiNoiMeeteiMayekExtensions
          MeeteiMayek HangulJamoExtended-A Javanese Cham MyanmarExtended-A
          TaiViet EthiopicExtended-A MeeteiMayekExtensions-A
          LinearBSyllabary LinearBIdeograms AegeanNumbers AncientGreekNumbers
          AncientSymbols PhaistosDisc Lycian Carian OldItalic Gothic Deseret
          Ugaritic OldPersian Shavian Osmanya CypriotSyllabary
          Kharoshthi TaiXuanJingSymbols Cuneiform CountingRodNumerals
          EgyptianHieroglyphs Bamum BamumSupplement KanaSupplement
          PlayingCards DominoTiles MahjongTiles EnclosedAlphanumericSupplement
          EnclosedIdeographicSupplement MiscellaneousSymbolsAndPictographs
          Emoticons TransportAndMapSymbols AlchemicalSymbols
        ].freeze

        def valid?(pattern, version = "1.0")
          Parser.new(pattern.to_s, version).valid?
        end

        class Parser
          def initialize(pattern, version = "1.0")
            @s = pattern
            @i = 0
            @len = pattern.length
            @xsd11 = version.to_s == "1.1"
          end

          def valid?
            return false unless parse_regexp?
            return false unless at_end?

            true
          rescue StandardError
            false
          end

          def at_end?
            @i >= @len
          end

          def peek(offset = 0)
            @s[@i + offset]
          end

          def parse_regexp?
            return false unless parse_branch?

            while peek == "|"
              @i += 1
              return false unless parse_branch?
            end
            true
          end

          def parse_branch?
            while !at_end? && peek != "|" && peek != ")"
              return false unless parse_piece?
            end
            true
          end

          def parse_piece?
            return false unless parse_atom?

            parse_quantifier?
          end

          def parse_atom?
            char = peek
            case char
            when "("
              @i += 1
              parse_regexp?
              return false unless peek == ")"

              @i += 1
            when "["
              char_class
            when "\\"
              parse_escape_outside?
            when ")", "|", nil, "?", "*", "+", "{", "}", "]"
              # a quantifier needs an atom before it; '}' and ']' are
              # not NormalChars and may not appear bare
              false
            else
              @i += 1
              true
            end
          end

          def parse_quantifier?
            char = peek
            case char
            when "?", "*", "+"
              @i += 1
              true
            when "{"
              parse_quantity?
            else
              true
            end
          end

          def parse_quantity?
            @i
            @i += 1 # {
            return false if @i >= @len

            first = digits
            return false if first.nil?

            if peek == "}"
              @i += 1
              return true
            end
            return false unless peek == ","

            @i += 1
            if peek == "}"
              @i += 1
              return true
            end
            second = digits
            return false if second.nil?
            return false unless peek == "}"

            @i += 1
            first <= second
          end

          def digits
            start = @i
            @i += 1 while !at_end? && peek.match?(Moxml::RactorLocal.regexp(/[0-9]/))
            return nil if @i == start

            Integer(@s[start...@i], 10)
          end

          def char_class
            @i += 1 # [
            @i += 1 if peek == "^"
            return false if at_end?

            group = false
            if peek == "-"
              return false if @xsd11 && peek(1) == "-"

              @i += 1
              group = true
            end
            loop do
              break if at_end?

              if peek == "]"
                @i += 1
                return group
              end
              if peek == "-" && peek(1) == "]"
                @i += 1
                group = true
                next
              end
              if !@xsd11 && peek == "-" && peek(1) == "-"
                @i += 1
                group = true
                next
              end
              return false unless char_group_item

              group = true
            end
            false
          end

          # One items of a positive/negative char group; returns true
          # when consumed, false when the char group ends (subtraction
          # or closing bracket).
          def char_group_item
            # char class subtraction: '-' '['
            if peek == "-" && peek(1) == "["
              @i += 1
              return char_class
            end
            return false if peek == "]"

            if @xsd11 && peek == "-" && peek(1) != "]" &&
                peek(1) != "[" && peek(1) != "-"
              @i += 1
              return true
            end
            parse_range?
          end

          def parse_range?
            first = char_or_escape
            return false unless first

            if peek == "-" && peek(1) != "[" && peek(1) != "]"
              @i += 1
              second = char_or_escape
              return false unless second
              return false unless second >= first
            end
            true
          end

          def char_or_escape
            char = peek
            return nil if char.nil?
            return nil if ["]", "[", "-", "\\"].include?(char) && false

            if char == "\\"
              escape_inside
            elsif ["]", "[", "-"].include?(char)
              nil
            else
              @i += 1
              char
            end
          end

          def parse_escape_outside?
            @i += 1
            kind = peek
            return false if kind.nil?

            case kind
            when "p", "P"
              parse_category_escape?
            when "s", "S", "i", "I", "c", "C", "d", "D", "w", "W",
                 "n", "r", "t", "\\", "|", ".", "-", "^", "?", "*", "+",
                 "{", "}", "(", ")", "[", "]"
              @i += 1
              true
            else
              false
            end
          end

          def escape_inside
            @i += 1
            kind = peek
            return nil if kind.nil?

            case kind
            when "p", "P"
              parse_category_escape?
            when "s", "S", "i", "I", "c", "C", "d", "D", "w", "W"
              @i += 1
              true
            when "n", "r", "t", "\\", "|", ".", "-", "^", "?", "*", "+",
                 "{", "}", "(", ")", "[", "]"
              @i += 1
              kind
            end
          end

          def parse_category_escape?
            @i += 1 # p/P
            return false unless peek == "{"

            close = @s.index("}", @i)
            return false unless close

            body = @s[(@i + 1)...close]
            @i = close + 1
            category_or_block?(body)
          end

          def category_or_block?(body)
            return false if body.nil? || body.empty?

            return true if body.start_with?("Is") && block_name?(body[2..])

            UNICODE_CATEGORIES.include?(body)
          end

          def block_name?(name)
            return false if name.nil? || name.empty?

            return true if BLOCK_NAMES.include?(name)

            # Unicode block names are alphabetic identifiers; accept
            # any well-formed name starting with an uppercase letter
            # (the suite's valid cases include newer block names).
            name.match?(Moxml::RactorLocal.regexp(/\A[A-Z][A-Za-z0-9-]*\z/))
          end
        end
      end

      # --- The checker -----------------------------------------------
      class Checker
        Unit = Struct.new(:root, :path, :tns, :base, :effective_tns,
                          :chameleon, :imports, keyword_init: true)

        attr_reader :findings

        def initialize(context, version: nil)
          @context = context
          @version_override = version
          @findings = []
          @globals = {
            element: {}, attribute: {}, complexType: {}, simpleType: {},
            group: {}, attributeGroup: {}, notation: {}
          }
          @global_nodes = Hash.new { |h, k| h[k] = {} }
          @declarations = []
          @units = []
          @external_namespaces = {}
          @root_units = {}.compare_by_identity
          @id_values = Hash.new { |h, k| h[k] = {} }
          @seen_id_nodes = {}.compare_by_identity
          @declared_annotations = []
        end

        def check(source, path: nil, paths: nil)
          units = build_units(source, path, paths)
          @units = units
          units.each do |unit|
            next if version_excluded?(unit.root)

            unless schema_root?(unit.root)
              add("scc-root", "root element of a schema document must be xs:schema")
              next
            end
            check_schema_unit(unit)
          end
          check_references
          @findings
        end

        private

        # --------------------------- helpers -------------------------

        def add(rule, message)
          @findings << "#{rule}: #{message}"
          nil
        end

        def schema_root?(node)
          node && node.name == "schema" &&
            node.namespace&.uri == XSD_NS
        end

        def xs?(node)
          node.namespace&.uri == XSD_NS
        end

        def plain_attr(node, name)
          attribute = node.attributes.find do |a|
            a.name == name && (a.namespace.nil? ||
                               a.namespace.uri.to_s.empty?)
          end
          attribute&.value
        end

        def attr_present?(node, name)
          node.attributes.any? do |a|
            a.name == name && (a.namespace.nil? ||
                               a.namespace.uri.to_s.empty?)
          end
        end

        def namespaced_attr(node, uri, name)
          node.attributes.find do |a|
            a.name == name && a.namespace&.uri == uri
          end
        end

        def children(node)
          node.children.select(&:element?).reject { |c| version_excluded?(c) }
        end

        # XSD 1.1 version-control (§C.3): elements carrying
        # vc:minVersion / vc:maxVersion outside the active processor
        # version are ignored (e.g. a hypothetical 5.0 facet under a
        # 1.1 processor).
        def version_excluded?(node)
          min = namespaced_attr(node, VC_NS, "minVersion")
          max = namespaced_attr(node, VC_NS, "maxVersion")
          if min || max
            version = node_effective_version(node)
            return true if min && version_compare(min.value, version).positive?
            return true if max && version_compare(version, max.value).positive?
          end
          return false unless node_effective_version(node) == "1.1"

          vc_condition_excluded?(node)
        end

        # XSD 1.1 §4.2.2 conditional inclusion: type/facet availability
        # annotations on a schema component. Only evaluated under the
        # 1.1 processor posture.
        def vc_condition_excluded?(node)
          available = namespaced_attr(node, VC_NS, "typeAvailable")
          unavailable = namespaced_attr(node, VC_NS, "typeUnavailable")
          facet_avail = namespaced_attr(node, VC_NS, "facetAvailable")
          facet_unavail = namespaced_attr(node, VC_NS, "facetUnavailable")
          if available
            tokens = available.value.to_s.strip.split(Moxml::RactorLocal.regexp(/[ \t\r\n]+/)).reject(&:empty?)
            return true unless tokens.all? { |q| vc_type_available?(node, q) }
          end
          if unavailable
            tokens = unavailable.value.to_s.strip.split(Moxml::RactorLocal.regexp(/[ \t\r\n]+/)).reject(&:empty?)
            return true unless tokens.any? { |q| !vc_type_available?(node, q) }
          end
          if facet_avail
            tokens = facet_tokens(facet_avail.value)
            return true unless tokens.all? { |f| VC_FACET_NAMES.include?(f) }
          end
          if facet_unavail
            tokens = facet_tokens(facet_unavail.value)
            return true unless tokens.any? { |f| !VC_FACET_NAMES.include?(f) }
          end
          false
        end

        def facet_tokens(value)
          value.to_s.split(Moxml::RactorLocal.regexp(/[ \t\r\n]+/)).reject(&:empty?)
            .map { |token| token.split(",", 2).first.to_s.split(":").last }
        end

        def vc_type_available?(node, token)
          qname = resolve_qname(token, node)
          return false unless qname.is_a?(String)

          if qname.start_with?("{#{XSD_NS}}")
            return BUILTIN_TYPES.include?(local_part(qname))
          end

          current = node
          current = current.parent while current && current.name != "schema" && current.parent
          return false unless current

          target = plain_attr(current, "targetNamespace").to_s
          ns = namespace_part(qname)
          local = local_part(qname)
          return false unless ns == target || (ns.empty? && target.empty?)

          xs_children(current).any? do |c|
            %w[simpleType complexType].include?(c.name) &&
              plain_attr(c, "name") == local
          end
        end

        def node_effective_version(node)
          return @version_override if @version_override

          current = node
          current = current.parent while current && current.name != "schema" &&
              current.parent
          current ||= node
          min = namespaced_attr(current, VC_NS, "minVersion")
          return "1.1" if min && min.value.to_s.strip.start_with?("1.1")

          ver = plain_attr(current, "version")
          ver.to_s.strip.start_with?("1.1") ? "1.1" : "1.0"
        end

        def version_compare(left, right)
          ws = Moxml::RactorLocal.regexp(/[ \t]+/)
          a = left.to_s.strip.split(ws).first.to_s.split(".").map(&:to_i)
          b = right.to_s.strip.split(ws).first.to_s.split(".").map(&:to_i)
          len = [a.length, b.length].max
          a.fill(0, a.length...len)
          b.fill(0, b.length...len)
          a <=> b
        end

        def xs_children(node)
          children(node).select { |c| xs?(c) }
        end

        def version_of(unit)
          return @version_override if @version_override

          root = unit.root
          min = namespaced_attr(root, VC_NS, "minVersion")
          return "1.1" if min && min.value.to_s.start_with?("1.1")

          ver = plain_attr(root, "version")
          ver.to_s.start_with?("1.1") ? "1.1" : "1.0"
        end

        def in_scope(node)
          chain = []
          current = node
          while current&.element?
            chain << current
            current = current.parent
          end
          bindings = {}
          chain.reverse.each do |element|
            element.namespaces.each do |namespace|
              bindings[namespace.prefix.to_s] = namespace.uri.to_s
            end
          end
          bindings
        end

        # Resolves a QName-valued attribute. Returns the Clark form,
        # :external when the namespace is an import the checker could
        # not load (remote), or nil when the lexical form or prefix is
        # unresolvable.
        def resolve_qname(value, node)
          value = value.to_s.strip
          return nil if value.empty?
          return nil unless QNAME.match?(value)

          prefix, colon, local = value.partition(":")
          bindings = in_scope(node)
          if colon.empty?
            local = value
            ns = bindings[""]
            if ns.nil? || ns.empty?
              unit = owner_unit(node)
              ns = unit&.chameleon ? unit.effective_tns.to_s : ""
            end
          elsif prefix == "xml"
            ns = XML_NS
          else
            ns = bindings[prefix]
            return nil if ns.nil?
          end
          return :external if @external_namespaces[ns]
          return :external if ns.start_with?("http://") &&
            @remote_namespaces&.include?(ns)

          "{#{ns}}#{local}"
        end

        def owner_unit(node)
          current = node
          current = current.parent while current.parent&.element?
          @root_units[current]
        end

        def local_part(qname)
          qname.to_s.split("}", 2).last
        end

        def namespace_part(qname)
          qname.to_s[1..].to_s.split("}", 2).first.to_s
        end

        def qname_valid?(value)
          value.to_s.strip.match?(Moxml::RactorLocal.regexp(QNAME))
        end

        def ncname?(value)
          Moxml::RactorLocal.regexp(NCNAME).match?(collapse(value.to_s))
        end

        def collapse(value)
          value.to_s.gsub(Moxml::RactorLocal.regexp(/[ \t\r\n]+/), " ").strip
        end

        def boolean_lexical?(value)
          BOOLEAN_VALUES.include?(collapse(value))
        end

        def check_qname_attr(node, name)
          value = plain_attr(node, name)
          return nil if value.nil?

          check_qname_value(node, name, value)
        end

        def check_qname_value(node, name, value)
          value = value.to_s.gsub(Moxml::RactorLocal.regexp(/[ \t\r\n]+/), " ").strip
          return nil if value.empty?

          unless qname_valid?(value)
            add("scc-qname", "the #{name} attribute value '#{value}' is not a QName")
            return nil
          end
          resolved = resolve_qname(value, node)
          if resolved.nil?
            add("scc-qname",
                "the QName '#{value}' in @#{name} uses an undeclared prefix")
            return nil
          end
          check_foreign_import(node, resolved) if resolved.is_a?(String)
          resolved
        end

        def check_foreign_import(node, qname)
          ns = namespace_part(qname)
          return if ns.empty? || ns == XSD_NS || ns == XML_NS
          return if ns == XSI_NS

          unit = owner_unit(node)
          return unless unit

          return if ns == unit.tns.to_s
          return if unit.imports && unit.imports[ns]
          return if @external_namespaces[ns]

          add("scc-import",
              "the namespace '#{ns}' referenced by a QName is not imported")
        end

        def qname_list(node, name)
          value = plain_attr(node, name)
          return nil if value.nil?

          tokens = value.to_s.split(Moxml::RactorLocal.regexp(/\s+/)).reject(&:empty?)
          if tokens.empty?
            add("scc-qname", "@#{name} must list at least one QName")
            return []
          end
          out = []
          tokens.each do |token|
            unless qname_valid?(token)
              add("scc-qname", "@#{name} lists '#{token}', not a QName")
              next
            end
            resolved = resolve_qname(token, node)
            if resolved.nil?
              add("scc-qname", "@#{name} lists '#{token}' with an undeclared prefix")
              next
            end
            out << [token, resolved]
          end
          out
        end

        # --------------------------- units ---------------------------

        def build_units(source, path, paths)
          units = []
          seen = {}
          queue = []
          if paths && !paths.empty?
            paths.each do |p|
              expanded = File.expand_path(p.to_s)
              root = parse_file(expanded)
              queue << [root, expanded, nil, nil] if root
            end
          else
            root = parse_source(source)
            return [] unless root

            queue << [root, path && File.expand_path(path.to_s), nil, nil]
          end
          until queue.empty?
            root, file_path, inherited_tns, = queue.shift
            raw_tns = plain_attr(root, "targetNamespace")
            tns = raw_tns || inherited_tns
            key = if file_path
                    begin
                      [File.realpath(file_path), tns]
                    rescue StandardError
                      [file_path, tns]
                    end
                  else
                    [:root, tns]
                  end
            next if seen[key]

            seen[key] = true
            unit = Unit.new(
              root: root, path: file_path, tns: tns,
              base: file_path ? File.dirname(file_path) : nil,
              effective_tns: tns,
              chameleon: raw_tns.nil? && !inherited_tns.nil?,
              imports: {}
            )
            @root_units[root] = unit
            if @inherited_imports && @inherited_imports[root]
              unit.imports.merge!(@inherited_imports[root])
            end
            units << unit
            next if version_excluded?(root)
            next unless schema_root?(root)

            xs_children(root).each do |child|
              next unless xs?(child)

              case child.name
              when "include", "redefine", "override"
                loc = plain_attr(child, "schemaLocation")
                next unless loc

                target = resolve_location(loc, unit)
                next unless target

                target_root = parse_file(target)
                if target_root
                  target_raw_tns = plain_attr(target_root, "targetNamespace")
                  if target_raw_tns && !target_raw_tns.empty? &&
                      target_raw_tns != tns.to_s
                    add("scc-#{child.name}-tns",
                        "#{child.name} target namespace '#{target_raw_tns}' " \
                        "does not match the including schema's '#{tns}'")
                  end
                  # chameleon included units adopt the includer's imports
                  @inherited_imports = @inherited_imports || {}
                  @inherited_imports[target_root] = unit.imports if raw_tns.nil?
                  queue << [target_root, target, tns, unit.path]
                end
              when "import"
                ns = plain_attr(child, "namespace").to_s
                unit.imports[ns] = true unless ns.empty?
                loc = plain_attr(child, "schemaLocation")
                next unless loc

                if loc.match?(Moxml::RactorLocal.regexp(%r{\Ahttps?://}i))
                  @external_namespaces[ns] = true unless ns.empty?
                  @remote_namespaces ||= {}
                  @remote_namespaces[ns] = true unless ns.empty?
                  next
                end
                target = resolve_location(loc, unit)
                next unless target

                target_root = parse_file(target)
                if target_root
                  target_raw_tns = plain_attr(target_root, "targetNamespace")
                  if ns.empty?
                    if target_raw_tns && !target_raw_tns.empty?
                      add("scc-import-tns",
                          "import without @namespace points at a schema with " \
                          "targetNamespace '#{target_raw_tns}'")
                    end
                  elsif target_raw_tns != ns
                    add("scc-import-tns",
                        "import @namespace '#{ns}' does not match the imported " \
                        "schema's targetNamespace '#{target_raw_tns}'")
                  end
                  unit.imports[ns] = true unless ns.empty?
                  queue << [target_root, target, nil, unit.path]
                else
                  @external_namespaces[ns] = true unless ns.empty?
                end
              end
            end
          end
          units
        end

        def parse_source(source)
          return nil if source.nil?

          @context.parse(source.to_s).root
        rescue StandardError
          nil
        end

        def parse_file(path)
          return nil unless File.file?(path)

          @context.parse(Moxml::XSD.read_schema_file(path)).root
        rescue StandardError
          nil
        end

        def resolve_location(loc, unit)
          return nil unless unit.base

          File.expand_path(loc.to_s, unit.base)
        end

        # ------------------------ schema unit -----------------------

        def check_schema_unit(unit)
          root = unit.root
          check_allowed_attributes(root, ALLOWED_ATTRIBUTES["schema"], unit)
          check_common_attrs(root, unit)

          tns = plain_attr(root, "targetNamespace")
          if attr_present?(root, "targetNamespace") && tns.to_s.empty?
            add("scc-targetNamespace", "targetNamespace must not be empty")
          end
          if tns == XSI_NS
            afd = plain_attr(root, "attributeFormDefault")
            if afd == "qualified"
              add("scc-no-xsi",
                  "targetNamespace must not be the XMLSchema-instance namespace " \
                  "when attributeFormDefault is qualified")
            end
          end
          check_form_default(root, "elementFormDefault")
          check_form_default(root, "attributeFormDefault")
          check_derivation_tokens(root, "finalDefault",
                                  DERIVATION_TOKENS + %w[substitution list union])
          check_derivation_tokens(root, "blockDefault",
                                  DERIVATION_TOKENS + %w[substitution])

          seen_declaration = false
          seen_default_open = false
          xs_children(root).each do |child|
            record_id(child, unit)
            name = child.name
            if DIRECTIVE_ELEMENTS.include?(name)
              if name == "override" && version_of(unit) != "1.1"
                # 1.1 construct; under 1.0 treat as a directive for tolerance
              end
              if seen_declaration
                add("scc-schema", "xs:#{name} must precede declarations")
              end
              check_directive(child, unit)
            elsif name == "defaultOpenContent"
              if seen_default_open || seen_declaration
                add("scc-schema", "xs:defaultOpenContent must appear once, before declarations")
              end
              seen_default_open = true
              check_default_open_content(child, unit)
            elsif DECLARATION_ELEMENTS.include?(name)
              seen_declaration = true
              check_declaration(child, unit, global: true)
            elsif name == "annotation"
              check_annotation(child, unit)
            else
              add("scc-schema", "xs:#{name} is not allowed as a schema child")
            end
          end
          check_attrs_children_positions(root, unit)
          check_schema_directives(root, unit)
        end

        def check_attrs_children_positions(root, _unit)
          # child elements outside the XSD namespace at schema level
          children(root).each do |child|
            unless xs?(child)
              add("scc-schema", "element #{child.name} is not in the XML Schema namespace")
            end
          end
        end

        def check_form_default(root, name)
          return unless attr_present?(root, name)

          value = plain_attr(root, name)
          return if FORM_VALUES.include?(value)

          add("scc-schema", "@#{name} must be qualified or unqualified, got '#{value}'")
        end

        def check_derivation_tokens(node, name, allowed)
          value = plain_attr(node, name)
          return if value.nil? || value.strip.empty?

          tokens = value.split(Moxml::RactorLocal.regexp(/\s+/)).reject(&:empty?)
          if tokens.include?("#all") && tokens.size > 1
            add("scc-derivation-tokens", "@#{name} #all cannot combine with other tokens")
          end
          tokens.each do |token|
            next if allowed.include?(token) || token == "#all"

            add("scc-derivation-tokens", "@#{name} lists unknown token '#{token}'")
          end
        end

        def check_directive(child, unit)
          name = child.name
          check_allowed_attributes(child, ALLOWED_ATTRIBUTES[name], unit)
          if ["redefine", "override"].include?(name)
            allowed_body = if name == "redefine"
                             %w[simpleType complexType group attributeGroup]
                           else
                             DECLARATION_ELEMENTS
                           end
            xs_children(child).each do |grand|
              if grand.name == "annotation"
                check_annotation(grand, unit)
              elsif allowed_body.include?(grand.name)
                check_declaration(grand, unit, global: true)
              else
                add("scc-#{name}", "xs:#{name} may not contain xs:#{grand.name}")
              end
            end
          else
            check_annotation_position(child, unit, allow_annotation: true)
            xs_children(child).each do |grand|
              next if grand.name == "annotation"

              add("scc-#{name}", "xs:#{name} may not contain xs:#{grand.name}")
            end
          end
          loc = plain_attr(child, "schemaLocation")
          case name
          when "include"
            if loc.nil? || loc.empty?
              add("scc-include", "xs:include requires schemaLocation")
            end
          when "redefine", "override"
            if loc.nil? || loc.empty?
              add("scc-#{name}", "xs:#{name} requires schemaLocation")
            end
          when "import"
            tns = plain_attr(unit.root, "targetNamespace")
            ns = plain_attr(child, "namespace")
            if tns.nil? && (ns.nil? || ns.empty?)
              add("scc-import",
                  "xs:import requires @namespace in a schema without targetNamespace")
            end
            if ns && !ns.empty? && tns && ns == tns
              add("scc-import.2",
                  "xs:import namespace must differ from the schema targetNamespace")
            end
          end
        end

        # include/import/redefine/override local targets must be schema
        # documents; the engine's schemaLocation loader ignores
        # non-schema documents while the suite expects the compile to
        # reject them.
        def check_schema_directives(root, unit)
          return unless unit.base

          xs_children(root).each do |child|
            next unless DIRECTIVE_ELEMENTS.include?(child.name)

            loc = plain_attr(child, "schemaLocation")
            next unless loc
            next if loc.match?(Moxml::RactorLocal.regexp(%r{\Ahttps?://}i))

            target = resolve_location(loc, unit)
            next unless target && File.file?(target)

            target_root = parse_file(target)
            unless schema_root?(target_root)
              add("scc-#{child.name}",
                  "the schemaLocation target '#{loc}' is not an xs:schema document")
            end
          end
        end

        # --------------------- annotation / ids ---------------------

        def check_annotation_position(node, unit, allow_annotation: true)
          kids = xs_children(node)
          annotations = kids.select { |k| k.name == "annotation" }
          if annotations.size > 1
            add("scc-annotation-count",
                "xs:#{node.name} may carry at most one xs:annotation")
          end
          if allow_annotation && annotations.any? &&
              kids.first.name != "annotation"
            add("scc-annotation-position",
                "xs:annotation must be the first child of xs:#{node.name}")
          end
          annotations.each { |a| check_annotation(a, unit) }
        end

        def check_annotation(node, unit)
          check_allowed_attributes(node, [], unit)
          kids = children(node)
          kids.each do |child|
            if xs?(child) && !%w[appinfo documentation].include?(child.name)
              add("scc-annotation", "xs:annotation may not contain xs:#{child.name}")
              next
            end
            check_appinfo_or_documentation(child, unit)
          end
        end

        def check_appinfo_or_documentation(node, unit)
          return unless xs?(node)

          name = node.name
          check_allowed_attributes(node, ALLOWED_ATTRIBUTES[name], unit)
          lang = namespaced_attr(node, XML_NS, "lang")
          if lang && !BuiltinLexical.valid?("xs:language", lang.value)
            add("scc-annotation", "xml:lang '#{lang.value}' is not a valid language")
          end
          # arbitrary content below documentation/appinfo — no schema checks
        end

        def record_id(node, unit)
          return unless xs?(node)
          return if @seen_id_nodes.key?(node)

          @seen_id_nodes[node] = true
          value = plain_attr(node, "id")
          return if value.nil?

          value = collapse(value)

          unless ncname?(value)
            add("scc-id", "id '#{value}' is not an NCName")
            return
          end
          seen = @id_values[unit]
          if seen.key?(value)
            add("scc-id-unique", "duplicate id '#{value}'")
          else
            seen[value] = node
          end
        end

        # ------------------- generic attribute checks ---------------

        def check_common_attrs(node, unit)
          record_id(node, unit)
        end

        def check_allowed_attributes(node, allowed, unit)
          record_id(node, unit)
          allowed_full = allowed + ["id"]
          if unit && version_of(unit) == "1.1"
            allowed_full += XSD11_ATTRIBUTES.fetch(node.name, [])
          end
          node.attributes.each do |a|
            ns = a.namespace&.uri.to_s
            if ns == XSD_NS
              add("scc-attribute",
                  "attribute '#{a.name}' must not be in the XML Schema namespace")
              next
            end
            next unless ns.empty?

            next if allowed_full.include?(a.name)

            add("scc-attribute",
                "attribute '#{a.name}' is not allowed on xs:#{node.name}")
          end
          unless %w[documentation appinfo].include?(node.name)
            node.children.each do |child|
              next unless child.respond_to?(:text?) && child.text?

              unless child.text.to_s.strip.empty?
                add("scc-content",
                    "unexpected text content inside xs:#{node.name}")
              end
            end
          end
        end

        # --------------------- declarations -------------------------

        def check_declaration(node, unit, global: false)
          record_id(node, unit)
          case node.name
          when "element" then check_element(node, unit, global: global)
          when "attribute" then check_attribute(node, unit, global: global)
          when "complexType" then check_complex_type(node, unit, global: global)
          when "simpleType" then check_simple_type(node, unit, global: global)
          when "group" then check_group(node, unit, global: global)
          when "attributeGroup"
            check_attribute_group(node, unit, global: global)
          when "notation" then check_notation(node, unit)
          end
        end

        def register_global(kind, node, unit, name = nil)
          name ||= plain_attr(node, "name")
          return unless name

          qname = "{#{unit.tns}}#{name}"
          return if name.empty?

          @declarations << { kind: kind.to_s, node: node, unit: unit,
                             qname: qname, name: name,
                             redefine: inside_redefine?(node) }
        end

        def inside_redefine?(node)
          current = node.parent
          while current&.element?
            return true if %w[redefine override].include?(current.name)
            return false if current.name == "schema"

            current = current.parent
          end
          false
        end

        def check_name_attr(node, _unit, global:)
          name = plain_attr(node, "name")
          name = collapse(name) if name
          ref = plain_attr(node, "ref")
          if global
            if name.nil? || name.empty?
              add("scc-name", "global xs:#{node.name} requires @name")
            elsif !ncname?(name)
              add("scc-name", "@name '#{name}' is not an NCName")
            end
            unless ref.nil?
              add("scc-ref", "global xs:#{node.name} cannot carry @ref")
            end
          else
            if name && ref
              add("scc-name", "xs:#{node.name} cannot carry both @name and @ref")
            elsif name.nil? && ref.nil?
              add("scc-name", "xs:#{node.name} requires @name or @ref")
            end
            if name && !name.empty? && !ncname?(name)
              add("scc-name", "@name '#{name}' is not an NCName")
            end
            if ref && !ref.empty?
              check_qname_attr(node, "ref")
            end
          end
        end

        # ---- element ----
        def check_element(node, unit, global: false)
          check_allowed_attributes(node, ALLOWED_ATTRIBUTES["element"], unit)
          check_name_attr(node, unit, global: global)

          name = plain_attr(node, "name")
          ref = plain_attr(node, "ref")
          is_ref = ref && !ref.empty?

          if is_ref
            %w[type nillable form].each do |forbidden|
              if attr_present?(node, forbidden)
                add("scc-element", "element ref cannot carry @#{forbidden}")
              end
            end
            if name && !name.empty?
              add("scc-element", "element ref cannot carry @name")
            end
          end

          if global
            %w[minOccurs maxOccurs form].each do |forbidden|
              add("scc-element", "global element cannot carry @#{forbidden}") if
                attr_present?(node, forbidden)
            end
          elsif !is_ref
            %w[abstract final].each do |forbidden|
              if attr_present?(node, forbidden)
                add("scc-element",
                    "a local element declaration cannot carry @#{forbidden}")
              end
            end
          end

          check_occurrence(node, unit)

          if attr_present?(node, "default") && attr_present?(node, "fixed")
            add("scc-element", "element cannot carry both @default and @fixed")
          end
          check_qname_attr(node, "type") if attr_present?(node, "type") &&
            !plain_attr(node, "type").to_s.empty?
          if attr_present?(node, "substitutionGroup") &&
              !plain_attr(node, "substitutionGroup").to_s.empty?
            if unit && version_of(unit) == "1.1"
              plain_attr(node, "substitutionGroup").to_s.split(
                Moxml::RactorLocal.regexp(/[ \t\r\n]+/),
              ).reject(&:empty?).each do |tok|
                check_qname_value(node, "substitutionGroup", tok)
              end
            else
              check_qname_attr(node, "substitutionGroup")
            end
          end

          %w[nillable abstract].each do |flag|
            value = plain_attr(node, flag)
            if value && !boolean_lexical?(value)
              add("scc-element", "@#{flag} must be boolean, got '#{value}'")
            end
          end
          check_derivation_tokens(node, "final",
                                  %w[extension restriction])
          check_derivation_tokens(node, "block",
                                  %w[extension restriction substitution])

          # children: annotation?, (simpleType | complexType)?, identity constraints*
          kids = xs_children(node)
          check_annotation_position(node, unit)
          content_kids = kids.reject { |k| k.name == "annotation" }
          children(node).each do |c|
            unless xs?(c)
              add("scc-element", "element may not contain foreign element #{c.name}")
            end
          end
          seen_type = false
          idc_seen = false
          alternative_seen = false
          content_kids.each do |child|
            case child.name
            when "simpleType", "complexType"
              if seen_type || alternative_seen
                add("scc-element", "element may declare only one type")
              end
              seen_type = true
              if idc_seen
                add("scc-element", "element type must precede identity constraints")
              end
              check_declaration(child, unit, global: false)
            when "alternative"
              alternative_seen = true
              if idc_seen
                add("scc-element", "xs:alternative must precede identity constraints")
              end
              check_alternative(child, unit)
            when "unique", "key", "keyref"
              idc_seen = true
              check_identity_constraint(child, unit)
            else
              add("scc-element", "xs:#{child.name} is not allowed in xs:element")
            end
          end

          register_global(:element, node, unit) if global
          @declarations << { kind: "element_local", node: node, unit: unit } unless global
        end

        # ---- attribute ----
        def check_attribute(node, unit, global: false)
          check_allowed_attributes(node, ALLOWED_ATTRIBUTES["attribute"], unit)
          check_name_attr(node, unit, global: global)

          ref = plain_attr(node, "ref")
          is_ref = ref && !ref.empty?
          if is_ref
            %w[type form].each do |forbidden|
              if attr_present?(node, forbidden)
                add("scc-attribute", "attribute ref cannot carry @#{forbidden}")
              end
            end
            if plain_attr(node, "name").to_s != ""
              add("scc-attribute", "attribute ref cannot carry @name")
            end
          end
          if global
            %w[use form].each do |forbidden|
              add("scc-attribute", "global attribute cannot carry @#{forbidden}") if
                attr_present?(node, forbidden)
            end
          end

          use = plain_attr(node, "use")
          if use && !USE_VALUES.include?(use)
            add("scc-attribute", "@use must be optional|required|prohibited, got '#{use}'")
          end
          if attr_present?(node, "default") && attr_present?(node, "fixed")
            add("scc-attribute", "attribute cannot carry both @default and @fixed")
          end
          if use == "prohibited" && attr_present?(node, "default")
            add("scc-attribute",
                "a prohibited attribute use cannot carry @default")
          end
          if use == "required" && attr_present?(node, "default")
            add("scc-attribute",
                "a required attribute use cannot carry @default")
          end
          check_qname_attr(node, "type") if attr_present?(node, "type") &&
            !plain_attr(node, "type").to_s.empty?

          form = plain_attr(node, "form")
          if form && !FORM_VALUES.include?(form)
            add("scc-attribute", "@form must be qualified|unqualified, got '#{form}'")
          end
          if form && global
            add("scc-attribute", "global attribute cannot carry @form")
          end
          if form == "qualified" && plain_attr(unit.root, "targetNamespace").nil?
            add("scc-attribute", "form='qualified' requires a targetNamespace")
          end

          kids = xs_children(node)
          check_annotation_position(node, unit)
          content_kids = kids.reject { |k| k.name == "annotation" }
          content_kids.each do |child|
            if child.name == "simpleType" && !is_ref
              check_declaration(child, unit, global: false)
            else
              add("scc-attribute",
                  "xs:#{child.name} is not allowed in xs:attribute")
            end
          end
          children(node).each do |c|
            unless xs?(c)
              add("scc-attribute", "attribute may not contain foreign element #{c.name}")
            end
          end

          register_global(:attribute, node, unit) if global
          @declarations << { kind: "attribute_local", node: node, unit: unit } unless global
        end

        # ---- complexType ----
        def check_complex_type(node, unit, global: false)
          check_allowed_attributes(node, ALLOWED_ATTRIBUTES["complexType"], unit)
          name = plain_attr(node, "name")
          if global
            if name.nil? || name.empty?
              add("scc-name", "global xs:complexType requires @name")
            elsif !ncname?(name)
              add("scc-name", "@name '#{name}' is not an NCName")
            end
            if attr_present?(node, "ref")
              add("scc-ref", "complexType cannot carry @ref")
            end
          elsif name && !name.empty?
            add("scc-name", "local xs:complexType cannot carry @name")
          end
          %w[mixed abstract].each do |flag|
            value = plain_attr(node, flag)
            if value && !boolean_lexical?(value)
              add("scc-complexType", "@#{flag} must be boolean, got '#{value}'")
            end
          end
          check_derivation_tokens(node, "final", DERIVATION_TOKENS)
          check_derivation_tokens(node, "block", DERIVATION_TOKENS)

          kids = xs_children(node)
          check_annotation_position(node, unit)
          children(node).each do |c|
            unless xs?(c)
              add("scc-complexType", "complexType may not contain foreign element #{c.name}")
            end
          end
          content_kids = kids.reject { |k| k.name == "annotation" }
          content = content_kids.select do |c|
            %w[simpleContent complexContent].include?(c.name)
          end
          if content.size > 1
            add("scc-complexType", "complexType may contain only one content model")
          end
          if content.any?
            wrapper = content.first
            type_mixed = plain_attr(node, "mixed")
            content_mixed = plain_attr(wrapper, "mixed") if wrapper.name == "complexContent"
            if type_mixed && content_mixed &&
                boolean_lexical?(type_mixed) && boolean_lexical?(content_mixed)
              type_true = %w[true 1].include?(collapse(type_mixed))
              content_true = %w[true 1].include?(collapse(content_mixed))
              if type_true != content_true
                add("ct-props-correct",
                    "complexType @mixed conflicts with complexContent @mixed")
              end
            end
            others = content_kids - content
            others.each do |other|
              if other.name == "assert"
                check_assert(other, unit)
              else
                add("scc-complexType",
                    "complexType with #{content.first.name} cannot also carry " \
                    "xs:#{other.name}")
              end
            end
            check_content_wrapper(content.first, unit)
          else
            check_complex_type_content(node, content_kids, unit)
          end

          register_global(:complexType, node, unit) if global
          @declarations << { kind: "complexType_local", node: node, unit: unit } unless global
        end

        def check_content_wrapper(node, unit)
          name = node.name
          check_allowed_attributes(node, ALLOWED_ATTRIBUTES[name], unit)
          kids = xs_children(node)
          check_annotation_position(node, unit)
          content_kids = kids.reject { |k| k.name == "annotation" }
          if content_kids.size != 1 ||
              !%w[restriction extension].include?(content_kids.first&.name)
            add("scc-#{name}",
                "xs:#{name} must contain exactly one restriction or extension")
            return
          end
          inner = content_kids.first
          if name == "simpleContent"
            # restriction/extension of simple content cannot carry a particle
            check_simple_content_derivation(inner, unit)
          else
            check_complex_content_derivation(inner, unit)
          end
        end

        def check_simple_content_derivation(node, unit)
          check_allowed_attributes(node, ALLOWED_ATTRIBUTES[node.name], unit)
          check_qname_attr(node, "base") if attr_present?(node, "base")
          unless attr_present?(node, "base")
            add("scc-#{node.name}", "xs:#{node.name} requires @base")
          end
          kids = xs_children(node)
          check_annotation_position(node, unit)
          content_kids = kids.reject { |k| k.name == "annotation" }
          attrs_seen = false
          any_attr_count = 0
          content_kids.each do |child|
            case child.name
            when "attribute", "attributeGroup"
              if attrs_seen
                add("scc-simpleContent", "attributes must precede anyAttribute")
              end
              check_declaration(child, unit, global: false)
            when "anyAttribute"
              any_attr_count += 1
              if any_attr_count > 1
                add("scc-simpleContent", "only one xs:anyAttribute is allowed")
              end
              attrs_seen = true
              check_any_attribute(child, unit)
            when "assert"
              check_assert(child, unit)
            when *FACET_ELEMENTS, *ASSERTION_FACET_ELEMENTS
              if node.name == "extension"
                add("scc-simpleContent", "simpleContent extension cannot carry facets")
              else
                check_facet(child, unit)
              end
            when "simpleType"
              if node.name == "extension"
                add("scc-simpleContent", "simpleContent extension cannot carry a simpleType")
              end
            else
              add("scc-simpleContent", "xs:#{child.name} is not allowed here")
            end
          end
          @declarations << { kind: "simple_content", node: node, unit: unit }
        end

        def check_complex_complex_derivation(node, unit)
          check_allowed_attributes(node, ALLOWED_ATTRIBUTES[node.name], unit)
          unless attr_present?(node, "base")
            add("scc-#{node.name}", "xs:#{node.name} requires @base")
          end
          check_qname_attr(node, "base") if attr_present?(node, "base")
          kids = xs_children(node)
          check_annotation_position(node, unit)
          content_kids = kids.reject { |k| k.name == "annotation" }
          if node.name == "restriction" &&
              content_kids.any? { |k| k.name == "openContent" } &&
              content_kids.none? { |k| %w[sequence choice all group].include?(k.name) }
            add("scc-restriction",
                "an openContent in a complexContent restriction requires an explicit content particle")
          end
          check_complex_type_content(node, content_kids, unit)
          @declarations << { kind: "complex_content", node: node, unit: unit }
        end

        def check_complex_content_derivation(node, unit)
          check_complex_complex_derivation(node, unit)
        end

        # Validates the content children of a complexType or of a
        # complexContent extension/restriction: optional particle,
        # then attributes then anyAttribute, annotation first.
        def check_complex_type_content(_node, content_kids, unit)
          particle_seen = false
          attrs_seen = false
          any_attr_seen = false
          content_kids.each do |child|
            name = child.name
            case name
            when "group", "all", "choice", "sequence"
              if particle_seen
                add("scc-complexType", "content model may declare only one particle")
              end
              if attrs_seen || any_attr_seen
                add("scc-complexType", "content model particle must precede attributes")
              end
              particle_seen = true
              check_particle(child, unit)
            when "attribute", "attributeGroup"
              if any_attr_seen
                add("scc-complexType", "attributes must precede anyAttribute")
              end
              attrs_seen = true
              check_declaration(child, unit, global: false)
            when "anyAttribute"
              if any_attr_seen
                add("scc-complexType", "only one xs:anyAttribute is allowed")
              end
              any_attr_seen = true
              check_any_attribute(child, unit)
            when "openContent"
              check_open_content(child, unit)
            when "assert"
              check_assert(child, unit)
            when *FACET_ELEMENTS
              # only valid inside simpleContent restriction
              add("scc-complexType", "facet xs:#{name} is not allowed in complexType")
            else
              add("scc-complexType", "xs:#{name} is not allowed here")
            end
          end
        end

        # ---- simpleType ----
        def check_simple_type(node, unit, global: false)
          check_allowed_attributes(node, ALLOWED_ATTRIBUTES["simpleType"], unit)
          name = plain_attr(node, "name")
          if global
            if name.nil? || name.empty?
              add("scc-name", "global xs:simpleType requires @name")
            elsif !ncname?(name)
              add("scc-name", "@name '#{name}' is not an NCName")
            end
            if attr_present?(node, "ref")
              add("scc-ref", "simpleType cannot carry @ref")
            end
          elsif name && !name.empty?
            add("scc-name", "local xs:simpleType cannot carry @name")
          end
          final_tokens = if unit && version_of(unit) == "1.1"
                           SIMPLE_DERIVATION_TOKENS + ["extension"]
                         else
                           SIMPLE_DERIVATION_TOKENS
                         end
          check_derivation_tokens(node, "final", final_tokens)

          kids = xs_children(node)
          check_annotation_position(node, unit)
          children(node).each do |c|
            unless xs?(c)
              add("scc-simpleType", "simpleType may not contain foreign element #{c.name}")
            end
          end
          content_kids = kids.reject { |k| k.name == "annotation" }
          if content_kids.size != 1 ||
              !%w[restriction list union].include?(content_kids.first&.name)
            add("scc-simpleType",
                "xs:simpleType must contain exactly one of restriction, list or union")
            content_kids.each do |child|
              case child.name
              when "restriction", "list", "union"
                check_simple_type_body(child, unit)
              else
                add("scc-simpleType", "xs:#{child.name} is not allowed in xs:simpleType")
              end
            end
          else
            check_simple_type_body(content_kids.first, unit)
          end

          register_global(:simpleType, node, unit) if global
          @declarations << { kind: "simpleType_local", node: node, unit: unit } unless global
        end

        def check_simple_type_body(node, unit)
          case node.name
          when "restriction"
            check_allowed_attributes(node, %w[base], unit)
            check_annotation_position(node, unit)
            kids = xs_children(node).reject { |k| k.name == "annotation" }
            has_base = attr_present?(node, "base") &&
              !plain_attr(node, "base").to_s.empty?
            inline_bases = kids.select { |k| k.name == "simpleType" }
            if has_base && inline_bases.any?
              add("scc-restriction", "restriction cannot have both @base and an inline simpleType")
            elsif !has_base && inline_bases.empty?
              add("scc-restriction", "restriction requires @base or an inline simpleType")
            elsif inline_bases.size > 1
              add("scc-restriction", "restriction may carry only one inline base simpleType")
            end
            if has_base
              bq = check_qname_attr(node, "base")
              if bq == "{#{XSD_NS}}anySimpleType"
                add("cos-st-restricts",
                    "a simpleType restriction base must not be xs:anySimpleType")
              elsif bq == "{#{XSD_NS}}anyAtomicType"
                add("cos-st-restricts",
                    "a simpleType restriction base must not be xs:anyAtomicType")
              end
            end
            inline_bases.each do |st|
              if attr_present?(st, "name")
                add("scc-restriction", "an inline restriction base simpleType cannot carry @name")
              end
              check_declaration(st, unit, global: false)
            end
            kids.each do |child|
              next if child.name == "simpleType"

              if FACET_ELEMENTS.include?(child.name) ||
                  ASSERTION_FACET_ELEMENTS.include?(child.name)
                check_facet(child, unit)
              elsif child.name == "annotation"
                next
              else
                add("scc-restriction",
                    "xs:#{child.name} is not allowed in a simpleType restriction")
              end
            end
          when "list"
            check_allowed_attributes(node, %w[itemType], unit)
            check_annotation_position(node, unit)
            kids = xs_children(node).reject { |k| k.name == "annotation" }
            has_item = attr_present?(node, "itemType") &&
              !plain_attr(node, "itemType").to_s.empty?
            inline = kids.select { |k| k.name == "simpleType" }
            if has_item && inline.any?
              add("scc-list", "list cannot have both @itemType and an inline simpleType")
            elsif !has_item && inline.empty?
              add("scc-list", "list requires @itemType or an inline simpleType")
            elsif inline.size > 1
              add("scc-list", "list may carry only one inline itemType simpleType")
            end
            if has_item
              iq = check_qname_attr(node, "itemType")
              if iq == "{#{XSD_NS}}anyAtomicType"
                add("scc-list", "xs:anyAtomicType cannot be the item type of a list")
              end
            end
            inline.each { |st| check_declaration(st, unit, global: false) }
            kids.each do |child|
              next if child.name == "simpleType"

              add("scc-list", "xs:#{child.name} is not allowed in xs:list")
            end
          when "union"
            check_allowed_attributes(node, %w[memberTypes], unit)
            check_annotation_position(node, unit)
            kids = xs_children(node).reject { |k| k.name == "annotation" }
            members = qname_list(node, "memberTypes")
            inline = kids.select { |k| k.name == "simpleType" }
            if (members.nil? || members.empty?) && inline.empty?
              add("scc-union", "union requires @memberTypes or inline simpleTypes")
            end
            (members || []).each do |(_, mq)|
              next unless mq == "{#{XSD_NS}}anyAtomicType"

              add("scc-union",
                  "xs:anyAtomicType cannot be a union member type")
            end
            inline.each { |st| check_declaration(st, unit, global: false) }
            kids.each do |child|
              next if child.name == "simpleType"

              add("scc-union", "xs:#{child.name} is not allowed in xs:union")
            end
          end
        end

        # ---- group / attributeGroup ----
        def check_group(node, unit, global: false)
          check_allowed_attributes(node, ALLOWED_ATTRIBUTES["group"], unit)
          check_name_attr(node, unit, global: global)
          kids = xs_children(node)
          check_annotation_position(node, unit)
          content_kids = kids.reject { |k| k.name == "annotation" }
          if global
            %w[minOccurs maxOccurs].each do |forbidden|
              if attr_present?(node, forbidden)
                add("scc-group", "a named group definition cannot carry @#{forbidden}")
              end
            end
            if content_kids.size != 1 ||
                !%w[sequence choice all].include?(content_kids.first&.name)
              add("scc-group", "a named group must contain exactly one model group")
            end
            if content_kids.size == 1 &&
                %w[sequence choice all].include?(content_kids.first.name)
              %w[minOccurs maxOccurs].each do |attr|
                value = plain_attr(content_kids.first, attr)
                if value && collapse(value) != "1"
                  add("scc-group",
                      "the model group of a named group definition cannot carry @#{attr} other than 1")
                end
              end
            end
            content_kids.each do |child|
              if %w[sequence choice all].include?(child.name)
                check_particle(child, unit)
              else
                add("scc-group", "xs:#{child.name} is not allowed in xs:group")
              end
            end
            register_global(:group, node, unit)
          else
            if plain_attr(node, "ref").nil? || plain_attr(node, "ref").empty?
              add("scc-group", "a group reference requires @ref")
            end
            content_kids.each do |child|
              add("scc-group", "a group reference cannot contain xs:#{child.name}")
            end
            check_occurrence(node, unit)
            @declarations << { kind: "group_ref", node: node, unit: unit }
          end
        end

        def check_attribute_group(node, unit, global: false)
          check_allowed_attributes(node, ALLOWED_ATTRIBUTES["attributeGroup"], unit)
          check_name_attr(node, unit, global: global)
          kids = xs_children(node)
          check_annotation_position(node, unit)
          content_kids = kids.reject { |k| k.name == "annotation" }
          if global
            any_seen = false
            content_kids.each do |child|
              case child.name
              when "attribute"
                if any_seen
                  add("scc-attributeGroup", "attributes must precede anyAttribute")
                end
                check_attribute(child, unit, global: false)
              when "attributeGroup"
                if any_seen
                  add("scc-attributeGroup", "attributeGroup refs must precede anyAttribute")
                end
                check_attribute_group(child, unit, global: false)
              when "anyAttribute"
                if any_seen
                  add("scc-attributeGroup", "only one xs:anyAttribute is allowed")
                end
                any_seen = true
                check_any_attribute(child, unit)
              else
                add("scc-attributeGroup",
                    "xs:#{child.name} is not allowed in xs:attributeGroup")
              end
            end
            register_global(:attributeGroup, node, unit)
          else
            if plain_attr(node, "ref").nil? || plain_attr(node, "ref").empty?
              add("scc-attributeGroup", "an attributeGroup reference requires @ref")
            end
            content_kids.each do |child|
              add("scc-attributeGroup",
                  "an attributeGroup reference cannot contain xs:#{child.name}")
            end
            @declarations << { kind: "attributeGroup_ref", node: node, unit: unit }
          end
        end

        # ---- notation ----
        def check_notation(node, unit, _global: false)
          check_allowed_attributes(node, ALLOWED_ATTRIBUTES["notation"], unit)
          check_name_attr(node, unit, global: true)
          if plain_attr(node, "public").to_s.empty? && plain_attr(node, "system").to_s.empty?
            add("scc-notation",
                "xs:notation requires @public or @system")
          end
          kids = xs_children(node)
          check_annotation_position(node, unit)
          kids.reject { |k| k.name == "annotation" }.each do |child|
            add("scc-notation", "xs:#{child.name} is not allowed in xs:notation")
          end
          children(node).each do |c|
            unless xs?(c)
              add("scc-notation", "notation may not contain foreign element #{c.name}")
            end
          end
          register_global(:notation, node, unit)
        end

        # ---- particles ----
        def check_particle(node, unit)
          case node.name
          when "sequence", "choice", "all"
            check_model_group(node, unit)
          when "group"
            check_group(node, unit, global: false)
          when "element"
            check_element(node, unit, global: false)
          when "any"
            check_any(node, unit)
          else
            add("scc-particle", "xs:#{node.name} is not a particle")
          end
        end

        def check_model_group(node, unit)
          check_allowed_attributes(node, ALLOWED_ATTRIBUTES[node.name], unit)
          check_occurrence(node, unit)
          kids = xs_children(node)
          check_annotation_position(node, unit)
          children(node).each do |c|
            unless xs?(c)
              add("scc-model-group",
                  "#{node.name} may not contain foreign element #{c.name}")
            end
          end
          content_kids = kids.reject { |k| k.name == "annotation" }
          case node.name
          when "all"
            v11 = unit && version_of(unit) == "1.1"
            min = plain_attr(node, "minOccurs")
            max = plain_attr(node, "maxOccurs")
            if min && !Moxml::RactorLocal.regexp(NONNEGATIVE_INTEGER).match?(min)
              add("scc-occurrence", "xs:all @minOccurs '#{min}' is not a nonNegativeInteger")
            end
            if max && !Moxml::RactorLocal.regexp(NONNEGATIVE_INTEGER).match?(max)
              add("scc-occurrence", "xs:all @maxOccurs '#{max}' is not a nonNegativeInteger")
            end
            unless v11
              if min && Integer(min, 10) > 1
                add("scc-all", "xs:all minOccurs must be 0 or 1")
              end
              if max && Integer(max, 10) != 1
                add("scc-all", "xs:all maxOccurs must be 1")
              end
            end
            all_names = {}
            content_kids.each do |child|
              unless %w[element].include?(child.name) ||
                  (v11 && %w[any group].include?(child.name))
                add("scc-all", "xs:all may contain only element declarations, got xs:#{child.name}")
                next
              end
              if child.name == "element"
                check_element(child, unit, global: false)
                ename = plain_attr(child, "ref") || plain_attr(child, "name")
                if ename && all_names[ename]
                  add("scc-all", "xs:all contains duplicate element '#{ename}'")
                end
                all_names[ename] = true if ename
                cmin = plain_attr(child, "minOccurs")
                cmax = plain_attr(child, "maxOccurs")
                if cmin && !Moxml::RactorLocal.regexp(NONNEGATIVE_INTEGER).match?(cmin)
                  add("scc-occurrence", "element @minOccurs '#{cmin}' is not a nonNegativeInteger")
                elsif !v11 && cmin && Integer(cmin, 10) > 1
                  add("scc-all", "xs:all element minOccurs must be 0 or 1")
                end
                if cmax && !(v11 && cmax == "unbounded") &&
                    !Moxml::RactorLocal.regexp(NONNEGATIVE_INTEGER).match?(cmax)
                  add("scc-occurrence", "element @maxOccurs '#{cmax}' is not a nonNegativeInteger")
                elsif !v11 && cmax && (cmax == "unbounded" || Integer(cmax, 10) > 1)
                  add("scc-all", "xs:all element maxOccurs must be 0 or 1")
                end
              else
                check_particle(child, unit)
              end
            end
          else
            content_kids.each do |child|
              unless %w[element group choice sequence any].include?(child.name)
                add("scc-#{node.name}",
                    "xs:#{child.name} is not allowed in xs:#{node.name}")
                next
              end
              check_particle(child, unit)
            end
          end
        end

        def check_occurrence(node, _unit = nil)
          min = plain_attr(node, "minOccurs")
          max = plain_attr(node, "maxOccurs")
          min_value = 1
          max_value = 1
          if min
            unless Moxml::RactorLocal.regexp(NONNEGATIVE_INTEGER).match?(min)
              add("scc-occurrence", "@minOccurs '#{min}' is not a nonNegativeInteger")
              return
            end
            min_value = Integer(min, 10)
          end
          if max
            if max != "unbounded"
              unless Moxml::RactorLocal.regexp(NONNEGATIVE_INTEGER).match?(max)
                add("scc-occurrence", "@maxOccurs '#{max}' is not a nonNegativeInteger or unbounded")
                return
              end
              max_value = Integer(max, 10)
              if min_value > max_value
                add("scc-occurrence",
                    "@minOccurs #{min_value} exceeds @maxOccurs #{max_value}")
              end
            end
          elsif min_value > 1
            add("scc-occurrence",
                "@minOccurs #{min_value} exceeds the default @maxOccurs 1")
          end
        end

        # ---- wildcards ----
        def check_any(node, unit)
          check_allowed_attributes(node, ALLOWED_ATTRIBUTES["any"], unit)
          check_occurrence(node)
          check_annotation_position(node, unit, allow_annotation: true)
          kids = xs_children(node)
          kids.reject { |k| k.name == "annotation" }.each do |child|
            add("scc-any", "xs:#{child.name} is not allowed in xs:any")
          end
          check_wildcard_namespace(node, "namespace")
          check_process_contents(node)
        end

        def check_any_attribute(node, unit)
          check_allowed_attributes(node, ALLOWED_ATTRIBUTES["anyAttribute"], unit)
          check_annotation_position(node, unit, allow_annotation: true)
          kids = xs_children(node)
          kids.reject { |k| k.name == "annotation" }.each do |child|
            add("scc-anyAttribute", "xs:#{child.name} is not allowed in xs:anyAttribute")
          end
          check_wildcard_namespace(node, "namespace")
          check_process_contents(node)
        end

        def check_wildcard_namespace(node, name)
          value = plain_attr(node, name)
          return if value.nil?

          tokens = value.to_s.split(Moxml::RactorLocal.regexp(/\s+/)).reject(&:empty?)
          if tokens.empty?
            return
          end

          if tokens.include?("##any")
            if tokens.size > 1 || tokens.first != "##any"
              add("scc-wildcard",
                  "@#{name} '##any' cannot combine with other namespace tokens")
            end
            return
          end
          if tokens.include?("##other")
            if tokens.size > 1
              add("scc-wildcard",
                  "@#{name} '##other' cannot combine with other namespace tokens")
            end
            return
          end
          tokens.each do |token|
            next if %w[##targetNamespace ##local].include?(token)

            if token.start_with?("##")
              add("scc-wildcard",
                  "@#{name} lists unknown namespace token '#{token}'")
              next
            end
          end
        end

        def check_process_contents(node)
          value = plain_attr(node, "processContents")
          return if value.nil?

          unless PROCESS_CONTENTS.include?(value)
            add("scc-wildcard",
                "@processContents must be strict|lax|skip, got '#{value}'")
          end
        end

        def strip_xpath_literals(test)
          out = +""
          i = 0
          while i < test.length
            ch = test[i]
            if ["'", '"'].include?(ch)
              q = ch
              i += 1
              i += 1 while i < test.length && test[i] != q
              i += 1
              out << " "
            else
              out << ch
              i += 1
            end
          end
          out
        end

        def check_alternative(node, unit)
          check_allowed_attributes(
            node, ALLOWED_ATTRIBUTES["alternative"], unit
          )
          test = plain_attr(node, "test")
          if test && test.to_s.strip.empty?
            add("scc-alternative", "xs:alternative @test must not be empty")
          end
          if test && !test.to_s.strip.empty?
            stripped = strip_xpath_literals(test.to_s)
            if Moxml::RactorLocal.regexp(/\$[A-Za-z_]/).match?(stripped)
              add("scc-alternative",
                  "xs:alternative test references an undeclared variable")
            end
            match = Moxml::RactorLocal.regexp(
              /instance\s+of\s+([A-Za-z_][\w.-]*(?::[A-Za-z_][\w.-]*)?)/,
            ).match(stripped)
            if match
              rest = stripped[match.end(0)..].to_s.lstrip
              unless rest.start_with?("(")
                qname = resolve_qname(match[1], node)
                unless qname.is_a?(String) && qname.start_with?("{#{XSD_NS}}")
                  add("scc-alternative",
                      "xs:alternative test uses a user-defined type in instance of")
                end
              end
            end
          end
          kids = xs_children(node)
          check_annotation_position(node, unit)
          kids.reject { |k| k.name == "annotation" }.each do |child|
            case child.name
            when "simpleType", "complexType"
              check_declaration(child, unit, global: false)
            else
              add("scc-alternative",
                  "xs:#{child.name} is not allowed in xs:alternative")
            end
          end
          # @type resolves after all global declarations are collected.
          @declarations << { kind: "alternative", node: node, unit: unit }
        end

        # ---- identity constraints ----
        def check_identity_constraint(node, unit)
          name = node.name
          allowed = ALLOWED_ATTRIBUTES[name]
          check_allowed_attributes(node, allowed, unit)
          v11 = unit && version_of(unit) == "1.1"
          cname = plain_attr(node, "name")
          ref = plain_attr(node, "ref")
          has_ref = v11 && ref && !ref.empty?
          if has_ref
            if qname_valid?(ref)
              check_qname_value(node, "ref", ref)
            else
              add("scc-ic", "xs:#{name} @ref '#{ref}' is not a QName")
            end
            if cname && !cname.empty?
              add("scc-ic", "xs:#{name} with @ref cannot carry @name")
            end
          else
            if cname.nil? || cname.empty?
              add("scc-ic", "xs:#{name} requires @name")
            elsif !ncname?(cname)
              add("scc-ic", "xs:#{name} @name '#{cname}' is not an NCName")
            end
            if name == "keyref"
              refer = plain_attr(node, "refer")
              if refer.nil? || refer.empty?
                add("scc-ic", "xs:keyref requires @refer")
              elsif !qname_valid?(refer)
                add("scc-ic", "xs:keyref @refer '#{refer}' is not a QName")
              end
            end
          end
          kids = xs_children(node)
          check_annotation_position(node, unit)
          content_kids = kids.reject { |k| k.name == "annotation" }
          if has_ref
            content_kids.each do |child|
              add("scc-ic", "xs:#{child.name} is not allowed with xs:#{name} @ref")
            end
          else
            selectors = content_kids.select { |k| k.name == "selector" }
            fields = content_kids.select { |k| k.name == "field" }
            if selectors.size != 1
              add("scc-ic", "xs:#{name} requires exactly one xs:selector")
            end
            if fields.empty?
              add("scc-ic", "xs:#{name} requires at least one xs:field")
            end
            seen_field = false
            content_kids.each do |child|
              case child.name
              when "selector"
                if seen_field
                  add("scc-ic", "xs:selector must precede the xs:field elements")
                end
                check_selector_or_field(child, unit, :selector)
              when "field"
                seen_field = true
                check_selector_or_field(child, unit, :field)
              else
                add("scc-ic", "xs:#{child.name} is not allowed in xs:#{name}")
              end
            end
          end
          constraint_qname = cname && !cname.empty? ? "{#{unit.tns}}#{collapse(cname)}" : nil
          @declarations << { kind: "identity_constraint", node: node,
                             unit: unit, ic_type: name,
                             qname: constraint_qname }
        end

        def check_selector_or_field(node, unit, kind)
          check_allowed_attributes(node, ALLOWED_ATTRIBUTES[node.name], unit)
          xpath = plain_attr(node, "xpath")
          if xpath.nil? || xpath.empty?
            add("scc-ic", "xs:#{kind} requires @xpath")
          else
            valid = if kind == :selector
                      valid_selector_xpath?(xpath, node)
                    else
                      valid_field_xpath?(xpath, node)
                    end
            unless valid
              add("c-selector-xpath",
                  "the #{kind} xpath '#{xpath}' is not in the XSD XPath subset")
            end
          end
          kids = xs_children(node)
          check_annotation_position(node, unit)
          kids.reject { |k| k.name == "annotation" }.each do |child|
            add("scc-ic", "xs:#{child.name} is not allowed in xs:#{kind}")
          end
        end

        def valid_selector_xpath?(value, node)
          validate_subset_xpath(value.to_s, node, field: false)
        end

        def valid_field_xpath?(value, node)
          validate_subset_xpath(value.to_s, node, field: true)
        end

        # Tokenizes the restricted XPath subset (XSD Structures
        # §3.11.6): whitespace separates tokens; "//", "::", "|",
        # "/", "@", ".", "*" and NameTests are tokens. Returns nil
        # when a malformed token appears.
        def xpath_tokens(value)
          tokens = []
          i = 0
          len = value.length
          while i < len
            ch = value[i]
            if ch&.match?(Moxml::RactorLocal.regexp(/\s/))
              i += 1
              next
            end
            case ch
            when "|", "/", "@", ".", "*"
              if ch == "." && value[i, 2] == ".."
                return nil
              end

              if ch == "/" && value[i, 2] == "//"
                tokens << "//"
                i += 2
              elsif ch == "." && value[i, 3] == ".//"
                # handled as '.' + '//' below
                tokens << "."
                i += 1
              else
                tokens << ch
                i += 1
              end
            when ":"
              if value[i, 2] == "::"
                tokens << "::"
                i += 2
              else
                return nil
              end
            else
              start = i
              i += 1 while i < len && value[i] =~ Moxml::RactorLocal.regexp(/[A-Za-z0-9_.\-\u00C0-\uFFFF]/)
              name = value[start...i]
              return nil if name.empty?

              if i < len && value[i] == ":" && value[i + 1] != ":"
                nxt = value[i + 1]
                if nxt == "*"
                  tokens << "#{name}:*"
                  i += 2
                elsif nxt && nxt =~ Moxml::RactorLocal.regexp(/[A-Za-z_\u00C0-\uFFFF]/)
                  j = i + 1
                  j += 1 while j < len && value[j] =~ Moxml::RactorLocal.regexp(/[A-Za-z0-9_.\-\u00C0-\uFFFF]/)
                  tokens << "#{name}:#{value[(i + 1)...j]}"
                  i = j
                else
                  return nil
                end
              else
                tokens << name
              end
            end
          end
          tokens
        end

        def validate_subset_xpath(value, node, field:)
          tokens = xpath_tokens(value)
          return false if tokens.nil? || tokens.empty?

          segments = split_xpath_union(tokens)
          return false if segments.nil?

          segments.all? { |seg| valid_xpath_segment?(seg, node, field) }
        end

        def split_xpath_union(tokens)
          segments = [[]]
          tokens.each do |tok|
            if tok == "|"
              return nil if segments.last.empty?

              segments << []
            else
              segments.last << tok
            end
          end
          return nil if segments.last.empty?

          segments
        end

        def valid_xpath_segment?(tokens, node, field)
          idx = 0
          # optional leading '.' and/or '//'
          if tokens[idx] == "."
            idx += 1
            if idx < tokens.size && %w[// /].include?(tokens[idx])
              idx += 1
            end
          elsif tokens[idx] == "//"
            idx += 1
          end
          if idx >= tokens.size
            # bare '.' is a valid path; bare '.' '//' is not
            return tokens == ["."]
          end

          loop do
            consumed, = xpath_step(tokens, idx, node, field)
            return false unless consumed

            idx = consumed
            break if idx >= tokens.size
            return false unless tokens[idx] == "/"

            idx += 1
            return false if idx >= tokens.size
          end
          true
        end

        def xpath_step(tokens, idx, node, field)
          tok = tokens[idx]
          if tok == "@"
            return nil unless field

            nxt = tokens[idx + 1]
            return nil unless nxt && valid_name_test?(nxt, node)

            return [idx + 2, true]
          end
          if tok == "."
            return [idx + 1, false]
          end

          if tok == "child" && tokens[idx + 1] == "::"
            nxt = tokens[idx + 2]
            return nil unless nxt && valid_name_test?(nxt, node)

            return [idx + 3, false]
          end
          if tok == "attribute" && tokens[idx + 1] == "::"
            return nil unless field

            nxt = tokens[idx + 2]
            return nil unless nxt && valid_name_test?(nxt, node)

            return [idx + 3, true]
          end
          return nil if %w[self descendant descendant-or-self attribute].include?(tok)

          return nil unless valid_name_test?(tok, node)

          [idx + 1, false]
        end

        def valid_name_test?(text, node)
          return false if text.nil? || text.empty?
          return true if text == "*"

          if text.include?(":")
            prefix, _, local = text.partition(":")
            return false if prefix.empty? || local.empty?
            return false unless ncname?(prefix)
            return false unless local == "*" || ncname?(local)
            return true if prefix == "xml"

            !in_scope(node)[prefix].nil?
          else
            ncname?(text)
          end
        end

        # ---- facets ----
        def check_facet(node, unit)
          name = node.name
          allowed = FACET_ATTRIBUTES + ALLOWED_ATTRIBUTES.fetch(name, [])
          check_allowed_attributes(node, allowed, unit)
          if name == "assertion"
            unless attr_present?(node, "test")
              add("scc-facet", "xs:assertion requires @test")
            end
          elsif !attr_present?(node, "value")
            add("scc-facet", "xs:#{name} requires @value")
          end
          fixed = plain_attr(node, "fixed")
          if fixed && !boolean_lexical?(fixed)
            add("scc-facet", "xs:#{name} @fixed must be boolean, got '#{fixed}'")
          end
          kids = xs_children(node)
          check_annotation_position(node, unit)
          kids.reject { |k| k.name == "annotation" }.each do |child|
            add("scc-facet", "xs:#{child.name} is not allowed in xs:#{name}")
          end
          children(node).each do |c|
            unless xs?(c)
              add("scc-facet", "facet may not contain foreign element #{c.name}")
            end
          end
          @declarations << { kind: "facet", node: node, unit: unit }
        end

        def check_assert(node, unit)
          check_allowed_attributes(node, ALLOWED_ATTRIBUTES["assert"], unit)
          unless attr_present?(node, "test")
            add("scc-assert", "xs:assert requires @test")
          end
          kids = xs_children(node)
          check_annotation_position(node, unit)
          kids.reject { |k| k.name == "annotation" }.each do |child|
            add("scc-assert", "xs:#{child.name} is not allowed in xs:assert")
          end
        end

        def check_open_content(node, unit)
          check_allowed_attributes(node, ALLOWED_ATTRIBUTES["openContent"], unit)
          mode = plain_attr(node, "mode")
          if mode && !%w[interleave suffix none].include?(mode)
            add("scc-openContent", "@mode must be interleave|suffix|none")
          end
          kids = xs_children(node)
          kids.each do |child|
            if child.name == "any"
              check_any(child, unit)
            elsif child.name != "annotation"
              add("scc-openContent", "xs:#{child.name} is not allowed in xs:openContent")
            end
          end
          check_annotation_position(node, unit)
        end

        def check_default_open_content(node, unit)
          check_allowed_attributes(node, ALLOWED_ATTRIBUTES["defaultOpenContent"], unit)
          mode = plain_attr(node, "mode")
          if mode && !%w[interleave suffix].include?(mode)
            add("scc-defaultOpenContent", "@mode must be interleave|suffix")
          end
          kids = xs_children(node)
          kids.each do |child|
            if child.name == "any"
              check_any(child, unit)
            elsif child.name != "annotation"
              add("scc-defaultOpenContent",
                  "xs:#{child.name} is not allowed in xs:defaultOpenContent")
            end
          end
          check_annotation_position(node, unit)
        end

        # ------------------- reference checking ---------------------

        def check_references
          collect_global_components
          @declarations.each do |decl|
            node = decl[:node]
            unit = decl[:unit]
            case decl[:kind]
            when "element", "element_local"
              check_element_references(node, unit, decl[:kind] == "element")
            when "attribute", "attribute_local"
              check_attribute_references(node, unit, decl[:kind] == "attribute")
            when "complexType", "complexType_local"
              check_complex_type_references(node, unit)
            when "simpleType", "simpleType_local"
              check_simple_type_references(node, unit)
            when "group", "attributeGroup", "group_ref", "attributeGroup_ref"
              check_group_references(node, unit)
            when "simple_content", "complex_content"
              check_derivation_references(node, unit)
            when "facet"
              check_facet_semantics(node, unit)
            when "identity_constraint"
              check_identity_constraint_references(node, unit)
            when "alternative"
              if attr_present?(node, "type")
                check_type_reference(node, unit, "type")
              end
            end
          end
          check_substitution_groups
          check_identity_constraint_integrity
          check_element_consistency
          check_attribute_integrity
          check_particle_upa
          check_simple_type_cycles
          check_simple_type_notation_rules
        end

        def identity_constraint_declarations
          @declarations.select do |d|
            d[:kind] == "identity_constraint" && d[:qname]
          end
        end

        def check_identity_constraint_integrity
          by_qname = {}
          identity_constraint_declarations.each do |decl|
            qname = decl[:qname]
            if by_qname.key?(qname)
              add("src-identity-constraint-definition",
                  "duplicate identity constraint name '#{decl[:node].attribute('name')&.value}'")
            else
              by_qname[qname] = decl
            end
          end
          identity_constraint_declarations.each do |decl|
            node = decl[:node]
            next unless node.name == "keyref"

            refer = plain_attr(node, "refer")
            next if refer.nil? || refer.empty?

            ref_qname = resolve_qname(refer, node)
            next unless ref_qname.is_a?(String)

            target = by_qname[ref_qname]
            next unless target
            next unless %w[key unique].include?(target[:ic_type])

            ours = xs_children(node).count { |c| c.name == "field" }
            theirs = xs_children(target[:node]).count { |c| c.name == "field" }
            if ours != theirs
              add("c-props-correct",
                  "keyref '#{plain_attr(node, 'name')}' has #{ours} fields but refers to a constraint with #{theirs}")
            end
          end
        end

        def content_particles(type_node)
          kids = xs_children(type_node)
          direct = kids.select { |c| %w[group all choice sequence].include?(c.name) }
          return direct unless direct.empty?

          inner = kids.find { |c| c.name == "complexContent" }
          return [] unless inner

          deriv = xs_children(inner).find do |c|
            %w[restriction extension].include?(c.name)
          end
          return [] unless deriv

          xs_children(deriv).select do |c|
            %w[group all choice sequence].include?(c.name)
          end
        end

        def check_element_consistency
          @declarations.each do |decl|
            next unless %w[complexType complexType_local].include?(decl[:kind])

            type_node = decl[:node]
            particles = content_particles(type_node)
            base_particles = extension_base_particles(type_node, {})
            particles = base_particles + particles
            next if particles.empty?

            seen = {}
            collect_content_elements(particles, seen, {})
            seen.each do |qname, types|
              unique = types.uniq
              next if unique.size <= 1
              next if unique.include?(:any) && unique.size == 2 && false

              add("cos-element-consistent",
                  "element '#{local_part(qname)}' is declared with inconsistent types in one content model")
            end
            wildcards = content_wildcards(particles)
            wildcards.each do |any_node|
              next if plain_attr(any_node, "processContents") == "skip"

              seen.each_key do |qname|
                global = @globals[:element][qname]
                next unless global
                next unless wildcard_admits_child?(any_node, qname)

                local_node = content_element_particles(particles).find do |p|
                  element_particle_qname(p) == qname
                end
                next unless local_node

                local_alts = element_alternatives_key(local_node)
                global_alts = element_alternatives_key(global)
                next if local_alts == global_alts

                add("cos-element-consistent",
                    "element '#{local_part(qname)}' type table conflicts with a wildcard-admitted global declaration")
              end
            end
          end
        end

        def content_element_particles(particles, visited = {}, out = [])
          particles.each do |particle|
            case particle.name
            when "element"
              out << particle
            when "sequence", "choice", "all"
              content_element_particles(xs_children(particle), visited, out)
            when "group"
              ref = plain_attr(particle, "ref")
              q = ref && resolve_qname(ref, particle)
              group = q.is_a?(String) ? @globals[:group][q] : nil
              next unless group
              next if visited[group.object_id]

              visited[group.object_id] = true
              inner = xs_children(group).find do |c|
                %w[all choice sequence].include?(c.name)
              end
              content_element_particles([inner], visited, out) if inner
            end
          end
          out
        end

        def content_wildcards(particles, visited = {}, out = [])
          particles.each do |particle|
            case particle.name
            when "any"
              out << particle
            when "sequence", "choice", "all"
              content_wildcards(xs_children(particle), visited, out)
            when "group"
              ref = plain_attr(particle, "ref")
              q = ref && resolve_qname(ref, particle)
              group = q.is_a?(String) ? @globals[:group][q] : nil
              next unless group
              next if visited[group.object_id]

              visited[group.object_id] = true
              inner = xs_children(group).find do |c|
                %w[all choice sequence].include?(c.name)
              end
              content_wildcards([inner], visited, out) if inner
            end
          end
          out
        end

        def wildcard_admits_child?(any_node, qname)
          ns = namespace_part(qname).to_s
          unit = owner_unit(any_node)
          tns = unit&.tns.to_s
          not_ns = plain_attr(any_node, "notNamespace")
          if not_ns && !not_ns.to_s.strip.empty?
            not_ns.to_s.split(Moxml::RactorLocal.regexp(/[ \t\r\n]+/)).each do |tok|
              return false if tok == "##local" && ns.empty?
              return false if tok == "##targetNamespace" && ns == tns
              return false if tok == ns
            end
            return true
          end
          grammar = plain_attr(any_node, "namespace").to_s.strip
          return true if grammar.empty? || grammar == "##any"
          return ns.empty? if grammar == "##local"
          if grammar == "##targetNamespace"
            return !tns.empty? && ns == tns
          end
          return !ns.empty? && ns != tns if grammar == "##other"

          grammar.split(Moxml::RactorLocal.regexp(/[ \t\r\n]+/)).any? do |tok|
            (tok == "##local" && ns.empty?) ||
              (tok == "##targetNamespace" && !tns.empty? && ns == tns) ||
              tok == ns
          end
        end

        # Particles inherited through a complexContent extension chain
        # join the derived type's content model for EDC purposes.
        def extension_base_particles(type_node, seen)
          return [] if seen[type_node.object_id]

          seen[type_node.object_id] = true
          kids = xs_children(type_node)
          wrapper = kids.find { |c| c.name == "complexContent" }
          return [] unless wrapper

          deriv = xs_children(wrapper).find { |c| c.name == "extension" }
          return [] unless deriv

          base_q = resolve_qname(plain_attr(deriv, "base").to_s, deriv)
          base_node = base_q.is_a?(String) ? @globals[:complexType][base_q] : nil
          return [] unless base_node

          extension_base_particles(base_node, seen) +
            content_particles(base_node)
        end

        def collect_content_elements(particles, seen, visited_groups)
          particles.each do |particle|
            case particle.name
            when "element"
              qname = element_particle_qname(particle)
              next unless qname

              (seen[qname] ||= []) << element_particle_type(particle)
              if plain_attr(particle, "ref")
                subst = substitution_members_map
                substitution_closure(qname, subst).each do |member|
                  next if member == qname

                  member_node = @globals[:element][member]
                  next unless member_node
                  next if %w[true 1].include?(plain_attr(member_node, "abstract").to_s.strip)

                  (seen[member] ||= []) << element_decl_type_key(member_node)
                end
              end
            when "group"
              ref = plain_attr(particle, "ref")
              next unless ref

              ref_qname = resolve_qname(ref, particle)
              next unless ref_qname.is_a?(String)
              next unless (group_node = @globals[:group][ref_qname])
              next if visited_groups[group_node.object_id]

              visited_groups[group_node.object_id] = true
              inner = xs_children(group_node).find do |c|
                %w[all choice sequence].include?(c.name)
              end
              collect_content_elements([inner], seen, visited_groups) if inner
            when "sequence", "choice", "all"
              collect_content_elements(xs_children(particle), seen, visited_groups)
            end
          end
        end

        def element_particle_qname(particle)
          ref = plain_attr(particle, "ref")
          if ref && !ref.empty?
            q = resolve_qname(ref, particle)
            return q.is_a?(String) ? q : nil
          end
          name = plain_attr(particle, "name")
          return nil if name.nil? || name.empty?

          name = collapse(name)
          unit = owner_unit(particle)
          form = plain_attr(particle, "form")
          qualified = if form
                        form == "qualified"
                      else
                        unit && plain_attr(unit.root, "elementFormDefault") == "qualified"
                      end
          tns = qualified ? unit&.tns.to_s : ""
          "{#{tns}}#{name}"
        end

        def element_particle_type(particle)
          ref = plain_attr(particle, "ref")
          if ref && !ref.empty?
            q = resolve_qname(ref, particle)
            node = q.is_a?(String) ? @globals[:element][q] : nil
            return node ? element_decl_type_key(node) : :unknown
          end
          element_decl_type_key(particle)
        end

        def element_decl_type_key(decl)
          type_key = begin
            type_attr = plain_attr(decl, "type")
            if type_attr && !type_attr.to_s.empty?
              q = resolve_qname(type_attr, decl)
              q.is_a?(String) ? q : :unknown
            else
              inline = xs_children(decl).find do |c|
                %w[simpleType complexType].include?(c.name)
              end
              inline ? "inline:#{inline.object_id}" : :any
            end
          end
          alternatives = xs_children(decl).select { |c| c.name == "alternative" }
          return type_key if alternatives.empty?

          alt_keys = alternatives.map do |alt|
            test = plain_attr(alt, "test").to_s
            atype = plain_attr(alt, "type")
            key = if atype && !atype.to_s.empty?
                    resolve_qname(atype, alt)
                  else
                    inline = xs_children(alt).find { |c| ["complexType", "simpleType"].include?(c.name) }
                    inline ? "inline:#{inline.object_id}" : :any
                  end
            "#{test}=>#{key}"
          end
          [type_key, alt_keys]
        end

        def element_alternatives_key(decl)
          xs_children(decl).select { |c| c.name == "alternative" }.map do |alt|
            test = plain_attr(alt, "test").to_s
            atype = plain_attr(alt, "type")
            key = if atype && !atype.to_s.empty?
                    resolve_qname(atype, alt)
                  else
                    inline = xs_children(alt).find { |c| ["complexType", "simpleType"].include?(c.name) }
                    inline ? "inline:#{inline.object_id}" : :any
                  end
            "#{test}=>#{key}"
          end
        end

        def substitution_type_compatible?(derived, base)
          return true if derived == base
          return true if base == :any
          return false if derived == :any

          if derived.is_a?(String) && base.is_a?(String)
            derives_from_type_qname?(derived, base, 0)
          else
            true
          end
        end

        def derives_from_type_qname?(derived, base, depth)
          return false if depth > 16
          return true if derived == base

          if derived.start_with?("{#{XSD_NS}}")
            return builtin_derives_from?(local_part(derived), local_part(base))
          end

          node = @globals[:simpleType][derived] || @globals[:complexType][derived]
          return false unless node

          bodies = if @globals[:simpleType][derived]
                     [xs_children(node).find { |c| c.name == "restriction" }]
                   else
                     content_derivs = xs_children(node).select do |c|
                       %w[simpleContent complexContent].include?(c.name)
                     end
                     content_derivs.filter_map do |c|
                       xs_children(c).find { |d| ["restriction", "extension"].include?(d.name) }
                     end
                   end
          bodies.compact.any? do |body|
            base_attr = plain_attr(body, "base")
            next false unless base_attr && !base_attr.empty?

            q = resolve_qname(base_attr, body)
            q.is_a?(String) && derives_from_type_qname?(q, base, depth + 1)
          end
        end

        def builtin_derives_from?(derived, base)
          chains = {
            "string" => [],
            "normalizedString" => %w[string],
            "token" => %w[normalizedString string],
            "language" => %w[token normalizedString string],
            "Name" => %w[token normalizedString string],
            "NCName" => %w[Name token normalizedString string],
            "ID" => %w[NCName Name token normalizedString string],
            "IDREF" => %w[NCName Name token normalizedString string],
            "ENTITY" => %w[NCName Name token normalizedString string],
            "NMTOKEN" => %w[token normalizedString string],
            "integer" => %w[decimal],
            "long" => %w[integer decimal],
            "int" => %w[long integer decimal],
            "short" => %w[int long integer decimal],
            "byte" => %w[short int long integer decimal],
            "nonNegativeInteger" => %w[integer decimal],
            "positiveInteger" => %w[nonNegativeInteger integer decimal],
            "unsignedLong" => %w[nonNegativeInteger integer decimal],
            "unsignedInt" => %w[unsignedLong nonNegativeInteger integer decimal],
            "unsignedShort" => %w[unsignedInt unsignedLong nonNegativeInteger integer decimal],
            "unsignedByte" => %w[unsignedShort unsignedInt unsignedLong nonNegativeInteger integer decimal],
            "nonPositiveInteger" => %w[integer decimal],
            "negativeInteger" => %w[nonPositiveInteger integer decimal],
          }
          chain = chains[derived]
          return false unless chain

          chain.include?(base) || base == "anySimpleType" || base == "anyAtomicType"
        end

        def check_attribute_integrity
          @declarations.each do |decl|
            next unless decl[:kind] == "attributeGroup"

            check_attribute_group_duplicates(decl[:node], decl[:node],
                                             decl[:unit], {})
          end
          @declarations.each do |decl|
            next unless %w[complexType complexType_local].include?(decl[:kind])

            check_type_attribute_duplicates(decl[:node], decl[:unit])
          end
        end

        def attribute_decl_qname(node)
          ref = plain_attr(node, "ref")
          if ref && !ref.empty?
            q = resolve_qname(ref, node)
            return q.is_a?(String) ? q : nil
          end
          name = plain_attr(node, "name")
          return nil if name.nil? || name.empty?

          name = collapse(name)
          unit = owner_unit(node)
          form = plain_attr(node, "form")
          qualified = if form
                        form == "qualified"
                      else
                        unit && plain_attr(unit.root, "attributeFormDefault") == "qualified"
                      end
          tns = if qualified
                  unit&.tns.to_s
                else
                  # global attributes always take the target namespace
                  node.parent && node.parent.name == "schema" ? unit&.tns.to_s : ""
                end
          "{#{tns}}#{name}"
        end

        def collect_group_attributes(group_node, root_node, unit, seen, into)
          return if seen[group_node.object_id]

          seen[group_node.object_id] = true
          xs_children(group_node).each do |child|
            case child.name
            when "attribute"
              q = attribute_decl_qname(child)
              next unless q

              if into.key?(q)
                add("ct-props-correct",
                    "attribute '#{local_part(q)}' is declared more than once")
              else
                into[q] = child
              end
            when "attributeGroup"
              ref = plain_attr(child, "ref")
              next unless ref

              ref_q = resolve_qname(ref, child)
              target = ref_q.is_a?(String) ? @globals[:attributeGroup][ref_q] : nil
              if target.nil?
                if ref_q.is_a?(String) && !@globals[:attributeGroup].key?(ref_q)
                  # unresolved refs are reported elsewhere
                end
                next
              end
              if seen[target.object_id] && target == group_node
                unless inside_redefine?(group_node) || inside_redefine?(child)
                  add("ct-props-correct",
                      "circular attributeGroup reference '#{plain_attr(group_node, 'name')}'")
                end
                next
              end
              check_attribute_group_duplicates(target, root_node, unit, seen,
                                               into: into)
            end
          end
        end

        def check_attribute_group_duplicates(group_node, root_node, unit, seen,
                                             into: nil)
          # circular detection pass
          if into.nil?
            collect_group_attributes(group_node, group_node, unit, seen, {})
            return
          end
          collect_group_attributes(group_node, root_node, unit, seen, into)
        end

        def type_direct_attributes(type_node)
          kids = xs_children(type_node)
          container = type_node
          complex = kids.find { |c| c.name == "complexContent" }
          if complex
            deriv = xs_children(complex).find do |c|
              %w[restriction extension].include?(c.name)
            end
            container = deriv if deriv
          end
          container ? xs_children(container) : []
        end

        def collect_type_attributes(type_node, seen_groups = {})
          result = {}
          type_direct_attributes(type_node).each do |child|
            case child.name
            when "attribute"
              q = attribute_decl_qname(child)
              next unless q

              if result.key?(q)
                add("ct-props-correct",
                    "attribute '#{local_part(q)}' is declared more than once")
              else
                result[q] = child
              end
            when "attributeGroup"
              ref = plain_attr(child, "ref")
              next unless ref

              ref_q = resolve_qname(ref, child)
              target = ref_q.is_a?(String) ? @globals[:attributeGroup][ref_q] : nil
              next unless target
              next if seen_groups[target.object_id]

              seen_groups[target.object_id] = true
              expand_attribute_group(target, result, seen_groups)
            end
          end
          result
        end

        def expand_attribute_group(group_node, result, seen_groups)
          xs_children(group_node).each do |child|
            case child.name
            when "attribute"
              q = attribute_decl_qname(child)
              next unless q

              if result.key?(q)
                add("ct-props-correct",
                    "attribute '#{local_part(q)}' is declared more than once")
              else
                result[q] = child
              end
            when "attributeGroup"
              ref = plain_attr(child, "ref")
              next unless ref

              ref_q = resolve_qname(ref, child)
              target = ref_q.is_a?(String) ? @globals[:attributeGroup][ref_q] : nil
              next unless target
              next if seen_groups[target.object_id]

              seen_groups[target.object_id] = true
              expand_attribute_group(target, result, seen_groups)
            end
          end
        end

        def check_type_attribute_duplicates(type_node, _unit)
          own = collect_type_attributes(type_node)
          kids = xs_children(type_node)
          complex = kids.find { |c| c.name == "complexContent" }
          return unless complex

          deriv = xs_children(complex).find do |c|
            %w[restriction extension].include?(c.name)
          end
          return unless deriv

          base_ref = plain_attr(deriv, "base")
          return if base_ref.nil? || base_ref.empty?

          base_q = resolve_qname(base_ref, deriv)
          return unless base_q.is_a?(String)
          return unless (base_node = @globals[:complexType][base_q])

          if deriv.name == "extension" && !inside_redefine?(type_node)
            base_attrs = collect_type_attributes(base_node)
            base_attrs.each do |q, base_attr_node|
              own_attr = own[q]
              next unless own_attr
              next if plain_attr(base_attr_node, "use") == "prohibited"

              add("ct-props-correct",
                  "extension re-declares attribute '#{local_part(q)}' from its base type")
            end
          end
          # fixed value consistency across the derivation
          base_attrs = collect_type_attributes(base_node)
          own.each do |q, own_attr|
            base_attr = base_attrs[q]
            next unless base_attr

            base_fixed = plain_attr(base_attr, "fixed")
            own_fixed = plain_attr(own_attr, "fixed")
            own_default = plain_attr(own_attr, "default")
            if base_fixed && own_fixed &&
                normalize_constraint_value(own_attr, own_fixed) !=
                    normalize_constraint_value(base_attr, base_fixed)
              add("derivation-ok-restriction",
                  "attribute '#{local_part(q)}' fixed value differs from its base attribute")
            end
            if base_fixed && own_default &&
                normalize_constraint_value(own_attr, own_default) !=
                    normalize_constraint_value(base_attr, base_fixed)
              add("derivation-ok-restriction",
                  "attribute '#{local_part(q)}' default value differs from its base fixed value")
            end
          end
        end

        def normalize_constraint_value(attr_node, value)
          type_attr = plain_attr(attr_node, "type")
          return collapse(value) if type_attr.nil? || type_attr.to_s.empty?

          q = resolve_qname(type_attr, attr_node)
          return value if q == "{#{XSD_NS}}string"

          collapse(value)
        end

        def check_attribute_reference_consistency
          @declarations.each do |decl|
            next unless %w[attribute attribute_local].include?(decl[:kind])

            node = decl[:node]
            ref = plain_attr(node, "ref")
            next if ref.nil? || ref.empty?
            next unless attr_present?(node, "fixed")

            ref_q = resolve_qname(ref, node)
            target = ref_q.is_a?(String) ? @globals[:attribute][ref_q] : nil
            next unless target

            global_fixed = plain_attr(target, "fixed")
            next unless global_fixed
            next if plain_attr(node, "fixed") == global_fixed

            add("a-props-correct",
                "attribute ref fixed value differs from the global attribute's fixed value")
          end
        end

        def check_substitution_groups
          check_attribute_reference_consistency
          # circular substitution groups
          @declarations.each do |decl|
            next unless decl[:kind] == "element"

            node = decl[:node]
            head = plain_attr(node, "substitutionGroup")
            next if head.nil? || head.empty?

            seen = { node.object_id => true }
            current = node
            loop do
              h = plain_attr(current, "substitutionGroup")
              break if h.nil? || h.empty?

              hq = resolve_qname(h, current)
              break unless hq.is_a?(String)

              head_node = @globals[:element][hq]
              break unless head_node

              if seen[head_node.object_id]
                add("st-props-correct",
                    "circular substitutionGroup at element '#{plain_attr(node, 'name')}'")
                break
              end
              seen[head_node.object_id] = true
              current = head_node
            end
          end
        end

        def global(kind, qname)
          @globals[kind][qname]
        end

        def builtin?(qname)
          namespace_part(qname) == XSD_NS &&
            BUILTIN_TYPES.include?(local_part(qname))
        end

        def check_type_reference(node, _unit, attr_name, simple_only: false)
          value = plain_attr(node, attr_name)
          return nil if value.nil? || value.empty?

          qname = check_qname_attr(node, attr_name)
          return nil unless qname
          return :external if qname == :external

          if simple_only && @globals[:complexType][qname]
            add("scc-type-ref",
                "@#{attr_name} '#{value}' refers to a complexType where a simple type is required")
            return nil
          end
          return qname if @globals[:simpleType][qname] ||
            @globals[:complexType][qname] || builtin?(qname)

          add("scc-type-ref",
              "@#{attr_name} '#{value}' does not resolve to a type definition")
          nil
        end

        def check_element_references(node, unit, _global)
          ref = plain_attr(node, "ref")
          if ref && !ref.empty?
            qname = check_qname_attr(node, "ref")
            if qname && qname != :external &&
                !@globals[:element].key?(qname)
              add("scc-element-ref",
                  "@ref '#{ref}' does not resolve to a global element declaration")
            end
            check_occurrence(node)
            return
          end

          if attr_present?(node, "type")
            type = check_type_reference(node, unit, "type")
            if type.is_a?(String)
              if derives_from_id?(type) &&
                  (!unit || version_of(unit) != "1.1") &&
                  (attr_present?(node, "default") || attr_present?(node, "fixed"))
                add("e-props-correct",
                    "an element of type xs:ID cannot carry a value constraint")
              end
              check_value_constraint(node, unit, type)
              if attr_present?(node, "default") || attr_present?(node, "fixed")
                base = if type.start_with?("{#{XSD_NS}}")
                         nil
                       else
                         @globals[:complexType][type]
                       end
                if base && !complex_has_simple_content?(base) &&
                    !%w[true 1].include?(plain_attr(base, "mixed"))
                  add("e-props-correct",
                      "element with element-only complex type cannot carry a value constraint")
                end
              end
            end
          end
          check_occurrence(node)

          sub = plain_attr(node, "substitutionGroup")
          if sub && !sub.empty?
            tokens = if unit && version_of(unit) == "1.1"
                       sub.to_s.split(Moxml::RactorLocal.regexp(/[ \t\r\n]+/))
                         .reject(&:empty?)
                     else
                       [sub]
                     end
            tokens.each do |tok|
              qname = resolve_qname(tok, node)
              if qname.is_a?(String) && qname != :external &&
                  !@globals[:element].key?(qname)
                add("scc-element-ref",
                    "@substitutionGroup '#{tok}' does not resolve to a global element")
              end
            end
            if unit && version_of(unit) == "1.1" && tokens.size > 1
              member_type = element_decl_type_key(node)
              tokens.each do |tok|
                hq = resolve_qname(tok, node)
                head_node = hq.is_a?(String) ? @globals[:element][hq] : nil
                next unless head_node

                head_type = element_decl_type_key(head_node)
                next if substitution_type_compatible?(member_type, head_type)

                add("cos-equiv-derived-ok",
                    "element type is not validly substitutable for substitution group head '#{tok}'")
              end
            end
          end

          inline = xs_children(node).find do |c|
            %w[simpleType complexType].include?(c.name)
          end
          if inline && attr_present?(node, "type")
            add("scc-element", "element cannot have both @type and an inline type")
          end
          if inline && inline.name == "complexType" &&
              (attr_present?(node, "default") || attr_present?(node, "fixed")) &&
              !complex_has_simple_content?(inline) &&
              !%w[true 1].include?(plain_attr(inline, "mixed"))
            add("e-props-correct",
                "element with element-only complex type cannot carry a value constraint")
          end
        end

        def type_global?(qname)
          @globals[:simpleType].key?(qname) || @globals[:complexType].key?(qname)
        end

        def complex_has_simple_content?(type_node)
          return false unless type_node

          xs_children(type_node).any? { |c| c.name == "simpleContent" }
        end

        def check_attribute_references(node, unit, global)
          ref = plain_attr(node, "ref")
          if ref && !ref.empty?
            qname = check_qname_attr(node, "ref")
            xsi_builtin = qname.is_a?(String) &&
              namespace_part(qname) == XSI_NS &&
              %w[type nil schemaLocation noNamespaceSchemaLocation].include?(
                local_part(qname),
              )
            if qname.is_a?(String) &&
                namespace_part(qname) != XML_NS && !xsi_builtin &&
                !@globals[:attribute].key?(qname)
              add("scc-attribute-ref",
                  "@ref '#{ref}' does not resolve to a global attribute declaration")
            end
            return
          end

          inline_types = xs_children(node).select { |c| c.name == "simpleType" }
          if inline_types.size > 1
            add("scc-attribute", "attribute may declare only one simpleType")
          end
          inline = inline_types.first
          if inline && attr_present?(node, "type")
            add("scc-attribute", "attribute cannot have both @type and an inline simpleType")
          end
          type = nil
          if attr_present?(node, "type")
            type = check_type_reference(node, unit, "type", simple_only: true)
          end
          if type.is_a?(String)
            if notation_qname?(type) && unit && version_of(unit) == "1.1"
              add("enumeration-required",
                  "xs:NOTATION is not allowed directly as an attribute type")
            end
            check_attribute_value_constraint(node, unit, type)
          end
          # An attribute declaration whose target namespace is the
          # XMLSchema-instance namespace is reserved (scc-no-xsi).
          attr_tns = if global
                       unit.tns.to_s
                     else
                       form = plain_attr(node, "form")
                       qualified = form == "qualified" ||
                         (form.nil? &&
                          plain_attr(unit.root, "attributeFormDefault") == "qualified")
                       qualified ? unit.tns.to_s : ""
                     end
          if attr_tns == XSI_NS
            add("scc-no-xsi",
                "an attribute declaration must not target the XMLSchema-instance namespace")
          end
        end

        def check_value_constraint(node, _unit, type_qname)
          value = plain_attr(node, "default") || plain_attr(node, "fixed")
          return if value.nil?
          return unless type_qname.is_a?(String)

          unless simple_value_valid?(value, type_qname, node, 0)
            add("scc-value-constraint",
                "value constraint '#{value}' does not satisfy its simple type")
          end
        end

        # Checks a default/fixed value against the simple type named
        # by +type_qname+: builtin lexical space, restriction base
        # chain, list items and every enumeration facet in the chain.
        # Unresolvable/unknown and non-simple types vouch (the
        # separate reference checks own dangling names).
        def simple_value_valid?(value, type_qname, node, depth)
          return true if depth > 16
          return true unless type_qname.is_a?(String)

          if type_qname.start_with?("{#{XSD_NS}}")
            builtin = local_part(type_qname)
            return true unless BuiltinLexical.names.include?("xs:#{builtin}")

            normalized = normalize_for_type(builtin, value.to_s)
            return BuiltinLexical.valid?("xs:#{builtin}", normalized)
          end
          simple_node = @globals[:simpleType][type_qname]
          return true unless simple_node

          simple_node_value_valid?(value, simple_node, node, depth + 1)
        end

        def simple_node_value_valid?(value, simple_node, node, depth)
          return true if depth > 16

          body = xs_children(simple_node).find do |c|
            %w[restriction list union].include?(c.name)
          end
          return true unless body

          case body.name
          when "restriction"
            base = plain_attr(body, "base")
            base_ok = if base && !base.empty?
                        qname = resolve_qname(base, body)
                        simple_value_valid?(value, qname, node, depth + 1)
                      else
                        inline = xs_children(body).find { |c| c.name == "simpleType" }
                        inline ? simple_node_value_valid?(value, inline, node, depth + 1) : true
                      end
            return false unless base_ok

            enums = xs_children(body).select { |c| c.name == "enumeration" }
            return true if enums.empty?

            normalized = collapse(value)
            enums.any? { |facet| collapse(plain_attr(facet, "value")) == normalized }
          when "list"
            item = plain_attr(body, "itemType")
            if item && !item.empty?
              qname = resolve_qname(item, body)
              items = value.to_s.split(Moxml::RactorLocal.regexp(/[ \t\r\n]+/))
                .reject(&:empty?)
              return true if items.empty?

              items.all? { |item| simple_value_valid?(item, qname, node, depth + 1) }
            else
              inline = xs_children(body).find { |c| c.name == "simpleType" }
              return true unless inline

              items = value.to_s.split(Moxml::RactorLocal.regexp(/[ \t\r\n]+/))
                .reject(&:empty?)
              items.all? { |item| simple_node_value_valid?(item, inline, node, depth + 1) }
            end
          when "union"
            members = qname_list(body, "memberTypes") || []
            members.any? do |(_, qname)|
              simple_value_valid?(value, qname, node, depth + 1)
            end || xs_children(body).any? do |inline|
              inline.name == "simpleType" &&
                simple_node_value_valid?(value, inline, node, depth + 1)
            end
          else
            true
          end
        end

        def check_attribute_value_constraint(node, unit, type_qname)
          if derives_from_id?(type_qname) &&
              (!unit || version_of(unit) != "1.1") &&
              (attr_present?(node, "default") || attr_present?(node, "fixed"))
            add("a-props-correct",
                "an attribute of type xs:ID cannot carry a value constraint")
          end
          check_value_constraint(node, unit, type_qname)
        end

        # xs:ID or a user simpleType derived from it (IDREFS is a list
        # of IDREF and not derived from ID).
        def derives_from_id?(qname, depth = 0)
          return false if depth > 16
          return local_part(qname) == "ID" if qname.start_with?("{#{XSD_NS}}")

          node = @globals[:simpleType][qname]
          return false unless node

          body = xs_children(node).find do |c|
            %w[restriction list union].include?(c.name)
          end
          return false unless body && body.name == "restriction"

          base = plain_attr(body, "base")
          return false if base.nil? || base.empty?

          base_qname = resolve_qname(base, body)
          return false unless base_qname.is_a?(String)

          derives_from_id?(base_qname, depth + 1)
        end

        def normalize_for_type(builtin, value)
          case builtin
          when "string", "normalizedString", "anyURI", "hexBinary",
               "base64Binary"
            value
          else
            value.to_s.gsub(Moxml::RactorLocal.regexp(/[ \t\r\n]+/), " ").strip
          end
        end

        def check_complex_type_references(node, unit)
          kids = xs_children(node)
          content = kids.find do |c|
            %w[simpleContent complexContent].include?(c.name)
          end
          if content
            inner = xs_children(content).find do |c|
              %w[restriction extension].include?(c.name)
            end
            return unless inner

            base = check_qname_attr(inner, "base") if attr_present?(inner, "base")
            return unless base.is_a?(String)

            check_derivation_base(node, inner, base, unit, content.name)
          end
        end

        def check_derivation_references(node, unit)
          # simpleContent / complexContent derivation semantics handled
          # by the containing complexType
        end

        def content_element_type_map(node, map = {}, depth = 0)
          return map if depth > 12

          xs_children(node).each do |child|
            case child.name
            when "element"
              qname = element_particle_qname(child)
              next unless qname

              type = element_particle_simple_type_qname(child)
              map[qname] ||= type if type
            when "sequence", "choice", "all", "group",
                 "complexContent", "extension", "restriction"
              content_element_type_map(child, map, depth + 1)
            end
          end
          map
        end

        def element_particle_simple_type_qname(particle)
          ref = plain_attr(particle, "ref")
          decl = particle
          if ref && !ref.empty?
            rq = resolve_qname(ref, particle)
            decl = rq.is_a?(String) ? @globals[:element][rq] : nil
            return nil unless decl
          end
          type_attr = plain_attr(decl, "type")
          if type_attr && !type_attr.to_s.empty?
            q = resolve_qname(type_attr, decl)
            return q if q.is_a?(String) &&
              (@globals[:simpleType].key?(q) || q.start_with?("{#{XSD_NS}}"))

            return nil
          end
          inline = xs_children(decl).find { |c| c.name == "simpleType" }
          inline ? "inline:#{inline.object_id}" : nil
        end

        def simple_type_leaf_types(qname, depth = 0)
          return [] if depth > 16

          if qname.start_with?("{#{XSD_NS}}")
            return [qname]
          end

          node = @globals[:simpleType][qname]
          return [] unless node

          body = xs_children(node).find do |c|
            %w[restriction list union].include?(c.name)
          end
          return [] unless body

          simple_type_body_leaf_types(body, depth + 1)
        end

        def simple_type_body_leaf_types(body, depth)
          return [] if depth > 16

          case body.name
          when "union"
            leaves = []
            (qname_list(body, "memberTypes") || []).each do |(_, q)|
              leaves.concat(q.is_a?(String) ? simple_type_leaf_types(q, depth + 1) : [])
            end
            xs_children(body).select { |c| c.name == "simpleType" }.each do |inline|
              inner = xs_children(inline).find do |c|
                %w[restriction list union].include?(c.name)
              end
              leaves.concat(simple_type_body_leaf_types(inner, depth + 1)) if inner
            end
            leaves.uniq
          when "restriction"
            base = plain_attr(body, "base")
            if base && !base.empty?
              bq = resolve_qname(base, body)
              bq.is_a?(String) ? simple_type_leaf_types(bq, depth + 1) : []
            else
              inline = xs_children(body).find { |c| c.name == "simpleType" }
              return [] unless inline

              inner = xs_children(inline).find do |c|
                %w[restriction list union].include?(c.name)
              end
              inner ? simple_type_body_leaf_types(inner, depth + 1) : []
            end
          else
            []
          end
        end

        def simple_type_contains_union?(qname, depth = 0)
          return false if depth > 16
          return false if qname.start_with?("{#{XSD_NS}}")

          node = @globals[:simpleType][qname]
          return false unless node

          body = xs_children(node).find do |c|
            %w[restriction list union].include?(c.name)
          end
          return false unless body
          return true if body.name == "union"

          if body.name == "restriction"
            base = plain_attr(body, "base")
            if base && !base.empty?
              bq = resolve_qname(base, body)
              return bq.is_a?(String) && simple_type_contains_union?(bq, depth + 1)
            end
            inline = xs_children(body).find { |c| c.name == "simpleType" }
            if inline
              inner = xs_children(inline).find do |c|
                %w[restriction list union].include?(c.name)
              end
              return inner && simple_type_contains_union_node?(inner, depth + 1)
            end
          end
          false
        end

        def simple_type_contains_union_node?(body, depth)
          return false if depth > 16
          return true if body.name == "union"
          return false unless body.name == "restriction"

          base = plain_attr(body, "base")
          if base && !base.empty?
            bq = resolve_qname(base, body)
            return bq.is_a?(String) && simple_type_contains_union?(bq, depth + 1)
          end
          inline = xs_children(body).find { |c| c.name == "simpleType" }
          inner = inline && xs_children(inline).find do |c|
            %w[restriction list union].include?(c.name)
          end
          inner ? simple_type_contains_union_node?(inner, depth + 1) : false
        end

        def simple_type_body(node)
          xs_children(node).find do |c|
            %w[restriction list union].include?(c.name)
          end
        end

        def simple_type_derives_named?(derived_q, target_q, depth = 0)
          return true if derived_q == target_q
          return false if depth > 16
          return false if derived_q.start_with?("{#{XSD_NS}}")

          node = @globals[:simpleType][derived_q]
          return false unless node

          body = simple_type_body(node)
          return false unless body && body.name == "restriction"

          base = plain_attr(body, "base")
          if base && !base.empty?
            bq = resolve_qname(base, body)
            return bq.is_a?(String) &&
                simple_type_derives_named?(bq, target_q, depth + 1)
          end
          inline = xs_children(body).find { |c| c.name == "simpleType" }
          return false unless inline

          inner = simple_type_body(inline)
          return false unless inner && inner.name == "restriction"

          base = plain_attr(inner, "base")
          return false if base.nil? || base.empty?

          bq = resolve_qname(base, inner)
          bq.is_a?(String) && simple_type_derives_named?(bq, target_q, depth + 1)
        end

        def simple_type_member_types(body)
          members = []
          (qname_list(body, "memberTypes") || []).each do |(_, q)|
            members << q if q.is_a?(String)
          end
          xs_children(body).select { |c| c.name == "simpleType" }.each do |inline|
            inner = simple_type_body(inline)
            members << inner if inner
          end
          members
        end

        def union_member_derivable?(derived_q, member, depth = 0)
          return false if depth > 16

          if member.is_a?(String)
            return true if simple_type_derives_named?(derived_q, member, depth)

            node = @globals[:simpleType][member]
            return false unless node

            body = simple_type_body(node)
            return false unless body

            case body.name
            when "union"
              simple_type_member_types(body).any? do |m|
                union_member_derivable?(derived_q, m, depth + 1)
              end
            when "restriction"
              base = plain_attr(body, "base")
              if base && !base.empty?
                bq = resolve_qname(base, body)
                return false unless bq.is_a?(String)
                return false if simple_type_contains_union?(bq)

                union_member_derivable?(derived_q, bq, depth + 1)
              else
                inline = xs_children(body).find { |c| c.name == "simpleType" }
                inner = inline && simple_type_body(inline)
                # a restricted union is not a valid derivation source
                # for one of its members (simple014/015)
                return false if (inner && simple_type_contains_union_node?(inner, depth + 1)) ||
                  (inner && inner.name == "union")

                inner ? union_member_derivable?(derived_q, inner, depth + 1) : false
              end
            else
              false
            end
          else
            body = member
            return false unless body

            if body.name == "union"
              simple_type_member_types(body).any? do |m|
                union_member_derivable?(derived_q, m, depth + 1)
              end
            elsif body.name == "restriction"
              base = plain_attr(body, "base")
              if base && !base.empty?
                bq = resolve_qname(base, body)
                return false unless bq.is_a?(String)
                return false if simple_type_contains_union?(bq)

                union_member_derivable?(derived_q, bq, depth + 1)
              else
                inline = xs_children(body).find { |c| c.name == "simpleType" }
                inner = inline && simple_type_body(inline)
                return false if inner && (inner.name == "union" ||
                  simple_type_contains_union_node?(inner, depth + 1))

                inner ? union_member_derivable?(derived_q, inner, depth + 1) : false
              end
            else
              false
            end
          end
        end

        def union_restriction_compatible?(derived_q, base_q)
          return true if derived_q == base_q

          base_node = @globals[:simpleType][base_q]
          return true unless base_node

          base_body = simple_type_body(base_node)
          return true unless base_body

          if base_body.name == "restriction"
            return simple_type_derives_named?(derived_q, base_q)
          end
          return true unless base_body.name == "union"

          return true if simple_type_derives_named?(derived_q, base_q)

          derived_node = @globals[:simpleType][derived_q]
          derived_body = derived_node && simple_type_body(derived_node)
          return false if derived_body && derived_body.name == "union"

          simple_type_member_types(base_body).any? do |m|
            union_member_derivable?(derived_q, m)
          end
        end

        def check_restriction_element_unions(deriv, base_node)
          base_types = content_element_type_map(base_node)
          deriv_types = content_element_type_map(deriv)
          deriv_types.each do |qname, derived_q|
            next unless derived_q.is_a?(String) &&
              @globals[:simpleType].key?(derived_q)

            base_q = base_types[qname]
            next unless base_q.is_a?(String) &&
              @globals[:simpleType].key?(base_q)
            next unless simple_type_contains_union?(base_q)
            next if union_restriction_compatible?(derived_q, base_q)

            add("derivation-ok-restriction",
                "restricted element '#{local_part(qname)}' is not validly derived from its base union type")
          end
        end

        def check_derivation_base(type_node, deriv, base, unit, wrapper)
          if !inside_redefine?(type_node)
            enclosing_name = plain_attr(type_node, "name")
            if enclosing_name && !enclosing_name.empty?
              own_qname = "{#{unit.tns}}#{enclosing_name}"
              if base == own_qname
                add("derivation-circular",
                    "type '#{enclosing_name}' cannot derive from itself outside a redefine")
              end
            end
          end
          base_kind = if builtin?(base)
                        base == "{#{XSD_NS}}anyType" ? :complex : :simple
                      elsif @globals[:complexType][base]
                        :complex
                      elsif @globals[:simpleType][base]
                        :simple
                      elsif base == :external
                        :unknown
                      else
                        add("scc-type-ref",
                            "@base does not resolve to a type definition")
                        return
                      end
          case wrapper
          when "complexContent"
            if base_kind == :simple
              add("scc-complexContent",
                  "complexContent base must be a complex type")
            end
            if base_kind == :complex && !base.start_with?("{#{XSD_NS}}")
              base_node = @globals[:complexType][base]
              if base_node && complex_has_simple_content?(base_node)
                particle = xs_children(deriv).any? do |c|
                  %w[group all choice sequence].include?(c.name)
                end
                if particle
                  add("scc-complexContent",
                      "complexContent cannot add element content to a simpleContent base")
                end
              end
            end
            if deriv.name == "extension" && base_kind == :complex &&
                !base.start_with?("{#{XSD_NS}}")
              check_final_blocks(type_node, base, "extension")
            end
            if deriv.name == "restriction" && base_kind == :complex &&
                !base.start_with?("{#{XSD_NS}}")
              check_final_blocks(type_node, base, "restriction")
            end
            check_mixed_consistency(type_node, deriv, base, base_kind)
            if deriv.name == "restriction" && base_kind == :complex
              base_node = @globals[:complexType][base]
              check_restriction_element_unions(deriv, base_node) if base_node
            end
          when "simpleContent"
            if base_kind == :complex
              base_node = @globals[:complexType][base]
              mixed_ok = version_of(unit) == "1.1" && base_node &&
                (mixed?(base_node) ||
                 (xs_children(base_node).any? { |c| c.name == "complexContent" } &&
                   effective_mixed?(base_node)))
              unless base_node &&
                  (xs_children(base_node).any? { |c| c.name == "simpleContent" } ||
                   mixed_ok)
                add("scc-simpleContent",
                    "simpleContent base must be a simple type or a complexType with simple content")
              end
            elsif deriv.name == "restriction"
              # XSD 1.0: a simpleContent restriction base must be a
              # complexType with simple content (simple-type bases are
              # an XSD 1.1 relaxation).
              unless version_of(unit) == "1.1"
                add("scc-simpleContent",
                    "simpleContent restriction base must be a complexType with simple content")
              end
            end

            if deriv.name == "extension"
              check_simple_final_blocks(base, "extension") if @globals[:simpleType][base]
            elsif @globals[:simpleType][base]
              check_simple_final_blocks(base, "restriction")
            end
          end
        end

        def effective_final(node, attr_name, default_attr)
          value = plain_attr(node, attr_name)
          if value.nil?
            unit = owner_unit(node)
            root = unit&.root
            value = root ? plain_attr(root, default_attr) : nil
          end
          value.to_s.split(Moxml::RactorLocal.regexp(/\s+/)).reject(&:empty?)
        end

        def check_final_blocks(_type_node, base_qname, derivation)
          base_node = @globals[:complexType][base_qname]
          return unless base_node

          final = effective_final(base_node, "final", "finalDefault")
          if final.include?("#all") || final.include?(derivation)
            add("derivation-final",
                "cannot derive by #{derivation} from type with final='#{final.join(' ')}'")
          end
        end

        def check_simple_final_blocks(base_qname, derivation)
          node = @globals[:simpleType][base_qname]
          return unless node

          final = effective_final(node, "final", "finalDefault")
          if final.include?("#all") || final.include?(derivation)
            add("derivation-final",
                "cannot derive by #{derivation} from a simpleType with final '#{derivation}'")
          end
        end

        def owning_complex_type(node)
          current = node.parent
          while current
            if current.respond_to?(:name) && current.name == "complexType"
              return current
            end

            current = current.parent
          end
          nil
        end

        # The content type's effective mixed flag (XSD 1.0 §3.4.2.3.3,
        # XSD 1.1 §3.4.2.3.3): complexContent/@mixed overrides the
        # complexType @mixed.
        def effective_mixed?(type_node)
          cc = xs_children(type_node).find { |c| c.name == "complexContent" }
          if cc && attr_present?(cc, "mixed")
            ["true", "1"].include?(plain_attr(cc, "mixed"))
          else
            mixed?(type_node)
          end
        end

        # Whether the content model declared by +holder+ (the
        # extension/restriction element, or a complexType) yields no
        # effective content: no particle, an empty all/sequence, or an
        # empty choice with minOccurs="0" (XSD 1.0 §3.4.2.3.3 cl. 2.1;
        # XSD 1.1 adds maxOccurs="0").
        def effective_content_empty?(holder, version = "1.0")
          particle = xs_children(holder).find do |c|
            %w[group all choice sequence].include?(c.name)
          end
          return true unless particle
          return true if version == "1.1" &&
            plain_attr(particle, "maxOccurs").to_s == "0"

          return false unless %w[all sequence choice].include?(particle.name)

          kids = xs_children(particle).reject { |c| c.name == "annotation" }
          return false unless kids.empty?

          particle.name != "choice" ||
            plain_attr(particle, "minOccurs").to_s == "0"
        end

        # The content variety of a complexType for the derivation
        # constraints: :simple (simpleContent), :empty, :mixed or
        # :element_only. With no effective content a mixed type still
        # specifies the synthesized empty sequence particle, while a
        # non-mixed one is empty.
        def content_variety(type_node, version = "1.0")
          kids = xs_children(type_node)
          return :simple if kids.any? { |c| c.name == "simpleContent" }

          cc = kids.find { |c| c.name == "complexContent" }
          holder = if cc
                     xs_children(cc).find do |c|
                       %w[extension restriction].include?(c.name)
                     end || cc
                   else
                     type_node
                   end
          m = effective_mixed?(type_node)
          empty = effective_content_empty?(holder, version)
          return :empty if !m && empty

          m ? :mixed : :element_only
        end

        def check_mixed_consistency(type_node, deriv, base, base_kind)
          return unless base_kind == :complex
          return if base.start_with?("{#{XSD_NS}}")

          base_node = @globals[:complexType][base]
          return unless base_node

          unit = owner_unit(type_node)
          version = unit ? version_of(unit) : "1.0"
          base_variety = content_variety(base_node, version)
          base_mixed = base_variety == :mixed
          derived_mixed = effective_mixed?(type_node)
          if deriv.name == "extension"
            # Extension with no effective content inherits the base's
            # content type (XSD 1.0 §3.4.2.3.3 cl. 3.2.1); an empty or
            # simple base has no element-only/mixed content to clash
            # with (cl. 1.4.3.2.1).
            inherited = !derived_mixed &&
              effective_content_empty?(deriv, version)
            comparable = %i[mixed element_only].include?(base_variety)
            if !inherited && comparable && base_mixed != derived_mixed
              add("derivation-ok",
                  "the content type of both the type and its base type must be mixed or element-only")
            end
          end
          if deriv.name == "restriction" && derived_mixed && !base_mixed
            add("derivation-ok",
                "a restriction cannot make an element-only content type mixed")
          end
          if deriv.name == "extension"
            derived_particle = xs_children(deriv).find do |c|
              %w[group all choice sequence].include?(c.name)
            end
            base_particle = xs_children(base_node).find do |c|
              %w[group all choice sequence].include?(c.name)
            end
            if derived_particle && base_particle
              derived_kind = particle_kind(derived_particle)
              base_kind_p = particle_kind(base_particle, base_node)
              if derived_kind == :all && base_kind_p && base_kind_p != :all
                add("cos-ct-extends",
                    "an xs:all particle cannot extend a non-all base content model")
              end
              if version != "1.1" && base_kind_p == :all && derived_particle &&
                  particle_has_element_content?(base_particle, base_node)
                add("cos-ct-extends",
                    "a type with xs:all content cannot be extended in XSD 1.0")
              end
              if version == "1.1" && base_kind_p == :all &&
                  derived_kind != :all
                add("cos-ct-extends",
                    "an xs:all base content model can only be extended by xs:all in XSD 1.1")
              end
              if version == "1.1" && base_kind_p == :all &&
                  derived_kind == :all
                check_all_extension(base_particle, derived_particle, base_node)
              end
            elsif version == "1.1" && derived_particle &&
                particle_kind(derived_particle) == :all &&
                (mn = plain_attr(derived_particle, "minOccurs")) &&
                collapse(mn) != "1"
              add("cos-ct-extends",
                  "an xs:all extension particle must have minOccurs=1")
            end
          end
        end

        # UPA ambiguity between element particles and substitution
        # groups in one model group: the admitted-name sets (the
        # particle's own element plus every transitive substitution
        # member) must not intersect unless both particles name the
        # same element with the same type signature (a repeated
        # same-name, same-type particle is legal). Wildcard pairs
        # whose namespace constraints overlap are ambiguous too.
        def check_particle_upa
          map = substitution_members_map
          @declarations.each do |decl|
            next unless %w[complexType complexType_local].include?(decl[:kind])

            check_group_upa_walk(decl[:node], map, {})
          end
        end

        def substitution_members_map
          @substitution_members_map ||= begin
            map = Hash.new { |h, k| h[k] = [] }
            @globals[:element].each do |qname, node|
              head = plain_attr(node, "substitutionGroup")
              next if head.nil? || head.empty?

              unit = owner_unit(node)
              tokens = if unit && version_of(unit) == "1.1"
                         head.to_s.split(Moxml::RactorLocal.regexp(/[ \t\r\n]+/))
                       else
                         [head]
                       end
              tokens.reject(&:empty?).each do |tok|
                hq = resolve_qname(tok, node)
                next unless hq.is_a?(String)

                head_node = @globals[:element][hq]
                block = head_node ? plain_attr(head_node, "block").to_s : ""
                next if block.split(Moxml::RactorLocal.regexp(/[ \t\r\n]+/))
                  .any? { |btok| %w[#all substitution].include?(btok) }

                map[hq] << qname
              end
            end
            map
          end
        end

        def substitution_closure(qname, map, seen = {})
          return [] if seen[qname]

          seen[qname] = true
          out = [qname]
          map[qname].each { |m| out.concat(substitution_closure(m, map, seen)) }
          out.uniq
        end

        def check_group_upa_walk(node, map, visited)
          return if visited[node.object_id]

          visited[node.object_id] = true
          xs_children(node).each do |child|
            if %w[sequence choice all].include?(child.name)
              check_group_upa([child], map)
              check_group_upa_walk(child, map, visited)
            elsif child.name == "group"
              ref = plain_attr(child, "ref")
              q = ref && resolve_qname(ref, child)
              group = q.is_a?(String) ? @globals[:group][q] : nil
              if group
                inner = xs_children(group).find do |c|
                  %w[sequence choice all].include?(c.name)
                end
                check_group_upa([inner], map) if inner
                check_group_upa_walk(group, map, visited)
              end
            else
              check_group_upa_walk(child, map, visited)
            end
          end
        end

        def check_group_upa(groups, map)
          groups.each do |group|
            next unless group

            kids = xs_children(group).reject { |c| c.name == "annotation" }
            elements = kids.select { |c| c.name == "element" }
            wildcards = kids.select { |c| c.name == "any" }
            element_sets = elements.filter_map do |particle|
              q = element_particle_qname(particle)
              next unless q

              [particle, q, substitution_closure(q, map), element_particle_type(particle)]
            end
            deterministic = group.name != "all" &&
              elements.all? do |particle|
                occur_value_for(particle, "minOccurs") == 1 &&
                  occur_value_for(particle, "maxOccurs") == 1
              end
            element_sets.each_with_index do |a, i|
              element_sets[(i + 1)..].each_with_index do |b, offset|
                next if deterministic
                next if group.name != "all" && offset.positive?

                overlap = a[2] & b[2]
                next if overlap.empty?
                next if a[1] == b[1] && a[3] == b[3]

                add("cos-nonambig",
                    "element particles '#{local_part(a[1])}' and " \
                    "'#{local_part(b[1])}' overlap in the same model group")
                break
              end
            end
            next unless group.name == "all"

            wildcards.each_with_index do |a, i|
              wildcards[(i + 1)..].each do |b|
                next unless wildcards_overlap?(a, b)

                add("cos-nonambig",
                    "wildcard particles overlap in the same model group")
                break
              end
            end
          end
        end

        def occur_value_for(particle, attr)
          value = plain_attr(particle, attr)
          return 1 if value.nil? || value.empty?
          return :unbounded if value == "unbounded"

          Integer(value, 10)
        rescue ArgumentError
          1
        end

        def wildcards_overlap?(left, right)
          pa = wildcard_namespace_expr(left)
          pb = wildcard_namespace_expr(right)
          case [pa[0], pb[0]]
          when ["any", "any"], ["any", "except"], ["except", "any"],
               ["except", "except"]
            true
          when ["except", "list"]
            pb[1].any? { |uri| !pa[1].include?(uri) }
          when ["list", "except"]
            pa[1].any? { |uri| !pb[1].include?(uri) }
          when ["list", "list"]
            !(pa[1] & pb[1]).empty?
          else
            false
          end
        end

        def wildcard_namespace_expr(node)
          not_ns = plain_attr(node, "notNamespace")
          if not_ns && !not_ns.to_s.strip.empty?
            return ["except", not_ns.to_s.split(Moxml::RactorLocal.regexp(/[ \t\r\n]+/))]
          end

          ns = plain_attr(node, "namespace").to_s.strip
          return ["any", []] if ns.empty? || ns == "##any"
          return ["except", ["##targetNamespace", "##local"]] if ns == "##other"

          ["list", ns.split(Moxml::RactorLocal.regexp(/[ \t\r\n]+/))]
        end

        def check_all_extension(base_particle, derived_particle, _base_node)
          base_kids = xs_children(base_particle).reject { |c| c.name == "annotation" }
          derived_kids = xs_children(derived_particle).reject { |c| c.name == "annotation" }
          if base_kids.empty? && !derived_kids.empty?
            add("cos-ct-extends",
                "an empty xs:all content model cannot be extended")
            return
          end
          %w[minOccurs maxOccurs].each do |attr|
            base_val = plain_attr(base_particle, attr)
            derived_val = plain_attr(derived_particle, attr)
            base_val = collapse(base_val) if base_val
            derived_val = collapse(derived_val) if derived_val
            base_val ||= "1"
            derived_val ||= "1"
            if base_val != derived_val
              add("cos-ct-extends",
                  "an xs:all extension particle must repeat the base particle's @#{attr}")
              return
            end
          end
          map = substitution_members_map
          base_names = base_kids.filter_map do |c|
            next unless c.name == "element"

            q = element_particle_qname(c)
            q ? [q, substitution_closure(q, map)] : nil
          end
          derived_names = derived_kids.filter_map do |c|
            next unless c.name == "element"

            q = element_particle_qname(c)
            q ? [q, substitution_closure(q, map)] : nil
          end
          base_names.each do |bq, bcl|
            derived_names.each do |dq, dcl|
              next if (bcl & dcl).empty? && bq != dq

              add("cos-nonambig",
                  "an xs:all extension redeclares or overlaps element '#{local_part(dq)}'")
              return
            end
          end
          base_wild = base_kids.select { |c| c.name == "any" }
          derived_wild = derived_kids.select { |c| c.name == "any" }
          base_wild.each do |bw|
            derived_wild.each do |dw|
              next unless wildcards_overlap?(bw, dw)

              add("cos-nonambig",
                  "an xs:all extension redeclares overlapping wildcards")
              return
            end
          end
        end

        def base_content_type_node(node)
          kids = xs_children(node)
          return nil if kids.any? { |k| %w[simpleContent].include?(k.name) }

          nil
        end

        def particle_has_element_content?(particle, type_node = nil, seen = {})
          return false unless particle
          return false if seen[particle.object_id]

          seen[particle.object_id] = true
          xs_children(particle).each do |child|
            case child.name
            when "element", "any"
              return true
            when "group"
              ref = plain_attr(child, "ref")
              next unless ref

              qname = resolve_qname(ref, particle)
              node = qname.is_a?(String) ? @globals[:group][qname] : nil
              next unless node

              inner = xs_children(node).find do |c|
                %w[all choice sequence].include?(c.name)
              end
              return true if particle_has_element_content?(inner, node, seen)
            when "choice", "sequence", "all"
              return true if particle_has_element_content?(child, type_node, seen)
            end
          end
          false
        end

        def particle_kind(particle, type_node = nil)
          return nil unless particle

          case particle.name
          when "all" then :all
          when "sequence" then :sequence
          when "choice" then :choice
          when "group"
            ref = plain_attr(particle, "ref")
            return nil unless ref && type_node

            qname = resolve_qname(ref, particle)
            node = qname.is_a?(String) ? @globals[:group][qname] : nil
            child = node && xs_children(node).find do |c|
              %w[all choice sequence].include?(c.name)
            end
            particle_kind(child)
          end
        end

        def mixed?(node)
          %w[true 1].include?(plain_attr(node, "mixed"))
        end

        def check_group_references(node, _unit)
          return unless ["group", "attributeGroup"].include?(node.name)

          ref = plain_attr(node, "ref")
          return if ref.nil? || ref.empty?

          qname = check_qname_attr(node, "ref")
          return unless qname.is_a?(String)

          kind = node.name.to_sym
          unless @globals[kind].key?(qname)
            add("scc-#{node.name}-ref",
                "@ref '#{ref}' does not resolve to a global #{node.name}")
          end
        end

        def owner_simple_type_name(node)
          name = plain_attr(node, "name")
          return nil if name.nil? || name.empty?

          unit = owner_unit(node)
          "{#{unit&.tns}}#{collapse(name)}"
        end

        # Every reference edge a global simpleType's body declares
        # joins the derivation graph: a cycle through restriction,
        # list or union is never a valid derivation (simple017-020,
        # IBM S3_16_2).
        def check_simple_type_cycles
          active_xsd11 = @version_override == "1.1" ||
            @units&.any? { |unit| version_of(unit) == "1.1" }
          return unless active_xsd11

          graph = {}
          redefined = {}
          @globals[:simpleType].each do |qname, node|
            redefined[qname] = true if inside_redefine?(node)
          end
          @globals[:simpleType].each do |qname, node|
            next if redefined[qname]

            body = xs_children(node).find do |c|
              %w[restriction list union].include?(c.name)
            end
            next unless body

            edges = []
            case body.name
            when "restriction"
              base = plain_attr(body, "base")
              edges << resolve_qname(base, body) if base && !base.empty?
            when "list"
              item = plain_attr(body, "itemType")
              edges << resolve_qname(item, body) if item && !item.empty?
            when "union"
              (qname_list(body, "memberTypes") || []).each do |(_, q)|
                edges << q if q.is_a?(String)
              end
            end
            graph[qname] = edges.select do |q|
              @globals[:simpleType].key?(q) && !redefined[q]
            end
          end

          visiting = {}
          done = {}
          reported = {}
          detect = lambda do |q|
            visiting[q] = true
            graph[q].each do |nxt|
              if visiting[nxt]
                unless reported[nxt]
                  reported[nxt] = true
                  add("st-props-correct",
                      "circular simpleType definition involving '#{local_part(nxt)}'")
                end
              elsif !done[nxt]
                detect.call(nxt)
              end
            end
            visiting.delete(q)
            done[q] = true
          end
          graph.each_key { |q| detect.call(q) unless done[q] }
        end

        def notation_qname?(qname)
          qname.is_a?(String) && qname == "{#{XSD_NS}}NOTATION"
        end

        def check_notation_restriction(body)
          base = plain_attr(body, "base")
          return unless base && !base.empty?

          qname = resolve_qname(base, body)
          return unless notation_qname?(qname)

          enums = xs_children(body).select { |c| c.name == "enumeration" }
          if enums.empty?
            add("enumeration-required",
                "a restriction of xs:NOTATION must carry an enumeration facet")
            return
          end
          enums.each do |facet|
            raw = plain_attr(facet, "value").to_s.strip
            resolved = resolve_qname(raw, facet)
            unless resolved.is_a?(String) && @globals[:notation].key?(resolved)
              add("enumeration-required",
                  "xs:NOTATION enumeration value '#{raw}' is not a declared notation")
            end
          end
        end

        def check_simple_type_notation_rules
          @globals[:simpleType].each_value do |node|
            unit = owner_unit(node)
            next unless unit && version_of(unit) == "1.1"

            body = xs_children(node).find do |c|
              %w[restriction list union].include?(c.name)
            end
            next unless body

            case body.name
            when "restriction"
              check_notation_restriction(body)
            when "list"
              item = plain_attr(body, "itemType")
              next unless item && !item.empty?

              qname = resolve_qname(item, body)
              if notation_qname?(qname)
                add("scc-list",
                    "xs:NOTATION cannot be the item type of a list")
              end
            when "union"
              (qname_list(body, "memberTypes") || []).each do |(_, qname)|
                next unless notation_qname?(qname)

                add("scc-union",
                    "xs:NOTATION cannot be a union member type")
              end
            end
          end
        end

        def check_simple_type_references(node, _unit)
          kids = xs_children(node)
          body = kids.find { |k| %w[restriction list union].include?(k.name) }
          return unless body

          case body.name
          when "restriction"
            base = plain_attr(body, "base")
            if base && !base.empty?
              qname = check_qname_attr(body, "base")
              if qname.is_a?(String)
                owner = owner_simple_type_name(node)
                if owner && qname == owner && !inside_redefine?(node)
                  add("derivation-circular",
                      "simpleType '#{local_part(owner)}' cannot restrict itself outside a redefine")
                end
                if simple_type_qname?(qname)
                  check_simple_final_blocks(qname, "restriction")
                else
                  add("scc-type-ref",
                      "@base '#{base}' does not resolve to a simple type")
                end
              end
            end
          when "list"
            item = plain_attr(body, "itemType")
            if item && !item.empty?
              qname = check_qname_attr(body, "itemType")
              if qname.is_a?(String) && !simple_type_qname?(qname)
                add("scc-type-ref",
                    "@itemType '#{item}' does not resolve to a simple type")
              elsif qname.is_a?(String)
                check_simple_final_blocks(qname, "list")
                if simple_type_variety(qname) == :list
                  add("scc-list", "the item type of a list must not itself be a list type")
                end
              end
            end
          when "union"
            members = qname_list(body, "memberTypes")
            (members || []).each do |(token, qname)|
              next unless qname.is_a?(String)

              if simple_type_qname?(qname)
                check_simple_final_blocks(qname, "union")

              else
                add("scc-type-ref",
                    "union memberType '#{token}' does not resolve to a simple type")
              end
            end
          end
        end

        def simple_type_variety(qname, depth = 0)
          return :list if qname == :external

          if qname.start_with?("{#{XSD_NS}}")
            name = local_part(qname)
            return :list if LIST_BUILTINS.include?(name)
            return :union if name == "anySimpleType"

            return :atomic
          end
          return nil if depth > 16

          node = @globals[:simpleType][qname]
          return nil unless node

          body = xs_children(node).find do |c|
            %w[restriction list union].include?(c.name)
          end
          return nil unless body

          case body.name
          when "list" then :list
          when "union" then :union
          when "restriction"
            base = plain_attr(body, "base")
            if base && !base.empty?
              bq = resolve_qname(base, body)
              return bq.is_a?(String) ? simple_type_variety(bq, depth + 1) : nil
            end
            inline = xs_children(body).find { |c| c.name == "simpleType" }
            inline && inline_variety(inline, depth + 1)
          end
        end

        def inline_variety(simple_type, depth)
          return nil if depth > 16

          body = xs_children(simple_type).find do |c|
            %w[restriction list union].include?(c.name)
          end
          return nil unless body

          case body.name
          when "list" then :list
          when "union" then :union
          when "restriction"
            base = plain_attr(body, "base")
            if base && !base.empty?
              bq = resolve_qname(base, body)
              return bq.is_a?(String) ? simple_type_variety(bq, depth + 1) : nil
            end
            inline = xs_children(body).find { |c| c.name == "simpleType" }
            inline && inline_variety(inline, depth + 1)
          end
        end

        def simple_type_qname?(qname)
          return true if qname == :external
          return true if @globals[:simpleType].key?(qname)

          # builtins that are simple types (anyType is complex-like)
          builtin?(qname) && local_part(qname) != "anyType"
        end

        def check_identity_constraint_references(node, _unit)
          ref = plain_attr(node, "ref")
          if ref && !ref.empty?
            qname = check_qname_attr(node, "ref")
            if qname.is_a?(String)
              target = @declarations.find do |decl|
                decl[:kind] == "identity_constraint" && decl[:qname] == qname
              end
              if target.nil?
                add("scc-identity-constraint",
                    "@ref '#{ref}' does not resolve to an identity constraint")
              elsif target[:ic_type] != node.name
                add("src-identity-constraint",
                    "@ref '#{ref}' refers to a #{target[:ic_type]} constraint, not a #{node.name}")
              end
            end
            return
          end
          return unless node.name == "keyref"

          refer = plain_attr(node, "refer")
          return if refer.nil? || refer.empty?

          qname = check_qname_attr(node, "refer")
          return unless qname.is_a?(String)

          @declarations.each do |decl|
            next unless decl[:kind] == "identity_constraint"
            next unless %w[key unique].include?(decl[:ic_type])
            next unless decl[:qname] == qname

            return
          end
          add("scc-keyref",
              "@refer '#{refer}' does not resolve to a key or unique constraint")
        end

        def collect_global_components
          @declarations.each do |decl|
            next unless %w[element attribute complexType simpleType group
                           attributeGroup notation].include?(decl[:kind])

            kind = decl[:kind].to_sym
            qname = decl[:qname]
            if %i[simpleType complexType].include?(kind)
              other = kind == :simpleType ? :complexType : :simpleType
              if @globals[other].key?(qname)
                # XSD 1.1 override only replaces a same-kind component;
                # a cross-kind override is ignored rather than a clash.
                if decl[:redefine]
                  next
                elsif @declarations.any? do |d|
                        d[:kind] == other.to_s && d[:qname] == qname && d[:redefine]
                      end
                  @globals[other].delete(qname)
                else
                  add("ct-props-correct",
                      "type name '#{decl[:name]}' is declared as both a simpleType and a complexType")
                end
              end
            end
            if @globals[kind].key?(qname)
              existing = @declarations.find do |d|
                d[:kind] == decl[:kind] && d[:qname] == qname
              end
              unless decl[:redefine] || (existing && existing[:redefine])
                add("scc-duplicate",
                    "duplicate global #{decl[:kind]} declaration '#{decl[:name]}'")
              end
            else
              @globals[kind][qname] = decl[:node]
            end
          end
        end

        # ---- facet semantics ----
        def check_facet_semantics(node, unit)
          value = plain_attr(node, "value")
          name = node.name
          if name == "assertion"
            compute_restriction_facets(node.parent, unit) if node.parent
            return
          end
          return if value.nil?

          if name == "explicitTimezone"
            unless %w[required prohibited optional].include?(value)
              add("facet-value",
                  "explicitTimezone must be required|prohibited|optional, got '#{value}'")
            end
            restriction = node.parent
            if restriction && restriction.name == "restriction"
              base_info = resolve_simple_base(restriction)
              if base_info &&
                  !%w[dateTime dateTimeStamp time date gYearMonth gYear
                      gMonthDay gDay gMonth].include?(base_info[:primitive].to_s)
                add("facet-applicability",
                    "the explicitTimezone facet is not applicable to its base type")
              elsif base_info && base_info[:builtin] == "dateTimeStamp" &&
                  value != "required"
                add("facet-value",
                    "explicitTimezone on dateTimeStamp must be 'required'")
              end
            end
            return
          end

          case name
          when "length", "minLength", "maxLength", "fractionDigits",
               "minScale", "maxScale"
            unless Moxml::RactorLocal.regexp(NONNEGATIVE_INTEGER).match?(value)
              add("facet-value",
                  "'#{value}' is not a nonNegativeInteger for the #{name} facet")
            end
          when "totalDigits"
            unless Moxml::RactorLocal.regexp(POSITIVE_INTEGER).match?(value)
              add("facet-value",
                  "'#{value}' is not a positiveInteger for the totalDigits facet")
            end
          when "whiteSpace"
            unless WHITESPACE_ORDER.key?(value)
              add("facet-value",
                  "'#{value}' is not preserve|replace|collapse for the whiteSpace facet")
            end
          when "pattern"
            unless RegexSyntax.valid?(value, unit && version_of(unit))
              add("pattern facet is not a valid XSD regular expression",
                  "'#{value}'")
            end
          when "minExclusive", "minInclusive", "maxExclusive", "maxInclusive"
            # lexical validation happens with the base type below
          when "enumeration"
            # lexical validation with the base type below
          end
          check_restriction_facets(node, unit)
        end

        # Checks the facet set of one simpleType restriction against its
        # base type: applicability, lexical values, cross-facet
        # consistency, and (when the base is a resolved type) narrowing.
        def check_restriction_facets(facet_node, unit)
          restriction = facet_node.parent
          return unless restriction && restriction.name == "restriction"

          cache = facet_set_cache(restriction)
          return unless cache == :pending || cache.nil?

          # computed once per restriction from the first facet
          compute_restriction_facets(restriction, unit)
        end

        def facet_set_cache(restriction)
          return :done if restriction.instance_variable_defined?(:@moxml_checked)

          nil
        end

        def compute_restriction_facets(restriction, _unit)
          return if restriction.instance_variable_defined?(:@moxml_checked)

          restriction.instance_variable_set(:@moxml_checked, true)
          base_info = resolve_simple_base(restriction)
          return unless base_info

          facets = xs_children(restriction).select do |child|
            FACET_ELEMENTS.include?(child.name)
          end

          # duplicate facet declarations
          by_name = facets.group_by(&:name)
          by_name.each do |fname, list|
            next if %w[pattern enumeration].include?(fname)
            next if list.size <= 1

            add("scc-facet-duplicate", "facet #{fname} is specified more than once")
          end

          by_name.each do |fname, list|
            list.each do |facet|
              check_facet_applicability(facet, fname, base_info)
              check_facet_lexical(facet, fname, base_info)
            end
          end

          check_cross_facet(by_name, base_info)
          check_length_conflict(by_name, base_info[:list])
          check_digits_conflict(by_name, base_info)
          check_enumeration_values(by_name, base_info)
          check_white_space_refinement(by_name, base_info)
          check_base_facet_refinement(by_name, base_info)
        end

        # Resolves the base of a simpleType restriction to a descriptor:
        # { primitive: "string"/"decimal"/..., list: bool, union: bool,
        #   facets: {...} (accumulated), node: ... }
        def resolve_simple_base(restriction)
          restriction_base_descriptor(restriction, 0)
        end

        def restriction_base_descriptor(body, depth)
          base_qname = plain_attr(body, "base")
          if base_qname && !base_qname.empty?
            qname = resolve_qname(base_qname, body)
            return nil if qname.nil? || qname == :external

            return base_descriptor(qname, depth + 1)
          end
          inline = xs_children(body).find { |c| c.name == "simpleType" }
          return nil unless inline

          simple_type_descriptor(inline, depth + 1)
        end

        def simple_type_descriptor(simple_type, depth)
          return nil if depth > 32

          body = xs_children(simple_type).find do |c|
            %w[restriction list union].include?(c.name)
          end
          return nil unless body

          case body.name
          when "restriction"
            desc = restriction_base_descriptor(body, depth)
            return nil unless desc

            desc = desc.dup
            desc[:facets] = desc[:facets].dup
            xs_children(body).each do |facet|
              next unless FACET_ELEMENTS.include?(facet.name)

              desc[:facets][facet.name] ||= facet
            end
            desc
          when "list"
            { primitive: "list", builtin: nil, list: true, union: false,
              facets: {}, node: nil }
          when "union"
            { primitive: "union", builtin: nil, list: false, union: true,
              facets: {}, node: nil }
          end
        end

        def base_descriptor(qname, depth)
          return nil if depth > 32

          if qname.start_with?("{#{XSD_NS}}")
            name = local_part(qname)
            return nil unless BUILTIN_TYPES.include?(name)
            return nil if %w[anyType].include?(name)

            return {
              primitive: primitive_of(name),
              builtin: name,
              list: LIST_BUILTINS.include?(name),
              union: name == "anySimpleType",
              facets: {},
              node: nil,
            }
          end
          node = @globals[:simpleType][qname]
          return nil unless node

          simple_type_descriptor(node, depth + 1)
        end

        def primitive_of(name)
          return "list" if LIST_BUILTINS.include?(name)
          return name if PRIMITIVE_TYPES.include?(name)

          current = name
          seen = {}
          while (parent = BUILTIN_BASE[current])
            return parent if PRIMITIVE_TYPES.include?(parent)
            return "number" if parent == "anyAtomicType" && false

            if seen[current]
              break
            end

            seen[current] = true
            current = parent
          end
          current
        end

        def check_facet_applicability(_facet, fname, base_info)
          if base_info[:union]
            return if %w[pattern enumeration whiteSpace].include?(fname)

            add("facet-applicability",
                "facet #{fname} is not applicable to a union type")
            return
          end

          base_info[:primitive]
          builtin = base_info[:builtin].to_s
          applicable = case fname
                       when "length", "minLength", "maxLength"
                         base_info[:list] ||
                           LENGTH_FACET_TYPES.include?(builtin)
                       when "minExclusive", "minInclusive", "maxExclusive",
                            "maxInclusive"
                         !base_info[:list] && ORDERED_TYPES.include?(builtin)
                       when "totalDigits", "fractionDigits"
                         !base_info[:list] && DIGITS_TYPES.include?(builtin)
                       else
                         true
                       end
          return if applicable

          add("facet-applicability",
              "the #{fname} facet is not applicable to its xs:#{builtin} base")
        end

        def check_facet_lexical(facet, fname, base_info)
          value = plain_attr(facet, "value")
          return if value.nil?
          return unless %w[minExclusive minInclusive maxExclusive maxInclusive
                           enumeration].include?(fname)

          builtin = base_info[:builtin]
          return unless builtin
          return if base_info[:list] || base_info[:union]

          return unless BuiltinLexical.names.include?("xs:#{builtin}")

          normalized = normalize_for_type(builtin, value)
          unless BuiltinLexical.valid?("xs:#{builtin}", normalized)
            add("facet-value",
                "'#{value}' is not a valid lexical of xs:#{builtin} for the #{fname} facet")
          end
        end

        def comparable_value(facet, base_info)
          value = plain_attr(facet, "value")
          return nil if value.nil?

          builtin = base_info[:builtin]
          return nil unless builtin

          type = base_info[:primitive]
          normalized = normalize_for_type(builtin, value)
          case type
          when "decimal"
            return nil unless BuiltinLexical.valid?("xs:integer", "0")

            parse_decimal(normalized)
          when "float", "double"
            parse_float(normalized)
          when "dateTime", "dateTimeStamp", "date", "time", "gYear",
               "gYearMonth", "gMonth", "gMonthDay", "gDay"
            parse_calendar(type, normalized)
          when "duration", "dayTimeDuration", "yearMonthDuration"
            parse_duration(normalized)
          end
        end

        def parse_decimal(value)
          return nil unless value.match?(Moxml::RactorLocal.regexp(/\A[+-]?(?:[0-9]+(?:\.[0-9]*)?|\.[0-9]+)\z/))

          Rational(value)
        rescue StandardError
          nil
        end

        def parse_float(value)
          case value
          when "INF" then Float::INFINITY
          when "-INF" then -Float::INFINITY
          when "NaN" then nil
          else
            Float(value)
          end
        rescue StandardError
          nil
        end

        # Converts a calendar lexical into a sortable Rational (UTC
        # seconds since year 0, timezone offset applied when present).
        def parse_calendar(_type, value)
          re = Moxml::RactorLocal.regexp(/\A(-?)([0-9]{4,})(?:-([0-9]{2}))?(?:-([0-9]{2}))?(?:T([0-9]{2}):([0-9]{2}):([0-9]{2})(\.[0-9]+)?)?(Z|[+-][0-9]{2}:[0-9]{2})?\z/)
          match = re.match(value)
          return nil unless match

          sign = match[1] == "-" ? -1 : 1
          year = sign * Integer(match[2], 10)
          month = match[3] ? Integer(match[3], 10) : 1
          day = match[4] ? Integer(match[4], 10) : 1
          hour = match[5] ? Integer(match[5], 10) : 0
          minute = match[6] ? Integer(match[6], 10) : 0
          second = match[7] ? Integer(match[7], 10) : 0
          frac = match[8] ? Rational(match[8]) : 0
          tz = match[9]
          offset = if tz.nil? || tz == "Z"
                     0
                   else
                     tz_sign = tz.start_with?("-") ? -1 : 1
                     tz_sign * ((Integer(tz[1, 2], 10) * 3600) + (Integer(tz[4, 2], 10) * 60))
                   end
          days = days_from_civil(year, month, day)
          ((days * 86_400) + (hour * 3600) + (minute * 60) + second + frac - offset).to_r
        end

        def days_from_civil(year, month, day)
          y = month <= 2 ? year - 1 : year
          era = (y >= 0 ? y : y - 399) / 400
          yoe = y - (era * 400)
          doy = (((153 * (month + (month > 2 ? -3 : 9))) + 2) / 5) + day - 1
          doe = (yoe * 365) + (yoe / 4) - (yoe / 100) + doy
          (era * 146_097) + doe - 719_468
        end

        def parse_duration(value)
          cleanup = normalize_for_type("duration", value)
          match = Moxml::RactorLocal.regexp(/\A(-)?P(?:([0-9]+)Y)?(?:([0-9]+)M)?(?:([0-9]+)D)?(?:T(?:([0-9]+)H)?(?:([0-9]+)M)?(?:([0-9]+(?:\.[0-9]+)?)S)?)?\z/).match(cleanup)
          return nil unless match

          sign = match[1] ? -1 : 1
          months = (Integer(match[2] || "0", 10) * 12) + Integer(match[3] || "0", 10)
          seconds = (Integer(match[4] || "0", 10) * 86_400) +
            (Integer(match[5] || "0", 10) * 3600) + (Integer(match[6] || "0", 10) * 60) +
            Rational(match[7] || "0")
          [sign * months, sign * seconds]
        end

        def check_cross_facet(by_name, base_info)
          mins = []
          maxs = []
          %w[minInclusive minExclusive].each do |f|
            (by_name[f] || []).each do |facet|
              v = comparable_value(facet, base_info)
              mins << [v, f == "minExclusive"] if v
            end
          end
          %w[maxInclusive maxExclusive].each do |f|
            (by_name[f] || []).each do |facet|
              v = comparable_value(facet, base_info)
              maxs << [v, f == "maxExclusive"] if v
            end
          end
          mins.product(maxs) do |(min_v, min_excl), (max_v, max_excl)|
            next unless min_v.is_a?(Numeric) && max_v.is_a?(Numeric)

            if min_v > max_v || (min_v == max_v && (min_excl || max_excl))
              add("cross-facet",
                  "the min/max facet values leave an empty value space")
            end
          end
          # duration comparisons (months, seconds)
          mins.each do |(mv, _)|
            next unless mv.is_a?(Array)
          end
        end

        def check_length_conflict(by_name, list_type)
          length = by_name["length"]&.first
          min = by_name["minLength"]&.first
          max = by_name["maxLength"]&.first
          if length && max
            add("length-minmax-conflict",
                "length cannot be specified together with maxLength")
          end
          if length && min && !list_type
            add("length-minmax-conflict",
                "length cannot be specified together with minLength")
          end
          if min && max
            a = plain_attr(min, "value")
            b = plain_attr(max, "value")
            if Moxml::RactorLocal.regexp(NONNEGATIVE_INTEGER).match?(a.to_s) &&
                Moxml::RactorLocal.regexp(NONNEGATIVE_INTEGER).match?(b.to_s) &&
                Integer(a, 10) > Integer(b)
              add("cross-facet", "minLength #{a} exceeds maxLength #{b}")
            end
          end
          if length
            lv = plain_attr(length, "value")
            next_ok = min && Moxml::RactorLocal.regexp(NONNEGATIVE_INTEGER).match?(plain_attr(min, "value").to_s)
            if lv && next_ok && Integer(lv, 10) < Integer(plain_attr(min, "value"), 10)
              add("cross-facet", "length is less than minLength")
            end
            mx = max && plain_attr(max, "value")
            if lv && mx && Moxml::RactorLocal.regexp(NONNEGATIVE_INTEGER).match?(mx) &&
                Integer(lv, 10) > Integer(mx)
              add("cross-facet", "length exceeds maxLength")
            end
          end
        end

        def check_digits_conflict(by_name, base_info)
          frac_only = by_name["fractionDigits"]&.first
          if frac_only && base_info[:builtin] &&
              DIGITS_TYPES.include?(base_info[:builtin]) &&
              !%w[decimal].include?(base_info[:builtin])
            value = plain_attr(frac_only, "value")
            if Moxml::RactorLocal.regexp(NONNEGATIVE_INTEGER).match?(value.to_s) && Integer(value, 10).positive?
              add("facet-valid-restriction",
                  "fractionDigits must be 0 for the integer-derived xs:#{base_info[:builtin]}")
            end
          end
          total = by_name["totalDigits"]&.first
          frac = by_name["fractionDigits"]&.first
          return unless total && frac

          t = plain_attr(total, "value")
          f = plain_attr(frac, "value")
          if Moxml::RactorLocal.regexp(POSITIVE_INTEGER).match?(t.to_s) && Moxml::RactorLocal.regexp(NONNEGATIVE_INTEGER).match?(f.to_s) &&
              Integer(f, 10) > Integer(t, 10)
            add("cross-facet",
                "fractionDigits #{f} exceeds totalDigits #{t}")
          end
        end

        def check_enumeration_values(by_name, base_info)
          return unless base_info[:builtin]

          builtin = base_info[:builtin]
          return unless BuiltinLexical.names.include?("xs:#{builtin}")
          return if base_info[:union]

          (by_name["enumeration"] || []).each do |facet|
            value = plain_attr(facet, "value")
            next if value.nil?

            normalized = if base_info[:list] || LIST_BUILTINS.include?(builtin)
                           value.to_s
                         else
                           normalize_for_type(builtin, value)
                         end
            unless BuiltinLexical.valid?("xs:#{builtin}", normalized)
              add("facet-value",
                  "enumeration value '#{value}' is not a valid lexical of xs:#{builtin}")
            end
          end
        end

        def check_white_space_refinement(by_name, base_info)
          facet = by_name["whiteSpace"]&.first
          return unless facet

          value = plain_attr(facet, "value")
          return unless WHITESPACE_ORDER.key?(value)

          base_ws = base_white_space(base_info)
          return unless base_ws
          return unless WHITESPACE_ORDER.key?(base_ws)

          if WHITESPACE_ORDER[value] < WHITESPACE_ORDER[base_ws]
            add("whiteSpace-valid-restriction",
                "whiteSpace '#{value}' is less restrictive than the base '#{base_ws}'")
          end
        end

        def base_white_space(base_info)
          facet = (base_info[:facets] || {})["whiteSpace"]
          return plain_attr(facet, "value") if facet

          name = base_info[:builtin].to_s
          case name
          when "string", "anySimpleType" then "preserve"
          when "normalizedString" then "replace"
          else "collapse"
          end
        end

        def check_base_facet_refinement(by_name, base_info)
          base_facets = base_info[:facets] || {}
          return if base_facets.empty?

          %w[minInclusive maxInclusive minExclusive maxExclusive].each do |fname|
            ours = by_name[fname]&.first
            base = base_facets[fname]
            next unless ours && base

            o = comparable_value(ours, base_info)
            b = comparable_value(base, base_info)
            next unless o.is_a?(Numeric) && b.is_a?(Numeric)

            narrow = %w[minInclusive minExclusive].include?(fname) ? (o >= b) : (o <= b)
            unless narrow
              add("facet-valid-restriction",
                  "#{fname} is not a valid restriction of the base facet")
            end
          end
          %w[length minLength maxLength totalDigits fractionDigits].each do |fname|
            ours = by_name[fname]&.first
            base = base_facets[fname]
            next unless ours && base

            o = Integer(plain_attr(ours, "value"), 10)
            b = Integer(plain_attr(base, "value"), 10)
            ok = case fname
                 when "minLength" then o >= b
                 when "maxLength", "totalDigits", "fractionDigits" then o <= b
                 when "length" then o == b
                 else true
                 end
            unless ok
              add("facet-valid-restriction",
                  "#{fname} is not a valid restriction of the base facet")
            end
          rescue ArgumentError
            nil
          end
        end
      end
    end
  end
  # rubocop:enable Performance/CollectionLiteralInLoop, Lint/HashCompareByIdentity, Style/CombinableLoops
end
