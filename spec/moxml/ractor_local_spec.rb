# frozen_string_literal: true

require "spec_helper"
require "ripper"

RSpec.describe Moxml::RactorLocal do
  describe ".regexp on the main Ractor" do
    it "keeps the Regexp it was handed" do
      pattern = /\A[a-z]+\z/
      expect(described_class.regexp(pattern)).to equal(pattern)
    end

    it "compiles a String pattern once and keeps its options" do
      first = described_class.regexp("\\A[ab]+\\z", Regexp::IGNORECASE)
      second = described_class.regexp("\\A[ab]+\\z", Regexp::IGNORECASE)

      expect(first).to be_a(Regexp)
      expect(second).to equal(first)
      expect(first.source).to eq("\\A[ab]+\\z")
      expect(first.options).to eq(Regexp::IGNORECASE)
      expect(first).to match("AB")
    end

    it "keeps distinct options as distinct patterns" do
      plain = described_class.regexp("ab")
      folded = described_class.regexp("ab", Regexp::IGNORECASE)

      expect(plain).not_to equal(folded)
      expect(plain).not_to match("AB")
      expect(folded).to match("AB")
    end

    it "answers a non-pattern argument untouched" do
      expect(described_class.regexp(nil)).to be_nil
    end

    it "ignores options for a Regexp, which keeps its own flags" do
      pattern = /\A[ab]+\z/
      expect(described_class.regexp(pattern, Regexp::IGNORECASE)).to equal(pattern)
      expect(described_class.regexp(pattern)).not_to match("AB")
    end
  end

  describe ".regexp in a worker Ractor" do
    include RactorScriptHelper

    before do
      skip "Ractor unavailable on this runtime" unless ractor_supported?
    end

    it "gives the worker its own copy on Ruby < 4.0 and shares the object on 4.0+" do
      out = run_ractor_script(<<~'RUBY')
        require "moxml"
        pattern = /\A[a-z]+\z/i
        main_regexp = Moxml::RactorLocal.regexp(pattern)
        workers = 2.times.map do
          Ractor.new(pattern) do |shared|
            copy = Moxml::RactorLocal.regexp(shared)
            again = Moxml::RactorLocal.regexp(shared)
            built = Moxml::RactorLocal.regexp("abc", Regexp::IGNORECASE)
            [
              copy.object_id,
              copy.equal?(shared),
              again.equal?(copy),
              copy.source == shared.source,
              copy.options == shared.options,
              copy.match?("abc"),
              built.match?("ABC"),
              built.equal?(Moxml::RactorLocal.regexp("abc", Regexp::IGNORECASE)),
            ].freeze
          end
        end
        values = workers.map { |w| w.respond_to?(:value) ? w.value : w.take }
        copies = Moxml::RactorLocal::SHARED_REGEXP_UNSAFE
        abort "main regexp changed" unless main_regexp.equal?(pattern)
        abort "not a copy on Ruby < 4.0" if copies && values.any? { |v| v[1] }
        abort "copy on Ruby 4.0+" if !copies && values.any? { |v| !v[1] }
        abort "not memoized" unless values.all? { |v| v[2] }
        abort "source or options lost" unless values.all? { |v| v[3] && v[4] }
        abort "copy does not match" unless values.all? { |v| v[5] }
        abort "String pattern failed" unless values.all? { |v| v[6] && v[7] }
        distinct = values[0][0] != values[1][0]
        abort "workers share one copy" if copies && !distinct
        abort "workers should share the object" if !copies && distinct
        puts "RACTOR_OK"
      RUBY
      expect(out).to include("RACTOR_OK"), "subprocess output:\n#{out}"
    end
  end

  # Every Regexp literal the library can run in a worker (and every
  # read of a Regexp constant) must go through RactorLocal.regexp: the
  # literal objects are frozen singletons in the shared ISeq, and Ruby
  # 3.3/3.4 corrupt the heap when two Ractors run one (#781).
  describe "library Regexp routing (#781)" do
    # A literal assigned straight to a constant is the shared source
    # itself; it is routed where it is used.
    def constant_definition?(node, ancestors)
      parent = ancestors.last
      parent.is_a?(Array) && parent[0] == :assign &&
        parent[1].is_a?(Array) && parent[1][0] == :var_field &&
        parent[1][1].is_a?(Array) && parent[1][1][0] == :@const &&
        parent[2].equal?(node)
    end

    # ... and the other half of that assignment: a constant alias.
    def constant_alias?(ancestors)
      parent = ancestors.last
      parent.is_a?(Array) && parent[0] == :assign &&
        parent[1].is_a?(Array) && parent[1][0] == :var_field &&
        parent[1][1].is_a?(Array) && parent[1][1][0] == :@const
    end

    def interpolated?(node)
      node[1].is_a?(Array) &&
        node[1].any? { |part| part.is_a?(Array) && part[0] == :string_embexpr }
    end

    def ractor_local_receiver?(receiver)
      case receiver
      when nil then false
      when Array
        case receiver[0]
        when :var_ref, :const_path_ref, :top_const_ref
          receiver.flatten.any?("RactorLocal")
        else false
        end
      end
    end

    def regexp_call?(call)
      call.is_a?(Array) && call[0] == :call &&
        call[3].is_a?(Array) && call[3][0] == :@ident &&
        call[3][1] == "regexp" && ractor_local_receiver?(call[1])
    end

    # True when the node is an argument of Moxml::RactorLocal.regexp(...),
    # in an ancestor call (paren or command form).
    def routed_argument?(ancestors)
      ancestors.any? do |ancestor|
        (ancestor[0] == :method_add_arg && regexp_call?(ancestor[1])) ||
          (ancestor[0] == :command && regexp_call?(ancestor[1]))
      end
    end

    def node_line(node)
      if node[0] == :var_ref
        node[1][2]&.first
      else # :regexp_literal content tokens: [:@tstring_content, str, [line, col]]
        node[1].grep(Array).filter_map do |item|
          item[2].first if item[2].is_a?(Array)
        end.first
      end
    end

    def each_node(node, ancestors = [], &block)
      return unless node.is_a?(Array)

      yield node, ancestors
      node.each { |child| each_node(child, ancestors + [node], &block) }
    end

    # Constants whose value is a shared Regexp literal (the "source"
    # side of the routing); reads of them are the "use" side.
    def regexp_constant_names(sexp)
      names = []
      each_node(sexp) do |node, _|
        if node[0] == :assign && constant_field?(node[1]) &&
            node[2].is_a?(Array) && node[2][0] == :regexp_literal
          names << node[1][1][1]
        end
      end
      names
    end

    def constant_field?(field)
      field.is_a?(Array) && field[0] == :var_field &&
        field[1].is_a?(Array) && field[1][0] == :@const
    end

    # What kind of shared Regexp the node is, or nil when the node is
    # not one the routing has to cover: an interpolated literal is a
    # fresh object per evaluation, a constant definition is the shared
    # source, and a constant alias is another name for that source.
    def shared_regexp_kind(node, ancestors, constants)
      return nil if interpolated?(node)

      if node[0] == :regexp_literal
        constant_definition?(node, ancestors) ? nil : :literal
      elsif regexp_constant_read?(node, ancestors, constants)
        :constant
      end
    end

    def regexp_constant_read?(node, ancestors, constants)
      node[0] == :var_ref && node[1].is_a?(Array) && node[1][0] == :@const &&
        constants.include?(node[1][1]) &&
        ancestors.none? { |a| a[0] == :string_embexpr } &&
        !constant_alias?(ancestors)
    end

    def unrouted_nodes(path, tree)
      constants = regexp_constant_names(tree)
      found = []
      each_node(tree) do |node, ancestors|
        kind = shared_regexp_kind(node, ancestors, constants)
        if kind && !routed_argument?(ancestors)
          found << "#{path.delete_prefix("#{library_root}/")}:" \
                   "#{node_line(node) || '?'} #{kind}"
        end
      end
      found
    end

    def library_root
      File.expand_path("../..", __dir__)
    end

    def library_files
      Dir.glob(File.join(library_root, "lib/**/*.rb"))
    end

    it "routes every shared Regexp the library can run in a worker" do
      unrouted = library_files.flat_map do |path|
        tree = Ripper.sexp(File.read(path))
        tree ? unrouted_nodes(path, tree) : []
      end

      expect(unrouted).to be_empty, lambda {
        "route these through Moxml::RactorLocal.regexp (#781):\n#{unrouted.join('\n')}"
      }
    end
  end
end
