# frozen_string_literal: true

module Moxml
  class Context
    # Runtimes without ObjectSpace::WeakMap take the strong Hash
    # registry (with its wholesale-clear valve).
    # MRI 3.3's ObjectSpace::WeakMap has a mark-time hazard: a
    # dangling VALUE in the weak table is dereferenced during
    # incremental-GC marking (SIGSEGV in wmap_mark_weak_table_i —
    # lutaml/moxml#303, reproduced with the leptris adapter on the
    # xmi suite; 100% crash rate 1.9.261-1.9.282, clean with these
    # registries strong). Ruby 3.4 rewrote WeakMap and is safe.
    # MRI < 3.4 takes the strong identity-Hash fallback (with the
    # 65,536 valve in register_wrapper).
    # The 4.0 line rode the same fallback from 5f52d1ab (ruby#489 /
    # #487 class: "4.0's GC rework drops the weak wrapper entries
    # mid-hydration"). That commit also recorded that the fallback did
    # NOT stop the crash it was aimed at: the orphaning was in the
    # adapter's document-hold chain, which has since been closed —
    # leptris >= 1.9.163.5 exposes the owning document on the native
    # itself (NATIVE_MUTATIONS_COHERENT / NN_DOCUMENT), so a native in
    # use keeps its C document alive and no wrapper registry is
    # load-bearing for it. What the fallback DID do is pin every
    # document a reused context ever parsed (#822: ~30 KB per 1.2 KB
    # document, unbounded below the valve), so 4.0.x is back on the
    # weak registry.
    # Validated on 4.0.7: WeakMap keeps its 3.4 identity semantics and
    # API (delete/size/each/key?), entries die with the native, and
    # 10,000 pairs cycled through GC, GC.stress and GC.compact neither
    # crash nor drop a live entry. Validated on 4.1.0 (2027-01-02): the
    # same contract holds (live entries survive GC.compact/stress and
    # dropped wrappers are collected, so a reused context no longer
    # pins every document it parsed — 30 dropped 300-node documents:
    # 45,030 wrappers / 51.5 MB RSS strong vs 0 wrappers / 43.0 MB weak).
    # Ruby >= 4.1 therefore uses the weak registry too; the version gate
    # is only the pre-3.4 MRI WeakMap hazard.
    RUBY_VERSION_SEGMENTS = RUBY_VERSION.split(".").map(&:to_i).freeze
    WEAK_WRAPPERS = !defined?(ObjectSpace::WeakMap).nil? &&
      !(RUBY_ENGINE == "ruby" &&
        (RUBY_VERSION_SEGMENTS <=> [3, 4]).negative?)
    attr_reader :config

    def initialize(adapter = nil, parent: nil)
      Adapter.warn_deprecated!(adapter) if adapter && !adapter.is_a?(Config)
      # A Config instance is accepted as-is (moxml#523): the probe
      # builds a fully-specified Config so selection is never
      # re-entered through Config.default.
      @config = adapter.is_a?(Config) ? adapter : Config.new(adapter)
      # The context a document-scoped one was derived from (#for_document):
      # its entity registry is answered instead of a fresh build.
      @parent = parent
      # Bumped on any namespace-scope mutation; Element scope caches
      # compare against it so every wrapper sees changes without
      # needing wrapper identity.
      @namespace_scope_generation = 0
      # Native → wrapper identity map: repeated traversals hand back
      # the same wrapper instead of allocating a fresh one per
      # access. Keyed by object identity; re-keyed by
      # Node#refresh_native! when an adapter swaps a native.
      # WeakMap where safe: entries die with their native —
      # parse-and-drop workloads release wrappers, natives, and (via
      # the binding's finalizer) the C subtrees, instead of pinning
      # up to the old 65,536 wholesale-clear valve which also
      # destroyed identity for live wrappers when it fired. On the
      # strong engines each entry pins its native and the native's
      # whole document for this context's lifetime: a long-lived
      # context scopes (#for_document) or releases (#release) — #648.
      # Workers keep the strong registry: WeakMap semantics under
      # concurrent Ractors are unvalidated (the Ruby 3.4 battery
      # crashes there), and a worker context lives with one document.
      weak_wrappers =
        WEAK_WRAPPERS && !(RactorLocal.available? && !RactorLocal.main?)
      @wrappers = if weak_wrappers
                    ObjectSpace::WeakMap.new
                  else
                    {}.compare_by_identity
                  end
      # Static per context (the registry flavor never changes).
      @wrappers_strong = !weak_wrappers
      # Resolved on first registration — the adapter-resolution
      # chain ran per mint and the decision never changes for a
      # context's adapter (re-configuring an adapter mid-context is
      # unsupported: minted wrappers already carry the old one).
      @register_wrappers = nil
    end

    def wrapper_for(native)
      @wrappers[native]
    end

    def register_wrapper(native, wrapper)
      # Adapter opt-in, resolved once (see initialize): adapters
      # whose natives are recreated per access (libxml mints fresh
      # Ruby objects for the same C node) opt out so the map does
      # not accumulate dead entries; the default is opt-in.
      if @register_wrappers.nil?
        @register_wrappers =
          @config&.adapter&.wrappers_recyclable? != false
      end
      return unless @register_wrappers

      # The strong fallback needs the wholesale-clear valve;
      # the WeakMap registry is self-cleaning.
      @wrappers.clear if @wrappers_strong && @wrappers.size >= 65_536
      @wrappers[native] = wrapper
    end

    # WeakMap has no delete — a nil value tombstones the entry (reads
    # as a miss) and dies with the native like any other.
    def unregister_wrapper(native)
      if @wrappers_strong
        @wrappers.delete(native)
      else
        @wrappers[native] = nil
      end
    end

    # Lets the registry go (#648): the context forgets every wrapper
    # it tracked. On the strong engines each entry pinned its native
    # and, through it, the native's whole document; after a release
    # the tree is collected once no wrapper references it. Wrappers
    # already handed out stay valid — each carries its native and
    # this context — and the context keeps minting as before. What a
    # release gives up is identity: a native wrapped again afterwards
    # may be a distinct wrapper, which the model never ruled out
    # (§Object model, Identity). Release between documents, or once a
    # consumer is done with the trees it bridged through this context.
    def release
      # WeakMap has no clear; a fresh table leaves the old entries to
      # die with their natives as usual.
      @wrappers = @wrappers_strong ? @wrappers.clear : ObjectSpace::WeakMap.new
      self
    end

    # A context for ONE document (#648): this context's configuration
    # — adapter, entity registry — under a wrapper registry of its
    # own. Hold it with the document it serves and nothing else: the
    # registry, its wrappers and (through the binding's finalizer)
    # the native tree are then collected together when the document
    # is dropped, where a long-lived context would have pinned them
    # for the process on the strong engines. Costs no configuration:
    # the parent's is shared, not rebuilt.
    def for_document
      self.class.new(config, parent: self)
    end

    # Children-memo generation: bumped by every tree mutation so
    # per-wrapper children memos can self-invalidate even when the
    # same logical node is reachable through multiple wrapper
    # representations (native vs binding duality).
    def children_generation
      @children_generation ||= 0
    end

    # Per-context compiled XPath cache (expression -> native compiled
    # handle + gate verdicts, plus the last namespace-set pointer).
    # Lazily created and owned by this context, so no state is shared
    # across contexts or Ractors and entries die with the context.
    def xpath_cache
      @xpath_cache ||= Moxml::XPath::ContextCache.new
    end

    def bump_children_generation
      # Shared counter — node wrappers' children memos key on it.
      @children_generation = (@children_generation || 0) + 1
    end

    # native => [rank, position] for every node of the document in
    # document order (Moxml::XPath::Ordering). Keyed on the children
    # generation: the index is one whole-document traverse, and a
    # consumer that queries each of thousands of subtrees (metanorma's
    # math cleanup over a formula-heavy standard) used to pay it per
    # query — two thousand traverses of a hundred thousand nodes, half
    # of the compile in GC alone. Between two mutations every wide
    # result now shares the one index.
    def document_position_index(document)
      if @position_index.nil? || @position_index_generation != children_generation
        index = {}.compare_by_identity
        position = 0
        document.traverse do |node|
          index[node.native] = [Moxml::XPath::Ordering::INDEXED_ELEMENT_RANK, position]
          position += 1
        end
        @position_index = index
        @position_index_generation = children_generation
        @position_index_rebuilds = (@position_index_rebuilds || 0) + 1
      end
      @position_index
    end

    # Number of whole-document position-index rebuilds performed by this
    # context (moxml-ruby#970 instrumentation for regression specs).
    def position_index_rebuilds
      @position_index_rebuilds || 0
    end

    # Lazy invalidation: when an index already exists but the tree has
    # changed, a selective result (small relative to the indexed tree)
    # takes the ancestry walk instead of rebuilding the whole-document
    # index. Wide results still rebuild once and reuse the index.
    POSITION_INDEX_LAZY_RATIO = 8

    def stale_position_index_selective?(result_size)
      !@position_index.nil? &&
        @position_index_generation != children_generation &&
        result_size * POSITION_INDEX_LAZY_RATIO < @position_index.size
    end

    # The position index only while it is current for this tree state:
    # a small result sorts through it when it is already there, and
    # takes the ancestry walk rather than a whole-document traverse
    # when it is not (Ordering#document_order).
    def fresh_position_index
      return nil unless @position_index &&
        @position_index_generation == children_generation

      @position_index
    end

    def namespace_scope_generation
      @namespace_scope_generation
    end

    def bump_namespace_scope_generation
      @namespace_scope_generation += 1
    end

    # Namespace scopes only need the per-mutation generation bump
    # while namespaces can exist. A builder-only document (no parse,
    # no xmlns write) never has one, and the bump sat on the attach
    # hot path (deletion experiment: build row 2.128x -> 1.923x).
    # Every namespace introduction route marks the context active
    # first — parse faces and the xmlns attribute-write face — so
    # the sticky flag never misses an introduction.
    def namespace_scopes_active?
      @namespace_scopes_active = false if @namespace_scopes_active.nil?
      @namespace_scopes_active
    end

    def mark_namespaces_active!
      @namespace_scopes_active = true
    end

    def entity_registry
      @entity_registry ||= @parent ? @parent.entity_registry : build_entity_registry
    end

    def create_document(native_doc = nil)
      Wrappers::Document.new(config.adapter.create_document(native_doc), self)
    end

    # Parse XML. `base_uri:` records the document's base URI (model
    # §Parsing): a File input defaults to its path, an explicit
    # `base_uri: nil` means none. Document#base_uri answers it on
    # every adapter; engines that carry the URI evaluate base-uri()
    # and document-uri() against it.
    def parse(xml, options = {})
      xml_string = if xml.is_a?(String)
                     xml
                   else
                     xml.read.tap do
                       xml.rewind if xml.is_a?(IO) || xml.is_a?(StringIO)
                     end
                   end
      # Allocation-free declaration sniff: String#strip would copy the
      # whole buffer just to test its prefix.
      # Invalid byte sequences would raise from the regex before any
      # adapter sees them; the adapters' named parse errors own
      # malformed input (taxonomy differential, malformed class).
      has_declaration = xml_string.valid_encoding? &&
        xml_string.match?(Moxml::RactorLocal.regexp(/\A[ \t\r\n\f\v\0]*<\?xml/))

      base_uri = if options.key?(:base_uri)
                   options[:base_uri]
                 elsif xml.is_a?(File)
                   xml.path
                 end

      # The untrusted-document profile is opt-in: only a parse carrying
      # one of the policy options is guarded (see ParsePolicy). The
      # guard runs on the raw input before any adapter sees a byte, so
      # every adapter answers the same policy decision.
      policy = ParsePolicy.from_options(options)
      policy&.enforce!(xml_string)

      # XML Catalogs (moxml#918): an explicit catalog resolver drives
      # external DTD/entity resolution before the adapter sees the
      # document. Under the untrusted profile catalogs are off and the
      # resolver is never consulted. Adapters with the moxml-rs
      # ParseConfig face (the native engine) receive catalog:,
      # resolve_external:, xinclude: and untrusted_profile: directly
      # and run the engine preprocessor/XInclude pass themselves.
      catalog_option = options[:catalog]
      xinclude_requested = options[:xinclude] ? true : false
      resolve_external = if options.key?(:resolve_external)
                           options[:resolve_external] ? true : false
                         else
                           !catalog_option.nil?
                         end
      engine_parse = config.adapter.respond_to?(:parse_config_supported?) &&
        config.adapter.parse_config_supported?
      catalog_resolver = nil
      if !engine_parse
        catalog_resolver = policy ? nil : Catalog.resolve(catalog_option)
        if !policy && resolve_external
          resolver = catalog_resolver ||
            Catalog::Resolver.new(catalogs: [], no_network: true,
                                  allow_local_files: true, env: false)
          xml_string = Catalog::Preprocessor.new(resolver)
            .process(xml_string, base_uri: base_uri)
        end
      end

      # Parse with adapter, passing self (context) so adapter can use our config
      parsed_options = default_options.merge(options)
      if policy
        ParsePolicy::OPTION_KEYS.each { |key| parsed_options.delete(key) }
        # The profile parses strictly, never recovers, and never
        # materializes DTD ATTLIST defaults.
        parsed_options[:strict] = true
        parsed_options[:recover] = false
        parsed_options[:dtdattr] = false
        if engine_parse
          parsed_options[:allow_doctype] = policy.allow_doctype
          if policy.max_depth
            parsed_options[:max_depth] = policy.max_depth
          end
          if policy.max_entity_expansion
            parsed_options[:max_entity_expansion] =
              policy.max_entity_expansion
          end
          parsed_options[:untrusted_profile] = true
          parsed_options.delete(:catalog)
          parsed_options[:resolve_external] = false
          parsed_options[:xinclude] = false
        end
      end
      if engine_parse
        # Catalog, external-resolution and XInclude options ride the
        # native ParseConfig; the untrusted-document profile stays inert.
      else
        %i[catalog xinclude resolve_external untrusted_profile].each do |key|
          parsed_options.delete(key)
        end
      end
      # libxml2 takes the document URL at parse only (no url= setter):
      # the File-derived URI must ride the options like an explicit one.
      parsed_options[:base_uri] = base_uri if base_uri
      doc = config.adapter.parse(xml_string, parsed_options, self)
      mark_namespaces_active!

      # Set declaration flag on Document wrapper (proper OOP)
      doc.has_xml_declaration = has_declaration if doc.is_a?(Document)
      doc.base_uri = base_uri if base_uri && doc.is_a?(Document)
      doc.source = xml_string if doc.is_a?(Document)

      # XInclude is opt-in and stays inert under the untrusted profile.
      if xinclude_requested && !policy && !engine_parse
        Moxml::XInclude.process(doc, resolver: catalog_resolver,
                                     base_uri: base_uri)
      end

      Diagnostics.log(
        "moxml.parse",
        level: "info",
        message: "Parsed XML document",
        attributes: {
          "bytes" => xml_string.bytesize,
          "adapter" => config.adapter_name.to_s,
        },
      )

      doc
    end

    # Tolerant HTML5 (WHATWG) parsing into the standard DOM: implied
    # end tags, void elements, case-insensitive lowercased names, the
    # HTML named-entity table, synthesized html/head/body. Pass
    # mode: :html4 for the libxml2/Nokogiri compatibility shape and
    # scripting: true to evaluate the scripting flag (noscript
    # content parsed as raw text). Supported by adapters with an
    # engine HTML mode (leptris >= 1.9.80, nokogiri); others raise
    # Moxml::AdapterError.
    def parse_html(html, options = {})
      config.adapter.parse_html(html, options, self)
    end

    # WHATWG fragment parse (issue #353): the parsed top-level
    # nodes with fragment semantics — the context element governs
    # tokenizer state, insertion mode and foreign-content integration
    # points (:body default). Returns an Moxml::HtmlFragment whose
    # #children are the moxml-wrapped top-level nodes.
    #
    # @param html [String, IO] the fragment source
    # @param context_tag [String, Symbol] the context element: an
    #   HTML tag name (:body, :td, :"select", ...) or a foreign
    #   context in html5lib's "svg <tag>" / "math <tag>" form
    #   (e.g. "svg path", "math mtext", "svg foreignObject")
    # @param scripting [Boolean] evaluate the scripting flag (parse
    #   `noscript` content as raw text)
    # @return [Moxml::HtmlFragment]
    # @raise [Moxml::AdapterError] on adapters without fragment
    #   support or an unknown context namespace
    def parse_html_fragment(html, context_tag: :body, scripting: false)
      html_string = html.is_a?(IO) || html.is_a?(StringIO) ? html.read : html.to_s
      HtmlFragment.new(
        config.adapter.parse_html_fragment(
          html_string, context_tag, self, scripting: scripting
        ),
        self,
      )
    end

    # Compile an XSLT stylesheet with this context's adapter
    # (implementation-agnostic; nokogiri/libxslt and leptris ship
    # engines, leptris covering XSLT 2.0/3.0 per its engine). Apply
    # the returned Stylesheet to documents parsed by this context.
    #
    # @param stylesheet [String, Moxml::Document] the stylesheet
    #   source; documents from other adapters serialize through their
    #   own adapter first
    # @return [Moxml::XSLT::Stylesheet]
    # @raise [Moxml::NotImplementedError] on adapters without an engine
    # @raise [Moxml::XsltError] on a malformed stylesheet
    # Compile an XSD schema for validation (moxml XSD contract).
    # Returns a Moxml::XSD::Schema; #validate/#valid? take a node or
    # raw XML string. Adapters without an engine raise
    # Moxml::NotImplementedError; Moxml::XSD.supported?(self)
    # answers without raising.
    #
    # Composing sources — xs:include / xs:redefine / xs:override
    # (moxml#522) — are REFUSED here with actionable guidance: the
    # bare-string face cannot resolve their schemaLocation
    # attributes, so the compile silently misses every included
    # component and validation fails with misleading "not declared"
    # findings. Use #xsd_file (the engine resolves schemaLocation
    # against the file's directory) or #xsd_set (imports resolve
    # across the whole set).
    #
    # @raise [Moxml::NotImplementedError] on adapters without a validator
    # @raise [ArgumentError] on a composing source (#522)
    COMPOSITION_DIRECTIVE = /<(?:[\w.-]+:)?(?:include|redefine|override)[\s>]/

    def xsd(schema_source, schema_version: nil)
      source = schema_source.to_s
      if source.match?(Moxml::RactorLocal.regexp(COMPOSITION_DIRECTIVE))
        raise ArgumentError,
              "the schema composes other documents (include/redefine/" \
              "override); the bare-string face cannot resolve their " \
              "schemaLocation — use Context#xsd_file (per-file include " \
              "resolution) or Context#xsd_set (multi-document compile)"
      end
      version = Moxml::XSD.normalize_schema_version(schema_version)
      handle = Moxml::XSD.compile_handle do
        config.adapter.xsd_compile(source)
      end
      refuted = Moxml::XSD.check_compile!(
        self, source, handle: handle, schema_version: version
      )
      Moxml::XSD::Schema.new(handle, self, source,
                             schema_version: version,
                             refuted_engine_error: refuted)
    end

    # Compile an XSD schema from a file path — <xs:include href>
    # resolves relative to the file's directory (the engine
    # resolves it; reading the file into #xsd would lose that).
    # The path is kept on the Schema (moxml#522): #validate resolves
    # the instance's xsi:schemaLocation hints against it and unions
    # the hinted documents into the compiled set.
    #
    # With +catalog:+ (a Moxml::Catalog::Resolver or catalog option)
    # the schema path and every xs:include / xs:import / xs:redefine /
    # xs:override schemaLocation are resolved through the catalog and
    # compiled from a private temporary preparation (moxml#918).
    def xsd_file(path, catalog: nil, schema_version: nil)
      version = Moxml::XSD.normalize_schema_version(schema_version)
      resolver = Catalog.resolve(catalog)
      unless resolver
        handle = Moxml::XSD.compile_handle do
          config.adapter.xsd_compile_file(path.to_s)
        end
        source = Moxml::XSD.read_schema_file(path.to_s)
        refuted = Moxml::XSD.check_compile!(
          self, source, handle: handle, path: path.to_s,
                        schema_version: version
        )
        return Moxml::XSD::Schema.new(
          handle, self, source, path: path.to_s,
                                schema_version: version, refuted_engine_error: refuted
        )
      end

      if config.adapter.xsd_compile_options? &&
          direct_catalog_compile?(resolver)
        prepared = config.adapter.xsd_prepare_catalog(path.to_s,
                                                      catalog: resolver)
        root_path = prepared.root_paths.first
        handle = Moxml::XSD.compile_handle do
          config.adapter.xsd_compile_file(root_path)
        end
        source = prepared.root_sources.first
        check_source = Moxml::XSD.read_schema_file(root_path)
        refuted = Moxml::XSD.check_compile!(
          self, check_source, handle: handle, path: root_path,
                              schema_version: version
        )
        schema_path = File.exist?(path.to_s) ? path.to_s : nil
        schema_path ||= Catalog::URIUtils.to_path(prepared.root_locations.first)
        return Moxml::XSD::Schema.new(
          handle, self, source, path: schema_path,
                                schema_version: version, refuted_engine_error: refuted
        )
      end

      Catalog::Composition.new(resolver, context: self)
        .with_prepared_xsd(path.to_s) do |prepared|
          handle = Moxml::XSD.compile_handle do
            config.adapter.xsd_compile_file(prepared.root_path)
          end
          source = prepared.root_source
          refuted = Moxml::XSD.check_compile!(
            self, Moxml::XSD.read_schema_file(prepared.root_path), handle: handle,
                                                                   path: prepared.root_path,
                                                                   schema_version: version
          )
          schema_path = File.exist?(path.to_s) ? path.to_s : nil
          schema_path ||= Catalog::URIUtils.to_path(prepared.root_location)
          Moxml::XSD::Schema.new(
            handle, self, source, path: schema_path,
                                  schema_version: version, refuted_engine_error: refuted
          )
        end
    end

    # Compile a SET of schema documents (paths) into one schema:
    # imports resolve across the whole set, so components declared
    # in importing documents (substitution-group members, derived
    # types) are visible to the head's content models — the
    # single-document faces cannot see them (#483 item 4). The
    # Schema's #version / SchemaRules index read the HEAD document
    # (the first path); engine-set semantics cover the rest. A set
    # is composition-shaped by contract, so the strict re-checks
    # stay off (#510): the index under-reports instead of
    # false-reporting components that live in a member.
    # Adapters without a set-capable engine raise
    # Moxml::NotImplementedError.
    #
    # With +catalog:+ every set member's schemaLocation references
    # resolve through the catalog (moxml#918).
    def xsd_set(*paths, catalog: nil, schema_version: nil)
      paths = paths.first if paths.size == 1 && paths.first.is_a?(Array)
      raise ArgumentError, "schema set needs at least one path" if paths.empty?

      version = Moxml::XSD.normalize_schema_version(schema_version)
      resolver = Catalog.resolve(catalog)
      unless resolver
        handle = Moxml::XSD.compile_handle do
          config.adapter.xsd_compile_set(paths.map(&:to_s))
        end
        source = Moxml::XSD.read_schema_file(paths.first.to_s)
        refuted = Moxml::XSD.check_compile!(
          self, source, handle: handle, paths: paths.map(&:to_s),
                        schema_version: version
        )
        return Moxml::XSD::Schema.new(
          handle, self, source, self_contained: false,
                                schema_version: version, refuted_engine_error: refuted
        )
      end

      if config.adapter.xsd_compile_options? &&
          direct_catalog_compile?(resolver)
        prepared = config.adapter.xsd_prepare_catalog(paths.map(&:to_s),
                                                      catalog: resolver)
        root_paths = prepared.root_paths
        handle = Moxml::XSD.compile_handle do
          config.adapter.xsd_compile_set(root_paths)
        end
        source = prepared.root_sources.first
        refuted = Moxml::XSD.check_compile!(
          self, source, handle: handle, paths: root_paths,
                        schema_version: version
        )
        return Moxml::XSD::Schema.new(
          handle, self, source, self_contained: false,
                                schema_version: version, refuted_engine_error: refuted
        )
      end

      Catalog::Composition.new(resolver, context: self)
        .with_prepared_xsd(paths.map(&:to_s)) do |prepared|
          handle = Moxml::XSD.compile_handle do
            config.adapter.xsd_compile_set(prepared.root_paths)
          end
          source = prepared.root_source
          refuted = Moxml::XSD.check_compile!(
            self, source, handle: handle, paths: prepared.root_paths,
                          schema_version: version
          )
          Moxml::XSD::Schema.new(
            handle, self, source, self_contained: false,
                                  schema_version: version, refuted_engine_error: refuted
          )
        end
    end

    # Compile a RELAX NG schema from source or from a file path (the
    # engine resolves relative includes against the file's directory).
    # Adapters without an RNG engine raise Moxml::NotImplementedError.
    def relaxng(schema_source)
      handle = config.adapter.relaxng_compile(schema_source.to_s)
      Moxml::RelaxNG::Schema.new(handle, self)
    end

    def relaxng_file(path)
      handle = config.adapter.relaxng_compile_file(path.to_s)
      Moxml::RelaxNG::Schema.new(handle, self)
    end

    # Compile an ISO/IEC 19757-3 (Schematron) schema from source.
    # Schematron rules run on the XPath 2.0/3.1 reference engine on every
    # adapter; +base_uri+ / +resolver+ resolve relative includes and
    # document() references (local files only unless a resolver is given).
    def schematron(schema_source, base_uri: nil, resolver: nil, phase: nil)
      Moxml::Schematron.compile(
        schema_source,
        context: self,
        base_uri: base_uri,
        resolver: resolver,
        phase: phase,
      )
    end

    # Compile a Schematron schema from a file path, resolving local
    # includes and document() references relative to the file.
    def schematron_file(path, phase: nil, resolver: nil)
      Moxml::Schematron.compile_file(
        path,
        context: self,
        phase: phase,
        resolver: resolver,
      )
    end

    # Compile an XSLT stylesheet. When +base_uri+ or +catalog+ is
    # given, xsl:include / xsl:import hrefs are resolved through the
    # catalog (or against +base_uri+) and the included stylesheet
    # modules are inlined before compilation (moxml#918). XSLT 2.0/3.0
    # stylesheets run on the pure-Ruby lane on every adapter.
    #
    # @param functions [Hash, Array, nil] extension functions
    #   (name => callable/ExtensionFunction, or ExtensionFunction list,
    #   plus optionally TypedExtensionFunction declarations) for the
    #   transform; the nokogiri/leptris XSLT 1.0 lane raises
    #   Moxml::XsltError at apply when functions are non-empty while the
    #   :native adapter serves them (typed callbacks incl. node-set/
    #   sequence/focus/state args and returns).
    def xslt(stylesheet, base_uri: nil, catalog: nil, functions: nil,
             typed_functions: nil)
      string_functions, typed_from_functions = Moxml::XSLT.split_functions(functions)
      typed = typed_from_functions.merge(
        Moxml::XSLT.normalize_typed_functions(typed_functions),
      )
      document = Moxml::XSLT.stylesheet_document(stylesheet, self)
      if document && Moxml::XSLT.ruby_lane?(document) &&
          (typed.empty? || !config.adapter.xslt_typed_extension_functions_supported?)
        unless typed.empty?
          raise Moxml::XsltError,
                "typed extension functions are not supported by this " \
                "adapter's native XSLT engine (#{typed.keys.join(', ')})"
        end
        return Moxml::XSLT.compile(
          document,
          context: self,
          base_uri: base_uri || document.base_uri,
          functions: string_functions,
        )
      end

      source = case stylesheet
               when Moxml::Document
                 base_uri ||= stylesheet.base_uri
                 stylesheet.to_xml
               else
                 stylesheet.to_s
               end
      resolver = Catalog.resolve(catalog)
      sheet =
        if (resolver || base_uri) && config.adapter.xslt_compile_options? &&
            (resolver.nil? || direct_catalog_compile?(resolver))
          options = {}
          options[:base_uri] = base_uri if base_uri
          options[:catalog] = resolver if resolver
          config.adapter.xslt_compile(source, **options)
        else
          if resolver || base_uri
            resolver ||= Catalog::Resolver.new(catalogs: [], env: false)
            source = Catalog::Composition.new(resolver, context: self)
              .prepare_xslt(source, base_uri: base_uri)
          end
          config.adapter.xslt_compile(source)
        end
      Moxml::XSLT::Stylesheet.new(
        sheet, self, functions: string_functions, typed_functions: typed
      )
    end

    # Compile an XSLT stylesheet from a file path, resolving
    # xsl:include / xsl:import relative to the file (and through
    # +catalog:+ when given).
    def xslt_file(path, catalog: nil, functions: nil, typed_functions: nil)
      xslt(File.read(path.to_s), base_uri: path.to_s, catalog: catalog,
                                 functions: functions,
                                 typed_functions: typed_functions)
    end

    # Processes XInclude in +target+ (a Moxml::Document, a node, or an
    # XML string, which is parsed with this context). Returns the
    # Moxml::Document. See Moxml::XInclude for the supported features.
    def xinclude(target, resolver: nil, base_uri: nil, no_network: true)
      doc = case target
            when Moxml::Document then target
            when Moxml::Node then target.document
            else
              parse(target, base_uri ? { base_uri: base_uri } : {})
            end
      Moxml::XInclude.process(
        doc,
        resolver: resolver,
        base_uri: base_uri || doc.base_uri,
        no_network: no_network,
      )
      doc
    end

    # Streaming incremental parse (leptris): yields each completed
    # element while parsing — :top_level yields the root's children,
    # :full_document every element in completion (post-order) order.
    # Memory stays bounded by the largest subtree, not the document
    # (iterparse_file streams the file C-side). Yielded elements are
    # parentless and valid only inside the block.
    # Parse an XML fragment: returns its top-level nodes as an
    # Array of wrappers, uniformly across adapters (issue #188 —
    # fragment: true was Nokogiri-only). Engines without a fragment
    # node type parse inside a synthetic root; the fragment's nodes
    # are the result either way.
    def parse_fragment(xml, host: nil, **options)
      adapter = config.adapter
      nodes = adapter.parse_fragment(xml, self, host: host, **options)
      mark_namespaces_active!
      nodes.map do |node|
        # Adapters that tie a parent_node lifetime chain (#245)
        # return wrapped nodes — pass them through untouched;
        # re-wrapping would race the weak wrapper map.
        node.is_a?(Moxml::Node) ? node : Moxml::Node.wrap(node, self)
      end
    end

    # An XML fragment wrapper (#715) over this context's parse —
    # the Moxml::DocumentFragment surface (children, xpath, css,
    # traverse, to_xml, to_str, text).
    def parse_document_fragment(xml)
      Moxml::DocumentFragment.parse(xml, self)
    end

    def iterparse(xml, mode: :top_level, &block)
      mark_namespaces_active!
      config.adapter.iterparse(xml, mode, self, &block)
    end

    def iterparse_file(path, mode: :top_level, &block)
      config.adapter.iterparse_file(path, mode, self, &block)
    end

    # Parse then flatten in one call — see Moxml::Materializer
    # (issue #132). Yields records; returns an Enumerator when no
    # block is given.
    def materialize(xml, options = {}, &block)
      parse(xml, options).materialize(&block)
    end

    # Parse then stream the zero-allocation field form (issue #143) —
    # see Moxml::Materializer.
    def materialize_fields(xml, options = {}, &block)
      raise ArgumentError, "materialize_fields requires a block" unless block

      parse(xml, options).materialize_fields(&block)
    end

    # Parse XML using SAX (event-driven) parsing
    #
    # SAX parsing is memory-efficient and suitable for large XML files.
    # Provide either a handler object or a block with DSL.
    #
    # @param xml [String, IO] XML string or IO object to parse
    # @param handler [Moxml::SAX::Handler, nil] Handler object (optional if block given)
    # @yield [block] DSL block for defining handlers (optional if handler given)
    # @return [void]
    # @raise [ArgumentError] if neither handler nor block is provided
    #
    # @example With handler object
    #   handler = MyHandler.new
    #   context.sax_parse(xml_string, handler)
    #
    # @example With block
    #   context.sax_parse(xml_string) do
    #     start_element { |name, attrs| puts name }
    #     characters { |text| puts text }
    #   end
    #
    def sax_parse(xml, handler = nil, &block)
      handler = prepare_sax_handler(handler, &block)
      config.adapter.sax_parse(xml, handler)
    end

    # Parse XML from an IO-like source incrementally using SAX.
    #
    # Adapters with a chunked IO SAX lane (leptris, nokogiri, rexml)
    # consume the source as it is read; adapters without one inherit
    # Adapter::Base#sax_parse_io, which reads the IO whole and delegates
    # to #sax_parse.
    #
    # @param io [IO, #read] XML source
    # @param handler [Moxml::SAX::Handler, nil] Handler object (optional if block given)
    # @yield [block] DSL block for defining handlers (optional if handler given)
    # @return [void]
    def sax_parse_io(io, handler = nil, &block)
      handler = prepare_sax_handler(handler, &block)
      config.adapter.sax_parse_io(io, handler)
    end

    # strict: (issue #371) flips unknown method_missing calls to
    # NoMethodError instead of silently creating empty elements —
    # nil defers to config.builder_strict.
    def build(strict: nil, &block)
      Builder.new(self, strict: strict).build(&block)
    end

    # Frozen serialization defaults, memoized per context — Node#to_xml
    # merged these from live config reads on every call (bulk element
    # serialization pays a hash build + 4 chain derefs per element).
    def default_serialize_options
      @default_serialize_options ||= {
        encoding: config.default_encoding,
        indent: config.default_indent,
        line_ending: config.default_line_ending,
        expand_empty: true,
      }.freeze
    end

    # The argless element.to_xml form resolves every option statically
    # (no declaration for non-document nodes, context defaults for the
    # rest) — this prebuilt frozen hash makes that path allocation-free.
    def default_element_serialize_options
      @default_element_serialize_options ||=
        default_serialize_options.merge(no_declaration: true).freeze
    end

    private

    # Whether a Moxml::Catalog::Resolver can be passed directly to an
    # adapter's engine CompileOptions catalog hook. Preloaded
    # Moxml::Catalog::Document entries have no native resolver builder
    # yet, so callers fall back to Ruby-side Catalog::Composition.
    def direct_catalog_compile?(resolver)
      resolver.catalog_locations.none?(Catalog::Document)
    end

    def prepare_sax_handler(handler, &block)
      # Create block handler if block given
      handler ||= SAX::BlockHandler.new(&block) if block

      # Validate handler
      raise ArgumentError, "Handler or block required" unless handler
      unless handler.is_a?(SAX::Handler)
        raise ArgumentError, "Handler must inherit from Moxml::SAX::Handler"
      end

      # Loud degradation: an engine that cannot report an event family
      # raises the named error when the handler subscribes, rather than
      # answering a silently incomplete stream (model, SAX).
      SAX::Handler::EVENT_METHODS.each_key do |family|
        next unless handler.handles?(family)
        next if config.adapter.sax_event_family_supported?(family)

        raise Moxml::NotImplementedError.new(
          "SAX #{family} events are not supported by the " \
          "#{config.adapter.name.split('::').last} adapter",
          feature: "sax_#{family}",
          adapter: config.adapter.name,
        )
      end

      handler
    end

    def build_entity_registry
      if config.entity_load_mode == :custom &&
          config.entity_provider.nil? && config.entity_provider_unshareable?
        raise Moxml::Error,
              "the configured entity_provider is not shareable and cannot " \
              "be used from a non-main Ractor; load custom entities on the " \
              "main Ractor or supply a shareable provider"
      end

      registry = EntityRegistry.new(
        mode: config.entity_load_mode,
        entity_provider: config.entity_provider,
      )
      config.preload_entity_sets.each do |set_name|
        case set_name
        when :html5 then registry.load_html5
        when :mathml then registry.load_mathml
        when :iso then registry.load_iso
        end
      end
      registry
    end

    def default_options
      {
        encoding: config.default_encoding,
        strict: config.strict_parsing,
        indent: config.default_indent,
      }
    end
  end
end
