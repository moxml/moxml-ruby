# frozen_string_literal: true

module Moxml
  module XPath2
    # XPath 2.0/3.1 value semantics: atomization, effective boolean
    # value, atomics comparison, arithmetic, deep-equal, node string
    # values, document ordering and sequence helpers.
    module Values
      module_function

      # --- Nodes -----------------------------------------------------

      def node_kind(node)
        case node
        when Moxml::Document then :document
        when Moxml::Element then :element
        when Moxml::Attribute then :attribute
        when Moxml::Text, Moxml::Cdata then :text
        when Moxml::Comment then :comment
        when Moxml::ProcessingInstruction then :processing_instruction
        when Moxml::Namespace then :namespace
        else :other
        end
      end

      def node_string_value(node)
        case node
        when Moxml::Attribute then node.value.to_s
        when Moxml::Text, Moxml::Cdata, Moxml::Comment,
             Moxml::ProcessingInstruction
          node.content.to_s
        when Moxml::Namespace then node.uri.to_s
        else node.text.to_s
        end
      end

      # The namespace URI of an element/attribute, nil when no namespace.
      def node_namespace_uri(node)
        case node
        when Moxml::Element, Moxml::Attribute
          namespace = node.namespace
          uri = namespace&.uri
          uri.nil? || uri.empty? ? nil : uri
        end
      end

      def node_local_name(node)
        case node
        when Moxml::Element, Moxml::Attribute
          node.name.to_s.split(":").last
        when Moxml::Namespace
          node.prefix.to_s
        when Moxml::ProcessingInstruction
          node.target.to_s
        else
          ""
        end
      end

      def node_qname(node)
        case node
        when Moxml::Element, Moxml::Attribute
          name = node.expanded_name.to_s
          if !name.empty? && !name.include?(":") &&
              !node_namespace_uri(node).nil?
            prefix = node.namespace&.prefix.to_s
            return "#{prefix}:#{name}" unless prefix.empty?
          end
          name
        when Moxml::Namespace
          node.prefix.to_s
        when Moxml::ProcessingInstruction
          node.target.to_s
        else
          ""
        end
      end

      def node_document(node)
        return node if node.is_a?(Moxml::Document)

        node.document
      end

      def same_node?(left, right)
        return false unless left.is_a?(Moxml::Node) && right.is_a?(Moxml::Node)
        return true if left.equal?(right) || left.native.equal?(right.native)

        if left.is_a?(Moxml::Namespace) || right.is_a?(Moxml::Namespace)
          return false unless left.is_a?(Moxml::Namespace) &&
            right.is_a?(Moxml::Namespace)

          left.prefix == right.prefix && left.uri == right.uri &&
            same_node?(left.parent, right.parent)
        end

        left.context.config.adapter.same_node?(left.native, right.native)
      rescue StandardError
        false
      end

      # Remove duplicate nodes (by native identity, with the owner in the
      # key for namespace nodes, which share natives per declaration).
      def dedup_nodes(nodes)
        seen = {}.compare_by_identity
        owners = nil
        nodes.reject do |node|
          if node.is_a?(Moxml::Namespace)
            owners ||= {}.compare_by_identity
            by_owner = (owners[node.native] ||= {}.compare_by_identity)
            owner = node.parent&.native
            duplicate = by_owner.key?(owner)
            by_owner[owner] = true
          else
            native = node.native
            duplicate = seen.key?(native)
            seen[native] = true
          end
          duplicate
        end
      end

      def document_order(nodes)
        return nodes if nodes.size < 2

        Moxml::XPath::Ordering.document_order(nodes)
      end

      def node_before?(left, right)
        return false if same_node?(left, right)

        positions = Moxml::XPath::Ordering.position_index(left)
        left_key = Moxml::XPath::Ordering.key_for(left, positions)
        right_key = Moxml::XPath::Ordering.key_for(right, positions)
        (left_key <=> right_key).negative?
      end

      # --- Atomization -----------------------------------------------

      def atomize_item(item)
        case item
        when Atomic then item
        when Moxml::Node
          Atomic.new(:untypedAtomic, node_string_value(item))
        when Map, ArrayValue, Function
          raise XPath2.evaluation_error(
            "FOTY0013", "atomization is not defined for function items " \
                        "(#{item.class.name})"
          )
        else
          raise XPath2.evaluation_error("XPTY0004",
                                        "cannot atomize #{item.class}")
        end
      end

      def atomize(sequence)
        sequence.map { |item| atomize_item(item) }
      end

      def string_value(item)
        case item
        when Moxml::Node then node_string_value(item)
        when Map, ArrayValue, Function
          raise XPath2.evaluation_error(
            "FOTY0014", "string value is not defined for function items"
          )
        else item.to_s
        end
      end

      # --- Effective boolean value (XPath 2.0 §2.4.3) ---------------

      def ebv(sequence)
        return false if sequence.empty?
        return true if sequence.first.is_a?(Moxml::Node)

        if sequence.size > 1
          raise XPath2.evaluation_error(
            "FORG0006",
            "effective boolean value is not defined for a sequence of " \
            "#{sequence.size} items",
          )
        end

        item = sequence.first
        case item
        when Atomic
          case item.type
          when :boolean then item.value
          when :string, :untypedAtomic, :anyURI then !item.value.to_s.empty?
          when :integer, :decimal then !item.value.zero?
          when :double, :float
            !(item.value.zero? || item.value.nan?)
          else
            raise XPath2.evaluation_error(
              "FORG0006",
              "effective boolean value is not defined for xs:#{item.type}",
            )
          end
        else
          raise XPath2.evaluation_error(
            "FORG0006",
            "effective boolean value is not defined for #{item.class}",
          )
        end
      end

      # --- Comparisons -----------------------------------------------

      GENERAL_UNORDERED = %i[eq ne].freeze

      def compare_atomics(left, right, operator, value_comparison: false)
        left, right = coerce_untyped(left, right, value_comparison)
        ordering = !GENERAL_UNORDERED.include?(operator)

        if left.numeric? && right.numeric?
          return numeric_compare(left, right, operator)
        end

        if left.string_like? && right.string_like?
          return string_compare(left.to_s, right.to_s, operator)
        end

        if left.type == :boolean && right.type == :boolean
          return boolean_compare(left.value, right.value, operator)
        end

        if temporal_type?(left.type) && left.type == right.type
          return temporal_compare(left.value, right.value, operator)
        end

        if left.duration? && right.duration?
          return duration_compare(left, right, operator, ordering)
        end

        if left.type == :QName && right.type == :QName
          unless %i[eq ne].include?(operator)
            raise XPath2.evaluation_error("XPTY0004",
                                          "xs:QName values are not ordered")
          end

          equal = left.value == right.value
          return operator == :eq ? equal : !equal
        end

        raise XPath2.evaluation_error(
          "XPTY0004",
          "cannot compare xs:#{left.type} with xs:#{right.type}",
        )
      end

      def temporal_type?(type)
        %i[date dateTime time].include?(type)
      end

      def coerce_untyped(left, right, value_comparison)
        if value_comparison
          left = cast_untyped(left, :string)
          right = cast_untyped(right, :string)
          return [left, right]
        end

        if left.type == :untypedAtomic && right.type == :untypedAtomic
          return [cast_untyped(left, :string), cast_untyped(right, :string)]
        end
        if left.type == :untypedAtomic
          return [cast_untyped(left, target_for_untyped(right.type)), right]
        end
        if right.type == :untypedAtomic
          return [left, cast_untyped(right, target_for_untyped(left.type))]
        end

        [left, right]
      end

      def target_for_untyped(other_type)
        case other_type
        when :integer, :decimal, :double, :float then :double
        when :boolean then :boolean
        when :date then :date
        when :dateTime then :dateTime
        when :time then :time
        when :duration then :duration
        when :yearMonthDuration then :yearMonthDuration
        when :dayTimeDuration then :dayTimeDuration
        else :string
        end
      end

      def cast_untyped(atomic, target)
        return atomic unless atomic.type == :untypedAtomic
        return atomic if target == :untypedAtomic

        Atomic.cast(atomic, target)
      end

      def numeric_compare(left, right, operator)
        lvalue = left.value
        rvalue = right.value
        if %i[double float].include?(left.type) || %i[double float].include?(right.type)
          lf = lvalue.to_f
          rf = rvalue.to_f
          return nan_comparison?(operator) if lf.nan? || rf.nan?

          return apply_comparison(lf, rf, operator)
        end

        apply_comparison(lvalue.to_r, rvalue.to_r, operator)
      end

      def nan_comparison?(operator)
        operator == :ne
      end

      def string_compare(left, right, operator)
        apply_comparison(left, right, operator)
      end

      def boolean_compare(left, right, operator)
        apply_comparison(left ? 1 : 0, right ? 1 : 0, operator)
      end

      def temporal_compare(left, right, operator)
        apply_comparison(left, right, operator)
      end

      def duration_compare(left, right, operator, ordering)
        if ordering && (left.type == :duration || right.type == :duration)
          raise XPath2.evaluation_error(
            "XPTY0004", "xs:duration values are not ordered"
          )
        end

        result = [left.value.months, left.value.seconds] <=>
          [right.value.months, right.value.seconds]
        apply_ordering(result, operator)
      end

      def apply_comparison(left, right, operator)
        result = left <=> right
        apply_ordering(result, operator)
      end

      def apply_ordering(result, operator)
        case operator
        when :eq then result.zero?
        when :ne then !result.zero?
        when :lt then result.negative?
        when :le then result <= 0
        when :gt then result.positive?
        when :ge then result >= 0
        else raise ArgumentError, "unknown comparison operator #{operator}"
        end
      end

      # Existential general comparison over two sequences.
      def compare_sequences(left_sequence, right_sequence, operator,
                            value_comparison: false)
        left = atomize(left_sequence)
        right = atomize(right_sequence)

        if value_comparison
          return [] if left.empty? || right.empty?
          if left.size > 1 || right.size > 1
            raise XPath2.evaluation_error(
              "XPTY0004",
              "value comparison requires single-item operands",
            )
          end

          return [Atomic.new(:boolean,
                             compare_atomics(left.first, right.first,
                                             operator,
                                             value_comparison: true))]
        end

        matched = left.any? do |l|
          right.any? do |r|
            compare_atomics(l, r, operator)
          end
        end
        [Atomic.new(:boolean, matched)]
      end

      # --- Arithmetic ------------------------------------------------

      def to_numeric_operand(sequence, operator)
        return nil if sequence.empty?
        if sequence.size > 1
          raise XPath2.evaluation_error(
            "XPTY0004",
            "arithmetic operator '#{operator}' requires single-item operands",
          )
        end

        atomic = atomize_item(sequence.first)
        atomic = Atomic.cast(atomic, :double) if atomic.type == :untypedAtomic
        unless atomic.numeric?
          raise XPath2.evaluation_error(
            "XPTY0004",
            "arithmetic operator '#{operator}' requires numeric operands, " \
            "got xs:#{atomic.type}",
          )
        end

        atomic
      end

      NUMERIC_RANKS = {
        integer: 0,
        decimal: 1,
        float: 2,
        double: 3,
      }.freeze

      def promote_type(*types)
        types.max_by { |type| NUMERIC_RANKS.fetch(type) }
      end

      def numeric_value(atomic, type)
        case type
        when :integer then atomic.value.to_i
        when :decimal then atomic.value.to_r
        when :float, :double then atomic.value.to_f
        end
      end

      def arithmetic(left_sequence, right_sequence, operator)
        left = to_numeric_operand(left_sequence, operator)
        right = to_numeric_operand(right_sequence, operator)
        return [] if left.nil? || right.nil?

        if operator == :div && left.type == :integer && right.type == :integer
          return [integer_divide(left.value, right.value)]
        end

        type = promote_type(left.type, right.type)
        type = :decimal if operator == :div && type == :integer
        lvalue = numeric_value(left, type)
        rvalue = numeric_value(right, type)
        [Atomic.new(type, compute_arithmetic(lvalue, rvalue, operator, type))]
      end

      def compute_arithmetic(left, right, operator, type)
        case operator
        when :add then left + right
        when :sub then left - right
        when :mul then left * right
        when :div
          if %i[integer decimal].include?(type)
            raise XPath2.evaluation_error("FOAR0001", "division by zero") if right.zero?

            # Integer division yields a decimal (exact Rational).
            left.to_r / right.to_r
          else
            left / right
          end
        when :idiv then integer_division(left, right, type)
        when :mod then modulo(left, right, type)
        else raise ArgumentError, "unknown arithmetic operator #{operator}"
        end
      end

      def integer_divide(left, right)
        raise XPath2.evaluation_error("FOAR0001", "division by zero") if right.zero?

        Atomic.new(:decimal, left.to_r / right.to_r)
      end

      def integer_division(left, right, type)
        if %i[double float].include?(type)
          lf = left.to_f
          rf = right.to_f
          if lf.nan? || rf.nan? || lf.infinite? || rf.infinite? || rf.zero?
            raise XPath2.evaluation_error("FOAR0002",
                                          "invalid operands for idiv")
          end

          (lf / rf).truncate
        else
          raise XPath2.evaluation_error("FOAR0001", "division by zero") if right.zero?

          (left.to_r / right.to_r).truncate
        end
      end

      def modulo(left, right, type)
        if %i[double float].include?(type)
          lf = left.to_f
          rf = right.to_f
          return Float::NAN if lf.nan? || rf.nan? || lf.infinite? || rf.zero?

          lf - ((lf / rf).truncate.to_f * rf)
        else
          raise XPath2.evaluation_error("FOAR0001", "division by zero") if right.zero?

          lr = left.to_r
          rr = right.to_r
          result = lr - ((lr / rr).truncate * rr)
          type == :integer ? result.to_i : result
        end
      end

      def unary_arithmetic(sequence, operator)
        operand = to_numeric_operand(sequence, operator)
        return [] if operand.nil?

        value = operator == :minus ? -operand.value : operand.value
        [Atomic.new(operand.type, value)]
      end

      # --- deep-equal -------------------------------------------------

      def deep_equal(left_sequence, right_sequence)
        return false unless left_sequence.size == right_sequence.size

        left_sequence.zip(right_sequence).all? do |left, right|
          deep_equal_item(left, right)
        end
      end

      def deep_equal_item(left, right)
        return false unless item_kind(left) == item_kind(right)

        case left
        when Moxml::Node then deep_equal_nodes(left, right)
        when Atomic then Atomic.same_value?(left, right)
        when Map then deep_equal_maps(left, right)
        when ArrayValue then deep_equal_arrays(left, right)
        else left.equal?(right)
        end
      end

      def item_kind(item)
        case item
        when Moxml::Node then :node
        when Atomic then :atomic
        when Map then :map
        when ArrayValue then :array
        when Function then :function
        else :other
        end
      end

      def deep_equal_maps(left, right)
        return false unless left.size == right.size

        left.raw_entries.all? do |key, value|
          other = right.raw_lookup(key)
          !other.nil? && deep_equal(value, other)
        end
      end

      def deep_equal_arrays(left, right)
        return false unless left.size == right.size

        left.raw_members.each_with_index.all? do |member, index|
          deep_equal(member, right.raw_member(index + 1))
        end
      end

      def deep_equal_nodes(left, right)
        return false unless node_kind(left) == node_kind(right)

        case left
        when Moxml::Element
          same_node_name?(left, right) &&
            deep_equal_attributes(left, right) &&
            deep_equal_children(left, right)
        when Moxml::Attribute
          same_node_name?(left, right) && left.value.to_s == right.value.to_s
        when Moxml::Document
          deep_equal_children(left, right)
        when Moxml::ProcessingInstruction
          left.target == right.target && left.content.to_s == right.content.to_s
        when Moxml::Namespace
          left.prefix.to_s == right.prefix.to_s && left.uri.to_s == right.uri.to_s
        else
          left.text.to_s == right.text.to_s
        end
      end

      def same_node_name?(left, right)
        node_local_name(left) == node_local_name(right) &&
          node_namespace_uri(left) == node_namespace_uri(right)
      end

      def deep_equal_attributes(left, right)
        left_attrs = left.attributes.to_a
        right_attrs = right.attributes.to_a
        return false unless left_attrs.size == right_attrs.size

        left_attrs.all? do |attribute|
          other = right_attrs.find do |candidate|
            same_node_name?(attribute, candidate)
          end
          other && attribute.value.to_s == other.value.to_s
        end
      end

      def deep_equal_children(left, right)
        left_children = left.children.to_a
        right_children = right.children.to_a
        return false unless left_children.size == right_children.size

        left_children.zip(right_children).all? do |l, r|
          deep_equal_item(l, r)
        end
      end

      # --- Function argument conversion helpers ----------------------

      def single_item(sequence, what = "argument")
        return nil if sequence.empty?
        if sequence.size > 1
          raise XPath2.evaluation_error(
            "XPTY0004",
            "#{what} must be a single item, got #{sequence.size}",
          )
        end

        sequence.first
      end

      def as_string(sequence, what = "argument")
        item = single_item(sequence, what)
        return "" if item.nil?

        atomize_item(item).to_s
      end

      def as_optional_atomic(sequence, what = "argument")
        item = single_item(sequence, what)
        return nil if item.nil?

        atomize_item(item)
      end

      def as_string_sequence(sequence, what = "argument")
        atomize(sequence).map do |atomic|
          if Atomic::STRING_LIKE_TYPES.include?(atomic.type)
            atomic.to_s
          else
            raise XPath2.evaluation_error(
              "XPTY0004",
              "#{what} must be xs:string*, got xs:#{atomic.type}",
            )
          end
        end
      end

      def as_numeric(sequence, what = "argument")
        atomic = as_optional_atomic(sequence, what)
        return nil if atomic.nil?

        if atomic.type == :untypedAtomic
          return Atomic.cast(atomic, :double)
        end

        unless atomic.numeric?
          raise XPath2.evaluation_error(
            "XPTY0004", "#{what} must be numeric, got xs:#{atomic.type}"
          )
        end

        atomic
      end

      def as_integer(sequence, what = "argument")
        atomic = as_optional_atomic(sequence, what)
        return nil if atomic.nil?

        Atomic.cast(atomic, :integer)
      end

      def as_boolean(sequence)
        ebv(sequence)
      end

      # Rounding helper shared by subsequence() and predicates.
      def round_toward_positive_infinity(value)
        if value.is_a?(Float)
          return value if value.nan? || value.infinite?

          (value + 0.5).floor
        else
          (value.to_r + Rational(1, 2)).floor
        end
      end
    end
  end
end
