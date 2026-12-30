# frozen_string_literal: true

module Moxml
  module Document
    include Node

    attr_accessor :has_xml_declaration

    def initialize(native, context, adapter = nil, node_type = nil)
      super
      self.adapter.register_document_state(native, context)
      @has_xml_declaration = false
      @base_uri = nil
      @retained_documents = nil
      @source = nil
    end

    # The URI the document was parsed with (model §Parsing): nil when
    # none. Assigning records the facade's answer and hands it to
    # engines that carry the document URI natively — leptris evaluates
    # base-uri() (xml:base-aware) and document-uri() against it;
    # nokogiri takes a URL at parse time only.
    def base_uri
      @base_uri
    end

    def base_uri=(uri)
      @base_uri = uri&.to_s
      adapter.set_document_base_uri(native, @base_uri) if @base_uri
    end

    # Nokogiri-compatible: Document#url is the document URI.
    def url
      base_uri
    end

    # leptris#1866: cross-document adoption lifetime anchor. An
    # adopted subtree is deep-copied by the native engine, but
    # adapter-level wrapper caches can retain references into the
    # SOURCE document's scratch arena (standoc svg cleanup: a
    # per-replacement scratch doc was collected and the host's
    # serializer then segfaulted / emitted empty attribute names).
    # Retaining the source Moxml document keeps every layer of the
    # scratch alive for as long as the target lives; the cost is
    # bounded by the number of cross-document adoptions.
    def retain_document!(other)
      return if other.nil? || other.equal?(self)

      (@retained_documents ||= []) << other
      other
    end

    def document
      self
    end

    # Nokogiri parity: a document node has no attributes; reads answer
    # nil and writes are ignored rather than raising on the wrapper.
    def [](_name)
      nil
    end

    def []=(_name, _value)
      nil
    end

    def root=(element)
      owner = element.is_a?(Node) && element.document
      # Only a genuinely ATTACHED foreign element adopts: the document
      # face answers arbitrary Document wrappers for FLOATING elements
      # (leptris: a stale mint-time document), and
      # adopting a floating element splices its (empty) copy as root —
      # the caller keeps appending to the detached original and the
      # tree serializes empty (lutaml's builder lost every
      # child this way). Attached means parented, or another
      # document's current root.
      attached = !element.parent.nil? ||
        (owner.is_a?(Document) && owner.root.equal?(element))
      if owner.is_a?(Document) && attached &&
          !owner.equal?(self) && element.context.equal?(context)
        installed = adapter.adopt_root(native, element.native)
        if installed
          # The engine deep-copies the foreign subtree into this
          # document's pool (leptris >= 1.9.292, engine #1495) and the
          # binding memoizes the INSTALLED handle — a fresh pointer.
          # Re-point the source wrapper so later writes reach the live
          # tree, and recompute its scope-derived memos.
          unless installed.equal?(element.native)
            element.refresh_native!(Moxml::Node.wrap(installed, context).native)
            element.invalidate_namespace_cache!
          end
          context.bump_children_generation
          invalidate_children_cache!
          return
        end
        # libleptris refuses a root owned by another document (the
        # engine's set_root ownership check), while Nokogiri adopts.
        # Cross-document CHILD attaches are supported, so build the
        # root here, mirror its declarations and attributes, and
        # splice the foreign subtree child-by-child — each attach
        # rides adapter add_child, which pins the owner document
        # against GC (issue #304).
        new_root = create_element(element.name)
        element.attribute_pairs.each { |k, v| new_root[k] = v }
        element.declared_namespaces.each do |prefix, uri|
          new_root.add_namespace(prefix, uri)
        end
        adapter.set_root(native, new_root.native)
        new_root.parent_node = self
        element.children.to_a.each { |child| new_root.add_child(child) }
        # The source wrapper follows the installed root (#845): a write
        # through it must reach this document's tree. This lane copies
        # the root (no adopt_root face); re-point the wrapper and drop
        # its scope-derived memos.
        element.refresh_native!(new_root.native)
        element.invalidate_namespace_cache!
        context.bump_children_generation
        invalidate_children_cache!
        return
      end
      adapter.set_root(native, element.native)
      element.parent_node = self
      # The root install retires structural memos (parent/siblings)
      # exactly like every other attach — the clock is their
      # invalidator and this path was the one attach that skipped it.
      context.bump_children_generation
      invalidate_children_cache!
    end

    def root
      root_element = adapter.root(native)
      root_element ? Moxml::Node.wrap(root_element, context) : nil
    end

    # Documents are container nodes: #text concatenates descendant
    # text, Nokogiri's Document#text contract (issue #400) — the base
    # Node#text answered "" and silently emptied consumers'
    # content-preservation checks.
    def text
      val = adapter.text_content(native)
      entity_bearing? ? adapter.restore_entities(val, entity_marker_key) : val
    end

    # Materialize the root subtree — see Moxml::Materializer.
    def materialize(&block)
      return to_enum(:materialize) unless block

      root&.materialize(&block)
    end

    # Zero-allocation streaming form over the root subtree (issue
    # #143) — see Moxml::Materializer.
    def materialize_fields(&block)
      raise ArgumentError, "materialize_fields requires a block" unless block

      root&.materialize_fields(&block)
    end

    # Deterministically release the adapter's native memory for this
    # document (issue #134) — batch workloads parsing thousands of
    # documents otherwise hold C trees until GC finalizers run.
    # GC-managed engines no-op. Further access raises the engine's
    # use-after-free error; ordinary garbage-collected documents keep
    # working via the finalizer either way.
    def free
      adapter.free_document(native)
      nil
    end

    # Parse diagnostics from the engine's recover path (issue #147):
    # [] when the parse was clean, otherwise the recorded error
    # messages. A non-strict leptris parse that came back empty
    # reports the fatal error that emptied it; Nokogiri reports its
    # recover-mode syntax errors; engines without an error channel
    # answer [].
    # Recover-class diagnostics the engine recorded during this
    # document's parse (issue #271): duplicate-attribute
    # recoveries and siblings, as [{ kind:, message: }] in record
    # order. Read while the document is alive — the engine owns
    # the list. [] when the parse was clean or the adapter has no
    # diagnostic surface.
    def parse_diagnostics
      adapter.parse_diagnostics(native)
    end

    def parse_errors
      adapter.parse_errors(native)
    end

    # HTML serialization (issue #354): documents parsed through
    # parse_html — and XML documents alike — serialize through the
    # adapter's HTML method: void elements slash-less, raw text
    # (script/style) verbatim, no XML declaration.
    #
    # indent: N (spaces per level) and indent_text: unit (e.g. "\t")
    # thread the pretty-print knobs on adapters that carry them
    # (leptris >= the #354 ride; nokogiri passes them to the
    # engine). Adapters without the knob raise Moxml::AdapterError.
    def to_html(options = {})
      return to_xhtml(options) if options[:xhtml]

      result = adapter.serialize_html(native, options)
      apply_line_ending(result,
                        options.fetch(:line_ending, Config::LINE_ENDING_LF))
      result
    end

    # XHTML-shaped serialization (issue #390): void elements
    # self-closed (<br/>), non-void elements paired, raw text
    # escaped (the XML method's §16.2-compatible escaping), no
    # declaration unless asked. Composes with the indent knobs.
    # Also selected by to_html(xhtml: true).
    #
    # Byte reference: Nokogiri's FORMAT | AS_XHTML | NO_DECLARATION
    # save flag; canon pins engine-vs-Nokogiri parity on its display
    # corpus before flipping its lane.
    def to_xhtml(options = {})
      result = adapter.serialize_xhtml(native, options)
      apply_line_ending(result,
                        options.fetch(:line_ending, Config::LINE_ENDING_LF))
      result
    end

    def create_element(name)
      # The mint path dereferenced `adapter` three times and re-probed
      # `mints_primed?` twice per element; the probe reads a class
      # constant, so its verdict is fixed for the context's lifetime —
      # deref once into a local and memoize the probe (the accessor's
      # context hop ran on every mint otherwise).
      a = @adapter || (@adapter = context.config.adapter)
      primed = @mints_primed
      primed = (@mints_primed = a.mints_primed?) if primed.nil?
      minted = if primed
                 a.create_primed_element(name, owner_doc: native,
                                               context: context, adapter: a)
               else
                 a.create_element(name, owner_doc: native)
               end
      # leptris-ruby#508 mints registered klasses at create: the node
      # IS a contract-carrying identity (@native is self) — prime it
      # in place instead of shelling a second wrapper (a raw mint
      # reaching ==/adapter dies on the nil @context).
      return minted if primed && minted.is_a?(Moxml::Node)
      return minted.prime_contract(minted, context, a) if minted.is_a?(Moxml::Node)

      Wrappers::Element.new(minted, context)
    end

    def create_text(content)
      minted = adapter.create_text(content, owner_doc: native)
      return minted.prime_contract(minted, context, adapter) if minted.is_a?(Moxml::Node)

      Wrappers::Text.new(minted, context)
    end

    alias_method :create_text_node, :create_text

    def create_cdata(content)
      Wrappers::Cdata.new(adapter.create_cdata(content, owner_doc: native), context)
    end

    def create_comment(content)
      Wrappers::Comment.new(adapter.create_comment(content, owner_doc: native), context)
    end

    def create_doctype(name, external_id, system_id)
      Wrappers::Doctype.new(
        adapter.create_doctype(name, external_id, system_id),
        context,
      )
    end

    def create_processing_instruction(target, content)
      Wrappers::ProcessingInstruction.new(
        adapter.create_processing_instruction(target, content),
        context,
      )
    end

    def create_declaration(version = "1.0", encoding = "UTF-8",
                           standalone = nil)
      decl = adapter.create_declaration(version, encoding, standalone)
      Wrappers::Declaration.new(decl, context)
    end

    def create_entity_reference(name)
      minted = adapter.create_entity_reference(name, native)
      adapter.mark_entity_markers(native)
      Wrappers::EntityReference.new(minted, context)
    end

    # Nokogiri-compatible: Document#name returns "document"
    def name
      "document"
    end

    # Nokogiri-compatible: renaming a document node is a no-op
    def name=(_value); end

    # Process XInclude 1.0 in this document (opt-in; see
    # Moxml::XInclude). Returns self.
    def xinclude(resolver: nil, base_uri: nil, no_network: true)
      Moxml::XInclude.process(self, resolver: resolver, base_uri: base_uri,
                                    no_network: no_network)
    end

    def add_child(node)
      node = prepare_node(node)

      if node.is_a?(Declaration)
        # A proper XML document carries at most one declaration
        # (issue #23).
        if @has_xml_declaration || adapter.has_declaration?(native, self)
          raise Moxml::ValidationError, "Document already has an XML declaration"
        end

        @has_xml_declaration = true
        adapter.add_child(native, node.native)
      elsif root && !node.is_a?(ProcessingInstruction) && !node.is_a?(Comment) && !node.is_a?(Doctype)
        raise Error, "Document already has a root element"
      else
        adapter.add_child(native, node.native)
        # Refresh native for adapters where identity changes (e.g., LibXML doc.root=).
        # Native equality via the adapter, not wrapper !=: re-mints can
        # arrive without context primed (1.9.373 actual_native), and
        # wrapper == dispatches through the adapter (issue #409-class).
        refreshed = adapter.actual_native(node.native, native)
        node.refresh_native!(refreshed) if refreshed &&
          !adapter.same_node?(refreshed, node.native)
      end
      node.parent_node = self
      # Same invalidation contract as every attach: the clock retires
      # the structural memos tree-wide (this document-level attach was
      # the one that skipped it).
      context.bump_children_generation
      invalidate_children_cache!
      self
    end

    # Relative name-test paths on the document resolve laxly, as
    # descendant-or-self anchored at the root — Nokogiri's own
    # Document#at/#search semantics (moxml#393; its #xpath/#at_xpath are
    # strict document-context, where the only element child is the root,
    # and the adapters disagree there anyway: leptris's engine returns []
    # for every relative path — leptris-ruby#502 — while Nokogiri's
    # #at/#xpath disagree with each other). Every strict match survives
    # the lax rewrite (the only strict-matchable first step is the root
    # itself), so this is purely additive. Non-name-test expressions
    # (axes, node types, ".", "..") keep document context.
    RELATIVE_NAME_TEST = /\A\s*(\*|[A-Za-z_][\w.-]*)(\s*\[|\s*\||\z|\/)/

    def xpath(expression, namespaces = nil)
      expression = lax_document_path(expression) if relative_name_test?(expression)

      result = adapter.xpath(native, expression, namespaces,
                             context: context)

      # Handle different result types:
      # - Scalar values (from functions): return directly
      # - NodeSet: already wrapped, return directly
      # - Array / LazyNodeSet: wrap in NodeSet (adapter results are
      #   document-ordered; the predicate-path guarantee rests on leptris
      #   >= 1.10.22 — engine fix e40826ac, leptris#2512; moxml#866, #856)
      case result
      when NodeSet, Numeric, String, TrueClass, FalseClass, NilClass
        result
      when Array, LazyNodeSet
        NodeSet.new(result, context, ordered: true)
      else
        # For other types, try to wrap in NodeSet
        NodeSet.new(result, context)
      end
    end

    # The first node of a node-set; scalar results (count(), string(),
    # boolean()) pass through unwrapped and uniform across adapters.
    # Adapters whose at_xpath lane falls back to the reference engine
    # when the native answer is empty (leptris, whose node-set index
    # is stale after sibling insertion) use it.
    def at_xpath(expression, namespaces = nil)
      if adapter.native_at_xpath?
        expression = lax_document_path(expression) if relative_name_test?(expression)
        result = adapter.at_xpath(native, expression, namespaces,
                                  context: context)
        return result if scalar_result?(result)

        return Moxml::Node.wrap(result, context)
      end
      result = xpath(expression, namespaces)
      result.is_a?(NodeSet) ? result.first : result
    end

    def scalar_result?(result)
      result.is_a?(Numeric) || result.is_a?(String) ||
        result == true || result == false || result.nil?
    end

    # Quick element creation and addition
    def add_element(name, attributes = {}, &block)
      elem = create_element(name)
      attributes.each { |k, v| elem[k] = v }
      add_child(elem)
      block&.call(elem)
      elem
    end

    # Convenience find methods
    def find(xpath)
      at_xpath(xpath)
    end

    def find_all(xpath)
      xpath(xpath).to_a
    end

    # The source text the document was parsed from (nil for constructed
    # documents). DTD validation uses it for source-position reporting and
    # character-reference provenance.
    attr_reader :source

    def source=(text)
      @source = text.is_a?(String) ? text : nil
    end

    # DTD validation findings (issue #917): an array of
    # Moxml::DTD::ValidationError; empty when the document is valid
    # against its DOCTYPE's internal and external subsets. A document with
    # no DTD is invalid ("no DTD found"), matching `xmllint --valid`.
    #
    # Options: base_uri: overrides the document base URI used to resolve
    # the external subset; resolver: a callable resolving external
    # resources; materialize_defaults: true (alias apply_defaults: true)
    # materializes declared attribute defaults onto the tree first.
    def dtd_errors(**options)
      Moxml::DTD.validate(self, **options)
    end

    # True when the document is valid against its DTD.
    def dtd_valid?(**options)
      dtd_errors(**options).empty?
    end

    # Raise Moxml::DTD::ValidationError when the document is not DTD-valid;
    # returns self when valid.
    def validate_dtd!(**options)
      errors = dtd_errors(**options)
      return self if errors.empty?

      raise Moxml::DTD::ValidationError.new(findings: errors)
    end

    # Naming-parity entry point: validate(:dtd) returns the findings array
    # (like XSD::Schema#validate); other targets raise ArgumentError.
    def validate(target = nil, **options)
      case target
      when :dtd
        dtd_errors(**options)
      when nil
        raise ArgumentError, "validate requires a target, e.g. validate(:dtd)"
      else
        raise ArgumentError, "unsupported validation target: #{target.inspect}"
      end
    end

    # Materialize declared default (and #FIXED) attribute values onto the
    # DOM elements that omit them; returns self.
    def apply_dtd_defaults!(**options)
      Moxml::DTD.apply_defaults(self, **options)
      self
    end

    private

    def relative_name_test?(expression)
      expression.match?(Moxml::RactorLocal.regexp(RELATIVE_NAME_TEST))
    end

    # Anchor every top-level union branch at the document root
    # ("//"= descendant-or-self): "a/b | c" -> "//a/b | //c" — one
    # adapter call, engine document order preserved, and the
    # attribute-terminal idiom (pinned below) stays intact, which the
    # ".//" form does not (libxml2 rejects .//r/a/@id).
    def lax_document_path(expression)
      split_top_level_unions(expression)
        .map { |branch| "//#{branch.strip}" }
        .join(" | ")
    end

    def split_top_level_unions(expression)
      branches = [+""]
      depth = 0
      quote = nil
      expression.each_char do |ch|
        if quote
          quote = nil if ch == quote
        elsif ["'", '"'].include?(ch)
          quote = ch
        elsif ["(", "["].include?(ch)
          depth += 1
        elsif [")", "]"].include?(ch)
          depth -= 1
        elsif ch == "|" && depth.zero?
          branches << +""
          next
        end
        branches.last << ch
      end
      branches
    end
  end
end
