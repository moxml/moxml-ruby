# frozen_string_literal: true

module Moxml
  class Builder
    RESERVED_METHOD_PATTERN = /\A(to_|as_json|marshal_|inspect|freeze|dup|clone)/

    def doc
      @document
    end

    # Nokogiri::XML::Builder.with parity: build into an existing node —
    # the DSL creates children under +node+ rather than a fresh
    # document. Returns the builder; a block runs as in #build.
    def self.with(node, &block)
      builder = new(node.context, root: node)
      builder.build(&block) if block
      builder
    end

    def initialize(context, strict: nil, fragment: false, root: nil)
      # A Document wrapper builds INTO it (#582 bug 3): the context
      # rides the wrapper, the DSL attaches to the passed document.
      # A Context mints a fresh document (the historical path). A root
      # node (Builder.with) builds into that node's document at it.
      if root
        @context = root.context
        @document = root.document
        @current = root
      elsif context.is_a?(Moxml::Context)
        @context = context
        @current = @document = context.create_document
      else
        @context = context.context
        @current = @document = context
      end
      @namespaces = {}
      # Fragment mode (#584): multi-root builds serialize as
      # concatenated markup. The markup-accumulating face flushes
      # through a single-root document parse, and the document model
      # guards one root — so fragments ride the tree path (face off)
      # inside an invisible scaffold root; to_xml serializes the
      # scaffold's children, which the scaffold never shows.
      @fragment = fragment
      @fragment_root = nil
      # Markup-accumulating face (leptris 1.9.313, #374 lever 2):
      # leaf DSL ops write markup into one String and a single
      # native crossing flushes the whole subtree at build end.
      # Tree-only ops (declaration/doctype/PI/entity/namespace)
      # flush first and run on the document; the face retires after
      # its first flush.
      if @fragment
        @fragment_root = @document.create_element("moxml-fragment")
        @document.root = @fragment_root
        @current = @fragment_root
        @face = nil
      elsif root
        @face = nil
      else
        @face = @context.config.adapter.builder_face(@document.native)
      end
      @face_stack = []
      @face_names = []
      @face_markup = +""
      @face_counts = Hash.new(0)
      @face_deferred = []
      @face_entity_markers = false
      # #371: strict mode — unknown methods raise instead of
      # silently becoming empty elements. Per-build override
      # (Context#build(strict:)), else the context's
      # config.builder_strict.
      @strict = strict.nil? ? @context.config.builder_strict : strict
      @arity = nil
      @caller_context = nil
      @building = false
      # Per-Ractor Regexp handles: the DSL resolves these on every
      # tag/text/attribute, so a per-builder memo keeps the Ractor
      # copy lookup out of the accumulation loop.
      @reserved_re = Moxml::RactorLocal.regexp(RESERVED_METHOD_PATTERN)
      @face_name_re = Moxml::RactorLocal.regexp(FACE_NAME)
      @escape_re = Moxml::RactorLocal.regexp(FACE_ESCAPE_RE)
    end

    def strict?
      @strict == true
    end

    # The tag-creation face NamespacedTags calls — the private
    # create_element_node stays private.
    def create_tag(tag_name, attrs = {}, text_content: nil, block: nil)
      create_element_node(tag_name, attrs, text_content: text_content,
                                           block: block)
    end

    # Nokogiri Builder parity (#710, #729): a build block that takes the
    # builder argument keeps the caller's self, and its arity is sticky
    # for every nested block; an argument-less block is evaluated
    # against the builder, which also delegates unknown methods to the
    # caller's context.
    def build(*args, **kwargs, &block)
      return create_dsl_element("build", args, kwargs, block) if @building

      if block
        @arity = block.arity
        @building = true
        begin
          if @arity <= 0
            @caller_context = begin
              block.binding.receiver
            rescue ArgumentError
              # A Symbol#to_proc (or other C-level Proc) has no binding.
              nil
            end
            instance_eval(&block)
          else
            @caller_context = nil
            yield(self)
          end
        ensure
          @building = false
        end
      end
      flush_face
      @document
    end

    # Nokogiri parity (#734): #doc stays the document accessor while
    # building; inside a build block #document is a tag.
    def document(*args, **kwargs, &block)
      return create_dsl_element("document", args, kwargs, block) if @building

      @document
    end

    # Nokogiri Builder parity (#711): the node currently being built.
    # The tree path reads @current; the face path flushes the
    # accumulated markup into the document and continues on the tree.
    def parent
      return @current if @face.nil? || @face_stack.empty?

      spill_face_to_tree!
      @current
    end

    # Fragment serialization (#584): every top-level node serialized
    # and concatenated — no root, no declaration. Fragment mode
    # only; document builds keep the document's own to_xml.
    #
    # The default is Nokogiri's Builder shape: empty elements stay
    # self-closing (<br/>). HTML pipelines reparse this output, and
    # an expanded </br> reads as a second <br>. Pass
    # expand_empty: true for the lane's expanded form.
    def to_xml(expand_empty: false)
      unless @fragment
        raise Moxml::AdapterError.new(
          "Builder#to_xml is the fragment-mode serialization; " \
          "serialize the built document instead (builder.document.to_xml)",
          adapter: @context.config.adapter.name,
          operation: "serialize",
        )
      end

      @fragment_root.children.map do |child|
        if expand_empty
          child.to_xml
        else
          child.to_xml(expand_empty: false, indent: 0)
        end
      end.join
    end

    # Namespace-scoped tag syntax (#371, Nokogiri's xml["p"].tag
    # parity): xml["w"].p creates <w:p>. The proxy creates through
    # the same face as plain method_missing — caller-context
    # blocks, text/attributes arguments, trailing-underscore
    # escape — and honors the strict mode.
    def [](namespace_prefix)
      raise ArgumentError, "namespace prefix required" if namespace_prefix.nil? || namespace_prefix.to_s.empty?

      NamespacedTags.new(self, namespace_prefix.to_s)
    end

    # Tag proxy bound to one namespace prefix. method_missing maps
    # tag names to prefixed element creation; explicit Builder
    # methods (text, element, ...) stay reachable by holding the
    # builder — the proxy is tags-only by design.
    class NamespacedTags
      def initialize(builder, prefix)
        @builder = builder
        @prefix = prefix
      end

      def [](nested_prefix)
        NamespacedTags.new(@builder, "#{@prefix}:#{nested_prefix}")
      end

      def method_missing(method_name, *args, &block)
        # Trailing-underscore escape, same as plain Builder tags
        # (type_ → type under the prefix).
        tag = "#{@prefix}:#{method_name.to_s.chomp('_')}"
        if @builder.strict?
          raise NoMethodError,
                "builder strict mode: unknown tag #{tag.inspect} " \
                "would have silently created an empty element (#371)"
        end

        attrs, text_content = @builder.normalize_tag_args(args)
        @builder.create_tag(tag, attrs,
                            text_content: text_content, block: block)
      end

      def respond_to_missing?(_method_name, _include_private = false)
        true
      end
    end

    # Element ops inside a face-accumulated subtree cannot touch the
    # tree yet (nothing exists until the flush): PIs ride the raw
    # hatch in exact position; namespace/entity/declaration/doctype
    # defer to the flush and re-target their element by position (an
    # element's namespace set is unordered, so deferral is exact;
    # deferred children land at their element's end).
    def face_defer(operation, args)
      @face_deferred << [operation, args, @face_stack.dup]
    end

    def declaration(*args, **kwargs, &block)
      if block || !args.empty? ||
          (kwargs.keys - %i[version encoding standalone]).any?
        return create_dsl_element("declaration", args, kwargs, block)
      end

      version = kwargs.fetch(:version, "1.0")
      encoding = kwargs.fetch(:encoding, "UTF-8")
      standalone = kwargs.fetch(:standalone, nil)
      args = [version, encoding, standalone]
      return face_defer(:declaration, args) if @face && @face_stack.any?

      flush_face
      @current.add_child(
        @document.create_declaration(version, encoding, standalone),
      )
    end

    # When called with a String name: creates an element with that tag.
    # With a Hash or no arguments: creates the <element> tag itself
    # (Nokogiri's builder has no element method).
    def element(name_or_attrs = nil, attributes = {}, &block)
      if name_or_attrs.is_a?(Hash)
        return create_element_node("element", name_or_attrs, block: block)
      end
      if name_or_attrs.nil?
        return create_element_node("element", attributes, block: block)
      end

      create_element_node(name_or_attrs, attributes, block: block)
    end

    # Nokogiri Builder parity (#712): `<<` parses a String operand as
    # markup and inserts the resulting nodes; #text stays the escaped
    # text face. A nil operand is a no-op (Nokogiri's fragment(nil)).
    def <<(content)
      return self if content.nil?

      if @face
        if @face_stack.any?
          @face_markup << content.to_s
          return self
        end

        flush_face
      end
      @current.add_child(content)
      self
    end

    def text(content)
      if @face
        return @face_markup << face_escape_text(content) if @face_stack.any?

        flush_face
      end
      @current.add_child(@document.create_text(content))
    end

    def cdata(content)
      if @face
        if @face_stack.any?
          return @face_markup << "<![CDATA[" << content.to_s << "]]>"
        end

        flush_face
      end
      @current.add_child(@document.create_cdata(content))
    end

    def comment(content)
      if @face
        if @face_stack.any?
          return @face_markup << "<!--" << face_escape_text(content) << "-->"
        end

        flush_face
      end
      @current.add_child(@document.create_comment(content))
    end

    def entity_reference(*args, **kwargs, &block)
      if block || !kwargs.empty? || args.length != 1
        return create_dsl_element("entity_reference", args, kwargs, block)
      end

      name = args.first
      # In-position through the marker face: the reference lands as
      # marker text exactly where the DSL puts it, and the flush
      # arms the document's entity-marker restoration.
      if @face && @face_stack.any?
        @face_markup << Entity.reference_marker(name)
        @face_entity_markers = true
        return
      end

      flush_face
      @current.add_child(@document.create_entity_reference(name))
    end

    def processing_instruction(*args, **kwargs, &block)
      if block || !kwargs.empty? || args.length != 2
        return create_dsl_element("processing_instruction", args, kwargs,
                                  block)
      end

      target, content = args
      if @face
        if @face_stack.empty?
          flush_face
        else
          @face_markup << "<?#{target} #{content}?>"
          return
        end
      end
      @current.add_child(
        @document.create_processing_instruction(target, content),
      )
    end

    def namespace(*args, **kwargs, &block)
      if block || !kwargs.empty? || args.length != 2
        return create_dsl_element("namespace", args, kwargs, block)
      end

      prefix, uri = args
      return face_defer(:namespace, [prefix, uri]) if @face && @face_stack.any?

      flush_face
      @current.add_namespace(prefix, uri)
      @namespaces[prefix] = uri
    end

    # Nokogiri parity (#734): the builder has no #doctype method, so
    # xml.doctype creates the <doctype> element. DOCTYPE declarations
    # use this explicitly named helper.
    def doctype_declaration(name, external_id = nil, system_id = nil)
      args = [name, external_id, system_id]
      return face_defer(:doctype, args) if @face && @face_stack.any?

      flush_face
      @current.add_child(
        @document.create_doctype(name, external_id, system_id),
      )
    end

    # Batch element creation
    # Dynamic element creation DSL.
    # xml.schema(attrs) { } creates <schema> with those attributes.
    # Uses yield so blocks preserve the caller's self context.
    # Supported call shapes: (), (String), (Hash), (String, Hash).
    def method_missing(method_name, *args, &block)
      name = method_name.name
      return super if @reserved_re.match?(name)

      unless @caller_context.nil? || !@caller_context.respond_to?(method_name)
        return @caller_context.public_send(method_name, *args, &block)
      end

      if @strict
        raise NoMethodError,
              "builder strict mode: unknown method #{method_name.inspect} " \
              "would have silently created an empty <#{method_name}> element " \
              "(#371); call a Builder method or use the explicit element face"
      end

      attrs, text_content = normalize_tag_args(args)

      # Strip trailing underscore to allow reserved Ruby method names as tags
      # (e.g., type_, class_, id_ become <type>, <class>, <id>)
      tag_name = name.end_with?("_") ? name.chop : name

      create_element_node(tag_name, attrs, text_content: text_content,
                                           block: block)
    end

    # Nokogiri's create_element argument normalization (#718): Hash
    # arguments are attributes, every other argument is content — the
    # last content argument wins, nil is skipped, non-Strings are
    # stringified.
    def normalize_tag_args(args)
      case args.length
      when 0
        [EMPTY_TAG_ATTRS, nil]
      when 1
        arg = args[0]
        if arg.is_a?(Hash)
          [arg, nil]
        elsif arg.nil?
          [EMPTY_TAG_ATTRS, nil]
        else
          [EMPTY_TAG_ATTRS, arg.to_s]
        end
      else
        attrs = nil
        content = nil
        args.each do |arg|
          if arg.is_a?(Hash)
            attrs = attrs ? attrs.merge(arg) : arg
          elsif !arg.nil?
            content = arg.to_s
          end
        end
        [attrs || EMPTY_TAG_ATTRS, content]
      end
    end

    def respond_to_missing?(method_name, _include_private = false)
      return super if @reserved_re.match?(method_name.name)

      true
    end

    FACE_NAME = /\A[a-zA-Z_][\w.-]*\z/
    FACE_ESCAPE = { "&" => "&amp;", "<" => "&lt;", ">" => "&gt;",
                    '"' => "&quot;" }.freeze
    FACE_ESCAPE_RE = /[&<>"]/
    EMPTY_TAG_ATTRS = {}.freeze

    private

    # Markup-accumulating face (#374 lever 2): the DSL accumulates
    # markup in @face_markup and the adapter's builder face performs
    # the single native flush (parse + attach). The face path keeps
    # no tree nodes, so #parent spills the accumulated markup into
    # the document and continues on the tree (#711).
    def face_text(content)
      @face_markup << face_escape_text(content)
    end

    def face_escape_text(value)
      text = value.to_s
      @escape_re.match?(text) ? text.gsub(@escape_re, FACE_ESCAPE) : text
    end

    # One element into the face markup; the face opens/closes around
    # the block itself, so nesting is free. Prefixed names (p:tag)
    # fall outside the face's name shape and ride the raw hatch with
    # manual escaping. Returns no wrapper: nothing exists until the
    # flush.
    def face_element(tag_name, attrs, text_content, block)
      unless @face_name_re.match?(tag_name)
        return face_raw_element(tag_name, attrs, text_content, block)
      end

      # One pass straight into the markup buffer: no per-element
      # attribute hash copy and no temporary open-tag String. Attr
      # escaping skips the gsub copy when the value has no escapable
      # character (the common case).
      markup = @face_markup
      markup << "<" << tag_name
      attrs.each do |key, value|
        k = key.is_a?(String) ? key : key.to_s
        if k == "xmlns" || k.start_with?("xmlns:")
          @namespaces[k.delete_prefix("xmlns:")] = value.to_s
        end
        markup << " " << k << '="' << face_escape_text(value) << '"'
      end
      push_face_element(tag_name) do
        if block || text_content
          @face_markup << ">"
          face_text(text_content) if text_content
          run_builder_block(block) if block
          @face_markup << "</" << tag_name << ">" if @face
        else
          @face_markup << "></" << tag_name << ">"
        end
      end
    end

    def face_raw_element(tag_name, attrs, text_content, block)
      markup = @face_markup
      markup << "<" << tag_name
      attrs.each do |key, value|
        k = key.is_a?(String) ? key : key.to_s
        if k == "xmlns" || k.start_with?("xmlns:")
          @namespaces[k.delete_prefix("xmlns:")] = value.to_s
        end
        markup << " " << k << '="' << face_escape(value) << '"'
      end
      push_face_element(tag_name) do
        if block || text_content
          @face_markup << ">"
          face_text(text_content) if text_content
          run_builder_block(block) if block
          @face_markup << "</" << tag_name << ">" if @face
        else
          @face_markup << "/>"
        end
      end
    end

    def push_face_element(tag_name)
      ordinal = @face_counts[@face_stack.length]
      @face_counts[@face_stack.length] = ordinal + 1
      @face_stack << ordinal
      @face_names << tag_name
      yield
    ensure
      @face_stack.pop
      @face_names.pop
      @face_counts.delete(@face_stack.length + 1)
      @current = face_path_node(@face_stack) unless @face
    end

    # Nokogiri's sticky block arity: the top-level build block's arity
    # decides instance_eval vs yield for every nested block (#729). A
    # direct builder used without #build sets it from the first block,
    # matching Nokogiri's Builder#insert, and arms the caller context from
    # that block the way #build does (Nokogiri's Builder#initialize), so
    # the delegation also covers the direct-builder path (#813).
    def run_builder_block(block)
      @arity ||= block.arity
      if @arity <= 0
        @caller_context ||= begin
          block.binding.receiver
        rescue ArgumentError
          # A Symbol#to_proc (or other C-level Proc) has no binding.
          nil
        end
        instance_eval(&block)
      else
        block.call(self)
      end
    end

    # A helper-named call with Nokogiri's tag call shape creates the
    # element of that name (#734).
    def create_dsl_element(tag_name, args, kwargs, block)
      normalized = kwargs.empty? ? args : args + [kwargs]
      attrs, text_content = normalize_tag_args(normalized)
      create_element_node(tag_name, attrs,
                          text_content: text_content,
                          block: block)
    end

    def face_escape(value)
      text = value.to_s
      @escape_re.match?(text) ? text.gsub(@escape_re, FACE_ESCAPE) : text
    end

    def flush_face
      return unless @face

      face = @face
      @face = nil
      face.raw(@face_markup) unless @face_markup.empty?
      face.flush
      @face_markup = +""
      finish_face_flush
    end

    # Spill the face into the tree (#711): close the open markup,
    # flush it into the document, and continue with @current on the
    # element that was being built.
    def spill_face_to_tree!
      face = @face
      @face = nil
      closing = @face_names.reverse.map { |name| "</#{name}>" }.join
      face.raw(@face_markup + closing)
      face.flush
      @face_markup = +""
      finish_face_flush
      @current = face_path_node(@face_stack)
    end

    def finish_face_flush
      if @face_entity_markers
        @context.config.adapter.mark_entity_markers(@document.native)
      end
      apply_face_deferred
    end

    def face_path_node(stack)
      return @document if stack.empty?

      node = @document.root
      stack[1..].each { |ordinal| node = node.elements.to_a[ordinal] }
      node
    end

    # Deferred tree-ops re-target their element by position: the
    # stack records each element's ordinal among its parent's
    # elements, and the flushed tree preserves markup order.
    def apply_face_deferred
      @face_deferred.each do |op, args, stack|
        target = @document.root
        stack[1..].each do |ordinal|
          target = target.elements.to_a[ordinal]
        end
        case op
        when :namespace
          target.add_namespace(*args)
          @namespaces[args[0]] = args[1]
        when :declaration
          target.add_child(@document.create_declaration(*args))
        when :doctype
          target.add_child(@document.create_doctype(*args))
        end
      end
      @face_deferred = []
    end

    # Single method for all element creation.
    def create_element_node(tag_name, attrs = {}, text_content: nil,
block: nil)
      if @face
        face_element(tag_name, attrs, text_content, block)
        return nil
      end

      el = @document.create_element(tag_name)

      attrs.each do |key, value|
        if key.to_s == "xmlns"
          el.add_namespace(nil, value.to_s)
        elsif key.to_s.start_with?("xmlns:")
          prefix = key.to_s.sub("xmlns:", "")
          el.add_namespace(prefix, value.to_s)
        else
          el[key] = value
        end
      end

      @current.add_child(el)

      el.add_child(@document.create_text(text_content)) if text_content

      if block
        previous = @current
        @current = el
        begin
          run_builder_block(block)
        ensure
          @current = previous
        end
      end

      el
    end
  end
end
