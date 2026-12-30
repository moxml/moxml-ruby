# frozen_string_literal: true

module Moxml
  module DTD
    # Element content-model AST, Glushkov position automaton (matching +
    # determinism/UPA), and the mixed/EMPTY/ANY model values.
    module ContentModel
      OCCURRENCES = {
        "?" => :optional,
        "*" => :zero_or_more,
        "+" => :one_or_more,
      }.freeze
      OCCURRENCE_SYMBOLS = {
        optional: "?",
        zero_or_more: "*",
        one_or_more: "+",
      }.freeze

      # A particle in a children content model.
      class Particle
        attr_reader :occurrence

        def initialize(occurrence: :once)
          @occurrence = occurrence
        end

        def names
          []
        end

        def to_s
          base_to_s + OCCURRENCE_SYMBOLS.fetch(occurrence, "")
        end
      end

      # An element name reference.
      class Element < Particle
        attr_reader :name

        def initialize(name, occurrence: :once)
          super(occurrence: occurrence)
          @name = name
        end

        def names
          [name]
        end

        def base_to_s
          name
        end
      end

      # A sequence group `(a, b, ...)`.
      class Sequence < Particle
        attr_reader :children

        def initialize(children, occurrence: :once)
          super(occurrence: occurrence)
          @children = children
        end

        def names
          children.flat_map(&:names)
        end

        def base_to_s
          "(#{children.join(', ')})"
        end
      end

      # A choice group `(a | b | ...)`.
      class Choice < Particle
        attr_reader :children

        def initialize(children, occurrence: :once)
          super(occurrence: occurrence)
          @children = children
        end

        def names
          children.flat_map(&:names)
        end

        def base_to_s
          "(#{children.join(' | ')})"
        end
      end

      # Compiles a children content model into a position automaton.
      # `deterministic?` implements XML 1.0's deterministic content model
      # (Unique Particle Attribution): at every reachable state no two
      # positions may share an element-name transition.
      class Compiled
        MAX_STATES = 10_000

        attr_reader :root

        def initialize(root)
          @root = root
          @positions = []
          @follow = []
          build
        end

        def deterministic?
          visited = {}
          queue = [@first]
          until queue.empty?
            state = queue.shift
            key = state.sort
            next if visited[key]

            visited[key] = true
            return true if visited.size > MAX_STATES

            transitions = transitions_for(state)
            transitions.each_value do |positions|
              return false if positions.size > 1

              next_state = follow_of(positions)
              next if next_state.empty?

              queue << next_state unless visited[next_state.sort]
            end
          end
          true
        end

        # Match an ordered list of child element names.
        def match?(names)
          state = @first
          names.each do |name|
            positions = positions_for(state, name)
            return false if positions.empty?

            state = follow_of(positions)
            return false if state.empty?
          end
          state.include?(@end_position)
        end

        def to_s
          @root.to_s
        end

        def names
          @root.names
        end

        private

        def build
          nullable, first, last = walk(@root)
          @end_position = @positions.size
          @positions << nil
          @follow << []
          add_edges(last, [@end_position])
          @first = nullable ? (first + [@end_position]).uniq : first
          @nullable = nullable
        end

        def find_or_create_follow(position)
          @follow[position] ||= []
        end

        def add_edges(from_positions, to_positions)
          from_positions.each do |from|
            list = find_or_create_follow(from)
            to_positions.each { |to| list << to unless list.include?(to) }
          end
        end

        # Returns [nullable, first_positions, last_positions].
        def walk(node)
          case node
          when Element
            position = @positions.size
            @positions << node.name
            @follow << []
            case node.occurrence
            when :one_or_more, :zero_or_more
              add_edges([position], [position])
            end
            nullable = %i[optional zero_or_more].include?(node.occurrence)
            [nullable, [position], [position]]
          when Sequence
            base_nullable, first, last = walk_sequence(node.children)
            apply_group_occurrence(
              node.occurrence, base_nullable, first, last
            )
          when Choice
            base_nullable, first, last = walk_choice(node.children)
            apply_group_occurrence(
              node.occurrence, base_nullable, first, last
            )
          else
            raise ArgumentError, "unknown content-model node #{node.class}"
          end
        end

        def apply_group_occurrence(occurrence, nullable, first, last)
          case occurrence
          when :optional
            [true, first, last]
          when :zero_or_more
            add_edges(last, first)
            [true, first, last]
          when :one_or_more
            add_edges(last, first)
            [nullable, first, last]
          else
            [nullable, first, last]
          end
        end

        def walk_sequence(children)
          parts = children.map { |child| walk(child) }
          nullable = parts.all? { |part| part[0] }
          first = []
          parts.each do |part|
            first = (first + part[1]).uniq
            break unless part[0]
          end
          last = []
          parts.reverse_each do |part|
            last = (last + part[2]).uniq
            break unless part[0]
          end
          parts.each_with_index do |part, index|
            following = []
            ((index + 1)...parts.size).each do |later|
              following = (following + parts[later][1]).uniq
              break unless parts[later][0]
            end
            add_edges(part[2], following) unless following.empty?
          end
          [nullable, first, last]
        end

        def walk_choice(children)
          parts = children.map { |child| walk(child) }
          nullable = parts.any? { |part| part[0] }
          first = parts.flat_map { |part| part[1] }.uniq
          last = parts.flat_map { |part| part[2] }.uniq
          [nullable, first, last]
        end

        def transitions_for(state)
          result = {}
          state.each do |position|
            next if position == @end_position

            name = @positions[position]
            (result[name] ||= []) << position
          end
          result
        end

        def positions_for(state, name)
          state.select do |position|
            position != @end_position && @positions[position] == name
          end
        end

        def follow_of(positions)
          result = []
          positions.each do |position|
            @follow[position].each do |target|
              result << target unless result.include?(target)
            end
          end
          result
        end
      end
    end
  end
end
