# frozen_string_literal: true

require "ffi"

require "stringio"
require "leptris"

module Moxml
  module Adapter
    # Adapter over the leptris FFI binding (libleptris C library).
    #
    # libleptris provides DOM parsing, a native XPath 1.0 engine, SAX,
    # and serialization. Its document-level creation surfaces exist
    # (set_doctype 1.9.176/#212, declaration setters #1094) but are
    # SET-ONLY — no unset for declaration, DOCTYPE, or document PIs —
    # while the moxml facade contract makes those parts removable
    # nodes. CustomizedLeptris value objects therefore remain the
    # lifecycle record, attached through NativeAttachment.
    class Leptris < Base
      # The binding floor (issue #149): 1.9.32 carried the traverse
      # fix (leptris-ruby#89) and made built documents reflect their
      # parts immediately (leptris-ruby#91); the document node
      # (1.9.26), DTDATTR (1.9.8), and the batch child-pointer read
      # (1.7.0) surfaces predate it. Older bindings are not eligible
      # for the default (see Config.leptris_preferred_available?) and
      # the adapter no longer carries accommodation paths for them.
      # Raised 1.9.32 -> 1.9.194.1 (2026-09-20): every known consumer
      # resolves a modern binding (canon itself pins ~> 1.9.193), and
      # the sub-1.9.194 accommodation paths are deleted.
      # Raised 1.9.194.1 -> 1.9.386.0 (2026-10-30, owner directive
      # "raise all floors"): the tested pair — every gate below it
      # unwound, and the floor is ENFORCED (the load refuses below it;
      # the README's "older bindings do not load" claim is now true).
      # Raised 1.9.410.0 -> 1.9.420.2 (2026-11-14, owner directive):
      # bind_consumer_contract (leptris-ruby#635) - the consumer
      # contract's C-defined children/attribute shapes on the hot
      # klasses; the face is floor-guaranteed instead of probe-gated.
      # Raised 1.9.386.0 -> 1.9.410.0 (2026-11-10, owner directive
      # "update floors"): the namespace-aware strict admission
      # (leptris#1964, 1.9.409) and the schG2 child-typing fix
      # (leptris#1979, 1.9.410) - the XSD conformance answers the
      # dataset and the suite now pin REQUIRE this wave.
      # Raised 1.9.420.2 -> 1.9.420.3 (2026-11-15, lutaml/moxml#551):
      # the LaneAttribute namespace face (c1838b9) - 420.3's native
      # factory supplies the 4-arg LaneAttribute call, and the released
      # 0.6.10 adapter's 2..3 arity hard-fails against it ("wrong
      # number of arguments (given 4, expected 2..3)"). The floor encodes
      # the pairing so the load refuses the broken combination.
      # Raised 1.9.420.3 -> 1.9.456.0 (2026-11-30, owner directive
      # "raise floors"): the tested pair. The interim window (420.3-455)
      # carried the untested wave - the adopt_move/diag-code FFI faces,
      # the dialect-armed XSD, and the competitive-perf engine internals
      # (#2256-#2260) - that the rides rolled through without adapter
      # changes; nothing below the tested pair is exercised any more.
      # Raised 1.9.456.0 -> 1.9.457.0 (2026-12-01, the #2262 train):
      # the xsi:type substitution fix - unprefixed local names stop
      # canonizing to builtin spellings and the union arm walks
      # xsd_type_derives_from per member; the lutaml-xsd ride battery
      # returns to 39/39 with this train.
      # Raised 1.9.457.0 -> 1.9.458.0 (2026-12-01, the #2271 wave):
      # the #2265 serialbench dispose-graveyard RSS cap, the CTA
      # union-selector alternatives (#2266), and openContent suffix
      # through the schema-set face (#2267) - the lutaml-xsd expanded
      # suite's cta0001/open001 families.
      # Raised 1.9.458.0 -> 1.9.460.0 (2026-12-05, the engine 1.9.459
      # wave): the CTA {test} data model isolated per XSD 1.1 §3.12.4
      # with fn:root registered (#2277 - saxonData cta0017), document
      # base/document URIs (#2278 - base-uri()/document-uri()), the
      # strict close-tag QName check (#2282), the billion-laughs guard
      # (#2281), and the parse/serialize perf train; 1.9.460 carries
      # the big-endian word-store fix. The binding rides the strict
      # fast path first with recover as the fallback (leptris-ruby#697).
      # Raised 1.9.460.0 -> 1.9.462.0 (2026-12-06, owner directive
      # "update all floors"): the engine 1.9.461 QName release - one
      # split rule for every name on both parse lanes (#2302/#2284),
      # namespace-uri() on attributes through the owner element
      # (#2303), named and positioned parse errors (#2293), the
      # attribute-axis predicate leak closed (#2305), and the parse
      # perf train (#2279); 1.9.462 converts byte order at every
      # word/string store (the big-endian follow-up). No new exported
      # symbols - no FFI attachment change.
      # Raised 1.9.462.0 -> 1.9.464.0 (2026-12-07, owner directive
      # "raise floors"): the engine 1.9.463 wave - the DOM node-layout
      # cut (base 12->8, element 44->36, text 32->28), close-tag
      # compare takes two masked words for 9..16-byte names, and the
      # last word-wide node-tag read with zeroed synthetic carves -
      # and 1.9.464: an XPath result released after its document reads
      # no member of it (leptris#2323), plus the absorbed-source
      # release fix on the binding (leptris-ruby#704). No new exported
      # symbols - no FFI attachment change.
      # Raised 1.9.464.0 -> 1.9.467.0 (2026-12-09, owner directive
      # "raise floors"): 1.9.465 - close-tag compare skips split+prefix
      # for prefix-free elements, guarded on the ns cache (#2279);
      # 1.9.466 - an inline attribute simpleType slot keys on its
      # owning declaration (#2330) and the ref-check declaration set
      # grows instead of capping at 512 (#2333); 1.9.467 - the
      # text-run probe scans CR and '<' in one pass and the amp-free
      # probe reads two windows (#2279). No new exported symbols - no
      # FFI attachment change.
      # Raised 1.9.467.0 -> 1.9.468.0 (2026-12-12, owner directive
      # "finish all"): the XSD unit registry grows its cap with its
      # allocation instead of failing above it (#2347). No new
      # exported symbols - no FFI attachment change.
      # Raised 1.9.468.0 -> 1.9.469.0 (2026-12-13, owner directive
      # "finish all"): a test-pin wave (the bounded lane's line-table
      # contract on the valws>0 class) - no engine behavior change. No
      # new exported symbols - no FFI attachment change.
      # Raised 1.9.469.0 -> 1.9.470.0 (2026-12-15, owner directive):
      # the platform set was complete at raise time (14 entries) and
      # the wave carries the xpath result-node owner export
      # (leptris_xpath_result_node_owner, engine 9d6d2df - the #679
      # attribute-namespace anchor), the #2352 flat-page parser
      # phases, the one-shot SAX fast path (2.0-9.9x), and the
      # serialize compaction fast paths. One new exported symbol,
      # attached by the binding - no moxml FFI change.
      # Raised 1.9.470.0 -> 1.9.470.1 (2026-12-16): the platform set
      # completed (14 entries) and the wave wires the ResultAttr owner
      # face (fd75e3a, leptris-ruby#712) - the row-direct
      # attribute-namespace contract is floor-guaranteed from here.
      # Raised 1.9.470.1 -> 1.10.0.0 (2026-12-16): the #2352
      # flat-page node-contract release - the register-promoted page
      # loop is the default parse lane (LEPTRIS_PAGE_LOOP=0 selects the
      # classic lane for bisection), plus the big-endian SWAR
      # first-hit fix (s390x stall, #2298 law). Zero public-header
      # diff; handles stable; platform set complete (14 entries).
      # Raised 1.10.0.0 -> 1.10.1.0 (2026-12-16): XSD fixes — the list
      # builtins validate their items, redefined-group self refs bind
      # to the original, circular groups are rejected. Platform set
      # complete (14 entries); relaton moved to the ~> 1.10.1 line.
      # Raised 1.10.1.0 -> 1.10.2.0 (2026-12-18, owner directive): the
      # nightly-fuzz crash fix — parser compact offsets are doc-aware
      # when the parse arena spills (the >1TB int32 pointer-difference
      # truncation made //@* read attr->name_view out of bounds, ASan
      # heap-buffer-overflow in vm_apply_axis_attribute). Zero
      # public-header diff; platform set complete (14 entries).
      # Raised 1.10.2.0 -> 1.10.11.0 (2026-12-24, owner directive):
      # recover-mode libxml2 parity (#2428) — a mismatched end tag
      # closes only the innermost open element and drops the end tag,
      # post-root content is ignored instead of aborting the parse,
      # element renames invalidate the document index, and malformed
      # entity references follow libxml2 in recover and strict modes.
      # Zero public-header diff; platform set complete (14 entries).
      MINIMUM_BINDING_VERSION = "1.10.11.0"

      # leptris-ruby#712 convergence: bindings >= 1.9.470.1 define
      # `parent` ON ResultAttr (fd75e3a) — the detached XPath result
      # row answers its owner element, so the row-direct namespace
      # read AND rebind converge (before it, the rebind answered the
      # named NotImplementedError). Floor-guaranteed since the 470.1
      # raise; the behavioral probe stays for introspection and the
      # out-of-order lockstep guard.
      RESULT_ROW_OWNER_FACE =
        if defined?(::Leptris::XML::ResultAttr)
          ::Leptris::XML::ResultAttr.instance_method(:parent).owner ==
            ::Leptris::XML::ResultAttr
        end

      class << self
        # The element unit serializer takes indent (the binding's
        # to_xml kwargs face), so element-level to_xml(indent:) is
        # honored - the facade's capability gate (D-09) passes and
        # consumers serializing subtrees with pretty indentation
        # (e.g. metanorma's key_cleanup embeds) run on leptris.
        def element_indent_supported?
          true
        end
      end

      # Snapshot-backed attribute listing native (moxml#520): the
      # listing face serves reads from the binding's flat packet face —
      # no Attr mint, no FFI::Pointer, no per-attribute C crossing on
      # the read path (the hydration-walk shape). The node held here is
      # whatever the listing read (a native node on the native layer, a
      # binding element otherwise); the binding element is resolved on
      # demand for the mutation and namespace-scope faces.
      class SnapshotAttribute
        attr_reader :name, :qualified_name

        def initialize(name, qualified_name, value, node)
          @name = name
          @qualified_name = qualified_name
          @value = value
          @node = node
        end

        def value
          @value
        end

        def value=(new_value)
          @value = new_value
        end

        # Binding element for adapter faces that need binding-side APIs
        # (mutations, namespace scope walks); reads never convert.
        def element
          @element ||= ::Moxml::Adapter::Leptris.to_binding(@node)
        end

        # Adopt a real binding Attr for mutation-contract returns
        # (name=/namespace= renames go through the element and yield
        # a fresh native).
        def resolve!
          element.attribute_nodes
            .reverse.find { |candidate| candidate.name == @qualified_name }
        end

        # Shape parity with the binding Attr the snapshot stands for:
        # consumers duck-check to_xml; delegate to the resolved Attr
        # so the engine's own escaping defines the output.
        def to_xml
          resolve!&.to_xml
        end
      end

      # The address-native lane's native (leptris-ruby#587/#589/#591):
      # a node as (binding document, raw C address, parent-reported
      # kind). Plain Ruby — one allocation per node, no TypedData
      # wrap, no binding identity-cache crossing. Reads resolve
      # through the address-keyed C faces; writes bridge through
      # #to_binding (address + document answer the bridge's
      # questions). The per-document token cache (#address_native)
      # hands the SAME token back per address while the document is
      # unmutated, so wrapper identity rides the context registry
      # unchanged. +kind+ is the children_addrs integer (0 element,
      # 1 text, 2 comment, 3 cdata, 4 pi) — VISIT_NODE_TYPES'
      # order.
      # Ractor-safe weak reference to a native document, used by
      # attachment values that must not keep their key document
      # strongly reachable (#1057): stdlib WeakRef relies on class
      # variables and is unavailable in worker Ractors, while a
      # WeakMap with a strong sentinel key held here keeps the
      # document value weak and resolves to nil once collected.
      class DocumentRef
        def initialize(document)
          @map = ::ObjectSpace::WeakMap.new
          @key = Object.new
          @map[@key] = document
        end

        def document
          @map[@key]
        end
      end

      class AddressNode
        attr_reader :address, :kind

        def initialize(document, address, kind, document_ref = nil)
          @document_ref = document_ref || DocumentRef.new(document)
          @address = address
          @kind = kind
        end

        def document
          @document_ref.document
        end
      end

      unless Moxml::VersionCompare.at_least?(
        ::Leptris::VERSION.to_s, MINIMUM_BINDING_VERSION
      )
        raise Moxml::AdapterError.new(
          "the leptris binding is #{::Leptris::VERSION}; moxml requires " \
          ">= #{MINIMUM_BINDING_VERSION} (the tested floor — older " \
          "bindings are untested and their accommodation paths are deleted)",
          adapter: :leptris,
          operation: "load",
        )
      end

      # leptris_parse_html_string shipped in bindings 1.9.80
      # (libleptris 1.9.75, engine #659) as Leptris::XML.parse_html.
      # Attribute-node xpath results carry proper wrappers since
      # 1.9.105 (leptris-ruby#153: ResultAttr with name/value);
      # before that the native gate routed them to the Ruby engine.

      # leptris_node_digest shipped in bindings 1.9.99 (libleptris
      # 1.9.99, engine #869): on-demand Merkle subtree hash, zero
      # cost when unused. Below it, Node#digest answers nil.

      # 1.9.163.7 added the XPath seams (TODO.perf/15+16):
      # Searchable#at_xpath materializes nodeset entry 0 and frees
      # the handle in one C dispatch — no NodeSet container, no
      # AutoPointer (2.8x on repeat at_xpath) — and
      # CompiledXPath#eval_ptrs runs the compiled handle against
      # raw pointers, skipping the per-call EvaluationContext
      # (~2us on every multi-result query).
      NATIVE_XPATH_SEAMS =
        defined?(::Leptris::XML::Native)

      # Opt-in native read layer (leptris-ruby#185, bindings >= 1.9.162.6):
      # TypedData node wrappers with C-bound hot reads and bulk
      # children construction. Minted from #root downward; the C
      # tree is shared with the binding, so writes made through the
      # bridged binding nodes are visible to native reads. Installs
      # without the compiled bundle (ruby-platform gem) simply stay
      # on the binding path.
      #
      # LEPTRIS_NO_NATIVE=1 is the binding's FFI-lane override
      # (moxml#1005): the adapter's own require must honour it too —
      # without the guard the require here would re-enter the native
      # layer the binding deliberately skipped, so the FFI-only lane
      # could never be exercised through moxml.
      unless ENV["LEPTRIS_NO_NATIVE"] == "1"
        begin
          require "leptris/xml/native_layer"
        rescue LoadError, StandardError
          nil
        end
      end
      NATIVE_READ_LAYER =
        defined?(::Leptris::XML::NativeNode)

      # The flat packet face (leptris-ruby#586, binding 1.9.406.1):
      # Native.attribute_packet(document, address) returns
      # [name1, value1, name2, value2, ...] — interned names, fresh
      # values, no per-element memo, no pair arrays, no Attr
      # objects, no FFI::Pointer. Supersedes the snapshot face for
      # the one-pass hydration walks the XMI lanes are (the binding
      # memo is a retention penalty there). Probed on the compiled
      # ext alone: the 1.9.406.1 version pairing died with the
      # 1.9.420.2 floor (every floor-passing binding carries the
      # face); the probe gates the compiled bundle's presence, which
      # no floor can.
      ELEMENT_ATTR_PACKET =
        NATIVE_READ_LAYER &&
        ::Leptris::XML::Native.respond_to?(:attribute_packet)

      # leptris-ruby#529: the whole XPath node-set result as an Array
      # of registered natives in ONE C crossing (Document#
      # xpath_result_rows_bulk). The eager lane below crosses once and
      # mints one wrapper per row on iterate-every-result. Probed on
      # the Document binding class (the class-level respond_to? for
      # instance surfaces) AND on the compiled ext face — a fresh
      # native_layer over a stale ext would NoMethodError mid-query.
      BULK_XPATH_ROWS =
        defined?(::Leptris::XML::Native) &&
        ::Leptris::XML::Native.respond_to?(:xpath_result_rows_bulk) &&
        ::Leptris::XML::Document.method_defined?(:xpath_result_rows_bulk)

      # TODO.sota/04 (build row): ONE-crossing construction —
      # create + attrs + attach (+ optional text) + version bump +
      # consumer mint, all in C off the parent wrapper's struct
      # (leptris-ruby perf/add-element-full). Probed on the class:
      # older exts take the existing two-crossing path.
      ADD_ELEMENT_FULL =
        defined?(::Leptris::XML::NativeNode) &&
        ::Leptris::XML::NativeNode.method_defined?(:add_element_full)

      # The unprimed construction face: same single-crossing
      # create+attach+attributes mint (plus the engine version bump),
      # but the wrapper carries NO contract ivars — lazy identity rows
      # read the document state by reference, so the build path pays
      # no ivar-table allocation per node.
      ADD_ELEMENT_WRAPPED =
        defined?(::Leptris::XML::Native) &&
        ::Leptris::XML::Native.respond_to?(:create_element_with_attrs_wrapped)
      EMPTY_ATTRS = [].freeze

      # leptris-ruby#460: set-text by document+address, kind-dispatched
      # in C — no binding twin mint per write. Face-probed, not
      # version-gated (the floor admits bindings without it).
      NATIVE_SET_BINDING_TEXT =
        defined?(::Leptris::XML::Native) &&
        ::Leptris::XML::Native.respond_to?(:set_binding_text)

      # leptris-ruby#532 (engine ride 1.9.379.x): Native.walk_columnar —
      # a whole subtree's walk data ([names, handles, depths]; preorder,
      # receiver at depth 0 — document/doctype receivers walk their
      # children at depth 0) in ONE C crossing. The children face primes
      # a per-document {native => children} map from that single call,
      # so a consumer walk pays one crossing per cold subtree instead of
      # one per node (leptris-ruby#527 measured the per-node
      # children+name crossing at ~23% of cold-walk samples). Handles
      # mint through the document's native-cache identity, so cached
      # entries ARE the children_read wrappers. Face-probed, not
      # version-gated.
      COLUMNAR_WALK =
        defined?(::Leptris::XML::Native) &&
        ::Leptris::XML::Native.respond_to?(:walk_columnar)

      # The address-keyed shadow faces (leptris-ruby#587/#589/#591):
      # children_addrs(parent) => [addrs, kinds] accepts a raw
      # address Integer, and the fast_* read faces (name, element
      # text, comment/cdata/pi payloads) read by address. The
      # address-native lane mints a plain AddressNode per node
      # instead of the TypedData wrap + identity-cache crossing the
      # columnar lane pays in C. Face-probed, not version-gated.
      ADDRESS_NATIVE =
        defined?(::Leptris::XML::Native) &&
        ::Leptris::XML::Native.respond_to?(:children_addrs) &&
        ::Leptris::XML::Native.respond_to?(:walk_addresses) &&
        ::Leptris::XML::Native.respond_to?(:fast_name) &&
        ::Leptris::XML::Native.respond_to?(:fast_text_content)

      # 1.9.163.2's native layer returns UTF-8, unfrozen strings
      # (1.9.162.x answered ASCII-8BIT — the reads retagged with a
      # dup+force_encoding per call).
      NATIVE_STRINGS_UTF8 =
        defined?(::Leptris::XML::NativeNode)

      # 1.9.163.5 (leptris-ruby#204/#208): native mutations are
      # version-coherent with the binding (both surfaces' memos
      # drop on mutation) — the builder factories and native
      # add_child are adoptable end-to-end; NativeNode grew a
      # document accessor and line numbers.
      NATIVE_MUTATIONS_COHERENT =
        defined?(::Leptris::XML::NativeNode)

      # Identity mode (#230 stage 2): the contract modules extended
      # onto natives shadow the C surface (Element#[] over
      # NativeNode#[]), so the adapter's native fast paths speak to
      # the native layer through these bound entries — bind_call is
      # the same C dispatch without the shadow lookup.
      # Always defined: nothing can be an instance of an anonymous
      # class, so on the FFI-only lane is_a?(NN) is uniformly false
      # and the ungated native-node conditionals keep their
      # semantics without the compiled ext.
      NN = NATIVE_READ_LAYER ? ::Leptris::XML::NativeNode : Class.new

      # The binding's Document.parse gained the strict: kwarg later
      # than the native layer's default-strict behavior — probe the
      # face instead of version-gating (the RECOVER_MODE pattern).
      STRICT_PARSE_KWARG =
        ::Leptris::XML::Document.method(:parse)
          .parameters.any? { |_, key| key == :strict }

      ADD_CHILD_NATIVE =
        NATIVE_READ_LAYER && NN.method_defined?(:add_child_native)

      if NATIVE_READ_LAYER
        NN_NAME = RactorLocal::MethodProxy.for(NN, :name)
        NN_PARENT = RactorLocal::MethodProxy.for(NN, :parent)
        NN_NEXT_SIBLING = RactorLocal::MethodProxy.for(NN, :next_sibling)
        NN_CONTENT = RactorLocal::MethodProxy.for(NN, :content)
        NN_CHILDREN = RactorLocal::MethodProxy.for(NN, :children)
        # The C element filter — captured because ElementBehavior's
        # element_children alias shadows the face on Identity natives
        # (a plain dispatch would recurse into the wrapper method).
        NN_ELEMENT_CHILDREN = RactorLocal::MethodProxy.for(NN, :element_children)
        NN_NODE_TYPE = RactorLocal::MethodProxy.for(NN, :node_type)
        NN_DOCUMENT = RactorLocal::MethodProxy.for(NN, :document)
        NN_ADD_CHILD = RactorLocal::MethodProxy.for(NN, :add_child)
      end

      # 1.9.181 (lockstep): Node#source_position — {line, col_start,
      # col_end} from the engine's source-position API (upstream
      # #1124); created nodes report zeros.

      # Entity-reference preservation (leptris-ruby#212 / upstream
      # #1094): 1.9.177 ships ParseOptions.keep_entity_refs plus
      # first-class EntityReference nodes — the marker machinery
      # becomes bypassable when the Context's entity_mode is :keep.
      NATIVE_ENTITY_REFS =
        defined?(::Leptris::XML::EntityReference)

      # 1.9.163.2 moved the native bulk children into C
      # (Native.bulk_children) and fixed the 512 truncation
      # (leptris-ruby#202). The 162.6-163.1 window carries the
      # binding-side truncation, so moxml fetches with its own
      # count-then-copy scratch there; newer bindings use their
      # C bulk path (version-memoized, cheaper than a per-call
      # count+copy).
      NATIVE_BULK_FIXED =
        defined?(::Leptris::XML::NativeNode)

      # Bulk SAX record drain (leptris#1298): leptris_sax_records_parse
      # + Leptris::XML::SAX::Records — one crossing per document,
      # handlers replay or walk the table. Ships in binding 1.9.242.0:
      # 1.9.240/241 carry the drain WITHOUT the duplicate-attribute
      # bail (moxml#281 — the record table has no error channel, so a
      # fatal dup-attr document parses with on_error never firing),
      # so the gate names the first release where the drain is
      # CORRECT, not merely present. Dev floor pins ~> 1.9.238;
      # older bindings take the callback Parser below.

      # Document#absorb (engine #1548): one call transfers a source
      # document's pool ownership into the destination, so
      # cross-document attaches of its nodes move by reference (O(1),
      # no deep copy) instead of rebuilding or copying at every seam.
      # Floor 1.9.311.3, not .0: the .0 finalizer double-freed pools
      # whose absorbed sources survived to process exit, and its
      # splice paths dropped absorbed nodes (both fixed in .3 —
      # leptris-ruby#386). The method_defined probe pairs with the
      # version gate (misrelease races — the NATIVE_PLAN_STRUCTS
      # lesson).
      NATIVE_DOC_ABSORB =
        defined?(::Leptris::XML::Document) &&
        ::Leptris::XML::Document.method_defined?(:absorb)

      # Document#to_html indent kwargs (issue #354, engine
      # leptris#1637 via leptris-ruby#421): the nested HTML layout
      # (indent_html ext option — libxml2 format-mode shape). The
      # parameter probe pairs the version gate: a pre-#421 binding's
      # to_html takes no kwargs and would raise ArgumentError from
      # the pass-through.
      HTML_SERIALIZE_INDENT =
        defined?(::Leptris::XML::Document) &&
        ::Leptris::XML::Document.method_defined?(:to_html) &&
        ::Leptris::XML::Document.instance_method(:to_html)
          .parameters.any? { |_, key| key == :indent }

      # Leptris::HTML.parse_fragment (leptris-ruby#422, engine
      # in-body drops leptris#1638): the binding's fragment face.
      # moxml's own fragment contexts (#915) are composed over the
      # WHATWG lane; the probe is kept for adapter-spec gating and
      # consumers that feature-detect it.
      HTML_FRAGMENT =
        defined?(::Leptris::HTML) &&
        ::Leptris::HTML.respond_to?(:parse_fragment)

      # The engine's recovery mode (moxml#369, engine leptris#1660
      # via binding 1.9.344.0): non-strict parses pass recover:
      # true and keep the best-effort tree (libxml2
      # XML_PARSE_RECOVER semantics — mismatched closers close
      # intermediates, unclosed elements close at EOF) instead of
      # the rescue-to-empty fallback. The kwarg probe pairs the
      # floor (a binding without the kwarg cannot arm).
      RECOVER_MODE =
        ::Leptris::XML::ParseOptions.instance_method(:initialize)
          .parameters.any? { |_, key| key == :recover }

      # moxml#375 — the element-attribute snapshot (binding
      # 1.9.353.0, engine leptris#1689): every attribute's
      # qualified name and value in ONE crossing, replacing the
      # per-attribute reads behind ::Leptris::XML::Element
      # #attribute_pairs.
      ELEMENT_ATTR_SNAPSHOT =
        ::Leptris::XML::Element.method_defined?(:attributes_snapshot)

      # Markup-accumulating builder face (leptris-ruby#374 lever 2,
      # binding 1.9.313): the DSL accumulates markup in a plain
      # String and ONE native crossing (parse + attach) flushes the
      # whole subtree. See Adapter::Base#builder_face.
      # XSD validation (leptris-ruby tier-1, #1075): the binding's
      # Leptris::XML::XSD faces — >= 1.9.321.0 carries instance
      # validation with accumulated errors (slices 3-4). Face probe
      # pairs the gate (misrelease races — NATIVE_PLAN_STRUCTS
      # lesson).
      NATIVE_XSD =
        defined?(::Leptris::XML::XSD) &&
        ::Leptris::XML::FFI.respond_to?(:leptris_xsd_validate)

      XSD_SUPPORTED = NATIVE_XSD

      # RELAX NG (moxml RelaxNG contract): the binding ships the RNG
      # facade over the engine's Jing-compatible validator.
      RELAXNG_SUPPORTED = begin
        require "leptris/xml/relaxng"
        defined?(::Leptris::XML::RelaxNG) &&
          ::Leptris::XML::RelaxNG.respond_to?(:parse_file)
      rescue LoadError
        false
      end

      # Schema#release (moxml#362.3, binding 1.9.342+): the
      # deterministic drop face — disarms the AutoPointer's GC
      # finalizer and frees now. Face-probed with the version
      # floor (the NATIVE_DOC_ABSORB pairing).
      XSD_RELEASE =
        defined?(::Leptris::XML::XSD::Schema) &&
        ::Leptris::XML::XSD::Schema.method_defined?(:release)

      NATIVE_BUILDER =
        defined?(::Leptris::XML::Builder) &&
        defined?(::Leptris::XML::Document) &&
        ::Leptris::XML::Document.method_defined?(:build)

      # XSLT 1.0/2.0/3.0 through the engine's compiled-stylesheet
      # faces (Moxml::XSLT contract). Top-level parameters are not
      # threaded through the faces yet (leptris-ruby#360) — non-empty
      # params raise Moxml::XsltError.
      XSLT_SUPPORTED = true

      # Defined unconditionally: the body self-guards, and call
      # sites must never depend on the layer having loaded
      # (issue #217 — binding-only installs crashed on the
      # unguarded bridges).
      # Class-body level: a bare @ivar inside `class << self` lands
      # on the singleton's singleton, invisible to the methods at
      # call time (same shape as @native_doc_roots below). Only the
      # no-Ractor-storage fallback uses the class ivar — on Ractor
      # runtimes the registry is Ractor-local and the unshareable
      # Hash must not exist on the class at all.
      unless RactorLocal.available?
        @binding_of = if Context::WEAK_WRAPPERS
                        ObjectSpace::WeakMap.new
                      else
                        {}.compare_by_identity
                      end
      end
      # Strong-mode valve (MRI < 3.4 only): the registry is
      # class-level and per-node, so a hard bound keeps parse-heavy
      # processes flat. A clear re-bridges on the next to_binding —
      # identity loss is the same trade the 65,536 context valve
      # made before the weak registry replaced it.
      BINDING_OF_CAP = 8_192
      BINDING_OF_KEY = :__moxml_leptris_binding_of__
      NATIVE_DOC_ROOTS_KEY = :__moxml_leptris_native_doc_roots__

      # Per-document contract state for lazy identity rows (see
      # identity_state): the state is a two-slot array stored on the
      # binding document's native_cache under DOC_STATE_KEY (the
      # cache's other keys are Integer addresses, so no collision).
      # Flags word:
      #   bit 0  entity-marker bearing (:entity_markers != false)
      #   bit 1  retains native entity references (:keep_entity_refs)
      #   bit 2  children_read splice-safe on this binding
      DOC_STATE_KEY = :__moxml_document_state__
      DOC_STATE_NO_DOCUMENT = [0, nil].freeze
      DOC_STATE_ENTITY_BEARING = 1
      DOC_STATE_KEEP_REFS = 2
      DOC_STATE_SPLICE_SAFE = 4
      DOC_STATE_XPATH_NAME_STALE = 8
      DOC_STATE_CLEAN_FAST = 4 # entity-free (bits 0-1 clear) + splice-safe
      DOC_STATE_ENTITY_BITS =
        [DOC_STATE_ENTITY_BEARING, DOC_STATE_KEEP_REFS].freeze

      class << self
        # The engine capability report (#493): one structured face
        # answering what THIS installed binding+engine serves, queried
        # once at attach — the replacement for the version-gate-
        # constant class. The support faces (xsd, relaxng, xslt,
        # digest) answer even when the floor makes them unconditional —
        # consumers ask for them by name; the internal routing gates
        # the floor made constant are absent by design. Frozen; the
        # keys are the model's capability names.
        #
        # Two versions, never conflated (the binding vendors the
        # engine; the numbers differ): +binding_version+ is the gem's
        # (Leptris::VERSION), +engine_version+ is libleptris's own
        # (the leptris_version() C face, face-probed — nil on a
        # binding without it).
        #
        # Support faces are DESCRIPTOR-AUTHORITATIVE (leptris-ruby#572
        # bridge, engine leptris#1905): a face answers true only when
        # the ENGINE's capability bitset serves it AND the binding
        # exposes it — a face the engine serves but the binding has
        # not bridged is indistinguishable from absent without the
        # bitset. On a binding without the bridge the probe answer
        # stands alone (never narrowed by missing data). The bit
        # values decode the engine's LEPTRIS_CAP_* layout (bits
        # append per the engine's contract; the binding re-encodes
        # nothing, the model names them).
        def capabilities
          snapshot = @capabilities
          return snapshot if snapshot

          if RactorLocal.available? && !RactorLocal.main?
            return RactorLocal.fetch(:__moxml_leptris_capabilities__) do
              build_capabilities
            end
          end

          @capabilities = RactorLocal.shareable(build_capabilities)
        end

        def build_capabilities
          {
            binding_version: ::Leptris::VERSION,
            engine_version:
              (::Leptris::XML::FFI.leptris_version if
                ::Leptris::XML::FFI.respond_to?(:leptris_version)),
            native_read_layer: !NATIVE_READ_LAYER.nil?,
            native_xpath_seams: !NATIVE_XPATH_SEAMS.nil?,
            bulk_xpath_rows: !!BULK_XPATH_ROWS,
            add_element_full: !!ADD_ELEMENT_FULL,
            native_strings_utf8: !NATIVE_STRINGS_UTF8.nil?,
            native_mutations_coherent: !NATIVE_MUTATIONS_COHERENT.nil?,
            native_entity_refs:
              !NATIVE_ENTITY_REFS.nil? && engine_serves?(:entity_ref_nodes),
            native_bulk_fixed: !NATIVE_BULK_FIXED.nil?,
            native_plan_structs: !!NATIVE_PLAN_STRUCTS,
            native_plan_typed: !!NATIVE_PLAN_TYPED,
            digest: !!engine_serves?(:digest),
            xsd: !!XSD_SUPPORTED && engine_serves?(:xsd),
            relaxng: !!RELAXNG_SUPPORTED && engine_serves?(:relaxng),
            xslt: !!XSLT_SUPPORTED && engine_serves?(:xslt),
            byte_offset: ::Leptris::XML::FFI.respond_to?(
              :leptris_node_byte_offset,
            ),
            source_spans: false,
          }.freeze
        end

        # The engine's capability descriptor (raw bitset), or nil on
        # a binding without the bridge. The bit values are the
        # engine's LEPTRIS_CAP_* layout at descriptor version 1 —
        # bits append, so the decode stays valid on later sets.
        ENGINE_CAPS_BITS = {
          digest: 1 << 9,
          xsd: 1 << 10,
          relaxng: 1 << 12,
          xslt: 1 << 14,
          entity_ref_nodes: 1 << 24,
        }.freeze

        def engine_serves?(face)
          descriptor = engine_descriptor
          return true unless descriptor

          descriptor[:caps].anybits?(ENGINE_CAPS_BITS.fetch(face))
        end

        def engine_descriptor
          snapshot = @engine_descriptor
          return snapshot if snapshot

          if RactorLocal.available? && !RactorLocal.main?
            return RactorLocal.fetch(:__moxml_leptris_engine_descriptor__) do
              leptris_capabilities
            end
          end

          @engine_descriptor = RactorLocal.shareable(leptris_capabilities)
        end

        # Leptris::XML.capabilities names the compiled Native module
        # itself and re-raises its NameError on the FFI-only lane; ask
        # only when that module is present.
        def leptris_capabilities
          return unless defined?(::Leptris::XML::Native)

          ::Leptris::XML.capabilities
        end

        # WeakMap registries are main-Ractor state: their semantics
        # under concurrent Ractors are unvalidated (the Ruby 3.4
        # battery crashes in the concurrent example). Workers keep
        # the strong identity Hash, like every non-3.4 runtime.
        def weak_registries?
          Context::WEAK_WRAPPERS &&
            !(RactorLocal.available? && !RactorLocal.main?)
        end

        # WeakMap has no #clear — 0.5.100's valve crashed every parse
        # crossing the cap on 3.4+ (NoMethodError). Replace the
        # registry wholesale, type-preserving: the WeakMap flavor
        # stays weak, the strong Hash keeps compare_by_identity.
        def fresh_node_registry
          if weak_registries?
            ObjectSpace::WeakMap.new
          else
            {}.compare_by_identity
          end
        end

        # native -> bridged binding node. The bridge object is
        # identity-stable for the native's lifetime (the binding's
        # per-document wrap cache), so repeat bridges — the write
        # loop on a factory-created element, re-accessed attribute
        # lists — skip the document resolution and pointer wrap.
        # Binding node for any native: identity for binding nodes
        # (and on installs without the native layer — the constant
        # check short-circuits), a Node.wrap over the shared C
        # pointer for NativeNodes.
        def xsd_compile(schema_source)
          unless XSD_SUPPORTED
            raise Moxml::NotImplementedError,
                  "XSD validation requires the leptris 1.9.321+ engine"
          end

          ::Leptris::XML::XSD.compile(schema_source)
        end

        def xsd_handle_match?(handle)
          defined?(::Leptris::XML::XSD::Schema) &&
            handle.is_a?(::Leptris::XML::XSD::Schema)
        end

        def xsd_compile_file(path)
          unless XSD_SUPPORTED && ::Leptris::XML::XSD.respond_to?(:compile_file)
            raise Moxml::NotImplementedError,
                  "XSD validation requires the leptris 1.9.326+ engine"
          end

          ::Leptris::XML::XSD.compile_file(path)
        end

        # Schema-set compilation (leptris 1.9.387, moxml#483 item 4):
        # every document compiles into one schema, so imports resolve
        # across the set and substitution-group members declared in
        # importing documents are visible to the head's content
        # models. Path-sourced only — the engine face reads files.
        def xsd_compile_set(paths)
          unless XSD_SUPPORTED &&
              defined?(::Leptris::XML::XSD::Schema) &&
              ::Leptris::XML::XSD::Schema.respond_to?(:compile_set)
            raise Moxml::NotImplementedError,
                  "Schema-set compilation requires the leptris 1.9.387+ " \
                  "engine (the compile_set face)"
          end

          ::Leptris::XML::XSD.compile_set(paths)
        end

        def relaxng_compile(schema_source)
          unless RELAXNG_SUPPORTED
            raise Moxml::NotImplementedError,
                  "RELAX NG validation requires a leptris binding with the RNG face"
          end

          ::Leptris::XML::RelaxNG.parse(schema_source)
        rescue ::Leptris::XML::Error => e
          raise Moxml::ValidationError.new(
            "RELAX NG schema parse failed: #{e.message}",
          )
        end

        def relaxng_compile_file(path)
          unless RELAXNG_SUPPORTED
            raise Moxml::NotImplementedError,
                  "RELAX NG validation requires a leptris binding with the RNG face"
          end

          ::Leptris::XML::RelaxNG.parse_file(path)
        rescue ::Leptris::XML::Error => e
          raise Moxml::ValidationError.new(
            "RELAX NG schema parse failed: #{e.message}",
          )
        end

        def relaxng_validate_errors(handle, document)
          handle.validate_errors(to_binding(document))
        end

        def relaxng_valid?(handle, document)
          handle.valid?(to_binding(document))
        end

        def xsd_declarations(xsd_handle)
          xsd_handle.declaration_count
        end

        def xsd_release(xsd_handle)
          return false unless XSD_RELEASE

          xsd_handle.release
        end

        # moxml#460 item 2: the ENGINE's effective version (the
        # authoritative source — it gates the 1.1 semantics). Nil
        # when the binding predates the face (fall back to the
        # rules heuristic on the facade side).
        def xsd_version(xsd_handle)
          return nil unless defined?(::Leptris::XML::XSD::Schema) &&
            xsd_handle.is_a?(::Leptris::XML::XSD::Schema) &&
            xsd_handle.respond_to?(:version)

          xsd_handle.version
        rescue ::Leptris::XML::Error
          nil
        end

        # moxml#460/#1841: the engine's structured report — one
        # {kind:, component:, line:, column:, message:} hash per
        # finding. Nil when the binding predates the face.
        def xsd_structured_errors(xsd_handle, doc)
          return nil unless defined?(::Leptris::XML::XSD::Schema) &&
            xsd_handle.is_a?(::Leptris::XML::XSD::Schema) &&
            (xsd_handle.respond_to?(:structured_errors) ||
             xsd_handle.respond_to?(:structured_errors, true))

          xsd_handle.structured_errors(doc)
        rescue ::Leptris::XML::Error
          nil
        end

        def xsd_compile_error(xsd_handle)
          xsd_handle.error
        end

        def xsd_simple_valid?(xsd_handle, type_name, lexical)
          xsd_handle.simple_valid?(type_name, lexical)
        end

        def xsd_content_valid?(xsd_handle, element_name, children)
          # The binding reads each child's name + effective
          # namespace through its own node API (c_ptr) — bridge to
          # the binding's nodes. 1.9.374+ mints registered klasses
          # at create, so children arrive as Identity wrappers whose
          # .native is self (no c_ptr); to_binding hands back the
          # binding node whatever the wrapper flavor.
          xsd_handle.content_valid?(
            element_name, children.map { |c| to_binding(c.native) }
          )
        end

        def xsd_validate(xsd_handle, native_document)
          # +xsd_handle+ is the binding's Leptris::XML::XSD::Schema;
          # validate_errors takes the binding document. Entries are
          # the #362.2 ValidationError contract; the engine payload
          # is message strings today (line/column/path ride
          # leptris-ruby#419 — the mapping fills them the day the
          # binding exposes them).
          doc = if native_document.is_a?(::Leptris::XML::Document)
                  native_document
                else
                  to_binding(native_document)
                end
          structured = defined?(::Leptris::XML::XSD::ValidationError)
          xsd_handle.validate_errors(doc).map do |entry|
            if structured &&
                entry.is_a?(::Leptris::XML::XSD::ValidationError)
              Moxml::XSD::ValidationError.new(
                message: entry.message, line: entry.line,
                column: entry.column, path: entry.path
              )
            else
              Moxml::XSD::ValidationError.new(message: entry.to_s)
            end
          end
        end

        def builder_face(native_document)
          return nil unless NATIVE_BUILDER && NATIVE_READ_LAYER

          doc = if native_document.is_a?(NN)
                  to_binding(native_document)
                else
                  native_document
                end
          ::Leptris::XML::Builder.new(doc)
        end

        def mark_entity_markers(native_document)
          doc = binding_document_for_state(native_document)
          return unless doc

          set_entity_markers(doc, true)
          bump_serialize_generation
        end

        # Per-document contract state for lazy identity rows. The state
        # lives on the binding document's own native_cache under a
        # Symbol key (native_cache's address keys are Integers, so no
        # collision) and is shared by every identity row of the
        # document by reference:
        #
        #   state[0] — flags word:
        #     bit 0  entity-marker bearing (:entity_markers != false;
        #            conservative default for an unrecorded document)
        #     bit 1  retains native entity references (:keep_entity_refs)
        #     bit 2  children_read splice-safe on this binding
        #   state[1] — facade Context
        #
        # Every flag write goes through set_entity_markers /
        # set_keep_entity_refs so the word never drifts from the
        # document's attachments; rows read it by reference, so a flip
        # needs no per-wrapper stamp invalidation. The state dies with
        # the binding document, like the attachment record.
        def binding_document_for_state(native_document)
          if native_document.is_a?(::Leptris::XML::Document)
            native_document
          elsif native_document.is_a?(NN)
            native_document.native_document
          elsif native_document.is_a?(::Moxml::Node)
            native = native_document.native
            native if native.is_a?(::Leptris::XML::Document)
          elsif NATIVE_READ_LAYER
            to_binding(native_document)
          end
        rescue ::Leptris::XML::Error, NoMethodError
          nil
        end

        def attachment_document_flags(doc)
          flags = 0
          flags |= DOC_STATE_ENTITY_BEARING unless
            attachments.get(doc, :entity_markers) == false
          flags |= DOC_STATE_KEEP_REFS if
            attachments.get(doc, :keep_entity_refs) == true
          flags |= DOC_STATE_SPLICE_SAFE if children_read_splice_safe?
          flags |= DOC_STATE_XPATH_NAME_STALE if
            attachments.get(doc, :xpath_name_stale)
          flags
        end

        def identity_state(node)
          doc = node.native_document
          return DOC_STATE_NO_DOCUMENT unless doc

          cache = doc.native_cache
          state = cache[DOC_STATE_KEY]
          return state if state

          state = [attachment_document_flags(doc), nil]
          cache[DOC_STATE_KEY] = state
          state
        end

        # Called when a Document wrapper is built: records the context
        # and seeds the flags from the current attachments.
        def register_document_state(native_document, context)
          return unless NATIVE_READ_LAYER

          doc = binding_document_for_state(native_document)
          return unless doc.is_a?(::Leptris::XML::Document)

          cache = doc.native_cache
          state = cache[DOC_STATE_KEY]
          if state
            state[1] = context if context
          else
            cache[DOC_STATE_KEY] = [attachment_document_flags(doc), context]
          end
          doc
        rescue ::Leptris::XML::Error, NoMethodError
          nil
        end

        def set_entity_markers(native_document, value)
          doc = binding_document_for_state(native_document)
          return unless doc

          attachments.set(doc, :entity_markers, value)
          update_document_state_flag(doc, DOC_STATE_ENTITY_BEARING, value != false)
        end

        def set_keep_entity_refs(native_document, value)
          doc = binding_document_for_state(native_document)
          return unless doc

          attachments.set(doc, :keep_entity_refs, value)
          update_document_state_flag(doc, DOC_STATE_KEEP_REFS, value == true)
        end

        def update_document_state_flag(doc, bit, on)
          return unless NATIVE_READ_LAYER

          state = doc.native_cache[DOC_STATE_KEY]
          return unless state

          flags = state[0]
          was_on = flags.anybits?(bit)
          state[0] = on ? (flags | bit) : (flags & ~bit)
          # A clean-parsed document that later becomes entity-bearing
          # (moved markers, retained entity references) invalidates the
          # hot classes' raw text reader: the hot classes exist only
          # for entity-free parses, and their fast text reader skips
          # the marker restore. Removing the hot reader restores the
          # inherited state-checked Element#text for every wrapper.
          if on && !was_on &&
              DOC_STATE_ENTITY_BITS.include?(bit) &&
              !(RactorLocal.available? && !RactorLocal.main?)
            deopt_hot_text!
          end
        end

        def to_binding(node)
          return node unless NATIVE_READ_LAYER &&
            (node.is_a?(::Leptris::XML::NativeNode) ||
             node.is_a?(AddressNode))

          # AddressNode tokens live in the document's attachment cache;
          # memoizing the bridge on the token would pin the document
          # through the bridge's own document reference (#1057). Native
          # nodes keep the per-node memo (it dies with the node — no
          # extra pinning); tokens use the binding wrapper cache and the
          # weak registry instead.
          memoize = !node.is_a?(AddressNode)
          if memoize &&
              node.instance_variable_defined?(:@moxml_binding_node)
            cached = node.instance_variable_get(:@moxml_binding_node)
            return cached if cached
          end

          # The registry memo is a fast path: the binding's own
          # per-document wrap cache already answers the same bridge for
          # the same pointer, which is what makes the bridge
          # identity-stable. On the strong engines (workers, and every
          # runtime where Context::WEAK_WRAPPERS is false) a
          # class-level memo pins every bridged native — and, through
          # it, its document — for the process (lutaml#1352), so the
          # memo is used only where the registry is weak.
          if weak_registries?
            bridged = binding_registry[node]
            if bridged
              node.instance_variable_set(:@moxml_binding_node, bridged) if memoize
              return bridged
            end
          end

          doc = node.is_a?(AddressNode) ? node.document : doc_for(node)
          ptr = ::FFI::Pointer.new(node.address)
          bridged = ::Leptris::XML::Node.wrap(ptr, doc)
          if memoize && !bridged.nil?
            node.instance_variable_set(:@moxml_binding_node, bridged)
          end
          if weak_registries?
            registry = binding_registry
            if registry.size >= BINDING_OF_CAP
              reset_binding_registry!
              registry = binding_registry
            end
            registry[node] = bridged unless bridged.nil?
          end
          bridged
        end

        def binding_registry
          if RactorLocal.available?
            RactorLocal.fetch(BINDING_OF_KEY) { fresh_node_registry }
          else
            @binding_of
          end
        end

        def reset_binding_registry!
          if RactorLocal.available?
            RactorLocal.store(BINDING_OF_KEY, fresh_node_registry)
          else
            @binding_of = fresh_node_registry
          end
        end
      end

      class << self
        # These three live OUTSIDE the NATIVE_READ_LAYER gate:
        # ungated methods (register_mint_klasses!, the
        # create/register seams) and the specs' singleton const_get
        # read them, and on the FFI-only lane the gate's Identity
        # classes do not exist. NATIVE_MUTATIONS_COHERENT is false
        # without the native layer, so all three evaluate false
        # there.
        NATIVE_IDENTITY = NATIVE_MUTATIONS_COHERENT

        NATIVE_C_MINT = NATIVE_IDENTITY

        NATIVE_KLASS_CHILDREN = NATIVE_IDENTITY
      end

      if NATIVE_READ_LAYER
        # root NativeNode -> binding document (recorded at #root
        # mint; the native layer exposes no document accessor). The
        # class ivar is the no-Ractor-storage fallback only; on
        # Ractor runtimes the registry is Ractor-local.
        unless RactorLocal.available?
          @native_doc_roots = if Context::WEAK_WRAPPERS
                                ObjectSpace::WeakMap.new
                              else
                                {}.compare_by_identity
                              end
        end
        # Same strong-mode valve, keyed per document root (tiny).
        NATIVE_DOC_ROOTS_CAP = 1_024

        class << self
          # Extend-in-place mint (#230 stage 2): a TypedData native
          # carries the contract modules on itself — the wrapper layer's
          # 3-4 Ruby frames collapse to the module call over the C
          # method. @native is self; every adapter method that accepts
          # a native already handles NativeNode receivers.
          # Identity mode v2 (#230): wrapper classes SUBCLASS the
          # TypedData native and include the contract modules, and
          # NativeNode.from honors its receiver (klass-injection,
          # 1.9.174.4+): the C wrap mints our class directly — no
          # Ruby-level extend (the v1 extend mint regressed the
          # pipeline 4x; this is the same TypedData wrap the base
          # mint pays). @native is self; the adapter's C-surface
          # bind_calls accept these receivers (they are NativeNode
          # instances). The hot bare reads super into the C methods
          # (exact-name = the bare-name contract).
          module Identity
            # The C faces are captured before the contract modules
            # shadow them — alias copies bind at this point, so the
            # overrides below plain-dispatch the native reads
            # (leptris-ruby#463 completed the surface: every contract
            # face is a C method at 50-84ns).
            # Lazy identity contract (structural-perf): rows handed out
            # by the C mint and children_read are identity wrappers with
            # NO Ruby ivars until a caller touches them. @native is self
            # (unset = self), the adapter is the class itself, and the
            # context plus document-level entity flags come from the
            # document's shared contract state (registered when the
            # Document wrapper is built, updated on every flag flip) —
            # so a fresh row answers the full node contract without an
            # ivar table allocation.
            module LazyContract
              def native
                @native || self
              end

              def adapter
                ::Moxml::Adapter::Leptris
              end

              def context
                @context || ::Moxml::Adapter::Leptris.identity_state(self)[1]
              end

              def identity_native?
                native.equal?(self)
              end

              def entity_bearing?
                ::Moxml::Adapter::Leptris.identity_state(self)[0]
                  .anybits?(::Moxml::Adapter::Leptris::DOC_STATE_ENTITY_BEARING)
              end

              def entity_marker_key
                return @entity_marker_key if defined?(@entity_marker_key) &&
                  @entity_marker_key

                doc = native_document
                @entity_marker_key =
                  ::Moxml::Adapter::Leptris.entity_marker_key(doc)
              end
            end

            ELEMENT = Class.new(::Leptris::XML::NativeNode) do
              alias_method :native_name, :name
              # Unshadowed element-children face: Element#elements
              # aliases the contract #element_children onto #elements,
              # so the bulk C face is captured before the includes.
              alias_method :native_element_children, :element_children
              # The C nn_document (the BINDING document handle) is
              # captured before Moxml::Node#document shadows it —
              # the construction fast path needs the binding doc,
              # not a facade wrapper (TODO.sota/04 bridge tax).
              alias_method :native_document, :document
              include ::Moxml::Node
              include ::Moxml::Element
              include LazyContract

              def node_type_cached
                :element
              end
              private :node_type_cached

              # Memo form kept: a warm read is an ivar hit (~30ns
              # vs the C call's 84ns); the cold read drops the
              # adapter round-trip and its PI-check bind_call.
              def name
                @name ||= native_name
              end

              # Element#text fast path: the C text_read face serves the
              # aggregated text from the binding's version-stamped read
              # memo (no allocation, no adapter crossing, no per-wrapper
              # ivar memo for the common entity-free document — the
              # wrapper stays ivar-free through a walk). Entity-bearing
              # documents take the generic contract (memo + restore).
              def text
                doc = native_document
                state = doc &&
                  doc.native_cache[::Moxml::Adapter::Leptris::DOC_STATE_KEY]
                state ||= ::Moxml::Adapter::Leptris.identity_state(self)
                return super if state[0].anybits?(1)

                text_read
              end

              # Element-only children on a clean document: the subtree
              # prime already memoized this element's child array
              # (children_read), and every element-kind child is an
              # identity wrapper carrying Moxml::Element — so the
              # elements face filters that memo instead of paying the
              # C element-children crossing's per-call buffer fetch.
              # The same mutation clock gates the memo; documents that
              # are not clean take the generic contract.
              def elements
                doc = native_document
                state = doc &&
                  doc.native_cache[::Moxml::Adapter::Leptris::DOC_STATE_KEY]
                state ||= ::Moxml::Adapter::Leptris.identity_state(self)
                unless (state[0] & 7) ==
                    ::Moxml::Adapter::Leptris::DOC_STATE_CLEAN_FAST
                  return super
                end

                ctx = state[1]
                return super unless ctx

                generation = ctx.children_generation
                if @elements_gen != generation
                  @elements = nil
                  @elements_gen = generation
                end
                return @elements if @elements

                kids = children_read
                rows = if kids.all?(::Moxml::Element)
                         kids
                       else
                         kids.grep(::Moxml::Element)
                       end
                @elements = NodeSet::IdentityRowSet.new(rows, ctx, self)
              end
            end
            TEXT = Class.new(::Leptris::XML::NativeNode) do
              alias_method :native_content, :content
              alias_method :native_document, :document
              include ::Moxml::Node
              include ::Moxml::Text
              include LazyContract

              def node_type_cached
                :text
              end
              private :node_type_cached

              # Text#content's memo + entity restore and raw_content's
              # re-key are the contract; the backing read drops the
              # adapter round-trip (dispatch + is_a? + bind_call) for
              # the C face.
              alias_method :backing_content, :native_content
            end
            CDATA = Class.new(::Leptris::XML::NativeNode) do
              alias_method :native_content, :content
              alias_method :native_document, :document
              include ::Moxml::Node
              include ::Moxml::Cdata
              include LazyContract

              def node_type_cached
                :cdata
              end
              private :node_type_cached

              def content
                native_content
              end
            end
            COMMENT = Class.new(::Leptris::XML::NativeNode) do
              alias_method :native_content, :content
              alias_method :native_document, :document
              include ::Moxml::Node
              include ::Moxml::Comment
              include LazyContract

              def node_type_cached
                :comment
              end
              private :node_type_cached

              # The nil bridge stays for floor-admitted bindings
              # where the native face answers nil for comment-kind
              # (leptris-ruby#313).
              def content
                content = native_content
                return ::Moxml::Adapter::Leptris.to_binding(self).content if content.nil?

                content
              end
            end
            PROCESSING_INSTRUCTION = Class.new(::Leptris::XML::NativeNode) do
              alias_method :native_content, :content
              alias_method :native_document, :document
              include ::Moxml::Node
              include ::Moxml::ProcessingInstruction
              include LazyContract

              def node_type_cached
                :processing_instruction
              end
              private :node_type_cached

              # Same nil bridge as Comment (leptris-ruby#344); the
              # separating whitespace after the target is not content
              # (uniform PI semantics, TODO.sota/02).
              def content
                content = native_content
                if content.nil?
                  return ::Moxml::Adapter::Leptris.to_binding(self)
                      .content.to_s
                      .sub(Moxml::RactorLocal.regexp(/\A\s+/), "")
                end

                content.sub(Moxml::RactorLocal.regexp(/\A\s+/), "")
              end
            end

            TYPES = {
              element: ELEMENT,
              text: TEXT,
              cdata: CDATA,
              comment: COMMENT,
              processing_instruction: PROCESSING_INSTRUCTION,
            }.freeze

            # Hot-read face selection: bindings >= 1.9.194.1 carry
            # unshadowed aliases (attr_read/text_read) that plain
            # dispatch reaches at method-cache cost — beats
            # UnboundMethod#bind_call (~86ns) on every bare read.
            ELEMENT_CONTRACT_READ =
              RactorLocal::MethodProxy.for(::Moxml::ElementBehavior, :[])

            # Bindings >= 1.9.194.1 (the floor) carry unshadowed

            module Reads
              # Document-level traversal facts in the stamp shape the
              # prewrapped traversal and the embedded contract slots
              # (leptris-ruby#808) carry:
              #   (generation << 2) | (entity_bearing ? 2 : 0) |
              #                        (keep_entity_refs ? 1 : 0)
              # Derived from the document's shared contract state, so
              # a flag flip is visible by reference without a
              # per-wrapper stamp write.
              def doc_state_stamp(gen = ::Moxml::Adapter::Leptris.serialize_generation)
                flags = ::Moxml::Adapter::Leptris.identity_state(self)[0]
                bearing =
                  flags.anybits?(::Moxml::Adapter::Leptris::DOC_STATE_ENTITY_BEARING)
                keep =
                  flags.anybits?(::Moxml::Adapter::Leptris::DOC_STATE_KEEP_REFS)
                (gen << 2) | (bearing ? 2 : 0) | (keep ? 1 : 0)
              end

              # Document-state stamp slot: plain wrappers keep it in an
              # ivar; the Embedded module overrides these with the
              # native struct slot (leptris-ruby#808), so a cold-walk
              # wrapper takes no Ruby ivar table.
              def embedded_doc_stamp
                @doc_entity_stamp
              end

              def embedded_doc_stamp=(value)
                @doc_entity_stamp = value
              end

              # Marker presence is a document-level fact held in the
              # document's shared contract state: one array slot read
              # by reference, no per-wrapper stamp ivar and no
              # generation hop. A flag flip updates the word every
              # identity row already points at.
              def doc_entity_bearing?
                ::Moxml::Adapter::Leptris.identity_state(self)[0]
                  .anybits?(::Moxml::Adapter::Leptris::DOC_STATE_ENTITY_BEARING)
              end

              # The verdict in the stamp shape the generic prewrapped
              # adoption compares.
              def doc_entity_stamp
                ::Moxml::Adapter::Leptris.identity_state(self)[0] &
                  ::Moxml::Adapter::Leptris::DOC_STATE_ENTITY_BEARING
              end

              def inherit_document_state(_parent, _stamp = nil)
                # Document-level state is read by reference from the
                # document's shared contract state; nothing to copy
                # per wrapper.
              end

              def [](key)
                if key.is_a?(String) && !key.include?(":")
                  # Uncached address read: the C attribute face
                  # (attr_read) memoizes per-name values in a hash
                  # stamped with the document version, and a miss
                  # after a mutation re-stamps the whole stale hash
                  # (leptris native.c nn_attribute), resurrecting
                  # deleted attribute values. fast_attribute reads
                  # the live tree.
                  value = ::Leptris::XML::Native.fast_attribute(
                    address, key
                  )
                  return value unless value.is_a?(String)
                  # Data fast path: restore_entities is the identity
                  # for a UTF-8 string with neither marker spelling,
                  # so skip the document-state lookup (a Ractor-local
                  # read per bare attribute read).
                  if value.encoding == Encoding::UTF_8 &&
                      !value.include?(::Moxml::Entity::MARKER) &&
                      !value.include?("&#xFFFC;")
                    return value
                  end
                  return value unless doc_entity_bearing?

                  return ::Moxml::Adapter::Leptris.restore_entities(
                    value, ::Moxml::Adapter::Leptris.native_entity_marker_key(self)
                  )
                end

                ELEMENT_CONTRACT_READ.bind_call(self, key)
              end

              def text
                value = text_read
                return value unless value.is_a?(String)
                if value.encoding == Encoding::UTF_8 &&
                    !value.include?(::Moxml::Entity::MARKER) &&
                    !value.include?("&#xFFFC;")
                  return value
                end
                return value unless doc_entity_bearing?

                ::Moxml::Adapter::Leptris.restore_entities(
                  value, ::Moxml::Adapter::Leptris.native_entity_marker_key(self)
                )
              end

              # C hot element `text` fallback (leptris-ruby#808): the
              # C face handles the marker-free UTF-8 branch inline and
              # delegates the entity-bearing / non-UTF-8 cases here.
              alias_method :__text_ruby, :text
            end
            ELEMENT.include(Reads)
            TEXT.include(Reads)

            # leptris-ruby#503: name_read joins attr_read/text_read as
            # the unshadowed contract faces. With them, the hot reads
            # plain-dispatch the C faces (one Ruby frame over the
            # ~45ns native call) instead of the adapter bind_call
            # crossing. Face-probed — older bindings keep the
            # adapter paths. The memos ride the existing
            # invalidation: name= and clear_native_memo! clear
            # @name, content= clears @content.
            if NN.method_defined?(:name_read)
              module ContractReads
                def name
                  @name ||= name_read
                end
              end
              ELEMENT.include(ContractReads)
            end

            if NN.method_defined?(:text_read)
              module TextContractReads
                # Content memo stays (a repeated read is an ivar hit);
                # the entity verdict comes from the shared document
                # state instead of a per-wrapper generation stamp.
                def content
                  value = @content
                  return value if value

                  value = text_read
                  flags = ::Moxml::Adapter::Leptris.identity_state(self)[0]
                  if flags.anybits?(
                    ::Moxml::Adapter::Leptris::DOC_STATE_ENTITY_BEARING,
                  )
                    value = ::Moxml::Adapter::Leptris.restore_entities(
                      value, ::Moxml::Adapter::Leptris.native_entity_marker_key(self)
                    )
                  end
                  @content = value
                end
              end
              TEXT.include(TextContractReads)
            end

            # leptris-ruby#507: children_read joins the alias set. The
            # generation-checked memo STAYS — re-walks of the same
            # document are the common harness/consumer shape and the
            # memo serves them allocation-free (dropping it regressed
            # the walk 2x in GC). Only the MISS gets cheaper: the
            # klass-children face plain-dispatches and returns the
            # already-minted wrappers, so the adapter crossing
            # (bind_call + to_a + keep-refs probe) drops out, and
            # entity-marker documents take super for the split.
            # NOTE (address-lane verdict, #531): the token arm was
            # tried HERE and measured — tokens cannot serve the
            # wrapper walk without breaking the klass-propagating
            # identity contract (children vs element_children mint
            # different wrapper classes for the same C node) and the
            # wrapper lifecycle (tokens pin the binding document, so
            # dropped documents stop releasing wrappers). The C-side
            # klass-injected native cache is the walk lane; the
            # address faces serve direct adapter consumers.
            if NN.method_defined?(:children_read)
              module ChildReads
                # Clean-document fast lane: the shared state word says
                # entity-free, no retained entity refs, splice-safe on
                # this binding — hand the C children array to NodeSet
                # as lazy identity rows (no per-child adoption or
                # priming; wrappers materialize on access). Every other
                # document state takes the generic path.
                def children
                  doc = native_document
                  state = doc &&
                    doc.native_cache[::Moxml::Adapter::Leptris::DOC_STATE_KEY]
                  state ||= ::Moxml::Adapter::Leptris.identity_state(self)
                  if (state[0] & 7) ==
                      ::Moxml::Adapter::Leptris::DOC_STATE_CLEAN_FAST
                    NodeSet::IdentityRowSet.new(children_read, state[1], self)
                  else
                    super
                  end
                end

                # Ruby fallback for the C hot children face
                # (leptris-ruby#808): the generic NodeBehavior children
                # contract owns the entity-bearing adapter split.
                def __children_ruby
                  __generic_children
                end
              end
              ELEMENT.include(ChildReads)
              TEXT.include(ChildReads)
            end

            # Embedded contract state (leptris-ruby#808): the walk
            # contract's per-wrapper state (native self, context,
            # adapter, node type, parent link, document-state stamp,
            # children memo and its generation) lives in the C native
            # struct, reached through the binding's contract_* faces.
            # A TypedData wrapper takes no Ruby ivar table, so the cold
            # walk allocates only wrappers, child arrays, NodeSets and
            # text strings. Face-probed: older bindings keep the
            # NodeBehavior ivar protocol unchanged.
            if NN.method_defined?(:contract_prime)
              module Embedded
                # Slot-first readers with the legacy ivar fallback: a
                # few C build/xpath faces prime @native/@context/@adapter
                # ivars directly (kept for consumer compatibility), so
                # a wrapper primed by those still answers here.
                def primed?
                  contract_primed? || instance_variable_defined?(:@context)
                end

                def native
                  v = contract_native
                  v.nil? ? (@native || self) : v
                end

                def native=(new_native)
                  contract_native_set(new_native)
                end

                def context
                  v = contract_context
                  v.nil? ? (@context || ::Moxml::Adapter::Leptris.identity_state(self)[1]) : v
                end

                def adapter
                  a = contract_adapter
                  a = @adapter if a.nil?
                  a || context&.config&.adapter || ::Moxml::Adapter::Leptris
                end

                def prime_contract(native, context, adapter = nil,
                                   node_type = nil)
                  contract_prime(context, adapter)
                  contract_native_set(native) unless native.equal?(self)
                  contract_node_type_set(node_type) unless node_type.nil?
                  self
                end

                def parent_node
                  contract_parent
                end

                def parent_node=(node)
                  contract_parent_set(node)
                end

                def children_memo
                  contract_children
                end

                def children_memo=(value)
                  contract_children_set(value)
                end

                def children_memo_clear
                  contract_children_set(nil)
                end

                def children_gen
                  contract_children_gen
                end

                def children_gen=(value)
                  contract_children_gen_set(value)
                end

                def embedded_doc_stamp
                  contract_stamp
                end

                def embedded_doc_stamp=(value)
                  contract_stamp_set(value)
                end

                private

                def node_type_cached
                  t = contract_node_type
                  return t unless t.nil?

                  t = adapter.node_type(native)
                  contract_node_type_set(t) unless t.nil?
                  t
                end
              end
              ELEMENT.include(Embedded)
              TEXT.include(Embedded)
              CDATA.include(Embedded)
              COMMENT.include(Embedded)
              PROCESSING_INSTRUCTION.include(Embedded)
            end
          end

          # leptris-ruby#246 klass-propagating reads: the read
          # family (children/element_children/next_sibling/parent)
          # mints the mapped subclass per kind, so children arrive
          # already carrying the contract — wrap_native's is_a?
          # guard short-circuits and the per-visit from() mint
          # (the second allocation of the pair) drops out. Kind
          # order is the C layer's node-type ints: element, text,
          # comment, cdata, pi.
          # C-side wrapper mint (leptris-ruby#340, bindings >= 1.9.255.2):
          # Document#register_wrapper_klasses makes the binding's walk
          # cache mint the registered consumer classes, and
          # create_element_with_attrs_wrapped mints the wrapper in the
          # same construction crossing. moxml registers the Identity
          # classes — walked and built nodes arrive already carrying the
          # contract, and the Ruby shell mint drops out entirely
          # (moxml#288: the entire remaining walk/build gap).
          if NATIVE_KLASS_CHILDREN
            kind_classes = [
              Identity::ELEMENT,
              Identity::TEXT,
              Identity::COMMENT,
              Identity::CDATA,
              Identity::PROCESSING_INSTRUCTION,
            ]
            kind_classes.each do |klass|
              klass.install_child_klasses(kind_classes)
            end
          end

          def wrap_native(node, type, _context)
            return nil unless NATIVE_IDENTITY &&
              node.is_a?(::Leptris::XML::NativeNode)

            # from() registers in the shared address-keyed native
            # cache, so later canonical/bulk mints hand OUR instance
            # back — a native already carrying the contract IS the
            # wrapper; minting again would loop per access.
            return node if node.is_a?(::Moxml::Node)

            klass = Identity::TYPES[type]
            return nil unless klass

            doc = doc_for(node)
            return nil unless doc

            klass.from(doc, node)
          end

          NATIVE_C_WALK =
            defined?(::Leptris::XML::NativeNode)

          # One C visit walk (TODO.perf/27: post-order/abort state in
          # the C callback, rb_yield direct — no FFI closure per
          # node) instead of per-level children walks. Pre-order via
          # entering; depth 0 is the receiver and stays unyielded.
          def walk_descendants(native, context, &block)
            return nil unless NATIVE_C_WALK

            root = to_binding(native)
            # The C subtree walk starts at an Element: the leptris
            # binding exposes `visit` on Element, not Document. A
            # Document receiver uses the recursive children fallback
            # in NodeBehavior#each_node.
            return nil unless root.is_a?(::Leptris::XML::Element)

            # Buffer the walk before yielding: non-local exits
            # (throw/break) and exceptions must not unwind through the
            # C visit callback (leptris-ruby#732).
            nodes = []
            root.visit do |node, entering, depth|
              if entering && depth.positive?
                nodes << wrap_binding_node(node, context)
              end
            end
            nodes.each(&block)
          end

          # Fast mint for walk-yielded binding nodes (#312): one
          # class-keyed hash answers wrapper class AND type — the
          # generic wrap path's node_type probe, wrap_native detour,
          # type map, and tap all drop out. Identity rides the
          # @moxml_wrapper ivar (cache-stable nodes, #270).
          IDENTITY_WALK_TYPE = {
            Identity::ELEMENT => :element,
            Identity::TEXT => :text,
            Identity::CDATA => :cdata,
            Identity::COMMENT => :comment,
            Identity::PROCESSING_INSTRUCTION =>
              :processing_instruction,
          }.freeze

          # Ruby 4.1 refuses a constant read from a worker Ractor unless
          # the whole object graph is shareable: the entries are frozen
          # too, not just the table (#807).
          BINDING_FAST_WRAP = {
            ::Leptris::XML::Element =>
              [Moxml::Wrappers::Element, :element].freeze,
            ::Leptris::XML::Text => [Moxml::Wrappers::Text, :text].freeze,
            ::Leptris::XML::CDATA =>
              [Moxml::Wrappers::Cdata, :cdata].freeze,
            ::Leptris::XML::Comment =>
              [Moxml::Wrappers::Comment, :comment].freeze,
            ::Leptris::XML::ProcessingInstruction =>
              [Moxml::Wrappers::ProcessingInstruction,
               :processing_instruction].freeze,
          }.freeze

          def wrap_binding_node(node, context)
            cached = node.instance_variable_get(:@moxml_wrapper)
            return cached if cached

            # C-mint (#340): registered walks mint the Identity
            # classes, which already carry the contract — the node
            # IS the wrapper. Prime in place with a self-marker
            # (never a shell, never the WeakMap round trip).
            if NATIVE_C_MINT && node.is_a?(::Moxml::Node)
              # #340 admits ANY NativeNode subclass as a registered
              # wrapper klass, and consumers register their own
              # (define_hot_readers subclasses, leptris-ruby#629) —
              # the exact-class hash answers only the Identity
              # originals, so a subclass minted nil here and every
              # walk-yielded node dropped from results (XPath
              # answered zero rows with subclasses registered).
              # Resolve the kind subclass-aware; the hash still
              # serves the exact originals without the ladder.
              type = IDENTITY_WALK_TYPE[node.class]
              unless type
                type = case node
                       when Identity::ELEMENT
                         :element
                       when Identity::TEXT
                         :text
                       when Identity::CDATA
                         :cdata
                       when Identity::COMMENT
                         :comment
                       when Identity::PROCESSING_INSTRUCTION
                         :processing_instruction
                       end
                return nil unless type
              end

              node.prime_contract(node, context, self, type)
              node.instance_variable_set(:@moxml_wrapper, node)
              return node
            end

            entry = BINDING_FAST_WRAP[node.class]
            return nil unless entry

            wrapper = entry[0].new(node, context, self, entry[1])
            node.instance_variable_set(:@moxml_wrapper, wrapper)
            wrapper
          end

          # The registry is the pre-1.9.163.5 document lookup (doc_for
          # climbs to the root and reads it). Where the native layer
          # exposes the owning document (NATIVE_MUTATIONS_COHERENT),
          # doc_for never reads it, and on the strong engines
          # (Context::WEAK_WRAPPERS false) every recorded
          # binding document pinned its whole native tree for the
          # process, up to the wholesale cap — a parse-and-drop
          # workload retained every document it parsed (lutaml#1352).
          def record_native_doc(root_native, doc)
            return if NATIVE_MUTATIONS_COHERENT

            registry = native_doc_roots_registry
            if registry.size >= NATIVE_DOC_ROOTS_CAP
              reset_native_doc_roots_registry!
              registry = native_doc_roots_registry
            end
            registry[root_native] = doc
          end

          def native_doc_roots_registry
            if RactorLocal.available?
              RactorLocal.fetch(NATIVE_DOC_ROOTS_KEY) { fresh_node_registry }
            else
              @native_doc_roots
            end
          end

          def reset_native_doc_roots_registry!
            if RactorLocal.available?
              RactorLocal.store(NATIVE_DOC_ROOTS_KEY, fresh_node_registry)
            else
              @native_doc_roots = fresh_node_registry
            end
          end

          # Protocol-level node equality: one engine can hand out
          # two wrapper classes over the same C node (native layer +
          # binding), so raw == is not identity across the seam.
          # Attributes are (name, value, element) triples without a
          # node pointer; identity is the owning element plus the
          # attribute name.
          def same_node?(one, other)
            return true if one.equal?(other)

            attr_like = ->(node) do
              node.is_a?(::Leptris::XML::Attr) || node.is_a?(SnapshotAttribute)
            end
            if attr_like.call(one) || attr_like.call(other)
              return false unless attr_like.call(one) && attr_like.call(other)

              name_one = one.is_a?(SnapshotAttribute) ? one.qualified_name : one.name
              name_other = other.is_a?(SnapshotAttribute) ? other.qualified_name : other.name
              return name_one == name_other &&
                  same_node?(one.element, other.element)
            end

            if NATIVE_READ_LAYER
              native_one = one.is_a?(::Leptris::XML::NativeNode) ||
                one.is_a?(AddressNode)
              native_other = other.is_a?(::Leptris::XML::NativeNode) ||
                other.is_a?(AddressNode)
              if native_one || native_other
                address_one = native_one ? one.address : one.c_ptr.address
                address_other = native_other ? other.address : other.c_ptr.address
                return address_one == address_other
              end
            end

            one == other
          end

          # Binding document for a NativeNode subtree: climb parents
          # to the root (C-bound reads) and look the doc up in the
          # root registry. Detached subtrees answer nil.
          def doc_for(node)
            # Address tokens carry their document (set at mint).
            return node.document if node.is_a?(AddressNode)

            # The 1.9.163.5 native layer exposes the owning document
            # directly; the root climb serves older bindings.
            return NN_DOCUMENT.bind_call(node) if NATIVE_MUTATIONS_COHERENT

            current = node
            current = current.parent while current&.parent
            native_doc_roots_registry[current]
          end
        end
      end

      # Binding node for any native: identity for binding nodes, a
      # Node.wrap over the shared C pointer for NativeNodes (used by
      # the write/serialize/namespace paths the native layer does
      # not carry).

      # Native C14N delegation probe: the engine's C14N must
      # byte-match the Ruby reference (ported from canon) on a
      # namespace-sorting + attributes + comments shape before
      # Moxml::C14n hands the default path to it. The engine
      # currently emits namespace declarations in document order
      # instead of lexicographic (filed leptris/leptris#881); the
      # probe auto-adopts the native path once a fixed build lands —
      # no moxml release needed.
      # Lazy, not load-time: the probe exercises the wrapper layer
      # (Document/serialize/C14n), which is circular while THIS
      # adapter file is still loading — the load-time form rescued
      # to false on every build and masked a landed engine fix.
      # --- XSLT (Moxml::XSLT contract, engine faces) ---

      def self.xslt_compile(sheet_source)
        ::Leptris::XML::XSLT.parse(sheet_source)
      rescue ::Leptris::XML::XPathError => e
        raise Moxml::XsltError, "stylesheet compile failed: #{e.message}"
      end

      # Bindings >= 1.9.290.0 thread top-level xsl:param overrides
      # (leptris#1478); older bindings raise the typed error (the
      # #360 face gap, face-probed so a misrelease degrades instead
      # of NoMethodError-ing — the 1.9.199.0 lesson).
      NATIVE_XSLT_PARAMS =
        NATIVE_READ_LAYER &&
        ::Leptris::XML::XSLT::Stylesheet.instance_method(:apply_to)
          .parameters.size > 1

      # The seam contract passes the libxslt flat quoted array; the
      # binding wants the raw name => value hash (leptris#1478
      # matches nokogiri's quoted-string semantics internally).
      def self.flat_params_to_hash(params)
        return params if params.is_a?(Hash)
        return {} if params.nil? || params.empty?

        params.each_slice(2).to_h { |name, value| [name, unquote_param(value)] }
      end

      def self.unquote_param(value)
        str = value.to_s
        str.start_with?("'") && str.end_with?("'") && str.length >= 2 ? str[1..-2] : str
      end

      def self.xslt_apply_document(sheet, document_native, params)
        if NATIVE_XSLT_PARAMS
          return sheet.apply_to(document_native,
                                params: flat_params_to_hash(params))
        end

        assert_xslt_no_params(params)
        sheet.apply_to(document_native)
      rescue ::Leptris::XML::XPathError => e
        raise Moxml::XsltError, "transform failed: #{e.message}"
      end

      def self.xslt_apply_string(sheet, document_native, params)
        if NATIVE_XSLT_PARAMS
          return sheet.serialize(document_native,
                                 params: flat_params_to_hash(params))
        end

        assert_xslt_no_params(params)
        sheet.serialize(document_native)
      rescue ::Leptris::XML::XPathError => e
        raise Moxml::XsltError, "transform failed: #{e.message}"
      end

      def self.assert_xslt_no_params(params)
        return if params.nil? || params.empty?

        raise Moxml::XsltError,
              "XSLT params are not threaded by this binding " \
              "(leptris-ruby#360); upgrade to leptris >= 1.9.290.0 or " \
              "pass an empty params hash"
      end

      def self.native_c14n_byte_safe?
        verdict = @native_c14n_byte_safe
        return verdict unless verdict.nil?

        if RactorLocal.available? && !RactorLocal.main?
          return RactorLocal.fetch(:__moxml_leptris_c14n_byte_safe__) do
            probe_native_c14n_byte_safe
          end
        end

        @native_c14n_byte_safe = probe_native_c14n_byte_safe
      end

      def self.probe_native_c14n_byte_safe
        probe_xml = %(<?xml version="1.0"?><doc xmlns:p="urn:p" xmlns="urn:d" b="2" a="1"><e p:x="v" z="w">t &amp; u</e><!-- c --></doc>)
        native_doc = ::Leptris::XML::Document.parse(probe_xml)
        native = native_doc.root.canonicalize(
          ::Leptris::XML::FFI::C14N_1_0, nil,
          mode: ::Leptris::XML::FFI::C14N_MODE_CANONICAL
        )
        wrapper = Moxml::Wrappers::Document.new(native_doc, Moxml::Context.new(:leptris))
        reference = Moxml::C14n::Inclusive10.new.canonicalize(wrapper.root)
        native == reference
      rescue StandardError
        false
      end

      # Bumped whenever a document's :entity_markers flag is written
      # (parse, parse_html, entity-reference mint) so wrapper-level
      # entity_bearing? memos invalidate.
      # attr_reader beats the ||= memo on every guarded read (the
      # entity guard consults this per bare read / text read).
      SERIALIZE_GENERATION_KEY = :__moxml_leptris_serialize_generation__
      @serialize_generation = 0

      # Native-side serialize epoch (#808): the C hot children path
      # validates an inherited document stamp against this Ractor-local
      # counter as well as the children generation, so a serialize
      # generation bump (entity-marker state move) retires inherited
      # stamps without a Ruby call per node. Absent on older bindings.
      SERIALIZE_EPOCH_NATIVE =
        defined?(::Leptris::XML::Native) &&
        ::Leptris::XML::Native.respond_to?(:bump_serialize_epoch)

      # Hot path: one Ractor-local slot read. The RactorLocal
      # helper chain (available? + get) doubled the per-call cost,
      # and every guarded read (bare attribute / text) and every
      # prewrapped child adoption consults the generation.
      if RactorLocal::AVAILABLE
        def self.serialize_generation
          ::Ractor.current[SERIALIZE_GENERATION_KEY] || 0
        end

        def self.bump_serialize_generation
          ::Ractor.current[SERIALIZE_GENERATION_KEY] =
            (::Ractor.current[SERIALIZE_GENERATION_KEY] || 0) + 1
          ::Leptris::XML::Native.bump_serialize_epoch if SERIALIZE_EPOCH_NATIVE
        end
      else
        def self.serialize_generation
          @serialize_generation
        end

        def self.bump_serialize_generation
          @serialize_generation += 1
          ::Leptris::XML::Native.bump_serialize_epoch if SERIALIZE_EPOCH_NATIVE
        end
      end

      # leptris-ruby#103: prefixed attribute tests inside predicates
      # stopped resolving through the document's in-scope declarations
      # on released 1.9.37–1.9.39; 1.9.40 (engine 1.9.14+) restored
      # the fallback. Older bindings keep the Ruby-engine routing in
      # native_expression?.
      PREFIXED_ATTR_PREDICATES_NATIVE = true

      # leptris/leptris#636 (leptris-ruby 1.9.42): libxml2-compatible
      # pretty-print — child-PI lines, DOCTYPE internal-subset layout,
      # no stray trailing newline after non-ASCII text, and the indent
      # unit (`to_xml`'s indent_text takes the unit string). Older
      # floor bindings treat indent_text as a display-form boolean, so
      # the passthrough and the parity pins gate on this.
      LIBXML2_LAYOUT_PARITY = true

      # leptris-ruby#109 (1.9.45): Element#to_xml takes the
      # indent-unit string, so moxml's per-child document composition
      # can carry `indent_text:` through. Text-bearing leaves still
      # emit spaces until the engine fix (leptris/leptris#658); the
      # boolean display form stays document-level and is never
      # forwarded (the element face raises on it).
      INDENT_UNIT_SUPPORTED = true

      # leptris-ruby#115 (fixed 1.9.50): the element unit path keeps
      # child comments.
      ELEMENT_UNIT_COMMENTS = true

      # leptris/leptris#677: the engine's DROP_WS_TEXT trims boundary
      # whitespace of non-blank text nodes. Probed at load rather
      # than version-gated so the C fix is adopted the moment a fixed
      # binding installs — no moxml release needed. While the probe
      # fails, noblanks drops blanks moxml-side after parse.
      ENGINE_NOBLANKS_SAFE = begin
        doc = ::Leptris::XML::Document.parse(
          "<r> x</r>", options: ::Leptris::XML::ParseOptions.noblanks
        )
        text = doc.root.children.first
        text.is_a?(::Leptris::XML::Text) && text.content == " x"
      rescue StandardError
        false
      end

      # leptris/leptris#687: the engine's subset serializer mangles
      # every internal-subset declaration after the first. Probed for
      # the same reason — once fixed, the whole-document fast path
      # serves multi-declaration subsets too.
      ENGINE_MULTI_DECL_SUBSET_OK = begin
        doc = ::Leptris::XML::Document.parse(
          %(<?xml version="1.0"?><!DOCTYPE r [<!ELEMENT r (#PCDATA)><!ATTLIST e a CDATA "d">]><r/>),
        )
        doc.to_xml.include?("<!ATTLIST")
      rescue StandardError
        false
      end

      NO_PARSE_ERRORS = [].freeze
      private_constant :NO_PARSE_ERRORS

      # Cohesive clusters extracted from this class — the adapter
      # protocol surface is unchanged; the modules hold the document
      # parts assembly, the entity-marker pipeline, and the bulk
      # materializer respectively.
      autoload :DocumentParts, "moxml/adapter/leptris/document_parts"
      autoload :HtmlFragmentParser, "moxml/adapter/leptris/html_fragment_parser"
      autoload :HtmlInput, "moxml/adapter/leptris/html_input"
      autoload :Markers, "moxml/adapter/leptris/markers"
      autoload :Materialize, "moxml/adapter/leptris/materialize"
      autoload :Serialize, "moxml/adapter/leptris/serialize"
      autoload :LeptrisSAXBridge, "moxml/adapter/leptris/sax_bridge"
      autoload :SaxRecordReplay, "moxml/adapter/leptris/sax_record_replay"
      autoload :ReaderRecordTable, "moxml/adapter/leptris/reader_record_table"
      extend Serialize
      extend DocumentParts
      extend Markers
      extend Materialize

      # Plan row stream (Moxml::Plan): the engine's one-pass C
      # snapshot is pre-order with the first text child on the row —
      # exactly the plan's shape, with no wrapper minting at all.
      # Marker-bearing documents stay on the generic path (the bulk
      # stream has no marker split).
      # moxml#344: engines 1.9.314-1.9.319 mis-match on the plan
      # path — child-row exact-URI ns_uri pointed into build
      # buffers (rows vanish after GC, leptris#1585) and plain
      # attribute rows did not leniently match namespace-qualified
      # wire attributes (nil captures, leptris#1586). Both are
      # SILENT wrong answers, so the gate names the fixed engine:
      # below 1.9.320.0 the plan faces degrade to the
      # always-correct generic wrapper walk.
      NATIVE_PLAN_ROWS = true

      # leptris-ruby#272 (binding 1.9.201.1): Native.plan_structs —
      # the C struct executor behind Moxml::StructPlan. The floor
      # is the varargs-mint fix: 1.9.197.1–1.9.201.0 seed unmapped
      # struct members with garbage (GC aborts, corrupted data);
      # StructPlan falls back to its spec-pinned Moxml::Plan path
      # below the fix. The probe guards the version gate: a
      # numerically newer lockstep can publish without the face
      # (1.9.199.0 shipped without it), and the gate alone would
      # NoMethodError. Floor also carries moxml#344: 1.9.314-1.9.319
      # mis-match on the plan path (leptris#1585/#1586, silent nil
      # captures) — the struct executor degrades to the Ruby Plan
      # fallback below the fix, same as the varargs-mint floor. The
      # FFI-only lane (no compiled Native module) takes that fallback
      # too: plan_structs names the module (#793).
      NATIVE_PLAN_STRUCTS =
        defined?(::Leptris::XML::Native) &&
        ::Leptris::XML::Native.respond_to?(:plan_structs)

      # leptris-ruby#275 (binding 1.9.204, the remove half of the
      # document-level surfaces): remove_pi, clear_declaration,
      # remove_doctype complete the set-only creation entries.
      # Attached DOCTYPEs materialize as native nodes, document-PI
      # removal works, and declaration state mirrors through.
      # The typed executor face (leptris-ruby: typed plan scalars —
      # [slot, tag] spec entries cast in C, no Ruby String for
      # numeric/boolean slots). Capability-probed, not
      # version-gated.
      NATIVE_PLAN_TYPED =
        defined?(::Leptris::XML::Native) &&
        ::Leptris::XML::Native.respond_to?(:plan_structs_typed?)

      NATIVE_DOC_PARTS =
        ::Leptris::XML::Document.method_defined?(:remove_doctype) &&
        ::Leptris::XML::Document.method_defined?(:clear_declaration)

      def self.plan_structs(native, spec)
        return nil unless NATIVE_PLAN_STRUCTS

        doc = if native.is_a?(::Leptris::XML::Document)
                native
              else
                doc_for(native)
              end
        return nil if doc.nil? || attachments.get(doc, :entity_markers)

        root_binding = if native.is_a?(::Leptris::XML::Document)
                         doc.root
                       else
                         to_binding(native)
                       end
        return nil unless root_binding

        ::Leptris::XML::Native.plan_structs(doc, root_binding.c_address,
                                            spec)
      end

      def self.plan_rows(native)
        return nil unless NATIVE_READ_LAYER && NATIVE_PLAN_ROWS

        doc = if native.is_a?(::Leptris::XML::Document)
                native
              else
                doc_for(native)
              end
        return nil if doc.nil? || attachments.get(doc, :entity_markers)

        root_binding = if native.is_a?(::Leptris::XML::Document)
                         doc.root
                       else
                         to_binding(native)
                       end
        return nil unless root_binding

        rows = ::Leptris::XML::Native.snapshot_rows(doc,
                                                    root_binding.c_address)
        rows.each do |row|
          yield(row[0], row[1], row[2], row[3])
        end
        true
      end

      class << self
        def attachments
          Moxml::NativeAttachment.for(:leptris)
        end

        # --- engine XPath index guard ---------------------------------
        # Sibling insertions do not invalidate the engine's document
        # index that the node-set XPath lane uses, so after one the
        # lane answers stale results (the tree and the first-only
        # entry are correct; upstream bug filed). Track the state per
        # binding document and route XPath to the reference Ruby
        # engine until a child insertion rebuilds the engine index.
        #
        # FIXED upstream in libleptris 1.9.378 (leptris/leptris#1802):
        # every splice path invalidates the index, so the guard is
        # dead weight on modern engines — and it sat on the builder
        # hot path (one Monitor-synchronized attachment set plus a
        # document hop per add_child). Retirement is probed, not
        # version-gated: any build that passes the #519 repro opts
        # itself out, no moxml release needed.
        XPATH_INDEX_STALE = :xpath_index_stale
        XPATH_NAME_STALE = :xpath_name_stale

        # Attachment key for the columnar children map (COLUMNAR_WALK).
        COLUMNAR_CHILDREN = :columnar_children_map

        def mark_xpath_index_stale(node)
          doc = xpath_index_document(node)
          if doc && attachments.get(doc, XPATH_NAME_STALE)
            attachments.set(doc, XPATH_NAME_STALE, false)
            update_document_state_flag(doc, DOC_STATE_XPATH_NAME_STALE, false)
          end
          return if native_xpath_index_fixed?

          attachments.set(doc, XPATH_INDEX_STALE, true) if doc
        end

        def clear_xpath_index_stale(node)
          doc = xpath_index_document(node)
          if doc && attachments.get(doc, XPATH_NAME_STALE)
            attachments.set(doc, XPATH_NAME_STALE, false)
            update_document_state_flag(doc, DOC_STATE_XPATH_NAME_STALE, false)
          end
          return if native_xpath_index_fixed?

          attachments.set(doc, XPATH_INDEX_STALE, false) if doc
        end

        # Element renames leave the engine's element index describing
        # the old names (leptris_element_set_name does not invalidate
        # it). A rename marks the document; the next structural
        # mutation rebuilds the index and clears the mark. Until then
        # native XPath routes to the Ruby engine.
        def mark_xpath_name_stale(node)
          doc = xpath_index_document(node)
          return unless doc

          attachments.set(doc, XPATH_NAME_STALE, true)
          update_document_state_flag(doc, DOC_STATE_XPATH_NAME_STALE, true)
        end

        def clear_xpath_name_stale(node)
          doc = xpath_index_document(node)
          if doc && attachments.get(doc, XPATH_NAME_STALE)
            attachments.set(doc, XPATH_NAME_STALE, false)
            update_document_state_flag(doc, DOC_STATE_XPATH_NAME_STALE, false)
          end
        end

        def xpath_index_stale?(doc)
          # Query-hot: on fixed bindings the stale verdict is one bit
          # in the document's shared contract state (the same array
          # identity rows read), not an attachment-record lookup per
          # query.
          if native_xpath_index_fixed?
            return false unless doc

            if NATIVE_READ_LAYER
              state = doc.native_cache[DOC_STATE_KEY]
              if state
                return state[0].anybits?(DOC_STATE_XPATH_NAME_STALE)
              end
            end

            return attachments.get(doc, XPATH_NAME_STALE) ? true : false
          end
          return true if doc && attachments.get(doc, XPATH_NAME_STALE)

          doc && attachments.get(doc, XPATH_INDEX_STALE)
        end

        # Runs the #519 repro once at the binding level: populate the
        # node-set index, insert a sibling, and require the re-query
        # to see the inserted element. True on fixed builds, so the
        # guard auto-retires without a moxml release.
        def native_xpath_index_fixed?
          verdict = @native_xpath_index_fixed
          return verdict unless verdict.nil?

          if RactorLocal.available? && !RactorLocal.main?
            return RactorLocal.fetch(:__moxml_leptris_xpath_index_fixed__) { probe_native_xpath_index_fixed }
          end

          @native_xpath_index_fixed = probe_native_xpath_index_fixed
        end

        def probe_native_xpath_index_fixed
          native_doc = ::Leptris::XML::Document.parse("<r><a/><b/></r>")
          root = native_doc.root
          root.xpath("child::*")
          b = root.children.to_a[1]
          b.add_previous_sibling(native_doc.create_element("c"))
          names = root.xpath("child::*").to_a.map { |n| n.name.to_s }
          names == %w[a c b]
        rescue StandardError
          false
        end

        # 1.9.381.0: the children_read face served a version-stamped
        # child memo (leptris-ruby#530) that raw-FFI writes did not
        # advance (leptris-ruby#545) — the adapter bumps the version at
        # every raw site (leptris-ruby#543), and the binding's own
        # element splice bumps it in C, so the memo observes splices.
        # Probe that contract once with a live splice through the same
        # faces the adapter uses: prime the memo, splice via the
        # binding's Element face (NativeNode has no add_*_ sibling
        # method), and require children_read to see the inserted node.
        # Unsafe builds take the adapter children path; fixed builds
        # restore the fast path automatically. Bindings without the
        # memo faces have nothing to go stale.
        def children_read_splice_safe?
          verdict = @children_read_splice_safe
          return verdict unless verdict.nil?

          if RactorLocal.available? && !RactorLocal.main?
            return RactorLocal.fetch(:__moxml_leptris_children_read_splice_safe__) { probe_children_read_splice_safe }
          end

          @children_read_splice_safe = probe_children_read_splice_safe
        end

        def probe_children_read_splice_safe
          if !NN.method_defined?(:children_read) ||
              !::Leptris::XML::Document.method_defined?(:native_node)
            return true
          end

          native_doc = ::Leptris::XML::Document.parse("<r><a/>\n<b/></r>")
          root = native_doc.native_node
          root.children_read.to_a # prime the version-stamped memo
          a = root.children.to_a.first
          bridged = ::Leptris::XML::Node.wrap(
            ::FFI::Pointer.new(a.address), native_doc
          )
          bridged.add_next_sibling(native_doc.create_element("x"))
          names = root.children_read.to_a.map { |n| n.name.to_s }
          names[0] == "a" && names[1] == "x"
        rescue StandardError
          false
        end

        def xpath_index_document(node)
          if NATIVE_READ_LAYER && node.is_a?(::Leptris::XML::NativeNode)
            return NN_DOCUMENT.bind_call(node)
          end
          return node if node.is_a?(::Leptris::XML::Document)

          node.respond_to?(:document) ? node.document : nil
        end

        def set_root(doc, element)
          to_binding(doc).root = to_binding(element)
        end

        def bare_set_qname_safe?
          true
        end

        def bare_get_qname_safe?
          true
        end

        # Expanded-name (URI + local) attribute VALUE lookup on the
        # engine — the same match rule as the resolver (xmlns
        # declarations invisible, no-namespace never matches a
        # prefixed name), without materializing the attribute list.
        def expanded_attr_reads?
          true
        end

        # Canonical XML excludes the initial whitespace of PI data;
        # the C canonicalizer keeps the raw separator when the source
        # used more than one whitespace character, so collapse it to
        # the single canonical space (libxml2 oracle). In canonical
        # output a literal "<?" can only start a PI: "<" is escaped in
        # text and attribute values, and comments/DTD are not emitted
        # on this lane.
        NATIVE_C14N_PI_SEPARATOR = /<\?([^\s?]+)[ \t\r\n]+/

        def native_inclusive10(native)
          return nil unless native_c14n_byte_safe?

          canonical = to_binding(native).canonicalize(
            ::Leptris::XML::FFI::C14N_1_0, nil,
            mode: ::Leptris::XML::FFI::C14N_MODE_CANONICAL
          )
          # The engine tags ASCII-only output US-ASCII and non-ASCII
          # output UTF-8. A shared Regexp body is re-prepared per
          # string encoding, which is not Ractor-safe (Ruby 3.3/3.4
          # corrupt the heap when Ractors mix them); keep every use
          # of NATIVE_C14N_PI_SEPARATOR on UTF-8.
          unless canonical.encoding == Encoding::UTF_8
            canonical = canonical.dup.force_encoding(Encoding::UTF_8)
          end
          canonical.gsub(Moxml::RactorLocal.regexp(NATIVE_C14N_PI_SEPARATOR), '<?\1 ')
        end

        def expanded_attr_value(element, uri, local)
          # Bridge first: identity-mode wrappers hand a NativeNode
          # (no attribute_ns); binding elements pass through as-is.
          # The class-receiver is_a? this method replaced was always
          # false — element.adapter IS the adapter class — so the
          # branch sat dead since identity mode and the binding-only
          # assumption went unnoticed (issue #242).
          to_binding(element).attribute_ns(uri, local)
        end

        # Fast bare-name read: the binding call plus marker
        # restoration when the document carries them (entity-free
        # documents — the common case — skip the scan; parentless
        # iterparse elements are never bearing).
        # Raw qualified-name read; the entity-restore decision is
        # the wrapper's (Element#[] rides its generation memo — the
        # document-plus-attachment probe here cost more than the
        # read itself).
        def bare_attr_value(element, name)
          # Exact-name C read: bare names target no-namespace
          # attributes (the documented contract — a bare "y" never
          # resolves a "p:y" sibling). Address tokens take the
          # address-keyed attribute face.
          # Direct address read: NativeNode#attribute memoizes
          # per-name values in a hash keyed on the document version,
          # and a post-mutation miss re-stamps the whole stale hash
          # (leptris native.c nn_attribute), resurrecting deleted
          # attribute values. The address-keyed face reads uncached.
          value = if element.is_a?(AddressNode) ||
              (NATIVE_READ_LAYER && element.is_a?(NN))
                    ::Leptris::XML::Native.fast_attribute(
                      element.address, name.to_s
                    )
                  else
                    element[name.to_s]
                  end
          if !NATIVE_STRINGS_UTF8 && NATIVE_READ_LAYER &&
              element.is_a?(::Leptris::XML::NativeNode) &&
              value.is_a?(String)
            return value.dup.force_encoding(Encoding::UTF_8)
          end

          value
        end

        def native_identity_stable?
          true
        end

        # Cross-document adoption rebuilds/moves the child into the
        # parent's pool and answers the installed native; the caller
        # wrapper must re-point at it (see NodeBehavior#attach_child).
        def add_child_returns_native?
          true
        end

        # Identity-stable natives resolve their parent through the
        # adapter (remove/replace fall back to that resolution when
        # the wrapper-side link is unset), and every mutation bumps
        # the children generation — so recording the link on attach
        # only materializes a fourth ivar per attached node
        # (object-shape transition, ~6% of the build row). Adapters
        # whose natives cannot self-resolve keep the link via
        # Base#attach_sets_parent_link?; parse_fragment mints its own
        # lifetime chain (#245) either way.
        def attach_sets_parent_link?
          false
        end

        # Our at_xpath falls back to the model's Ruby engine when the
        # native lane answers nothing — the engine's node-set XPath
        # index is stale after sibling insertion, so `at` must not be
        # routed through the node-set lane.
        def native_at_xpath?
          true
        end

        # UTF-8 is the default effective encoding; a prolog declaring
        # another encoding hands byte validity to that encoding's lane.
        DECLARED_ENCODING_RE =
          /<\?xml\s[^>]*?encoding\s*=\s*["']([^"']+)["']/i
        private_constant :DECLARED_ENCODING_RE

        def encoding_lane_owns_validity?(xml_string)
          # Binary-tagged head: the prolog is ASCII, and matching
          # never raises on binary-tagged bytes (invalid-UTF-8 input
          # is exactly the case this check exists for).
          declared = xml_string.b[0, 256].match(Moxml::RactorLocal.regexp(DECLARED_ENCODING_RE))
          declared &&
            !declared[1].match?(Moxml::RactorLocal.regexp(/\A(?:utf-?8|us-ascii|ascii)\z/i))
        end

        # Non-strict parses historically preserved a bare `&` (and the
        # strict lane did not fail on it). The 1.10.11 engine follows
        # libxml2 and drops/rejects it; escape only malformed `&` so
        # the parsed text keeps the character while every valid
        # entity/character reference stays intact.
        #
        # Well-formed documents contain no bare `&`, and the probe is one
        # C-level scan; the tag walk below runs only for input that needs
        # it (#791 — a per-byte Ruby walk on every parse cost ~1s per
        # 400KB).
        BARE_AMPERSAND_RE =
          /&(?!(?:[A-Za-z_][A-Za-z0-9_.:-]*|#[0-9]+|#[xX][0-9A-Fa-f]+);)/
        private_constant :BARE_AMPERSAND_RE

        # The walk runs on a binary view: on a multibyte String every
        # character index is O(n) in MRI (str_utf8_nth), which made the
        # tag walk quadratic on large UTF-8 documents (#806). Byte
        # offsets are O(1), and every delimiter the walk looks for is
        # ASCII, so the splits land on character boundaries by
        # construction.
        # Byte-walk with deferred copying (#868): the pre-scan used a
        # String#[] per tag (and String#[]-per-byte before) to decide
        # what to escape; guards are integer getbyte tests now, and
        # only the regions that actually carry an "&" are sliced and
        # escaped — everything else is copied in bulk from the binary
        # view at flush points.
        def escape_bare_ampersands(str)
          return str unless str.include?("&") && bare_ampersand?(str)

          bytes = str.b
          out = +"".b
          flush_from = 0
          len = bytes.bytesize
          # Cursor: the next "&" at or after +i+, or +len+ once none is
          # left. Only searched forward: a fresh lookup from +i+ per tag
          # rescanned to the document end when the sole bare "&" sat
          # early.
          amp = bytes.index("&") || len
          i = 0
          while i < len
            amp = bytes.index("&", i) || len if amp < i
            lt = bytes.index("<", i)
            segment_end = lt || len
            if amp < segment_end
              out << bytes[flush_from...i] if flush_from < i
              out << escape_bare_ampersands_in_segment(bytes[i...segment_end])
              flush_from = segment_end
              amp = bytes.index("&", segment_end) || len
            end
            break unless lt

            second = bytes.getbyte(lt + 1)
            if second == 33 # "!"
              third = bytes.getbyte(lt + 2)
              if third == 45 && bytes.getbyte(lt + 3) == 45 # "<!--"
                close = bytes.index("-->", lt + 4)
                return str unless close

                i = close + 3
              elsif third == 91 &&
                  bytes.byteslice(lt, 9) == "<![CDATA["
                close = bytes.index("]]>", lt + 9)
                return str unless close

                i = close + 3
              else
                close = skip_declaration(bytes, lt + 2)
                return str unless close

                i = close + 1
              end
            elsif second == 63 # "?"
              close = bytes.index("?>", lt + 2)
              return str unless close

              i = close + 2
            else
              close = find_tag_end(bytes, lt + 1)
              return str unless close

              if amp <= close
                out << bytes[flush_from...lt] if flush_from < lt
                out << escape_bare_ampersands_in_segment(bytes[lt..close])
                flush_from = close + 1
                amp = bytes.index("&", close + 1) || len
              end
              i = close + 1
            end
          end
          return str if out.empty?

          out << bytes[flush_from...len] if flush_from < len
          out.force_encoding(str.encoding)
        end

        def escape_bare_ampersands_in_segment(segment)
          return segment unless segment.include?("&")

          segment.gsub(Moxml::RactorLocal.regexp(BARE_AMPERSAND_RE), "&amp;")
        end

        def bare_ampersand?(str)
          Moxml::RactorLocal.regexp(BARE_AMPERSAND_RE).match?(str)
        rescue ArgumentError
          # Invalid bytes in the declared encoding: that verdict belongs
          # to the engine lane (strict parses raised before reaching here).
          false
        end

        XML_SPACE_BYTES = [9, 10, 13, 32].freeze
        QUOTE_BYTES = [34, 39].freeze

        # True only when the root element closed cleanly and non-space,
        # non-comment/PI content follows it. Unparseable/recoverable
        # input answers nil so the engine's recovery lane stays in
        # charge; the 1.10.11 engine silently ignores trailing content.
        #
        # The common case — a document ending with its root's closing
        # tag (or a self-closing root), optionally followed only by
        # whitespace, comments and PIs — is answered from the tail
        # (#852): a non-strict parse of a 10 MB document used to pay a
        # full-buffer Ruby tag walk (~30x the parse). Anything else
        # falls back to the forward scan, which owns the exact
        # semantics on malformed and trailing-content input.
        def trailing_content_after_root?(xml)
          # Binary view: byte indexing stays O(1) on multibyte input
          # (#806); only ASCII delimiters are inspected.
          xml = xml.b
          !root_closes_at_tail?(xml) &&
            forward_trailing_content_after_root?(xml)
        end

        # Fast tail check: does the document end with the root
        # element's close (its closing tag or the self-closing root)
        # followed only by whitespace, comments and PIs? Only the
        # answer false (no trailing content) is trusted here; every
        # other shape goes to the forward scan.
        def root_closes_at_tail?(xml)
          root = leading_root_tag(xml)
          return false unless root

          first_start, root_name = root
          pos = trailing_significant_end(xml)
          return false unless pos && pos > 1
          return false unless xml.getbyte(pos - 1) == 62 # ">"

          lt = xml.rindex("<", pos - 2)
          return false unless lt

          tag = xml.byteslice(lt, pos - lt)
          if tag.start_with?("</") && tag.end_with?(">")
            inner = tag.byteslice(2, tag.bytesize - 3).strip
            return false unless inner == root_name

            # Malformed input can close the root earlier and still end
            # with a matching close tag (<r></r></r>, trailing text
            # before a stray close): the final tag is the root's own
            # close only when no earlier "</name" occurs in the text.
            return xml.index("</#{root_name}", 0) == lt
          end
          return false unless lt == first_start && tag.end_with?("/>")

          tag_name_ends_at?(tag, root_name)
        end

        # [start index, name] of the document's leading element start
        # tag, skipping the prolog (whitespace, comments, PIs,
        # declarations). nil when no element start is parsable.
        def leading_root_tag(xml)
          index = 0
          length = xml.bytesize
          while index < length
            byte = xml.getbyte(index)
            if XML_SPACE_BYTES.include?(byte)
              index += 1
            elsif byte != 60 || xml.byteslice(index, 2) == "</" # "<"
              return nil
            elsif xml.byteslice(index, 4) == "<!--"
              close = xml.index("-->", index + 4)
              return nil unless close

              index = close + 3
            elsif xml.byteslice(index, 2) == "<?"
              close = xml.index("?>", index + 2)
              return nil unless close

              index = close + 2
            elsif xml.byteslice(index, 2) == "<!"
              close = skip_declaration(xml, index + 2)
              return nil unless close

              index = close + 1
            else
              return [index, tag_name_at(xml, index)]
            end
          end
          nil
        end

        # The element name starting at byte `index` (just past the "<").
        def tag_name_at(xml, index)
          stop = index + 1
          length = xml.bytesize
          while stop < length
            byte = xml.getbyte(stop)
            break if byte == 47 || byte == 62 ||
              XML_SPACE_BYTES.include?(byte)

            stop += 1
          end
          xml.byteslice(index + 1, stop - index - 1)
        end

        # A self-closing tag's element name equals `name`.
        def tag_name_ends_at?(tag, name)
          stop = 1
          length = tag.bytesize
          while stop < length
            byte = tag.getbyte(stop)
            break if byte == 47 || byte == 62 ||
              XML_SPACE_BYTES.include?(byte)

            stop += 1
          end
          tag.byteslice(1, stop - 1) == name
        end

        # Index just past the last byte that is not whitespace, a
        # comment or a PI. nil when the tail is unterminated (the
        # forward scan decides).
        def trailing_significant_end(xml)
          pos = xml.bytesize
          loop do
            while pos.positive? &&
                XML_SPACE_BYTES.include?(xml.getbyte(pos - 1))
              pos -= 1
            end
            if pos >= 3 && xml.getbyte(pos - 1) == 62 &&
                xml.byteslice(pos - 3, 3) == "-->"
              start = xml.rindex("<!--", pos - 4)
              return nil unless start

              pos = start
            elsif pos >= 2 && xml.getbyte(pos - 1) == 62 &&
                xml.byteslice(pos - 2, 2) == "?>"
              start = xml.rindex("<?", pos - 3)
              return nil unless start

              pos = start
            else
              return pos
            end
          end
        end

        def forward_trailing_content_after_root?(xml)
          index = 0
          depth = 0
          root_seen = false
          length = xml.bytesize
          while index < length
            lt = xml.index("<", index)
            return false unless lt

            second = xml.getbyte(lt + 1)
            case second
            when 33 # "!"
              third = xml.getbyte(lt + 2)
              if third == 45 && xml.getbyte(lt + 3) == 45 # "<!--"
                close = xml.index("-->", lt + 4)
                return false unless close

                index = close + 3
              elsif third == 91 &&
                  xml.byteslice(lt, 9) == "<![CDATA["
                close = xml.index("]]>", lt + 9)
                return false unless close

                index = close + 3
              else
                close = skip_declaration(xml, lt + 2)
                return false unless close

                index = close + 1
              end
            when 63 # "?"
              close = xml.index("?>", lt + 2)
              return false unless close

              index = close + 2
            when 47 # "/"
              close = xml.index(">", lt + 2)
              return false unless close

              depth -= 1 if depth.positive?
              index = close + 1
              if root_seen && depth.zero?
                return trailing_after_root?(xml, index)
              end
            else
              close = find_tag_end(xml, lt + 1)
              return false unless close

              self_closing = xml.getbyte(close - 1) == 47
              if root_seen
                depth += 1 unless self_closing
              else
                root_seen = true
                if self_closing
                  return trailing_after_root?(xml, close + 1)
                end

                depth = 1
              end
              index = close + 1
            end
          end
          false
        end

        # Byte scans (getbyte): the pre-scan walks every byte of the
        # markup, and `xml[index]` minted a 1-char String per byte
        # (22% of the HTML-stage parse's allocations). The inputs are
        # binary views; ASCII delimiters never occur inside a UTF-8
        # continuation byte.
        def trailing_after_root?(xml, index)
          length = xml.bytesize
          while index < length
            byte = xml.getbyte(index)
            if XML_SPACE_BYTES.include?(byte)
              index += 1
            elsif byte == 60 && xml.getbyte(index + 1) == 33 &&
                xml.getbyte(index + 2) == 45 && xml.getbyte(index + 3) == 45
              close = xml.index("-->", index + 4)
              return false unless close

              index = close + 3
            elsif byte == 60 && xml.getbyte(index + 1) == 63
              close = xml.index("?>", index + 2)
              return false unless close

              index = close + 2
            else
              return true
            end
          end
          false
        end

        def find_tag_end(xml, index)
          quote = nil
          length = xml.bytesize
          while index < length
            byte = xml.getbyte(index)
            if quote
              quote = nil if byte == quote
            elsif QUOTE_BYTES.include?(byte)
              quote = byte
            elsif byte == 62
              return index
            end
            index += 1
          end
          nil
        end

        def skip_declaration(xml, index)
          bracket = 0
          quote = nil
          length = xml.bytesize
          while index < length
            byte = xml.getbyte(index)
            if quote
              quote = nil if byte == quote
            elsif QUOTE_BYTES.include?(byte)
              quote = byte
            elsif byte == 91
              bracket += 1
            elsif byte == 93
              bracket -= 1 if bracket.positive?
            elsif byte == 62
              return index if bracket.zero?
            elsif byte == 60 && xml.getbyte(index + 1) == 33 &&
                xml.getbyte(index + 2) == 45 && xml.getbyte(index + 3) == 45
              close = xml.index("-->", index + 4)
              return nil unless close

              index = close + 3
              next
            end
            index += 1
          end
          nil
        end

        private :escape_bare_ampersands,
                :escape_bare_ampersands_in_segment,
                :bare_ampersand?,
                :trailing_content_after_root?,
                :root_closes_at_tail?, :leading_root_tag,
                :tag_name_at, :tag_name_ends_at?,
                :trailing_significant_end,
                :forward_trailing_content_after_root?,
                :trailing_after_root?,
                :find_tag_end, :skip_declaration

        def parse(xml, options = {}, _context = nil)
          xml_string = xml.is_a?(IO) || xml.is_a?(StringIO) ? xml.read : xml.to_s
          # Strict-lane well-formedness pre-validation (issue #914): the
          # engine's strict parser admits several XML 1.0/1.1 + Namespaces
          # well-formedness errors, so the facade validates the document
          # grammar before the engine sees it. check! also returns the
          # engine-ready text: the original string when no preparation is
          # needed, otherwise a UTF-8 copy with the declaration encoding
          # rewritten and XML 1.1 restricted character references
          # materialized. Recover mode (strict: false) is untouched.
          if options[:strict]
            xml_string = StrictWF.engine_text!(
              xml_string,
              skip_dup_detection: options[:skip_dup_detection] == true,
              require_declared_entities:
                options[:require_declared_entities] == true,
            )
          end
          # Strict parse raises on bytes invalid in the effective
          # encoding (default UTF-8; declared non-UTF-8 encodings own
          # their validity) — the validating engines do this at load
          # (libxml2: "Invalid bytes in character encoding"), the
          # leptris engine lane does not yet (leptris-ruby#514), so
          # the facade names it (taxonomy differential, D-18).
          if options[:strict] && !xml_string.valid_encoding? &&
              !encoding_lane_owns_validity?(xml_string)
            raise Moxml::ParseError.new(
              "Invalid bytes in character encoding (#{xml_string.encoding})",
              source: xml_string[0, 100],
            )
          end
          # The marker flag rides preprocess's own `&` scan — no
          # second full-buffer probe (issue #132 parse-side note).
          entity_mode_keep =
            NATIVE_ENTITY_REFS &&
            (_context&.config&.entity_mode == :keep || options[:keep_entity_refs] == true)
          marker_key = nil
          processed, entity_markers =
            if entity_mode_keep
              [xml_string, false]
            else
              Entity.preprocess_with_marker_flag(xml_string) do
                marker_key = Entity.mint_key
              end
            end
          processed = escape_bare_ampersands(processed)

          # readonly: true (issue #133): the binding memoizes reads and
          # refuses mutations — the parse-and-read lifecycle for
          # multi-pass consumers (comparison, diff, signature).
          # dtdattr: true opts into DTD ATTLIST default materialization
          # (off by default since libleptris 1.9.8, matching libxml2).
          # #369: non-strict parses RECOVER on engines that carry
          # the mode (1.9.344+) — the best-effort tree survives
          # recoverable structural errors (libxml2
          # XML_PARSE_RECOVER semantics). Strict callers never
          # recover: malformed input raises. Direct adapter calls
          # are caller-owned-options by contract (Context applies
          # config.strict_parsing; bypassing it means the caller
          # chose the mode).
          recover = !options[:strict] && RECOVER_MODE
          trailing_content =
            recover && trailing_content_after_root?(xml_string)
          native_doc = begin
            ::Leptris::XML::Document.parse(
              processed,
              readonly: options[:readonly] == true,
              # The FFI fallback lane parses leniently by default —
              # the strict intent must ride explicitly or strict
              # callers silently get a best-effort tree.
              **(options[:strict] && STRICT_PARSE_KWARG ? { strict: true } : {}),
              options: parse_flags(options, recover: recover,
                                            context: _context),
            )
          rescue ::Leptris::XML::Error => e
            # Invalid encoding bytes surface as the base engine
            # error class, not ParseError — parse failures are all
            # named by the facade (taxonomy differential, malformed
            # class).
            if options[:strict]
              offset, line, column = parse_error_position(e.message, processed)
              raise Moxml::ParseError.new(
                e.message,
                line: line,
                column: column,
                offset: offset,
              )
            end

            # Engines below the 1.9.344 recover floor (or the
            # residual unrecoverable edges, e.g. trailing content
            # after the root close) have no best-effort tree: the
            # empty-document fallback stands, with the fatal error
            # as parse diagnostics (issue #147) — otherwise nothing
            # says why it came back empty.
            recover_errors = [e.message]
            create_document
          end
          if recover && trailing_content
            # 1.10.11's recover lane ignores trailing content silently;
            # the historical contract refused it (rootless document
            # with the reason on parse_errors).
            recover_errors =
              ["leptris parse: extra content after the root element"]
            native_doc = create_document
          end
          if recover && native_doc.root.nil? && !recover_errors
            # The recover path answers a rootless document for
            # input with nothing to recover into (whitespace-only,
            # declaration-only) — libxml2's recover behaves the
            # same. Surface WHY on parse_errors so consumers report
            # it instead of silently holding an empty tree.
            recover_errors =
              ["leptris parse recovered no document root " \
               "(empty or whitespace-only input)"]
          end

          register_mint_klasses!(
            native_doc, hot: !entity_markers && !entity_mode_keep
          )
          ctx = _context || Context.new(:leptris)
          doc = Wrappers::Document.new(native_doc, ctx)

          if options[:noblanks] && !ENGINE_NOBLANKS_SAFE
            # The engine's DROP_WS_TEXT trims boundary whitespace of
            # NON-blank text nodes at parse (leptris/leptris#677), so
            # the flag is not forwarded — blanks drop here instead.
            if options[:readonly] == true
              raise ArgumentError,
                    "noblanks: true requires a mutable document (readonly: true freezes the tree at parse)"
            end

            strip_blank_text_nodes!(native_doc)
          end

          record_source_declaration(native_doc, processed)
          set_entity_markers(native_doc, entity_markers)
          # Per-document marker key (#835): the markers this parse minted
          # verify only against it. Attached even when the parse saw no
          # entity markers: host_fragment_children reuses the document's
          # key, and minting a fresh one per fragment parse (an OS
          # urandom read each) cost seconds on a formula-heavy standard.
          attachments.set(native_doc, :entity_marker_key, marker_key) if marker_key
          set_keep_entity_refs(native_doc, entity_mode_keep)
          bump_serialize_generation
          attachments.set(native_doc, :parse_errors, recover_errors) if recover_errors

          doc
        end

        # Tolerant HTML4/5 parsing into the standard DOM (engine
        # leptris/leptris#659): implied end tags, void elements,
        # raw-text script/style, case-insensitive lowercased names,
        # the HTML named-entity table, synthesized html/head/body.
        # The engine decodes HTML entities directly into text — no
        # marker pipeline, so the marker split scan is stood down.
        # Incremental parse (libleptris v1.6/#586): yields completed
        # elements as the parse runs; each prior subtree is released.
        # Yielded elements are parentless (document nil) and valid
        # only inside the block — the wrapper mirrors that lifetime.
        # Wrapper-parse: the synthetic root's children are the
        # fragment's top-level nodes (the append_xml / inner_xml=
        # trick). Children come through the normal children path so
        # entity-marker splitting applies.
        def parse_fragment(xml, context = nil, host: nil, **options)
          # A fragment for an existing document is parsed INTO that
          # document's pool (leptris DocumentFragment): the nodes are
          # born in the host, attaching them is a same-document move,
          # and nothing outside the host is created. The path below — a
          # fragment parsed into a document of its own — is adopted
          # through absorb: the source pool joins the host's and stays
          # for the host's life (one whole document per fragment, the
          # multi-GB presentation stages), and the per-fragment parse
          # opens a context of its own whose wrapper registry then pins
          # every wrapper it mints.
          host_doc = host_document(host)
          if host_doc
            return host_fragment_children(xml, host_doc, context,
                                          strict: options[:strict] == true)
          end

          # Reuse the caller's context: a fresh Context per fragment
          # re-resolves the adapter (and preloads its namespace) on
          # every call; the fragment's wrappers belong to the caller's
          # context just like document parse (#parse passes self).
          doc = parse("<m>#{xml}</m>", {}, context)
          # Lifetime seam (#245): the fragment's natives live in the
          # parse document's C tree, and the binding Document is the
          # sole owner with a GC finalizer. The parent_node chain
          # (fragment -> synthetic <m> -> Document wrapper) keeps the
          # owning wrappers strongly reachable from every returned
          # node; the wrappers are minted HERE and returned as-is —
          # re-wrapping at the caller would race the context map's
          # weak values and silently drop the chain.
          root_wrapper = doc.root
          # Malformed markup with nothing recoverable into a root
          # answers a rootless document; there are no fragment nodes.
          return [] if root_wrapper.nil?

          doc_context = doc.context
          root_wrapper.parent_node = doc
          children(root_wrapper.native).map do |child|
            wrapped = Node.wrap(child, doc_context)
            wrapped.parent_node = root_wrapper
            wrapped
          end
        end

        # The host document a fragment parse can use: the document
        # binding the caller's node belongs to, or nil when there is
        # none to parse into (a detached node).
        def host_document(host)
          return nil unless host

          doc = to_binding(host.respond_to?(:native) ? host.native : host)
          doc.is_a?(::Leptris::XML::Document) ? doc : nil
        end

        def host_fragment_children(xml, host_doc, context, strict: false)
          xml_string =
            xml.is_a?(IO) || xml.is_a?(StringIO) ? xml.read : xml.to_s
          keep_entity_refs =
            NATIVE_ENTITY_REFS &&
            (context&.config&.entity_mode == :keep)
          marker_key = attachments.get(host_doc, :entity_marker_key)
          processed, entity_markers =
            if keep_entity_refs
              [xml_string, false]
            elsif marker_key
              Entity.preprocess_with_marker_flag(xml_string, key: marker_key)
            else
              Entity.preprocess_with_marker_flag(xml_string) do
                marker_key = Entity.mint_key
              end
            end
          processed = escape_bare_ampersands(processed)
          if strict && (err = strict_fragment_error(processed))
            raise Moxml::ParseError.new(err, source: xml_string[0, 100])
          end

          frag = host_fragment(processed, host_doc, strict)
          return [] unless frag

          if entity_markers
            # The fragment's markers are the host document's markers
            # (#835): they verify against the host key.
            mark_entity_markers(host_doc)
          end
          # A host document created without a parse (builder, imported
          # tree) minted its key here: keep it so the next fragment
          # parse reuses it instead of reading the OS entropy pool.
          attachments.set(host_doc, :entity_marker_key, marker_key) if marker_key
          if NATIVE_READ_LAYER
            children(
              AddressNode.new(
                host_doc, frag.c_address, 0, document_ref(host_doc)
              ),
            )
          else
            # The address read is native-layer only; the FFI-only lane
            # answers the binding's fragment children (the context
            # wraps them) — the address path dropped every fragment
            # node silently there (a Ruby 4.1 install without a native
            # bundle, #843).
            frag.children.to_a
          end
        end

        # nil when the engine recovered nothing from the markup; a strict
        # caller hears the engine's error instead.
        def host_fragment(processed, host_doc, strict)
          ::Leptris::XML::DocumentFragment.parse(processed, host_doc)
        rescue ::Leptris::XML::ParseError
          raise if strict

          nil
        end

        # The engine's fragment parse recovers mismatched tags silently
        # (status 0: <a><b></a> comes back as <a><b/></a>), where the
        # strict document parse the fragment path replaces raised. A
        # strict caller (append_xml) gets the nesting checked here; the
        # engine still does the actual parse.
        def strict_fragment_error(xml)
          xml = xml.b # byte scan: the HTML pre-scan indexes every byte
          stack = []
          i = 0
          while (lt = xml.index("<", i))
            if xml[lt, 4] == "<!--"
              close = xml.index("-->", lt)
              return "unterminated comment" unless close

              i = close + 3
              next
            end
            if xml[lt, 9] == "<![CDATA["
              close = xml.index("]]>", lt)
              return "unterminated CDATA section" unless close

              i = close + 3
              next
            end
            gt = tag_end(xml, lt)
            return "unterminated tag" unless gt

            tag = xml[lt..gt]
            if tag.start_with?("<!", "<?")
              if tag.match?(Moxml::RactorLocal.regexp(/\A<!(?i:doctype)/))
                return "doctype in fragment"
              end
            elsif tag.start_with?("</")
              name = tag[2...-1].strip
              return "unexpected closing tag </#{name}>" unless stack.pop == name
            else
              stack << tag[1...-1].split(Moxml::RactorLocal.regexp(/\s/), 2).first unless tag.end_with?("/>")
            end
            i = gt + 1
          end
          stack.empty? ? nil : "unclosed tag <#{stack.last}>"
        end

        # The ">" ending the tag at +from+, skipping quoted attribute
        # values. Byte-indexed (getbyte + integer compares — no
        # 1-char String per byte, #868) on the binary view its caller
        # hands in.
        def tag_end(xml, from)
          quote = nil
          i = from
          length = xml.bytesize
          while i < length
            byte = xml.getbyte(i)
            if quote
              quote = nil if byte == quote
            elsif QUOTE_BYTES.include?(byte)
              quote = byte
            elsif byte == 62
              return i
            end
            i += 1
          end
          nil
        end

        def iterparse(xml, mode = :top_level, _context = nil, &block)
          raise ArgumentError, "iterparse requires a block" unless block

          ctx = _context || Context.new(:leptris)
          ::Leptris::XML::Iterparse.parse(xml, mode: mode) do |element|
            yield(Node.wrap(element, ctx))
          end
        end

        def iterparse_file(path, mode = :top_level, _context = nil, &block)
          raise ArgumentError, "iterparse_file requires a block" unless block

          ctx = _context || Context.new(:leptris)
          ::Leptris::XML::Iterparse.parse_file(path, mode: mode) do |element|
            yield(Node.wrap(element, ctx))
          end
        end

        def serialize_html(node, options = {})
          kwargs = options.slice(:indent, :indent_text).compact
          if kwargs.empty?
            return node.to_html
          end
          unless HTML_SERIALIZE_INDENT
            raise Moxml::AdapterError.new(
              "HTML serialization with indent options requires leptris >= 1.9.338.0 " \
              "(got #{::Leptris::VERSION})",
              adapter: name, operation: "serialize_html",
            )
          end
          node.to_html(**kwargs)
        end

        # XHTML shape (issue #390): the binding's XML method on an
        # HTML document — void elements short-form (<br/>), non-void
        # paired, raw text escaped, no declaration. The indent knobs
        # thread the #354 machinery.
        def serialize_xhtml(node, options = {})
          kwargs = { no_decl: true }
          kwargs.merge!(options.slice(:indent, :indent_text, :encoding).compact)
          if node.is_a?(::Leptris::XML::Document)
            safe_document_to_xml(node, kwargs)
          else
            safe_element_to_xml(node, kwargs)
          end
        end

        def parse_html_fragment(html, context_tag = :body, _context = nil,
                                scripting: false)
          HtmlFragmentParser.parse(html, context_tag, scripting: scripting)
        end

        def fragment_children(native_fragment)
          native_fragment.children
        end

        def serialize_fragment(native_fragment)
          native_fragment.to_html
        end

        # leptris#1771's parse-lint (§13.2.5): the binding's parse_html
        # accepts collect_errors (and mode) and records the error-token
        # stream into the document's diagnostic channel, which
        # parse_diagnostics reads. Face-probed — the zero-dep gem lets
        # consumers resolve bindings predating the kwarg.
        COLLECT_ERRORS_NATIVE = HtmlInput::COLLECT_ERRORS_NATIVE

        # The HTML parse is HTML5 (WHATWG) by default, the browser and
        # html5lib model; pass mode: :html4 for the libxml2/Nokogiri
        # compatibility shape. Pass scripting: true to parse noscript
        # elements as RAWTEXT (what a browser with scripting does).
        #
        # HtmlInput prepares the source (CRLF normalisation, NUL
        # handling, scripting stand-in) and normalises the parsed tree
        # (NUL restoration, text-node coalescing) — engine-level gaps
        # documented in issue #915.
        def parse_html(html, options = {}, _context = nil)
          html_string = html.is_a?(IO) || html.is_a?(StringIO) ? html.read : html.to_s
          mode = options.fetch(:mode, :whatwg)
          prepared = HtmlInput.prepare(html_string,
                                       scripting: options[:scripting] == true)
          native_doc = HtmlInput.parse_native(
            prepared.text,
            mode: mode,
            collect_errors: options[:collect_errors] == true,
          )
          HtmlInput.restore_document(native_doc, prepared)
          # HTML nodes are minted through the wrapper classes like XML
          # parses: without the registration, nodes created from an HTML
          # document answer the bare binding classes, which lack the
          # contract faces (e.g. the `native_document` alias the
          # mutation paths call).
          register_mint_klasses!(native_doc, hot: true)
          set_entity_markers(native_doc, false)
          bump_serialize_generation
          Wrappers::Document.new(native_doc, _context || Context.new(:leptris))
        end

        # nil when no parse flag is requested — the binding treats a
        # nil options hash as plain defaults (matching libxml2/
        # Nokogiri semantics: blanks kept, no ATTLIST defaults).
        # noblanks forwards only once the engine flag is libxml2-safe
        # (see ENGINE_NOBLANKS_SAFE); otherwise it is moxml-side.
        #
        # The SKIP_ bookkeeping opt-outs (leptris-ruby#352, engine
        # 1.9.272): duplicate attributes admit silently (first wins,
        # no recover diagnostic) and source columns degrade (lines
        # still resolve). Caller opt-in only — never defaults. The
        # constant probe is the dependency-boundary check (the gem
        # is zero-dep; user-resolved binding versions predate them).
        NATIVE_PARSE_SKIPS =
          ::Leptris::XML::ParseOptions.const_defined?(:SKIP_DUP_DETECTION) &&
          ::Leptris::XML::ParseOptions.const_defined?(:SKIP_SOURCE_POSITIONS)

        def parse_flags(options, recover: false, context: nil)
          flags = 0
          flags |= ::Leptris::XML::ParseOptions::DTDATTR if options[:dtdattr] == true
          flags |= ::Leptris::XML::ParseOptions::KEEP_ENTITY_REFS if NATIVE_ENTITY_REFS &&
            (context&.config&.entity_mode == :keep ||
             options[:keep_entity_refs] == true)
          flags |= ::Leptris::XML::ParseOptions::NOBLANKS if options[:noblanks] == true && ENGINE_NOBLANKS_SAFE
          if NATIVE_PARSE_SKIPS
            po = ::Leptris::XML::ParseOptions
            flags |= po::SKIP_DUP_DETECTION if options[:skip_dup_detection] == true
            flags |= po::SKIP_SOURCE_POSITIONS if options[:skip_source_positions] == true
          end
          if recover
            # #369: flags and the recover kwarg ride the same
            # options struct (leptris-ruby's constructor composes
            # both).
            return ::Leptris::XML::ParseOptions.new(flags, recover: true)
          end

          flags.zero? ? nil : ::Leptris::XML::ParseOptions.new(flags)
        end

        # XML whitespace exactly — \v and \f are not XML space.
        BLANK_TEXT_RE = /\A[ \t\r\n]*\z/

        # libxml2's XML_PARSE_NOBLANKS semantics (issues #153/#156):
        # drop WHOLLY-whitespace text nodes; the boundary spaces of
        # text-bearing nodes stay (mixed content cannot be
        # re-indented). Raw-pointer walk over the root subtree — the
        # same batch child-pointer pattern the materializer uses.
        def strip_blank_text_nodes!(doc)
          binding_ffi = ::Leptris::XML::FFI
          root = binding_ffi.leptris_document_root(doc.c_ptr)
          return unless root && !root.null?

          strip_blanks_under(root, binding_ffi, ::FFI::MemoryPointer.new(:pointer, 64), 64)
        end

        def strip_blanks_under(ptr, binding_ffi, buf, capacity)
          count = binding_ffi.leptris_node_children(ptr, buf, capacity)
          while count == capacity
            capacity *= 4
            buf = ::FFI::MemoryPointer.new(:pointer, capacity)
            count = binding_ffi.leptris_node_children(ptr, buf, capacity)
          end

          # Snapshot before unlinking or recursing — both reuse the
          # buffer for the next level.
          children = buf.read_array_of_pointer(count)
          children.each do |child|
            case binding_ffi.leptris_node_get_type(child)
            when ::Leptris::XML::FFI::NODE_ELEMENT
              strip_blanks_under(child, binding_ffi, buf, capacity)
            when ::Leptris::XML::FFI::NODE_TEXT
              content = binding_ffi.leptris_text_node_get_content(child)
              next unless content.match?(Moxml::RactorLocal.regexp(BLANK_TEXT_RE))

              binding_ffi.check_status(binding_ffi.leptris_node_unlink(child))
            end
          end
        end

        def parse_errors(native_doc)
          attachments.get(native_doc, :parse_errors) || NO_PARSE_ERRORS
        end

        # leptris#1200 recover diagnostics (binding FFI >= the
        # 1.9.206 surface adoption; probed, not version-gated —
        # lockstep trains have shipped gems without faces).
        DIAG_KINDS = %i[
          invalid not_allowed_anywhere not_allowed_here
          not_allowed_yet incomplete missing_required_attr
          attr_not_allowed attr_value_invalid
          char_content_invalid recover
        ].freeze

        def parse_diagnostics(native_doc)
          ffi = ::Leptris::XML::FFI
          return [] unless native_doc.is_a?(::Leptris::XML::Document) &&
            ffi.respond_to?(:leptris_document_parse_diag_count)

          doc = native_doc.c_ptr
          count = ffi.leptris_document_parse_diag_count(doc)
          return [] if count.zero?

          # leptris#1771: one face carries the diag's machine-readable
          # code plus line/column with the entry (nil when the engine
          # has no token code — pre-#1771 records). The face probe
          # keeps older bindings on kind+message (issue #408).
          lint_code = if ffi.respond_to?(:leptris_document_parse_diag_code)
                        ffi.method(:leptris_document_parse_diag_code)
                      end

          kind_ptr = ::FFI::MemoryPointer.new(:int)
          diagnostics = []
          count.times do |i|
            buffer = ::FFI::MemoryPointer.new(512)
            next unless ffi.leptris_document_parse_diag(
              doc, i, kind_ptr, buffer, 512
            ) == 1

            kind = DIAG_KINDS[kind_ptr.read_int] || :unknown
            diag = { kind: kind, message: buffer.read_string }
            if lint_code
              code_buf = ::FFI::MemoryPointer.new(:char, 128)
              line_ptr = ::FFI::MemoryPointer.new(:int)
              column_ptr = ::FFI::MemoryPointer.new(:int)
              lint_code.call(doc, i, code_buf, 128, line_ptr, column_ptr)
              code = code_buf.read_string
              diag[:code] = code.empty? ? nil : code
              diag[:line] = line_ptr.read_int.zero? ? nil : line_ptr.read_int
              diag[:column] =
                column_ptr.read_int.zero? ? nil : column_ptr.read_int
            end
            diagnostics << diag
          end
          diagnostics
        end

        def create_document(_native_doc = nil)
          register_mint_klasses!(::Leptris::XML::Document.create)
        end

        # Register the Identity classes as the document's walk- and
        # construction-mint classes (NATIVE_C_MINT, leptris-ruby#340):
        # kind order matches install_child_klasses — element, text,
        # comment, cdata, pi. Parsed documents register right after
        # the binding mint. Unregistered bindings (older floors, the
        # C-mint off) are unchanged — the shell path stays.
        # Identity lives under the NATIVE_READ_LAYER gate — on the
        # FFI-only lane (windows, or a binding whose native bundle
        # fails to load) the constant must not be referenced at load
        # time. register_mint_klasses! never reads it there
        # (NATIVE_C_MINT is false).
        MINT_KIND_CLASSES = if NATIVE_READ_LAYER
                              [
                                Identity::ELEMENT,
                                Identity::TEXT,
                                Identity::COMMENT,
                                Identity::CDATA,
                                Identity::PROCESSING_INSTRUCTION,
                              ].freeze
                            else
                              [].freeze
                            end

        # The hot klass variants (TODO.perf/39(a), leptris-ruby#627):
        # define_hot_readers installs the C readers (name/content)
        # directly on the subclass, so lookup answers in C with no
        # contract-module shadow. The C bodies must not shadow
        # contract semantics: `attribute` answers the value string
        # (the contract returns the attribute object) and `name` is
        # element-shaped (non-element contracts shape it), so those
        # stay shadowed. Memoized lazily: the Native module can be
        # defined after this file evaluates.
        def hot_kind_classes
          return nil if RactorLocal.available? && !RactorLocal.main?

          @hot_kind_classes ||=
            if NATIVE_READ_LAYER &&
                defined?(::Leptris::XML::Native) &&
                ::Leptris::XML::Native.respond_to?(:define_hot_readers)
              hot_el = Class.new(Identity::ELEMENT)
              ::Leptris::XML::Native.define_hot_readers(hot_el)
              if ::Leptris::XML::Native.respond_to?(:define_hot_text)
                # The binding's C hot text face handles the marker-free
                # UTF-8 branch inline and delegates entity-bearing and
                # non-UTF-8 cases to `__text_ruby` (leptris-ruby#808).
                ::Leptris::XML::Native.define_hot_text(hot_el)
              else
                # Hot element text: the C content reader IS the
                # element's aggregated text on entity-free documents
                # (the only documents hot classes are registered on),
                # so alias it without a Ruby frame. deopt_hot_text!
                # removes the alias (falling back to the state-checked
                # Element#text) the moment a hot document turns
                # entity-bearing.
                hot_el.alias_method(:text, :text_read)
                @hot_text_aliased = true
              end
              hot_el.remove_method(:attribute)
              hot_tx = Class.new(Identity::TEXT)
              ::Leptris::XML::Native.define_hot_readers(hot_tx)
              hot_tx.remove_method(:attribute)
              hot_tx.remove_method(:name)
              # REVERTED (measured, the pinned runner): the
              # consumer-contract binding (leptris-ruby#635) was
              # bound here in 0.6.10 - the C children/attribute
              # SHADOWED the facade's tuned lanes (the address-token
              # children and the attribute packet) and every
              # structural row regressed: walk warm 0.67x -> 0.49x,
              # attr pairs 8.18x -> 6.65x, xpath count 2.13x -> 1.48x.
              # The faces remain available to row-shaped consumers
              # via the moxml-rs data plane; the facade dispatch
              # keeps its tuned lanes.
              hot_set = [hot_el, hot_tx, Identity::COMMENT,
                         Identity::CDATA,
                         Identity::PROCESSING_INSTRUCTION].freeze
              # The klass-propagating reads (#246) mint through the
              # RECEIVER class's child map - the hot classes need
              # their own, or the C visit mint yields nil for their
              # entries (the root-level // gather truncated at depth
              # >= 2 while the C children read stayed correct).
              if NATIVE_KLASS_CHILDREN
                hot_set.first(2).each do |klass|
                  klass.install_child_klasses(hot_set)
                end
              end
              hot_set
            end
        end

        # Removes the hot classes' raw text alias: from then on the
        # inherited state-checked Element#text serves (entity restores
        # apply). Called when a document that was hot-registered
        # (clean parse) turns entity-bearing. Main Ractor only — hot
        # classes are never registered on worker Ractors.
        def deopt_hot_text!
          return if RactorLocal.available? && !RactorLocal.main?
          return unless @hot_text_aliased

          klasses = @hot_kind_classes
          return unless klasses

          hot_el = klasses[0]
          return unless hot_el.instance_method(:text).owner == hot_el

          hot_el.remove_method(:text)
          nil
        rescue NameError
          nil
        end

        def register_mint_klasses!(binding_doc, hot: false)
          return binding_doc unless NATIVE_C_MINT && binding_doc

          klass_set = if hot && (klasses = hot_kind_classes)
                        klasses
                      else
                        MINT_KIND_CLASSES
                      end
          binding_doc.register_wrapper_klasses(klass_set)
          binding_doc
        end

        # Native builder factories: one C call and a TypedData wrap.
        # Adopted from 1.9.163.5, where native mutations became
        # version-coherent (leptris-ruby#204/#208) — the earlier
        # rejection (stale binding memos + per-attach bridge cost)
        # no longer applies: add_child carries a native fast path.
        def create_native_element(name, owner_doc = nil)
          if NATIVE_MUTATIONS_COHERENT && owner_doc
            return owner_doc.native_create_element(name.to_s)
          end

          (owner_doc || create_document).create_element(name.to_s)
        end

        # MINT_PRIMED: the compiled ext's create_element takes
        # optional (context, adapter) and pre-writes the contract
        # ivars in C — arity -1 vs the old 2. Self-gating: no
        # version floor, the probe reads the loaded ext.
        MINT_PRIMED = defined?(::Leptris::XML::NativeNode) &&
          ::Leptris::XML::NativeNode
            .method(:create_element).arity == -1

        def mints_primed?
          MINT_PRIMED
        end

        def create_primed_element(name, owner_doc:, context:, adapter:)
          validate_element_name(name)
          # One dispatch: the compiled mint IS the wrapper factory.
          # The binding's native_create_element hop added a Ruby frame
          # (plus a redundant to_s and nil-branch) around a C call
          # that takes the same four arguments.
          ::Leptris::XML::NativeNode.create_element(owner_doc, name.to_s, context, adapter)
        end

        def create_native_text(content, owner_doc = nil)
          if NATIVE_MUTATIONS_COHERENT && owner_doc
            return owner_doc.native_create_text(content)
          end

          (owner_doc || create_document).create_text_node(content)
        end

        def create_native_cdata(content, owner_doc = nil)
          (owner_doc || create_document).create_cdata(content)
        end

        def create_native_comment(content, owner_doc = nil)
          (owner_doc || create_document).create_comment(content)
        end

        def create_native_processing_instruction(target, content)
          doc = create_document
          doc.create_processing_instruction(target.to_s, content.to_s)
        end

        def create_native_doctype(name, external_id, system_id)
          CustomizedLeptris::Doctype.new(name, external_id, system_id)
        end

        def create_native_declaration(version, encoding, standalone)
          CustomizedLeptris::Declaration.new(version, encoding, standalone)
        end

        def create_native_entity_reference(name, owner_doc = nil)
          if NATIVE_ENTITY_REFS && owner_doc
            # The document now retains a native entity reference. The
            # C-mint children lane registers five kinds and mints any
            # other as a base shell that has lost its kind, so its
            # trees take the binding children path (native_keep_entity_refs?).
            set_keep_entity_refs(owner_doc, true)
            return owner_doc.create_entity_reference(name.to_s)
          end

          CustomizedLeptris::EntityReference.new(name)
        end

        def entity_reference_name(node)
          return node.name if NATIVE_ENTITY_REFS &&
            node.is_a?(::Leptris::XML::EntityReference)

          node.name if node.is_a?(CustomizedLeptris::EntityReference)
        end

        def declaration_attribute(declaration, attr_name)
          declaration.public_send(attr_name) if attr_matches?(attr_name)
        end

        def set_declaration_attribute(declaration, attr_name, value)
          declaration.public_send("#{attr_name}=", value) if attr_matches?(attr_name)
        end

        def attr_matches?(attr_name)
          %w[version encoding standalone].include?(attr_name.to_s)
        end
        private :attr_matches?

        def has_declaration?(native_doc, _wrapper)
          return true if attachments.get(native_doc, :declaration)

          attachments.key?(native_doc, :had_source_declaration) &&
            attachments.get(native_doc, :had_source_declaration)
        end

        def remove_declaration(native_doc)
          attachments.delete(native_doc, :declaration)
          attachments.delete(native_doc, :had_source_declaration)
          if NATIVE_DOC_PARTS && native_doc.is_a?(::Leptris::XML::Document)
            native_doc.clear_declaration
          end
        end

        def create_native_namespace(element, prefix, uri)
          element = to_binding(element) if NATIVE_READ_LAYER
          result = element.add_namespace_definition(prefix, uri)
          attachments.delete(element, :namespace_cleared) if prefix.nil?
          result
        end

        # The engine's declaration face (present on the binding floor,
        # 1.9.462.0); the raw attribute removal raises "Not found"
        # here — a declaration was never an attribute on this lane
        # (#653).
        def remove_namespace_definition(element, prefix)
          element = to_binding(element) if NATIVE_READ_LAYER
          element.remove_namespace_definition(prefix)
          nil
        end

        # remove_namespaces!: strip every declaration and clear the raw
        # binding namespace links so the engine's native XPath (which
        # matches on native namespace membership) sees the same
        # unqualified tree the wrapper faces report.
        def native_remove_namespaces(node)
          binding = node.is_a?(NN) ? to_binding(node) : node
          unless binding.is_a?(::Leptris::XML::Node) ||
              binding.is_a?(::Leptris::XML::Document)
            return nil
          end

          clear_element_namespaces!(binding)
          binding
        end

        def clear_element_namespaces!(node)
          if node.is_a?(::Leptris::XML::Element)
            node.attribute_pairs.each do |qualified, value|
              qualified = qualified.to_s
              next unless qualified.include?(":")

              node.remove_attribute(qualified)
              node[qualified.split(":", 2).last] = value.to_s
            end
            node.namespace_definitions.each do |decl|
              node.remove_namespace_definition(decl.prefix)
            rescue ::Leptris::XML::Error
              nil
            end
            node.namespace = nil
          end
          node.children.each do |child|
            clear_element_namespaces!(child) if child.is_a?(::Leptris::XML::Element)
          end
        end

        def set_namespace(node, namespace)
          node = to_binding(node) if NATIVE_READ_LAYER
          if node.is_a?(::Leptris::XML::Attr) || node.is_a?(SnapshotAttribute)
            return set_attribute_namespace(node, namespace)
          end

          # XPath-result rows carry no rebinding face (ResultAttr has
          # no name=): with an owner element the rebind goes through
          # the same recreate-with-qualified-name path; a DETACHED row
          # (the common @* result — no owner scope to resolve against,
          # #679) is a named NotImplementedError, not a NoMethodError.
          if node.is_a?(::Leptris::XML::ResultAttr)
            return set_attribute_namespace(node, namespace) if node.parent.is_a?(::Leptris::XML::Element)

            raise Moxml::NotImplementedError.new(
              "rebinding a detached XPath-result attribute is not supported by the " \
              "leptris adapter — read the attribute through its element " \
              "(element[name] or element.attributes) and rebind that one",
              feature: "Attribute#namespace=",
              adapter: name,
            )
          end

          element = node
          if namespace.nil?
            # Nokogiri contract (#164, #738): detach this element's
            # namespace only. Rename prefixed elements to their local
            # part (the engine drops the namespace link with it); for
            # unprefixed elements record the cleared state on the
            # element, leaving the tree's declarations untouched so
            # descendants keep their own namespaces and a root does not
            # gain a duplicate xmlns="".
            unless element.prefix.to_s.empty?
              element.name = element.name.split(":", 2)[-1]
            end
            attachments.set(element, :namespace_cleared, true)
            return element
          end

          attachments.delete(element, :namespace_cleared)
          prefix = namespace.is_a?(String) ? nil : namespace.prefix
          uri = namespace.is_a?(String) ? namespace : namespace.href
          if prefix.nil? || prefix.empty?
            element.default_namespace = uri.to_s
            # Drop any prefix from the element name: a default namespace
            # never applies to a prefixed name.
            element.name = element.name.split(":", 2)[-1] if element.name.include?(":")
          else
            # Name is the local part re-prefixed (a qname create leaves
            # "p:c"; re-joining without the split would double —
            # issue #208). Declare only when the prefix is not already
            # in scope: under a parent that binds p, a bare name set
            # is enough (leptris resolves through ancestors). Detached
            # elements still get the declaration so a standalone
            # serialize stays well-formed.
            local = element.name.split(":", 2)[-1]
            element.name = "#{prefix}:#{local}"
            already = resolve_prefix_ns(element, prefix)
            needs_decl = already.nil? || already.href.to_s != uri.to_s
            # Detached elements that will be attached under a declaring
            # parent must not carry their own declaration — that is
            # the create_element(qname) + namespace= + attach order
            # (issue #208). Standalone serialize of a still-detached
            # namespaced element is the add_namespace caller's job.
            if needs_decl && !element.parent.nil?
              element.add_namespace_definition(prefix, uri.to_s)
            end
          end
          element
        end

        # Attr is an immutable value object: namespace changes go
        # through the owning element, recreating the attribute with a
        # qualified name, and yield a fresh native for the wrapper.
        # A parent-backed ResultAttr anchors on node.parent.
        def set_attribute_namespace(attr, namespace)
          element = attr.is_a?(::Leptris::XML::ResultAttr) ? attr.parent : attr.element
          local = attr.name.include?(":") ? attr.name.split(":", 2)[1] : attr.name
          value = attr.value
          qualified_old = attr.is_a?(SnapshotAttribute) ? attr.qualified_name : attr.name
          element.remove_attribute(qualified_old)
          prefix = namespace.is_a?(String) ? nil : namespace&.prefix
          uri = namespace.is_a?(String) ? namespace : namespace&.href
          qualified = prefix.nil? || prefix.empty? ? local : "#{prefix}:#{local}"
          element[qualified] = value
          if prefix && !prefix.empty? && !uri.to_s.empty? && !resolve_prefix_ns(element, prefix)
            element.add_namespace_definition(prefix, uri.to_s)
          end
          if attr.is_a?(SnapshotAttribute)
            # Mutation-return contract: hand back the same native
            # CLASS the caller tracks, refreshed for the new qname.
            return SnapshotAttribute.new(local, qualified, value, element)
          end

          element.attribute_nodes.reverse.find { |candidate| candidate.name == qualified }
        end

        def namespace(node)
          node = to_binding(node) if NATIVE_READ_LAYER
          if node.is_a?(::Leptris::XML::Element) &&
              attachments.get(node, :namespace_cleared)
            return nil
          end

          # SnapshotAttribute: resolve the prefix against the owning
          # element's scope (same contract as the Attr branch below);
          # unprefixed names (plain attributes, xmlns declarations)
          # resolve the real binding Attr for the declaration walk.
          if node.is_a?(SnapshotAttribute)
            if (prefix = prefix_part(node.qualified_name))
              resolved = resolve_prefix_ns(node.element, prefix)
              return resolved if resolved
              return implicit_xml_namespace(node) if prefix == "xml"

              return nil
            end

            real = node.resolve!
            return real && namespace(real)
          end

          # XPath results mint ResultAttr (parent-backed): the same
          # prefix-against-owner contract as the Attr branch below,
          # anchored on the parent element — ResultAttr carries no
          # namespace/element faces of its own (#582 bug 1: the Attr
          # branch's node.namespace crashed it).
          if node.is_a?(::Leptris::XML::ResultAttr)
            if (prefix = prefix_part(node.name))
              resolved = resolve_prefix_ns(node.parent, prefix)
              return resolved if resolved
              return implicit_xml_namespace(node) if prefix == "xml"

              return nil
            end

            return nil
          end

          # The binding resolves Attr#namespace to the declaration but
          # without the prefix; when the qualified name carries one,
          # prefer the in-scope declaration that binds it so wrappers
          # keep prefix and uri.
          if node.is_a?(::Leptris::XML::Attr) &&
              (prefix = node.prefix || prefix_part(node.name))
            resolved = resolve_prefix_ns(node.element, prefix)
            return resolved if resolved
            # The xml prefix is reserved (Namespaces in XML 1.0 §2.10):
            # bound to its URI on every element, never in
            # namespace_definitions, so the scope walk always misses.
            return implicit_xml_namespace(node) if prefix == "xml"
          end

          ns = node.namespace
          return implicit_xml_namespace(node) if reserved_xml_uri?(ns)
          return ns unless ns.nil?

          # Set-side namespaces (created attributes, renamed elements)
          # carry a prefix the native resolver did not bind; resolve
          # through the scope chain so wrapper-level access stays
          # XML-correct.
          owner = node.is_a?(::Leptris::XML::Attr) ? node.element : node
          prefix = if node.is_a?(::Leptris::XML::Attr)
                     node.prefix || prefix_part(node.name)
                   else
                     prefix_part(node.name)
                   end
          return nil if prefix.nil?

          resolve_prefix_ns(owner, prefix)
        end

        # Nearest in-scope declaration of prefix, walking owner then
        # ancestors. Unbound prefix → nil. Returns the Namespace object
        # so wrappers keep prefix and uri.
        def resolve_prefix_ns(owner, prefix)
          current = owner
          while current.is_a?(::Leptris::XML::Element)
            hit = current.namespace_definitions.find { |ns| ns.prefix == prefix }
            return hit if hit

            current = current.parent
          end
          nil
        end

        # The binding reports an attribute's namespace as a bare URI
        # String; when no prefix can be recovered from the qualified
        # name, the reserved xml binding must still answer for xml:*
        # attributes.
        RESERVED_XML_URI = "http://www.w3.org/XML/1998/namespace"

        def reserved_xml_uri?(namespace)
          case namespace
          when ::Leptris::XML::Namespace
            namespace.prefix.to_s.empty? && namespace.href == RESERVED_XML_URI
          when String
            namespace == RESERVED_XML_URI
          else
            false
          end
        end

        def implicit_xml_namespace(node)
          owner = if node.is_a?(::Leptris::XML::Attr) ||
              node.is_a?(SnapshotAttribute)
                    node.element
                  elsif node.is_a?(::Leptris::XML::ResultAttr)
                    node.parent
                  else
                    node
                  end
          return nil unless owner.is_a?(::Leptris::XML::Element)

          ::Leptris::XML::Namespace.new(owner, RESERVED_XML_URI, prefix: "xml")
        end

        def prefix_part(name)
          name.include?(":") ? name.split(":", 2)[0] : nil
        end

        def processing_instruction_target(node)
          if NATIVE_READ_LAYER &&
              (node.is_a?(NN) || node.is_a?(AddressNode))
            return to_binding(node).target
          end

          node.target
        end

        # Walk-minted binding nodes carry the engine's kind int in
        # @node_type (the visit callback primes it); one ivar read
        # replaces the class-case chain on the per-wrap hot path.
        VISIT_NODE_TYPES = %i[element text comment cdata
                              processing_instruction doctype].freeze

        def node_type(node)
          # SnapshotAttribute natives are first-class attributes: the
          # listing face and the pure-Ruby XPath engine's attribute
          # steps both produce them; reads (name/value/element) are
          # complete on the snapshot itself.
          return :attribute if node.is_a?(SnapshotAttribute)

          return :namespace if node.is_a?(::Leptris::XML::Namespace)

          # Address tokens carry the parent-reported WS kind.
          if node.is_a?(AddressNode)
            mapped = VISIT_NODE_TYPES[node.kind]
            return mapped if mapped
          end

          if node.is_a?(::Leptris::XML::Node) &&
              node.instance_variable_defined?(:@node_type)
            kind = node.instance_variable_get(:@node_type)
            if kind.is_a?(Integer)
              mapped = VISIT_NODE_TYPES[kind]
              return mapped if mapped
            end
          end

          if NATIVE_READ_LAYER &&
              node.is_a?(::Leptris::XML::NativeNode)
            type = NN_NODE_TYPE.bind_call(node)
            # The native layer spells PIs :pi; the wrapper contract
            # (node_type_map) says :processing_instruction.
            return :processing_instruction if type == :pi

            return type
          end

          # Frequency-ordered: elements and text dominate every real
          # document, and Node.wrap dispatches here once per cold
          # wrap. CDATA must precede Text (CDATA < Text in the
          # binding).
          case node
          when ::Leptris::XML::Element then :element
          when ::Leptris::XML::CDATA then :cdata
          when ::Leptris::XML::Text, CustomizedLeptris::TextSegment then :text
          when ::Leptris::XML::Attr, ::Leptris::XML::ResultAttr then :attribute
          when ::Leptris::XML::Comment then :comment
          when ::Leptris::XML::ProcessingInstruction then :processing_instruction
          when ::Leptris::XML::Document then :document
          when ::Leptris::XML::DocType, CustomizedLeptris::Doctype then :doctype
          when CustomizedLeptris::Declaration then :declaration
          when CustomizedLeptris::EntityReference then :entity_reference
          when ::Leptris::XML::EntityReference then :entity_reference if NATIVE_ENTITY_REFS
          else :unknown
          end
        end

        # Subtree digest over the binding node (issue #173). Only
        # binding Nodes carry a C node handle: the synthetic
        # wrappers (declarations, doctypes, entity markers) and the
        # lightweight Attr triples answer nil.
        def digest(node, drop_ws_text: false)
          if NATIVE_READ_LAYER &&
              (node.is_a?(::Leptris::XML::NativeNode) ||
               node.is_a?(AddressNode))
            return to_binding(node).digest(drop_ws: drop_ws_text)
          end
          return nil unless node.is_a?(::Leptris::XML::Node) &&
            !node.is_a?(::Leptris::XML::ResultAttr)

          node.digest(drop_ws: drop_ws_text)
        end

        def node_name(node)
          return node.root_name if node.is_a?(::Leptris::XML::DocType)

          # Address tokens: the fast_name face is element-only (nil
          # otherwise); PIs answer their target.
          if node.is_a?(AddressNode)
            if node.kind == 4
              return ::Leptris::XML::Native.fast_pi_target(
                node.address,
              ).to_s
            end

            return ::Leptris::XML::Native.fast_name(node.address).to_s
          end

          if NATIVE_READ_LAYER && node.is_a?(::Leptris::XML::NativeNode)
            # PIs expose no name through the native layer.
            return to_binding(node).target.to_s if NN_NODE_TYPE.bind_call(node) == :pi

            name = NN_NAME.bind_call(node)
            return name if NATIVE_STRINGS_UTF8

            name.dup.force_encoding(Encoding::UTF_8)
          end

          # FFI-only lane: the binding's Element#name memo freezes the
          # lexical QName it computed while the prefix had no resolved
          # namespace yet (create_element + add_namespace + namespace=),
          # and later reads keep it — C14N then renders "ds:ds:SignedInfo"
          # (#846). Read the local name fresh and apply the binding's
          # own rule: an UNDECLARED prefix keeps the QName (ruby#474).
          if node.is_a?(::Leptris::XML::Element)
            local = ::Leptris::XML::FFI.leptris_element_name(node.c_ptr)
            prefix = node.prefix
            return "#{prefix}:#{local}" if prefix && !prefix.empty? &&
              node.namespace.nil?

            return local.to_s.dup.force_encoding("UTF-8")
          end

          node.name.to_s.dup.force_encoding("UTF-8")
        end

        def set_node_name(node, name)
          node = to_binding(node) if NATIVE_READ_LAYER
          result = case node
                   when ::Leptris::XML::ProcessingInstruction then node.target = name
                   else node.name = name
                   end
          mark_xpath_name_stale(node)
          result
        end

        def duplicate_node(node)
          node = to_binding(node) if NATIVE_READ_LAYER
          case node
          when CustomizedLeptris::Declaration
            CustomizedLeptris::Declaration.new(node.version, node.encoding, node.standalone)
          when CustomizedLeptris::Doctype
            CustomizedLeptris::Doctype.new(node.name, node.external_id, node.system_id)
          when CustomizedLeptris::EntityReference
            CustomizedLeptris::EntityReference.new(node.name)
          when ::Leptris::XML::Element
            # Nokogiri parity: a duplicated node belongs to the source
            # node's document (detached, no parent), so attaching it
            # there is a same-document move rather than a cross-document
            # adoption.
            doc = node.document
            doc ? duplicate_element_in_document(doc, node) : node.dup
          when ::Leptris::XML::Text, ::Leptris::XML::CDATA,
               ::Leptris::XML::Comment, ::Leptris::XML::ProcessingInstruction
            doc = node.document
            doc ? duplicate_content_in_document(doc, node) : node.dup
          when ::Leptris::XML::EntityReference
            doc = node.document
            doc ? doc.create_entity_reference(node.name.to_s) : node.dup
          else
            node.dup
          end
        end

        # Copy a content node into +doc+ (Nokogiri dup keeps the source
        # document).
        def duplicate_content_in_document(doc, node)
          case node
          when ::Leptris::XML::Text
            doc.create_text_node(node.content.to_s)
          when ::Leptris::XML::CDATA
            doc.create_cdata(node.content.to_s)
          when ::Leptris::XML::Comment
            doc.create_comment(node.content.to_s)
          when ::Leptris::XML::ProcessingInstruction
            doc.create_processing_instruction(node.target.to_s, node.content.to_s)
          else
            node.dup
          end
        end

        # Deep-copy an element subtree inside its own document. Own
        # declarations are copied verbatim; namespace bindings the
        # subtree inherits from ancestors outside the copy (element
        # names and attribute prefixes) are materialized on the copy
        # root, as libxml2 does when duplicating a node.
        def duplicate_element_in_document(doc, src)
          needed = {}
          copy = duplicate_element_copy(doc, src, {}, needed)
          needed.each do |prefix, uri|
            key = prefix.to_s
            next if copy.namespace_definitions.any? do |decl|
              decl.prefix.to_s == key
            end

            copy.add_namespace_definition(key.empty? ? nil : key, uri)
          rescue ::Leptris::XML::Error
            nil
          end
          copy
        end

        def duplicate_element_copy(doc, src, scope, needed)
          sub = doc.create_element(duplicated_element_name(src))
          child_scope = scope
          src.namespace_definitions.each do |decl|
            prefix = decl.prefix.to_s
            sub.add_namespace_definition(prefix.empty? ? nil : prefix, decl.href)
            child_scope = child_scope.merge(prefix => decl.href.to_s)
          rescue ::Leptris::XML::Error
            nil
          end
          record_inherited_element_namespace(src, child_scope, needed)
          attrs = src.respond_to?(:attribute_pairs) ? src.attribute_pairs : []
          attrs.each do |qualified, value|
            qualified = qualified.to_s
            record_inherited_attribute_namespace(src, qualified, child_scope, needed)
            sub[qualified] = value.to_s
          end
          src.children.to_a.each do |child|
            case child
            when ::Leptris::XML::Text
              sub.add_child(doc.create_text_node(child.content.to_s))
            when ::Leptris::XML::Element
              sub.add_child(duplicate_element_copy(doc, child, child_scope, needed))
            when ::Leptris::XML::CDATA
              sub.add_child(doc.create_cdata(child.content.to_s))
            when ::Leptris::XML::Comment
              sub.add_child(doc.create_comment(child.content.to_s))
            when ::Leptris::XML::ProcessingInstruction
              sub.add_child(
                doc.create_processing_instruction(child.target.to_s, child.content.to_s),
              )
            when ::Leptris::XML::EntityReference
              sub.add_child(doc.create_entity_reference(child.name.to_s))
            end
          end
          sub
        end

        def duplicated_element_name(src)
          prefix = src.prefix.to_s
          local = src.name.to_s
          return local if prefix.empty?
          return local if local.start_with?("#{prefix}:")

          "#{prefix}:#{local}"
        end

        def record_inherited_element_namespace(src, scope, needed)
          ns = src.namespace
          return unless ns

          prefix = ns.prefix.to_s
          href = ns.href.to_s
          return if scope[prefix] == href

          needed[prefix] ||= href
        end

        def record_inherited_attribute_namespace(src, qualified, scope, needed)
          return unless qualified.include?(":")

          prefix = qualified.split(":", 2).first
          return if prefix == "xml"

          decl = resolve_prefix_ns(src, prefix)
          return unless decl
          return if scope[prefix] == decl.href.to_s

          needed[prefix] ||= decl.href.to_s
        end

        # Nokogiri/libxml2 parity: an attached element that re-declares
        # a prefix its new ancestor scope already binds to the same URI
        # drops the redundant declaration. Applied to the whole attached
        # subtree, since descendants can carry declarations of their own.
        def reconcile_attached_namespaces(node)
          element = node.is_a?(NN) ? to_binding(node) : node
          return unless element.is_a?(::Leptris::XML::Element)

          # Fast path: an inserted subtree without any namespace
          # declarations has nothing to reconcile against the ancestor
          # scope; ask the engine once instead of walking every node
          # (metanorma presentation hot path: node.next= on large
          # namespace-free subtrees).
          if element.respond_to?(:namespace_declarations_snapshot) &&
              element.namespace_declarations_snapshot.empty?
            return
          end

          reconcile_namespace_declarations(element)
        end

        def reconcile_namespace_declarations(root)
          stack = [root]
          until stack.empty?
            element = stack.pop
            parent = element.parent
            if parent.is_a?(::Leptris::XML::Element)
              element.namespace_definitions.each do |decl|
                ancestor = resolve_prefix_ns(parent, decl.prefix)
                next unless ancestor &&
                  ancestor.href.to_s == decl.href.to_s

                element.remove_namespace_definition(decl.prefix)
              end
            end
            element.children.each do |child|
              stack << child if child.is_a?(::Leptris::XML::Element)
            end
          end
        end

        # A cross-document sibling insert installs a copy in the anchor's
        # document, but the returned/anchored binding object can still
        # name the source (absorbed) document. Answer the sibling as the
        # anchor's document sees it so the facade can re-point the
        # caller's wrapper there.
        def installed_sibling_native(anchor, candidate, direction)
          anchor_binding = anchor.is_a?(NN) ? to_binding(anchor) : anchor
          return candidate unless anchor_binding.is_a?(::Leptris::XML::Node)

          candidate_binding = candidate.is_a?(NN) ? to_binding(candidate) : candidate
          sibling = direction == :previous ? anchor_binding.previous_sibling : anchor_binding.next_sibling
          return candidate unless sibling.is_a?(::Leptris::XML::Node)
          if candidate_binding.is_a?(::Leptris::XML::Node) &&
              sibling.document.equal?(candidate_binding.document)
            return candidate
          end

          sibling
        rescue ::Leptris::XML::Error
          candidate
        end

        NATIVE_ROOT_ADOPT = NATIVE_READ_LAYER

        # The engine deep-copies the foreign subtree into the target
        # document's pool (leptris#1495) and the binding memoizes the
        # INSTALLED handle — a fresh pointer distinct from the consumed
        # source. Answer the installed binding element; callers re-point
        # wrappers at it.
        def adopt_root(doc, element)
          return nil unless NATIVE_ROOT_ADOPT

          binding_doc = to_binding(doc)
          binding_doc.root = to_binding(element)
          binding_doc.root
        end

        # Element-only children through the engine-level filter: the
        # C face mints element-kind natives directly (klass-children),
        # so interleaved text/comment nodes cost nothing. Entity
        # markers are text-kind — the element filter excludes them by
        # construction, no marker split needed.
        def element_children(node)
          if NATIVE_READ_LAYER && node.is_a?(::Leptris::XML::NativeNode)
            if node.is_a?(Identity::ELEMENT)
              return node.native_element_children.to_a
            end

            return NN_ELEMENT_CHILDREN.bind_call(node).to_a
          end

          to_binding(node).element_children
        end

        # Whether the element-children rows are lazy-contract identity
        # rows whose document state is clean (entity-free, no retained
        # references, splice-safe): Element#elements hands them out as
        # an IdentityRowSet.
        def element_children_identity_rows?(node)
          return false unless NATIVE_READ_LAYER &&
            node.is_a?(::Leptris::XML::NativeNode)

          state = identity_state(node)
          (state[0] & 7) == DOC_STATE_CLEAN_FAST
        end

        # The compiled-bundle arm above mints registered Identity
        # classes — contract-carrying rows NodeSet iterates prewrapped.
        def element_children_prewrapped?
          NATIVE_READ_LAYER ? true : false
        end

        # The adapter's public children read takes one positional
        # argument, matching the adapter contract; entity-marker
        # documents take the marker-aware path through the companion
        # #children_with_entity_bearing (#218).
        def children(node)
          children_impl(node, false)
        end

        def children_with_entity_bearing(node)
          children_impl(node, true)
        end

        def children_impl(node, entity_bearing)
          # NATIVE_READ_LAYER gates the whole keep-path: it consults
          # NN_DOCUMENT (defined only with the native layer), and
          # native-less installs answer through the binding case
          # branch below, whose children already carry first-class
          # EntityReference nodes (issue #240).
          if NATIVE_READ_LAYER && NATIVE_ENTITY_REFS &&
              native_keep_entity_refs?(node)
            return to_binding(node).children.to_a
          end

          # Address tokens: element receivers take the token arm;
          # terminal kinds answer [] through the case chain below.
          if NATIVE_READ_LAYER && node.is_a?(AddressNode)
            doc = node.document
            return address_children(doc, node) if doc && node.kind.zero?

            return []
          end

          if NATIVE_READ_LAYER && node.is_a?(::Leptris::XML::NativeNode)
            # The address-native arm outranks the columnar lane: the
            # same child lists, but the tokens are plain
            # (document, address, kind) AddressNodes — the columnar
            # crossing mints a TypedData wrap + identity-cache write
            # per node in C, this arm allocates one plain token per
            # node in Ruby (ADDRESS_NATIVE above). Element receivers
            # only: their children's kinds are the WS enum the token
            # carries; document receivers keep the assembly path
            # (declaration/doctype kinds are outside the enum).
            if ADDRESS_NATIVE && !entity_bearing && element_native?(node)
              doc = doc_for(node)
              return address_children(doc, node) if doc
            end

            # Bulk C children through moxml's own scratch (see
            # NATIVE_READ_LAYER note above). Entity-marker documents
            # bridge each child for the marker split — the
            # TextSegment reconstruction reads binding text nodes;
            # the wrapper's memo supplies the flag, so deriving it
            # here costs no C parent climb per call.
            # Plain children-of-node read (no entity-marker split): the
            # columnar map answers from the last cold-subtree crossing —
            # one walk_columnar primes every child list under the asked
            # node, so a top-down consumer walk pays one crossing at the
            # root and none below it (COLUMNAR_WALK above).
            if COLUMNAR_WALK && !entity_bearing
              hit = columnar_children_hit(node)
              return hit if hit

              return prime_columnar_children(node)
            end

            natives = if NATIVE_BULK_FIXED
                        NN_CHILDREN.bind_call(node).to_a
                      else
                        bulk_native_children(node)
                      end
            return natives unless entity_bearing

            # Entity-marker documents: bridge for the marker split
            # (TextSegment reconstruction reads binding text nodes).
            doc = doc_for(node)
            bound_children = natives.map { |child| to_binding(child) }
            if doc && attachments.get(doc, :entity_markers) == false
              return bound_children
            end

            return split_entity_markers(bound_children, to_binding(node))
          end
          # Frequency-ordered: elements dominate every walk and paid
          # ten failed compares to reach the else arm.
          case node
          when ::Leptris::XML::Element
            natives = node.children.to_a
            if NATIVE_READ_LAYER && natives.size == 512
              # Binding scratch truncation (leptris-ruby#202): a
              # full batch is ambiguous — refetch through moxml's
              # own buffers to be sure.
              natives = bulk_binding_children(node)
            end
            # Parse records whether the preprocessed source held any
            # entity markers, and the ER builder path flips the flag
            # when it mints one. A false flag lets traversal skip the
            # marker split — including the per-text content fetch that
            # dominates cold children cost. Cross-document moves of
            # marker-bearing text into an entity-free document degrade
            # to literal text.
            return natives if node.document.nil? ||
              attachments.get(node.document, :entity_markers) == false

            split_entity_markers(natives, node)
          when ::Leptris::XML::Document
            assemble_document_children(node)
          when CustomizedLeptris::Declaration, CustomizedLeptris::Doctype,
               CustomizedLeptris::EntityReference, CustomizedLeptris::TextSegment,
               # Terminal node kinds pay an FFI round trip for an empty
               # list; unfiltered recursions visit every text node.
               # Address tokens of the terminal kinds (text, comment,
               # cdata, pi) have no children either.
               ::Leptris::XML::Text, ::Leptris::XML::Comment,
               ::Leptris::XML::CDATA, ::Leptris::XML::ProcessingInstruction,
               ::Leptris::XML::Attr, ::Leptris::XML::DocType,
               ::Leptris::XML::Declaration, AddressNode
            []
          else
            node.children.to_a
          end
        end

        # The address-native arm's child list: one children_addrs
        # crossing, one token per child (ADDRESS_NATIVES cache for
        # identity stability).
        ADDRESS_NATIVES = :address_natives

        def address_children(doc, node)
          addrs, kinds = ::Leptris::XML::Native.children_addrs(
            node.is_a?(AddressNode) ? node.address : node,
          )
          children = Array.new(addrs.size)
          i = 0
          while i < addrs.size
            children[i] = address_native(doc, addrs[i], kinds[i])
            i += 1
          end
          children
        end

        # One address token per (document version, address): the
        # context registry keys wrapper identity on the token, so a
        # stable token per address keeps the children[0].equal?
        # semantics across traversals. The document version stamps
        # the map — any mutation invalidates wholesale, the same
        # discipline as the columnar map and the binding's own
        # children memo.
        ADDRESS_NATIVES_CAP = 1_048_576
        DOCUMENT_REF = :document_ref

        # Shared weak reference per native document (#1057): tokens
        # and absorbed-source sets stored in attachments must not
        # strong-reference the key document or its finalizer never
        # fires.
        def document_ref(doc)
          ref = attachments.get(doc, DOCUMENT_REF)
          return ref if ref.is_a?(DocumentRef)

          ref = DocumentRef.new(doc)
          attachments.set(doc, DOCUMENT_REF, ref)
          ref
        end

        def address_native(doc, address, kind)
          pair = attachments.get(doc, ADDRESS_NATIVES)
          unless pair.is_a?(Array) && pair[0] == doc.version
            pair = [doc.version, {}]
            attachments.set(doc, ADDRESS_NATIVES, pair)
          end
          map = pair[1]
          map.clear if map.size >= ADDRESS_NATIVES_CAP
          token = map[address]
          return token if token

          token = AddressNode.new(doc, address, kind, document_ref(doc))
          map[address] = token
          token
        end

        # Element-ness of a native receiver, for the address arm's
        # gate (one kind read; the token lane answers from the
        # parent-reported kind without a crossing).
        def element_native?(node)
          NN_NODE_TYPE.bind_call(node) == :element
        end

        # Map hit for a primed node (see COLUMNAR_WALK). Served dup'd so
        # no consumer can mutate the cached list in place.
        def columnar_children_hit(node)
          doc = doc_for(node)
          return nil unless doc

          pair = attachments.get(doc, COLUMNAR_CHILDREN)
          return nil unless pair.is_a?(Array) && pair[0] == doc.version

          map = pair[1]
          return nil unless map&.key?(node)

          map[node].dup
        end

        # One walk_columnar crossing over node's subtree; stores a
        # children list for every visited node and returns node's own
        # list. Preorder + depths rebuild the parent chain on a stack;
        # the receiver's child depth is read off the first row (the
        # binding walks document/doctype receivers' children at depth
        # 0). Docless detached subtrees answer the receiver's list
        # unprimed.
        def prime_columnar_children(node)
          _names, handles, depths =
            ::Leptris::XML::Native.walk_columnar(node)
          return [] if handles.empty?

          child_depth =
            if handles[0].equal?(node)
              depths[0] + 1
            else
              depths[0]
            end
          doc = doc_for(node)
          map = doc ? {} : nil
          mine = []
          stack = []
          handles.each_with_index do |handle, i|
            depth = depths[i]
            stack[depth] = handle
            map[handle] = [] if map
            if depth >= child_depth && map
              parent = stack[depth - 1]
              map[parent] << handle if map.key?(parent)
            end
            mine << handle if depth == child_depth
          end
          # Memo-version law: the pair is stamped with the binding
          # Document#@version the map was primed under; every mutation
          # face advances that version in C, so a stale map misses the
          # hit check and re-primes — no write-side drop walk needed.
          attachments.set(doc, COLUMNAR_CHILDREN, [doc.version, map]) if map
          mine
        end

        def native_keep_entity_refs?(node)
          return false unless NATIVE_READ_LAYER &&
            node.is_a?(::Leptris::XML::NativeNode)

          doc = NN_DOCUMENT.bind_call(node)
          attachments.get(doc, :keep_entity_refs) == true
        end

        def parent(node)
          if NATIVE_READ_LAYER && node.is_a?(::Leptris::XML::NativeNode)
            parent = NN_PARENT.bind_call(node)
            return parent if parent

            doc = doc_for(node)
            return doc if doc&.root && doc.root.c_ptr.address == node.address

            return nil
          end

          # Frequency-ordered: elements dominate navigation and paid
          # three failed compares to reach the else arm.
          case node
          when ::Leptris::XML::Element then root_parent(node)
          when ::Leptris::XML::Document then nil
          when CustomizedLeptris::Declaration, CustomizedLeptris::Doctype then node.parent_doc
          when CustomizedLeptris::TextSegment, CustomizedLeptris::EntityReference then node.parent
          # Same body as the Element arm by design (frequency
          # ordering); the generic kinds are cold.
          else root_parent(node) # rubocop:disable Lint/DuplicateBranch
          end
        end

        # Fallback for natives without a registered document: walk
        # first_child/next_sibling at the FFI level and wrap binding
        # nodes over the raw pointers.
        def sibling_walk_children(node)
          ptr = ::FFI::Pointer.new(node.address)
          first = ::Leptris::XML::FFI.leptris_node_first_child(ptr)
          children = []
          current = first
          until current.null?
            children << ::Leptris::XML::Node.wrap(current, nil)
            current = ::Leptris::XML::FFI.leptris_node_next_sibling(current)
          end
          children
        end

        # Native twin for a binding node through the document's
        # address-keyed native cache — minting on miss so every
        # accessor converges on one native per node (issue #219).
        # Binding natives (Attribute/Attr, synthetic wrappers) and
        # docless nodes pass through unchanged.
        def native_twin(doc, node)
          return node unless node.is_a?(::Leptris::XML::Element)

          cache = doc.native_cache
          cache[node.c_ptr.address] ||=
            ::Leptris::XML::NativeNode.from(doc, node.c_ptr)
        end

        # The binding-node twin of bulk_native_children (identity via
        # the binding's wrap cache).
        def bulk_binding_children(node)
          copied, pointers = bulk_child_buffers(node.c_ptr)
          return node.children.to_a if copied.zero?

          doc = node.document
          Array.new(copied) do |i|
            ::Leptris::XML::Node.wrap(pointers.get_pointer(i * 8), doc)
          end
        end

        # Bulk child fetch with moxml's own grow-to-fit thread-local
        # scratch: count first (exact), size the buffers to it, wrap
        # each pointer as a native-layer node. Correct on every
        # binding version — the binding's own scratch truncates at
        # 512 on 1.9.163.x (leptris-ruby#202).
        def bulk_native_children(node)
          copied, pointers = bulk_child_buffers(::FFI::Pointer.new(node.address))
          return [] if copied.zero?

          doc = doc_for(node)
          if doc.nil?
            # Unregistered native (adapter-level use outside #root):
            # the 163.2 binding's bulk needs a document, so walk
            # siblings instead of crashing through a doc-less wrap.
            return sibling_walk_children(node)
          end

          # Share the layer's per-document identity cache (keyed by
          # node address): NativeNode.from alone mints fresh objects
          # per call on 1.9.163.x, which would fork moxml wrappers.
          cache = doc.native_cache
          Array.new(copied) do |i|
            child_ptr = pointers.get_pointer(i * 8)
            cache[child_ptr.address] ||=
              ::Leptris::XML::NativeNode.from(doc, child_ptr)
          end
        end

        # Shared count-then-copy fetch over moxml's grow-to-fit
        # thread-local scratch — the layer above the binding's
        # (buggy on 1.9.163.x) own buffers. Returns [copied, pointers].
        def bulk_child_buffers(ptr)
          total = ::Leptris::XML::FFI.leptris_node_children_ex(ptr, nil, nil, 0)
          return [0, nil] if total.zero?

          scratch = (Thread.current[:moxml_leptris_children] ||= {})
          pointers = scratch[:pointers]
          if pointers.nil? || pointers.size / 8 < total
            pointers&.free
            pointers = scratch[:pointers] =
              ::FFI::MemoryPointer.new(:pointer, total)
          end
          kinds = scratch[:kinds]
          if kinds.nil? || kinds.size / 4 < total
            kinds&.free
            kinds = scratch[:kinds] = ::FFI::MemoryPointer.new(:int, total)
          end
          copied = ::Leptris::XML::FFI.leptris_node_children_ex(
            ptr, pointers, kinds, total
          )
          [copied, pointers]
        end

        # The binding reports the root element and the document-level
        # parts as parentless; the moxml contract roots them at the
        # document. DocType carries no #parent at all (plain
        # c_ptr+document value object) and a parentless PI is a
        # document-level one by construction — in-tree parts have
        # element parents.
        def root_parent(node)
          return node.document if node.is_a?(::Leptris::XML::DocType)

          # Address tokens carry no parent face: bridge once, then
          # answer through the binding parent — as a document-cache
          # twin so the answer stays in the native representation.
          # The binding reports the root element and document-level
          # parts parentless; the moxml contract roots them at the
          # document (same rule as the binding arm below).
          if node.is_a?(AddressNode)
            doc = node.document
            bound = to_binding(node)
            parent = bound&.parent
            return native_twin(doc, parent) if parent

            return doc if doc && (doc.root&.c_address == node.address ||
              bound.is_a?(::Leptris::XML::ProcessingInstruction) ||
              (bound.is_a?(::Leptris::XML::Comment) &&
                document_comment?(doc, bound)))

            return nil
          end

          parent = node.parent
          return parent if parent

          doc = node.document
          return nil unless doc

          return doc if doc.root == node ||
            node.is_a?(::Leptris::XML::ProcessingInstruction) ||
            (node.is_a?(::Leptris::XML::Comment) && document_comment?(doc, node))

          nil
        end

        def next_sibling(node)
          return next_sibling(to_binding(node)) if node.is_a?(AddressNode)

          return NN_NEXT_SIBLING.bind_call(node) if NATIVE_READ_LAYER &&
            node.is_a?(::Leptris::XML::NativeNode)

          node.next_sibling if node.is_a?(::Leptris::XML::Node)
        end

        def previous_sibling(node)
          # Bridged, not the native sibling walk: the native layer
          # exposes next_sibling only, and its children batch
          # truncates at 512 — the predecessor beyond that would be
          # wrong.
          node = to_binding(node)
          node.previous_sibling if node.is_a?(::Leptris::XML::Node)
        end

        def document(node)
          return node.document if node.is_a?(AddressNode)

          if node.is_a?(SnapshotAttribute) ||
              node.is_a?(::Leptris::XML::ResultAttr)
            owner = attribute_element(node)
            return owner && document(owner)
          end

          return doc_for(node) if NATIVE_READ_LAYER &&
            node.is_a?(::Leptris::XML::NativeNode)

          case node
          when ::Leptris::XML::Document then node
          when CustomizedLeptris::Declaration, CustomizedLeptris::Doctype then node.parent_doc
          else node.document
          end
        end

        def root(document)
          r = document.root
          return nil if r.nil?

          if NATIVE_READ_LAYER
            # Through the same address-keyed cache as the children
            # path: NativeNode.from alone mints a fresh object per
            # call on 1.9.163.x, splitting the wrappers (issue #219).
            native = native_twin(document, r)
            record_native_doc(native, document)
            return native
          end
          r
        end

        def source_position(node)
          to_binding(node).source_position
        end

        # Byte offset of the node's markup (`<` of its start tag) in the
        # parse source; nil when unknown (created nodes; documents past
        # 2 GiB) or when the binding has no byte-offset face. The engine
        # exposes no end offset, so Node#source_span stays nil.
        def byte_offset(node)
          binding = to_binding(node)
          return nil unless binding.respond_to?(:byte_offset)

          offset = binding.byte_offset.to_i
          offset.zero? ? nil : offset
        end

        # The binding's strict-parse error message names the byte offset
        # ("XML parse error at byte 14: ...") but exposes no position
        # accessor; derive the 1-based line/character column and byte
        # offset in the parsed source (the source handed to the engine).
        def parse_error_position(message, source)
          match = message.to_s[Moxml::RactorLocal.regexp(/XML parse error at byte (\d+)/), 1]
          return [nil, nil, nil] unless match && source.is_a?(String)

          offset = match.to_i
          offset = source.bytesize if offset > source.bytesize
          prefix = source.byteslice(0, offset) || source
          line = prefix.count("\n") + 1
          newline = prefix.rindex("\n")
          tail = newline ? prefix[(newline + 1)..] : prefix
          [offset, line, tail.length + 1]
        end

        def line_number(node)
          if NATIVE_MUTATIONS_COHERENT &&
              node.is_a?(::Leptris::XML::NativeNode)
            line = node.line
            return line.nil? || line.zero? ? nil : line
          end
          return nil unless node.is_a?(::Leptris::XML::Node)

          line = node.line
          line.zero? ? nil : line
        end

        # Single-crossing construction (#312/#1344 consumer face):
        # create + attach under parent + all attributes in ONE
        # Ruby->C call (create_child is create+attach; the attr
        # loop is C->C dlsym). Requires parent binding + the face;
        # callers fall back to create_element + set_attribute +
        # add_child when absent.
        # TODO.sota/04: the ONE-crossing build face. Returns the
        # contract-carrying row, or nil when this binding cannot
        # serve it (caller takes the legacy path).
        def add_element_full(parent, name, attrs)
          # Fast path first: a lazy identity element parent (the
          # builder hot path) mints through the unprimed construction
          # crossing — no contract ivars, one attach crossing.
          if ADD_ELEMENT_WRAPPED && parent.is_a?(Identity::ELEMENT)
            validate_element_name(name)
            flat = attrs.empty? ? EMPTY_ATTRS : attrs.flatten
            minted = ::Leptris::XML::Native.create_element_with_attrs_wrapped(
              parent.native_document, parent.address,
              name.is_a?(String) ? name : name.to_s, flat
            )
            return minted unless minted.nil?
          end

          return nil unless NATIVE_C_MINT && ADD_ELEMENT_FULL &&
            parent.is_a?(::Leptris::XML::NativeNode)

          validate_element_name(name)
          parent.add_element_full(name.to_s,
                                  attrs.empty? ? EMPTY_ATTRS : attrs.flatten,
                                  nil)
        end

        def create_element_with_attrs(parent, name, attrs)
          validate_element_name(name)
          # NativeNode parents need NO FFI twin (TODO.sota/04 bridge
          # tax): the bridge existed only to obtain c_address +
          # document, and the NativeNode answers both natively
          # (address / document). The twin mint per building parent
          # (FFI::Pointer + binding Node.wrap + registry insert) is
          # pure construction overhead. NN keeps the FFI-only lane on
          # the binding path: NativeNode is undefined there (#793).
          if parent.is_a?(NN)
            doc = parent.respond_to?(:native_document) &&
              parent.native_document or return nil
            return nil unless ::Leptris::XML::Native.respond_to?(:create_element_with_attrs)

            flat = attrs.flatten
            if NATIVE_C_MINT &&
                ::Leptris::XML::Native.respond_to?(:create_element_with_attrs_wrapped)
              minted = ::Leptris::XML::Native.create_element_with_attrs_wrapped(
                doc, parent.address, name.to_s, flat
              )
              return minted unless minted.nil?
            end

            addr = ::Leptris::XML::Native.create_element_with_attrs(
              doc.c_address, parent.address, name.to_s, flat
            )
            return nil if addr.nil? || addr.zero?

            return native_twin(
              doc, ::Leptris::XML::Node.wrap(::FFI::Pointer.new(addr), doc)
            )
          end
          binding_parent = to_binding(parent)
          doc = binding_parent.document or return nil
          return nil unless defined?(::Leptris::XML::Native) &&
            ::Leptris::XML::Native.respond_to?(:create_element_with_attrs)

          flat = attrs.flatten
          # C-mint (#340): on registered documents the wrapped face
          # mints the wrapper IN the construction crossing — the
          # registered Identity class arrives contract-carrying, no
          # separate Node.wrap and no canonical convergence pass.
          if NATIVE_C_MINT &&
              ::Leptris::XML::Native.respond_to?(:create_element_with_attrs_wrapped)
            minted = ::Leptris::XML::Native.create_element_with_attrs_wrapped(
              doc, binding_parent.c_address, name.to_s, flat
            )
            return minted unless minted.nil?

            return nil
          end

          addr = ::Leptris::XML::Native.create_element_with_attrs(
            doc.c_address, binding_parent.c_address, name.to_s, flat
          )
          return nil if addr.nil? || addr.zero?

          # The binding's own wrap produces the proper binding
          # Element (kind class, @c_address, @document); canonical
          # convergence (#219) hands every accessor — children
          # included — the SAME native, so the wrapper identity
          # holds across later traversals.
          native_twin(doc,
                      ::Leptris::XML::Node.wrap(::FFI::Pointer.new(addr), doc))
        end

        def attributes(element)
          # moxml#520: serve the listing from the binding's flat packet
          # face when the native layer exposes it — ONE flat array of
          # interned names + fresh values, no per-element memo, no
          # pair arrays, no Attr objects, no FFI::Pointer. The native
          # node's own (document, address) serve directly: to_binding
          # converts per call (a Node.wrap + registry hit, ~6s/3M
          # allocations per million-element walk), and only mutation
          # faces need the binding element.
          # moxml#540: the bulk export serves RAW values (its engine
          # loop skips the lazy entity-run decode the single getters
          # apply). '&' cannot occur in a decoded value except through
          # an undecoded reference, so any '&' in the bulk output
          # re-serves the whole packet through attribute_packet, whose
          # values ride the decoding getter. Idempotent after the
          # engine gains the decode: the lazy decode replaced the
          # attribute's view, so the re-read answers the same bytes.
          if ELEMENT_ATTR_PACKET
            doc, addr = attr_packet_target(element)
            if doc
              flat = ::Leptris::XML::Native.attribute_pairs(doc, addr)
              if flat.any? { |v| v.is_a?(String) && v.include?("&") }
                flat = ::Leptris::XML::Native.attribute_packet(doc, addr)
              end
              return packet_attributes(flat, element)
            end
          end

          binding_element = to_binding(element)
          unless binding_element.respond_to?(:attribute_pairs)
            return binding_element.attribute_nodes
          end

          binding_element.attribute_pairs.map do |qualified, value|
            SnapshotAttribute.new(local_name(qualified), qualified, value,
                                  binding_element)
          end
        end

        # Moxml::Element#attributes fast lane: the packet listing is a
        # fresh SnapshotAttribute array private to the set — wrap each
        # row directly. The generic wrap path paid a wrapper-cache
        # probe (WeakMap hit impossible: the snapshot is new) and a
        # WeakMap insert (nothing will ever look the snapshot up
        # again) per attribute.
        def wrapped_attributes(element, context)
          raw = attributes(element)
          return nil unless raw.is_a?(Array) &&
            (raw.empty? || raw.first.is_a?(SnapshotAttribute))

          adapter = self
          raw.map do |snap|
            Moxml::Wrappers::Attribute.new(snap, context, adapter, :attribute)
          end
        end

        def attr_packet_target(element)
          if element.is_a?(AddressNode)
            [element.document, element.address]
          elsif NATIVE_READ_LAYER && element.is_a?(NN)
            [NN_DOCUMENT.bind_call(element), element.address]
          elsif element.respond_to?(:c_address)
            [element.document, element.c_address]
          end
        end

        def packet_attributes(flat, node)
          result = Array.new(flat.size / 2)
          i = 0
          j = 0
          while i < flat.size
            qualified = flat[i]
            result[j] = SnapshotAttribute.new(local_name(qualified), qualified,
                                              flat[i + 1], node)
            i += 2
            j += 1
          end
          result
        end

        # One C crossing per element on bindings with the bulk face
        # (leptris-ruby#278): interned names, fresh values, zero
        # Attr objects. Face-probed, not version-gated — the floor
        # (1.9.194.1) admits bindings without it, which take the
        # base default over #attributes. The packet face
        # (ELEMENT_ATTR_PACKET, 1.9.406.1) outranks the snapshot
        # face: same stride, no binding-side memo retention.
        def attribute_pairs(element)
          binding_element = to_binding(element)
          return super unless binding_element.respond_to?(:attribute_pairs)

          # attribute_packet (leptris_attribute_get_value) decodes
          # entity runs itself — moxml#540's guard applies only to the
          # attribute_pairs export, which serves raw values.
          pairs = if ELEMENT_ATTR_PACKET
                    ::Leptris::XML::Native
                      .attribute_packet(binding_element.document,
                                        binding_element.c_address)
                      .each_slice(2).to_a
                  elsif ELEMENT_ATTR_SNAPSHOT
                    binding_element.attributes_snapshot.to_a
                  else
                    binding_element.attribute_pairs
                  end
          # The engine exposes qualified names; the facade's listing
          # face is bare (Attribute#name), uniform with every adapter.
          pairs.map { |(name, value)| [local_name(name), value] }
        end

        # moxml#520: local-name splits are interned — element/attribute
        # vocabularies are bounded per document, so the same qualified
        # names recur; one frozen local string per name instead of an
        # allocation per read. Bounded so an adversarial document
        # cannot grow the table without limit.
        LOCAL_NAME_INTERN_MAX = 4096

        def local_name_intern
          if RactorLocal.available?
            RactorLocal.fetch(:__moxml_leptris_local_name_intern__) { {} }
          else
            @local_name_intern ||= {}
          end
        end

        def local_name(name)
          return name unless name.include?(":")

          intern = local_name_intern
          cached = intern[name]
          return cached if cached

          local = name.split(":", 2)[1].freeze
          if intern.size < LOCAL_NAME_INTERN_MAX
            intern[name] = local
          end
          local
        end

        def attribute_element(attr)
          return attr.element if attr.is_a?(SnapshotAttribute)

          # XPath results mint ResultAttr (parent-backed); document
          # attributes are binding Attr (element-backed).
          if attr.is_a?(::Leptris::XML::ResultAttr)
            attr.parent
          else
            attr.element
          end
        end

        def attribute_name(attr)
          return attr.name if attr.is_a?(SnapshotAttribute)

          # XPath-result ResultAttr: detached (no owner scope to
          # resolve against), so the qualified name IS the answer —
          # the prefix has no other carrier (#582 bug 1: to_s must
          # render `x:id="Y"` for //a/@x:id).
          return attr.name.to_s.dup.force_encoding("UTF-8") if attr.is_a?(::Leptris::XML::ResultAttr)

          # leptris Attr names are qualified; the wrapper composes the
          # prefix, so expose the local part.
          return attr.name.split(":", 2)[1] if attr.name.include?(":")

          attr.name.to_s.dup.force_encoding("UTF-8")
        end

        # The native's own qualified spelling — the snapshot's
        # qualified_name, or the binding's already-qualified name
        # (#582 bug 2: the attributes surface's bracket lookup).
        def attribute_qualified_name(attr)
          return attr.qualified_name if attr.is_a?(SnapshotAttribute)

          attr.name.to_s.dup.force_encoding("UTF-8")
        end

        # Self-gating by method_defined? — older exts fall through to
        # the to_binding bridge below.
        SET_ATTRIBUTE_NATIVE =
          NATIVE_READ_LAYER && NN.method_defined?(:set_attribute)

        # TODO.perf/41 (leptris-ruby#622 ask 3): the module-level C
        # entry Native.set_binding_attribute(document, addr, name,
        # value) — free/readonly gates + binding-version bump + engine
        # set in one crossing. It serves the (document, address) pairs
        # the TypedData instance face cannot reach: AddressNode tokens
        # on the address-native lane and native nodes on exts without
        # the instance method. Semantically the bridge's twin: the
        # version bump IS the binding-memo invalidation (both
        # surfaces' memos drop on mutation), and callers invalidate
        # the wrapper caches exactly as before.
        SET_BINDING_ATTRIBUTE =
          NATIVE_READ_LAYER &&
          defined?(::Leptris::XML::Native) &&
          ::Leptris::XML::Native.respond_to?(:set_binding_attribute)

        def set_attribute(element, name, value)
          # Native write face (leptris-ruby#204's nn_set_attribute):
          # gates + version bump + engine set in one C frame on the
          # TypedData self — the builder hot path skips the to_binding
          # bridge (FFI::Pointer + wrapper mint + registry) entirely.
          # Cache coherence stays at the resolver: callers invalidate
          # after this returns, exactly as for the bridge.
          if SET_ATTRIBUTE_NATIVE && element.is_a?(::Leptris::XML::NativeNode)
            return element.set_attribute(name.to_s, value.to_s)
          end

          # TODO.perf/41: the module-level entry for the addressed
          # lane — one crossing instead of to_binding's Pointer wrap
          # + registry mint + memo'd hash write.
          if SET_BINDING_ATTRIBUTE
            doc, addr = attr_packet_target(element)
            if doc
              return ::Leptris::XML::Native.set_binding_attribute(
                doc, addr, name.to_s, value.to_s
              )
            end
          end

          element = to_binding(element) if NATIVE_READ_LAYER
          element[name.to_s] = value.to_s
        end

        def set_attribute_name(attr, name)
          if attr.is_a?(SnapshotAttribute)
            # Renames go through the owning element; the mutation
            # return contract hands back the same native CLASS the
            # caller tracks (a refreshed snapshot), not the binding
            # Attr the rename minted.
            element = attr.element
            value = attr.value
            element.remove_attribute(attr.qualified_name)
            element[name.to_s] = value
            return SnapshotAttribute.new(name.to_s, name.to_s, value,
                                         element)
          end

          # Attr is an immutable value object; renames go through the
          # element and yield a fresh native, which the wrapper adopts.
          element = attr.element
          value = attr.value
          element.remove_attribute(attr.name)
          element[name.to_s] = value
          element.attribute_nodes.reverse.find { |candidate| candidate.name == name.to_s }
        end

        def set_attribute_value(attr, value)
          if attr.is_a?(SnapshotAttribute)
            # Write through the element (the engine mutates in place);
            # refresh the snapshot so the wrapper's memo serves the
            # new value without a crossing.
            attr.element[attr.qualified_name] = value.to_s
            attr.value = value.to_s
            return attr
          end

          attr.value = value.to_s
          attr
        end

        def get_attribute(element, name)
          element = to_binding(element)
          return element.attribute_nodes.find { |attr| attr.name == name.to_s } unless
            element.respond_to?(:attribute_pairs)

          # moxml#520: locate through the one-crossing pairs face —
          # attribute_nodes mints a binding Attr + FFI::Pointer per
          # attribute just to find one.
          pair = element.attribute_pairs.find { |qualified, _| qualified == name.to_s }
          return nil unless pair

          SnapshotAttribute.new(local_name(pair[0]), pair[0], pair[1], element)
        end

        def get_attribute_value(element, name)
          element = to_binding(element)
          element[name.to_s]
        end

        def remove_attribute(element, name)
          element = to_binding(element)
          element.remove_attribute(name.to_s)
        end

        def remove_attribute_native(attr)
          if attr.is_a?(SnapshotAttribute)
            attr.element.remove_attribute(attr.qualified_name)
            return attr
          end

          attr.element.remove_attribute(attr.name)
          attr
        end

        # Rebuild a cross-document ELEMENT inside the parent's document
        # through the binding's create faces, recursing over the source
        # subtree (namespace declarations ride the copy). Returns the
        # INSTALLED binding element.
        def structural_adopt(parent_nn, child_nn)
          doc = NN_DOCUMENT.bind_call(parent_nn)
          src = to_binding(child_nn)
          installed = copy_binding_subtree(doc, src)
          advance_mutation_version(parent_nn)
          ::Leptris::XML::FFI.check_status(
            ::Leptris::XML::FFI.leptris_element_append_child(
              ::FFI::Pointer.new(parent_nn.address), installed.c_ptr
            ),
          )
          installed
        end

        # moxml#335: the engine's document resolution can mis-report
        # pool ownership under spec-order state (the #1242 TLS-memo
        # family), so a plain add can -1 for ANY node kind — not just
        # elements and text. Elements rebuild structurally (the #376
        # contract); every other kind carries no cross-document
        # identity worth preserving, so reconstruct it in the parent's
        # document through the binding's create faces.
        def contains_foreign_child?(parent_nn, children)
          parent_doc = NN_DOCUMENT.bind_call(parent_nn)
          return false if parent_doc.nil?

          children.any? do |child|
            child_doc = NN_DOCUMENT.bind_call(child)
            child_doc && !child_doc.equal?(parent_doc)
          end
        end

        def rebuild_foreign_child(parent_nn, child_nn)
          doc = NN_DOCUMENT.bind_call(parent_nn)
          inherit_document_facts(doc, NN_DOCUMENT.bind_call(child_nn))
          rebuilt =
            case child_nn.node_type
            when :element
              return structural_adopt(parent_nn, child_nn)
            when :text
              doc.create_text_node(child_nn.text)
            when :comment
              doc.create_comment(child_nn.text)
            when :cdata
              doc.create_cdata(child_nn.text)
            when :processing_instruction, :pi
              doc.create_processing_instruction(
                child_nn.target, child_nn.content.to_s
              )
            else
              raise Moxml::DocumentStructureError.new(
                "cannot rebuild a #{child_nn.node_type} node",
              )
            end
          # The raw engine add rejects binding-family children —
          # append through the FFI face like structural_adopt.
          advance_mutation_version(parent_nn)
          ::Leptris::XML::FFI.check_status(
            ::Leptris::XML::FFI.leptris_element_append_child(
              ::FFI::Pointer.new(parent_nn.address), rebuilt.c_ptr
            ),
          )
          rebuilt
        end

        def copy_binding_subtree(doc, src)
          # Qualified name: the binding's #name is the local name, so
          # copying it verbatim drops the declared prefix and the
          # rebuilt element resolves to the default namespace.
          sub = doc.create_element(duplicated_element_name(src))
          (src.respond_to?(:attributes) ? src.attributes : {}).each do |k, v|
            sub[k.to_s] = v.to_s
          end
          src.namespace_definitions.each do |decl|
            sub.add_namespace_definition(decl.prefix, decl.href)
          rescue ::Leptris::XML::Error
            nil
          end
          src.children.to_a.each do |c|
            case c
            when ::Leptris::XML::Text
              sub.add_child(doc.create_text_node(c.content.to_s))
            when ::Leptris::XML::Element
              sub.add_child(copy_binding_subtree(doc, c))
            when ::Leptris::XML::CDATA
              sub.add_child(doc.create_cdata(c.content.to_s))
            when ::Leptris::XML::Comment
              sub.add_child(doc.create_comment(c.content.to_s))
            when ::Leptris::XML::ProcessingInstruction
              sub.add_child(
                doc.create_processing_instruction(c.target.to_s, c.content.to_s),
              )
            end
          end
          sub
        end

        def actual_native(child_native, parent_native)
          if NATIVE_DOC_PARTS && child_native.is_a?(CustomizedLeptris::Doctype) &&
              parent_native.is_a?(::Leptris::XML::Document)
            attached = attachments.get(parent_native, :doctype)
            return attached if attached.is_a?(::Leptris::XML::DocType)
          end
          if child_native.is_a?(::Leptris::XML::Comment) &&
              parent_native.is_a?(::Leptris::XML::Document)
            installed = consume_installed_document_comment(
              parent_native, child_native
            )
            return installed if installed
          end
          child_native
        end

        # moxml#304: a cross-document attach makes the target's tree
        # point into the child's owning document; when that document is
        # collected its arena dies and the subtree vanishes (empty
        # output, nameless element pairs — silent, GC-dependent). Pin
        # the owning document on the target's document so the arena
        # outlives every attached subtree. Absorb (1.9.311) is NOT
        # taken here: the binding's splice paths are unreliable for
        # absorbed sources (transitively-stale handles drop nodes), so
        # only the element moves that route through the raw engine add
        # (add_child / sibling inserts below) absorb first.
        def pin_foreign_owner_document(parent, child)
          return unless child.is_a?(NN) || child.is_a?(::Leptris::XML::Node)

          # Two document fetches + identity compare on the same-document
          # hot path (every builder add_child); the bridge and the
          # pin only pay when the child actually comes from another
          # document.
          child_doc = child.is_a?(NN) ? NN_DOCUMENT.bind_call(child) : child.document
          return if child_doc.nil?

          parent_doc = parent.is_a?(NN) ? NN_DOCUMENT.bind_call(parent) : parent.document
          return if parent_doc.nil? || child_doc.equal?(parent_doc)

          # Nokogiri parity: a cross-document attach MOVES the node —
          # detach it from its old parent first. The engine's insert
          # copies an attached source, which otherwise leaves the
          # original in place and duplicates the subtree.
          detach_cross_document_source(child)
          inherit_document_facts(parent_doc, child_doc)

          # moxml#308: one source document's children attach
          # node-by-node — dedup by identity or the pin list grows
          # linearly with append count (GB-scale malloc on
          # large-document hydration). Distinct owners stay few.
          owner = child_doc.is_a?(NN) ? to_binding(child_doc) : child_doc
          # A binding-family attach absorbs the source before this pin
          # runs; the absorbed pool already lives in parent_doc and the
          # source's :absorbed_by keeps parent_doc alive while the
          # source lives, so an adopted-docs pin here would only close
          # a strong two-document cycle (#1057).
          return if absorbed_source?(parent_doc, owner)

          docs = attachments.get(parent_doc, :adopted_docs) || []
          return if docs.include?(owner)

          docs << owner
          attachments.set(parent_doc, :adopted_docs, docs)
        end

        def detach_cross_document_source(child)
          node = child.is_a?(NN) ? to_binding(child) : child
          return unless node.is_a?(::Leptris::XML::Node)

          old_parent = node.parent
          return unless old_parent

          node.unlink
        rescue ::Leptris::XML::Error, NoMethodError
          nil
        end

        # Document-level facts travel with moved content (marker
        # presence, native entity references): a subtree or text node
        # leaving a marker-bearing document carries its markers, so
        # the receiving document is bearing from here on — reads and
        # walks restore them. Built documents are entity-free by
        # default; without this the moved text degraded to literal
        # marker characters. Wrapper stamps re-derive only when a
        # fact actually changed.
        def inherit_document_facts(parent_doc, child_doc)
          return if parent_doc.nil? || child_doc.nil? ||
            child_doc.equal?(parent_doc)

          changed = false
          child_bearing = if attachments.key?(child_doc, :entity_markers)
                            attachments.get(child_doc, :entity_markers) != false
                          else
                            # No record: unknown provenance — conservative.
                            true
                          end
          if child_bearing && attachments.get(parent_doc, :entity_markers) != true
            set_entity_markers(parent_doc, true)
            changed = true
          end
          if attachments.get(child_doc, :keep_entity_refs) == true &&
              attachments.get(parent_doc, :keep_entity_refs) != true
            set_keep_entity_refs(parent_doc, true)
            changed = true
          end
          # The moved markers are signed under the source document's
          # key(s) (#835): the destination adopts them, so the moved
          # text still restores here.
          adopt_marker_keys(parent_doc, entity_marker_key(child_doc))
          bump_serialize_generation if changed
        end

        # True when new_node's owning document (or the absorber its
        # pool moved into) was absorbed into node's document: the pool
        # is already the destination's, so splices must not take the
        # adopt/copy paths. The engine re-parents pool ownership but
        # NOT the node→document handles (they keep answering the
        # original parse document), so the absorbed-sources set is the
        # only authority. The binding's splice paths also drop
        # absorbed-source nodes upstream (their absorbed_into? check
        # is not transitive) — route absorbed splices through the raw
        # engine faces.
        def source_absorbed_into?(node, new_node)
          return false unless NATIVE_DOC_ABSORB

          node_doc = node.is_a?(NN) ? NN_DOCUMENT.bind_call(node) : node.document
          new_doc = new_node.is_a?(NN) ? NN_DOCUMENT.bind_call(new_node) : new_node.document
          return false if node_doc.nil? || new_doc.nil? || node_doc.equal?(new_doc)

          owner = new_doc.is_a?(NN) ? to_binding(new_doc) : new_doc
          dest = node_doc.is_a?(NN) ? to_binding(node_doc) : node_doc
          absorbed_source?(dest, owner)
        end

        # :absorbed_sources holds weak DocumentRefs (#1057): the
        # destination keeps no strong reference back to an absorbed
        # source (the source's :absorbed_by keeps the destination
        # alive while the source lives), so an absorbed pair is
        # collectable once both documents are dropped.
        def absorbed_source?(dest, doc)
          attachments.get(dest, :absorbed_sources)&.any? do |ref|
            ref.document.equal?(doc)
          end || false
        end

        # 1.9.311 (engine #1548): move semantics for doomed splice
        # sources. Absorbing the child's document into the target
        # transfers pool ownership, so every later attach of its nodes
        # moves by reference instead of copying (the #376 structural
        # rebuild and its pointer-identity loss disappear; the engine
        # re-parents node→document so the same-doc gates resolve).
        # Absorb exactly once per (dest, owner): re-absorbing is an
        # engine error. On success the source's free becomes
        # handle-only — the reverse attachment pins the new pool owner
        # on the source, so a living source can never outlive the
        # memory its reads still touch.
        def absorb_source_document(dest, owner)
          return nil unless NATIVE_DOC_ABSORB
          return :direct if absorbed_source?(dest, owner)

          # The child's document handle keeps answering its original
          # parse document even after that document's pool was
          # absorbed upward — the pool follows the absorber. On a
          # rejected absorb (already owned elsewhere), chase the
          # absorber chain and absorb the current pool owner. Returns
          # :direct on a first-attempt absorb, :chased when the pool
          # had to be taken from an upstream absorber (the binding's
          # splice paths drop such nodes — their absorbed_into? checks
          # are not transitive — so only raw engine faces may follow a
          # chase), nil when absorb is unavailable/refused.
          status = :direct
          candidate = owner
          while candidate
            begin
              dest.absorb(candidate)
            rescue ::Leptris::XML::Error, ::RuntimeError
              status = :chased
              candidate = attachments.get(candidate, :absorbed_by)
              next
            end
            refs = attachments.get(dest, :absorbed_sources) || []
            sub = attachments.get(candidate, :absorbed_sources)
            refs.concat(sub) if sub
            [candidate, owner].each do |doc|
              next if refs.any? { |ref| ref.document.equal?(doc) }

              refs << document_ref(doc)
            end
            attachments.set(dest, :absorbed_sources, refs)
            # Un-pin: a pinned absorbed owner lives until exit and
            # its finalizer double-frees the transferred pool
            # (leptris-ruby#386).
            docs = attachments.get(dest, :adopted_docs)
            if docs
              docs.delete_if do |doc|
                doc.equal?(owner) || doc.equal?(candidate)
              end
              if docs.empty?
                attachments.delete(dest, :adopted_docs)
              else
                attachments.set(dest, :adopted_docs, docs)
              end
            end
            attachments.set(candidate, :absorbed_by, dest)
            attachments.set(owner, :absorbed_by, dest) unless owner.equal?(candidate)
            return status
          end
          nil
        end

        def add_child(parent, child)
          result = add_child_impl(parent, child)
          # A successful child insertion rebuilds the engine's
          # document index; the upstream sibling-insert bug leaves it
          # stale (see native_xpath), so a rebuild clears the guard.
          clear_xpath_index_stale(parent) if result
          reconcile_attached_namespaces(result) if result
          result
        end

        def add_child_impl(parent, child)
          # TextSegment value objects (the entity-retention split
          # runs) are the adapter's own parse output - attaching one
          # attaches its text content (#606): the raw value object
          # would fall through to the binding, which rejects anything
          # that is not a native Node or String.
          child = child.content.to_s if child.is_a?(CustomizedLeptris::TextSegment)
          # Same-document Identity append — the builder hot path. One
          # document pair decides the verdict: the pin, the absorb
          # checks and the binding bridges only exist for
          # cross-document work, and the plain C append (version bump
          # inside) is the whole job. bind_call, not dispatch — the
          # contract modules shadow add_child on Identity receivers
          # (moxml#2560 note below).
          if NATIVE_MUTATIONS_COHERENT && parent.is_a?(NN) && child.is_a?(NN) &&
              !child.is_a?(CustomizedLeptris::EntityReference)
            parent_doc = NN_DOCUMENT.bind_call(parent)
            if parent_doc
              child_doc = NN_DOCUMENT.bind_call(child)
              if child_doc && parent_doc.equal?(child_doc)
                # add_child_native (leptris-ruby#509) plain-dispatches
                # on Identity receivers — one frame, no bind_call.
                return parent.add_child_native(child) if ADD_CHILD_NATIVE

                return NN_ADD_CHILD.bind_call(parent, child)
              end
            end
          end
          # 1.9.311: binding-family children (created PIs, texts...) —
          # a DIRECT absorb makes the binding add below move the node
          # by reference. A source already owned elsewhere would need
          # a chase, and the binding's splice drops chased sources
          # upstream (its absorbed_into? checks are not transitive) —
          # those keep the pin + adoption copy. Entity references
          # keep the marker flow below.
          if NATIVE_READ_LAYER && NATIVE_DOC_ABSORB && !child.is_a?(NN) &&
              child.is_a?(::Leptris::XML::Node) &&
              !child.is_a?(CustomizedLeptris::EntityReference)
            child_doc = child.document
            parent_doc = parent.is_a?(NN) ? NN_DOCUMENT.bind_call(parent) : parent.document
            if child_doc && parent_doc && !child_doc.equal?(parent_doc)
              owner = to_binding(child_doc)
              absorb_source_document(to_binding(parent_doc), owner) if
                attachments.get(owner, :absorbed_by).nil?
            end
          end
          if NATIVE_READ_LAYER && !(NATIVE_MUTATIONS_COHERENT &&
                   parent.is_a?(::Leptris::XML::NativeNode) &&
                   child.is_a?(::Leptris::XML::NativeNode))
            parent = to_binding(parent)
            child = to_binding(child)
          end
          pin_foreign_owner_document(parent, child)
          case parent
          when ::Leptris::XML::Document then add_document_child(parent, child)
          else
            if child.is_a?(CustomizedLeptris::EntityReference)
              # The marker is minted under the parent document's key
              # (#835): the keyed restore verifies its tag against it.
              doc = parent.document
              marker = doc.create_text_node(
                Entity.reference_marker(
                  child.name, attachments.get(doc, :entity_marker_key)
                ),
              )
              parent.add_child(marker)
              set_entity_markers(doc, true)
              bump_serialize_generation
              return child
            end
            if NATIVE_ENTITY_REFS && child.is_a?(::Leptris::XML::EntityReference)
              # An attached native entity reference (created under
              # another document, or a detached one) puts the parent's
              # document on the binding children path too — see
              # create_native_entity_reference.
              set_keep_entity_refs(parent.document, true)
            end
            if NATIVE_MUTATIONS_COHERENT && parent.is_a?(NN) && child.is_a?(NN)
              # 1.9.304 (leptris-ruby#376): the plain C add rejects
              # foreign-pool children (-1) and the adoption seam's
              # namespace lift crashes on moxml's created shapes.
              # Rebuild the child in the parent's pool through the
              # binding's create faces — correct tree; the caller's
              # wrapper keeps addressing the source original (pointer
              # identity waits on the upstream installed-handle face).
              # 1.9.311 (engine #1548): absorb the source document
              # first and the plain add MOVES the element by reference
              # (O(1), no copy, no live-set doubling) — the rebuild
              # only fires when absorb is refused. Non-element kinds
              # keep the pin + plain C add: the binding's splices drop
              # absorbed-source nodes upstream.
              child_doc = NN_DOCUMENT.bind_call(child)
              parent_doc = NN_DOCUMENT.bind_call(parent)
              if child_doc && parent_doc && !child_doc.equal?(parent_doc)
                if child.node_type == :element
                  absorb_source_document(to_binding(parent_doc), to_binding(child_doc))
                  return structural_adopt(parent, child) unless
                    source_absorbed_into?(parent, child)
                else
                  # moxml#347: the C add_child's foreign-child
                  # fallback dispatches parent.add_child through
                  # RUBY — on Identity natives the contract modules
                  # shadow the C method, so that dispatch re-enters
                  # Moxml's add_child forever. Foreign content kinds
                  # (text/comment/CDATA/PI) rebuild in the parent's
                  # pool directly; they carry no cross-document
                  # identity worth a move.
                  return rebuild_foreign_child(parent, child)
                end
              end

              doc = NN_DOCUMENT.bind_call(parent)
              child = doc.create_text_node(child) if child.is_a?(String)
              # The engine's document resolution can mis-report pool
              # ownership under spec-order state (the #1242 TLS-memo
              # family) — an -1 rejection rebuilds the child in the
              # parent's document for every reconstructible kind
              # (moxml#335), rather than raising through the flow.
              begin
                return NN_ADD_CHILD.bind_call(parent, child)
              rescue ::Leptris::XML::Error, ::RuntimeError => e
                raise unless e.message.include?("append_child failed")

                rebuild_foreign_child(parent, child)
              end
            end

            # The FFI-only lane: the binding's add_child drops a
            # foreign-pool child silently (the engine's plain add
            # rejects it, -1). Rebuild the child in the parent's
            # document through the binding's create faces (#845).
            if !NATIVE_READ_LAYER && child.is_a?(::Leptris::XML::Node)
              child_doc = child.document
              parent_doc = parent.document
              if child_doc && parent_doc && !child_doc.equal?(parent_doc)
                return rebuild_foreign_binding_child(parent, child)
              end
            end

            child = parent.document.create_text_node(child) if child.is_a?(String)
            parent.add_child(child)
          end
        end

        # FFI-only lane twin of rebuild_foreign_child: elements are a
        # structural copy in the parent's document, other kinds are
        # reconstructed there (they carry no cross-document identity
        # worth moving).
        def rebuild_foreign_binding_child(parent, child)
          doc = parent.document
          inherit_document_facts(doc, child.document)
          rebuilt =
            case node_type(child)
            when :element
              copy_binding_subtree(doc, child)
            when :text
              doc.create_text_node(child.content)
            when :comment
              doc.create_comment(child.content)
            when :cdata
              doc.create_cdata(child.content)
            when :processing_instruction
              doc.create_processing_instruction(child.target,
                                                child.content.to_s)
            else
              raise Moxml::DocumentStructureError.new(
                "cannot rebuild a #{node_type(child)} node",
              )
            end
          parent.add_child(rebuilt)
          rebuilt
        end

        def add_sibling_returns_inserted?
          true
        end

        def add_previous_sibling(node, new_node)
          result = add_previous_sibling_impl(node, new_node)
          mark_xpath_index_stale(node)
          installed = installed_sibling_native(node, result || new_node, :previous)
          reconcile_attached_namespaces(installed)
          installed
        end

        def add_previous_sibling_impl(node, new_node)
          if NATIVE_READ_LAYER
            node = to_binding(node)
            new_node = to_binding(new_node)
          end
          # anchor the BINDING document: its handle owns the engine
          # pool — while it lives, no retained address can dangle
          if node.respond_to?(:document) && new_node.respond_to?(:document)
            target = node.document
            bsrc = new_node.document
            target.retain_document!(bsrc) if target.respond_to?(:retain_document!) &&
              bsrc.respond_to?(:freed?)
          end
          pin_foreign_owner_document(node, new_node)
          # A PI inserted before the root lives at document level in
          # libleptris's model, not in the element tree.
          if new_node.is_a?(::Leptris::XML::ProcessingInstruction) &&
              node.document&.root == node
            node.document.add_pi(new_node.target, new_node.content.to_s)
            return new_node
          end
          # A comment inserted before the root is the prolog twin
          # (libleptris#2387): insert at the end of the PROLOG rather
          # than appending to the epilog.
          if new_node.is_a?(::Leptris::XML::Comment) &&
              node.document&.root == node &&
              ::Leptris::XML::FFI.respond_to?(:leptris_document_add_comment_before_root)
            doc = node.document
            witness = ::Leptris::XML::FFI.leptris_document_add_comment_before_root(
              doc.c_ptr, new_node.content.to_s
            )
            if witness.null?
              raise ::Leptris::XML::Error,
                    "leptris_document_add_comment_before_root failed"
            end

            doc.advance_version if doc.respond_to?(:advance_version)
            installed = ::Leptris::XML::Node.wrap(witness, doc)
            mark_document_comment(doc, installed)
            return installed
          end
          # 1.9.311: an absorbed element source moves through the raw
          # engine faces — the binding's sibling insert drops it.
          # NATIVE_READ_LAYER: the absorb needs the raw engine add to
          # land the source; on the FFI lane the binding's own insert
          # handles it and the absorbed-source splice loses the node.
          if NATIVE_READ_LAYER && new_node.is_a?(::Leptris::XML::Element) &&
              !new_node.is_a?(NN)
            new_doc = new_node.document
            node_doc = node.document
            if new_doc && node_doc && !new_doc.equal?(node_doc)
              absorb_source_document(node_doc, new_doc)
            end
          end
          return node.add_previous_sibling(new_node) if node.is_a?(::Leptris::XML::Element) &&
            !source_absorbed_into?(node, new_node)

          # Non-element receivers: raw-FFI anchor (issue #245, same
          # shape as add_next_sibling).
          # leptris-ruby#543: the raw-FFI splice is a wrapper-visible
          # mutation — advance the binding document's version or the
          # walk-read memos warmed before it serve stale children.
          node.document&.advance_version if
            node.document.respond_to?(:advance_version)
          adopt_for_sibling_insert(new_node, node)
          advance_mutation_version(node)
          ::Leptris::XML::FFI.check_status(
            ::Leptris::XML::FFI.leptris_element_insert_before(
              node.c_ptr, new_node.c_ptr
            ),
          )
          new_node
        end

        def add_next_sibling(node, new_node)
          result = add_next_sibling_impl(node, new_node)
          mark_xpath_index_stale(node)
          installed = installed_sibling_native(node, result || new_node, :next)
          reconcile_attached_namespaces(installed)
          installed
        end

        def add_next_sibling_impl(node, new_node)
          if NATIVE_READ_LAYER
            node = to_binding(node)
            new_node = to_binding(new_node)
          end
          pin_foreign_owner_document(node, new_node)
          # 1.9.311: an absorbed element source moves through the raw
          # engine faces — the binding's sibling insert drops it.
          # NATIVE_READ_LAYER: the absorb needs the raw engine add to
          # land the source; on the FFI lane the binding's own insert
          # handles it and the absorbed-source splice loses the node.
          if NATIVE_READ_LAYER && new_node.is_a?(::Leptris::XML::Element) &&
              !new_node.is_a?(NN)
            new_doc = new_node.document
            node_doc = node.document
            if new_doc && node_doc && !new_doc.equal?(node_doc)
              absorb_source_document(node_doc, new_doc)
            end
          end
          return node.add_next_sibling(new_node) if node.is_a?(::Leptris::XML::Element) &&
            !source_absorbed_into?(node, new_node)

          # Non-element receivers (Text/Comment/CDATA): the binding's
          # method is Element-only, but the C insert anchors on any
          # node — route through the FFI entry directly, keeping the
          # binding's namespace-lift adoption for element inserts
          # (issue #245).
          # leptris-ruby#543: the raw-FFI splice is a wrapper-visible
          # mutation — advance the binding document's version or the
          # walk-read memos warmed before it serve stale children.
          node.document&.advance_version if
            node.document.respond_to?(:advance_version)
          adopt_for_sibling_insert(new_node, node)
          advance_mutation_version(node)
          ::Leptris::XML::FFI.check_status(
            ::Leptris::XML::FFI.leptris_element_insert_after(
              node.c_ptr, new_node.c_ptr
            ),
          )
          new_node
        end

        # The binding's add_*_ sibling methods lift an adopted
        # element's namespace declarations into the target scope;
        # the raw-FFI path above must preserve that.
        def adopt_for_sibling_insert(new_node, anchor)
          return unless new_node.is_a?(::Leptris::XML::Element)
          return if ::Leptris::XML::Element.skip_adoption_lift?(new_node)

          scope = anchor.parent.is_a?(::Leptris::XML::Element) ? anchor.parent.namespaces : {}
          ::Leptris::XML::Element.lift_namespaces_for_adoption(new_node, scope)
        end

        # The binding's version-stamped read memos (the #530
        # walk-reads, the C content/attribute memos) key their
        # validity on the owning Document's mutation version. The
        # gated Ruby faces advance it (Node#ensure_writable!) and
        # the C-bound faces bump in C — a RAW FFI write bypasses
        # both, so every raw write in this adapter bumps here,
        # before the call, mirroring ensure_writable!'s
        # conservative discipline (a failed write merely discards
        # memos). Without it, a children memo warmed before the
        # insert serves the pre-insert tree forever.
        def advance_mutation_version(node)
          doc = if NATIVE_READ_LAYER && node.is_a?(NN)
                  NN_DOCUMENT.bind_call(node)
                elsif node.respond_to?(:document)
                  node.document
                end
          doc.advance_version if doc.respond_to?(:advance_version)
        rescue ::Leptris::XML::Error
          nil
        end

        # The binding's Document#wrapper_cache and NativeNode cache hold
        # one wrapper per C node address for the document's lifetime. A
        # destructive write releases the replaced nodes' memory, which
        # the engine may reuse for new nodes: a later wrap at a reused
        # address would then return the old node's wrapper (and its
        # cached content). Drop both caches after destructive writes.
        def invalidate_binding_wrappers(node)
          doc = if NATIVE_READ_LAYER && node.is_a?(NN)
                  node.native_document
                elsif node.is_a?(::Leptris::XML::Document)
                  node
                elsif node.is_a?(::Moxml::Node)
                  binding_document_for_state(node)
                elsif node.is_a?(::Leptris::XML::Node)
                  node.document
                end
          return unless doc.is_a?(::Leptris::XML::Document)

          doc.wrapper_cache.clear
          if NATIVE_READ_LAYER
            # The document contract state rides the same cache under
            # a Symbol key: drop the address entries but keep the
            # state (rows reference it; dropping it would orphan the
            # context and flags of every live wrapper).
            state = doc.native_cache[DOC_STATE_KEY]
            doc.clear_native_cache
            doc.native_cache[DOC_STATE_KEY] = state if state
          end
        rescue ::Leptris::XML::Error
          nil
        end

        def remove(node)
          node = to_binding(node) if NATIVE_READ_LAYER
          clear_xpath_name_stale(node)
          case node
          when CustomizedLeptris::Declaration
            remove_declaration(node.parent_doc) if node.parent_doc
          when CustomizedLeptris::Doctype
            attachments.delete(node.parent_doc, :doctype) if node.parent_doc
          when ::Leptris::XML::DocType
            if NATIVE_DOC_PARTS
              doc = node.document || doc_for(node)
              if doc
                doc.remove_doctype
                attachments.delete(doc, :doctype)
              end
            end
          when CustomizedLeptris::EntityReference
            remove_entity_marker(node.parent, node.name)
          when ::Leptris::XML::Comment
            doc = node.document
            if doc && document_comment?(doc, node) &&
                doc.respond_to?(:remove_child)
              begin
                doc.remove_child(node)
                unmark_document_comment(doc, node)
              rescue ::Leptris::XML::Error => e
                raise unless e.message.include?("Not found")
              end
            else
              begin
                node.unlink
              rescue ::Leptris::XML::Error => e
                raise unless e.message.include?("Not found")
              end
            end
          else
            begin
              node.unlink
            rescue ::Leptris::XML::Error => e
              # "Not found" from unlink means the node is already in
              # no parent list — detached (replace, children=, engine
              # paths the wrapper layer cannot clear links for).
              # Nokogiri's unlink is a no-op there; match it instead
              # of crashing cleanup passes.
              raise unless e.message.include?("Not found")
            end
          end
        end

        def replace(node, new_node)
          clear_xpath_name_stale(node)
          # leptris#1866: keep a cross-document source (a scratch doc
          # parsed only to build the replacement) anchored on the
          # target — wrapper caches on the target side may hold
          # references the engine copy cannot see. STRICTLY
          # best-effort: bare adapter-contract nodes carry no
          # context/document, and retention must never break a
          # replace.
          begin
            target = node.document if node.respond_to?(:document)
            source = new_node.document if new_node.respond_to?(:document)
            if target.respond_to?(:retain_document!) &&
                source.respond_to?(:retain_document!)
              target.retain_document!(source)
              # the scratch CONTEXT (config + adapter) is part of the
              # retained object graph — its death frees the native
              # registrations even when the document wrapper survives
              target.retain_document!(new_node.context)
            end
          rescue StandardError
            # context/document unreadable on some wrapper flavors
          end
          if NATIVE_READ_LAYER
            node = to_binding(node)
            new_node = to_binding(new_node)
          end
          if node.is_a?(::Leptris::XML::Element)
            # NOT Element#replace: it detaches via
            # leptris_element_remove_child, which leaves the replaced
            # node's sibling links pointing into the live tree. A later
            # append of that node splices the stale run under the new
            # parent, and when the run contains the append target the
            # tree cycles (standoc term cleanup does
            # t << n.replace(t2)). Insert + unlink instead: the unlink
            # path clears the sibling links.
            # leptris#1866: return the INSTALLED sibling, not
            # new_node — a cross-document new_node belongs to its
            # scratch document's arena (the insert deep-copies), and
            # the temp wrapper returned here used to be stored in the
            # parent's children memo; once the scratch was collected
            # the memo handed out freed addresses (serializer
            # segfault + empty attribute names in the output).
            installed = node.add_next_sibling(new_node)
            node.unlink
            reconcile_attached_namespaces(installed || new_node)
            return installed || new_node
          end

          # libleptris only offers element-anchored insertion, so a
          # content node (text/comment/CDATA/PI) is replaced by
          # unlinking and re-inserting: after an element sibling when
          # one exists, else appended (end-of-list) to the parent.
          # Raw engine faces, not the binding add: a parent resolved
          # through an absorbed source's stale document handle sends
          # same-pool adds down the adoption path, which drops
          # non-element kinds (leptris-ruby#376 family).
          parent = node.parent
          unless parent
            raise Moxml::DocumentStructureError.new(
              "cannot replace a detached node",
            )
          end

          prev = node.previous_sibling
          node.unlink
          if prev.is_a?(::Leptris::XML::Element)
            advance_mutation_version(prev)
            ::Leptris::XML::FFI.check_status(
              ::Leptris::XML::FFI.leptris_element_insert_after(
                prev.c_ptr, new_node.c_ptr
              ),
            )
            # leptris#1866: the raw face deep-copies; the caller must
            # never keep the scratch wrapper (see the element branch).
            prev.next_sibling || new_node
          else
            advance_mutation_version(parent)
            ::Leptris::XML::FFI.check_status(
              ::Leptris::XML::FFI.leptris_element_append_child(
                parent.c_ptr, new_node.c_ptr
              ),
            )
            parent.children.last || new_node
          end
        end

        NATIVE_APPEND_CHILDREN = NATIVE_READ_LAYER

        def replace_children(node, new_children)
          clear_xpath_name_stale(node)
          # Cross-pool children: the binding's bulk face adopts per
          # node and fails on mixed kinds (inner_xml= with
          # text+elements died with Memory allocation failed —
          # pre-existing). Rebuild foreign children in this pool
          # after the clear — fragment children carry no identity
          # worth preserving; same-document children keep the plain
          # add, in order.
          if NATIVE_MUTATIONS_COHERENT && node.is_a?(NN) &&
              new_children.all?(NN) &&
              contains_foreign_child?(node, new_children)
            ::Leptris::XML::FFI.check_status(
              ::Leptris::XML::FFI.leptris_element_remove_children(
                ::FFI::Pointer.new(node.address),
              ),
            )
            node_doc = NN_DOCUMENT.bind_call(node)
            new_children.each do |child|
              child_doc = NN_DOCUMENT.bind_call(child)
              if child_doc && !child_doc.equal?(node_doc)
                rebuild_foreign_child(node, child)
              else
                NN_ADD_CHILD.bind_call(node, child)
              end
            end
            reconcile_children_namespaces(node)
            invalidate_binding_wrappers(node)
            return node
          end
          if NATIVE_READ_LAYER
            node = to_binding(node)
            new_children = new_children.map { |child| to_binding(child) }
          end
          if NATIVE_APPEND_CHILDREN && !new_children.empty?
            # One crossing to clear, one to append N (leptris-ruby#366's
            # bulk face; the old path paid an append crossing per child).
            ::Leptris::XML::FFI.check_status(
              ::Leptris::XML::FFI.leptris_element_remove_children(node.c_ptr),
            )
            result = node.append_children(new_children)
            reconcile_children_namespaces(node)
            invalidate_binding_wrappers(node)
            return result
          end
          result = (node.children = new_children)
          reconcile_children_namespaces(node)
          invalidate_binding_wrappers(node)
          result
        end

        def reconcile_children_namespaces(node)
          binding = node.is_a?(NN) ? to_binding(node) : node
          return unless binding.is_a?(::Leptris::XML::Element)

          binding.children.each do |child|
            reconcile_attached_namespaces(child) if child.is_a?(::Leptris::XML::Element)
          end
        rescue ::Leptris::XML::Error
          nil
        end

        def text_content(node)
          # Address tokens dispatch the same kind table the native
          # layer's #content uses (elements aggregate via
          # fast_element_text; text/comment/cdata/pi carry their
          # payload faces).
          if node.is_a?(AddressNode)
            native = ::Leptris::XML::Native
            content = case node.kind
                      when 0 then native.fast_element_text(node.address)
                      when 1 then native.fast_text_content(node.address)
                      when 2 then native.fast_comment_content(node.address)
                      when 3 then native.fast_cdata_content(node.address)
                      when 4 then native.fast_pi_data(node.address)
                      end
            return content.to_s
          end

          if NATIVE_READ_LAYER && node.is_a?(::Leptris::XML::NativeNode)
            content = NN_CONTENT.bind_call(node)
            return content if NATIVE_STRINGS_UTF8

            content.dup.force_encoding(Encoding::UTF_8)
          end

          # Frequency-ordered: elements dominate reads; they paid
          # three failed compares to reach the else arm. The
          # duplicated branch bodies are the point.
          case node
          when ::Leptris::XML::Element, ::Leptris::XML::Text
            node.content.to_s
          when ::Leptris::XML::Document then node.root ? node.root.content : ""
          when CustomizedLeptris::Declaration, CustomizedLeptris::Doctype,
               CustomizedLeptris::EntityReference
            ""
          when CustomizedLeptris::TextSegment then node.content
          else node.content.to_s # rubocop:disable Lint/DuplicateBranch
          end
        end

        def inner_text(node)
          node = to_binding(node) if NATIVE_READ_LAYER
          # moxml semantic: direct text children only — no descendant
          # text (that is #text), no comments. Entity references
          # contribute their serialized form.
          children(node).filter_map do |child|
            case child
            when CustomizedLeptris::EntityReference then "&#{child.name};"
            when ::Leptris::XML::CDATA then child.content
            when ::Leptris::XML::Text, CustomizedLeptris::TextSegment
              child.content.to_s.dup.force_encoding("UTF-8")
            end
          end.join
        end

        # SET_TEXT_NATIVE: bindings with the unshadowed C alias
        # (the add_child_native pattern — set_text_native aliases
        # content= on the TypedData self) take the one-frame write:
        # no doc_for climb, no address read, no module dispatch.
        # Self-gating by respond_to? — older exts fall through to
        # the set_binding_text face.
        SET_TEXT_NATIVE = defined?(::Leptris::XML::NativeNode) &&
          ::Leptris::XML::NativeNode.method_defined?(:set_text_native)

        def set_text_content(node, content)
          if SET_TEXT_NATIVE && node.is_a?(::Leptris::XML::NativeNode)
            begin
              # A childless element loses no existing node to the
              # write (only a new text child is born), so the
              # document-wide wrapper caches hold nothing that could
              # address-collide: the destructive-write clear is
              # skipped. Elements that replace children (and every
              # other kind) keep the clear — the wrapper-cache reuse
              # contract.
              childless = node.is_a?(::Moxml::Element) &&
                node.children_read.empty?
              node.set_text_native(content.to_s)
              invalidate_binding_wrappers(node) unless childless
              return
            rescue ::Leptris::XML::Error => e
              # Same #401 contract as the fallback below: a detached
              # (parentless) node re-raises as the named Moxml::Error.
              raise if node.parent

              raise Moxml::Error,
                    "cannot set text content on a detached " \
                    "(parentless) node — attach it to a document " \
                    "first (issue #401): #{e.message}"
            end
          end

          # Native-layer fast path (leptris-ruby#460): the C setter
          # takes document+address directly — no binding twin mint
          # per write. The Identity wrapper's own content= would
          # re-enter the facade, so call the module face.
          if NATIVE_SET_BINDING_TEXT && node.is_a?(::Leptris::XML::NativeNode) &&
              (doc = doc_for(node))
            ::Leptris::XML::Native.set_binding_text(
              doc, node.address, content.to_s
            )
            invalidate_binding_wrappers(node)
            return
          end

          node = to_binding(node) if NATIVE_READ_LAYER
          case node
          when ::Leptris::XML::Document
            node.root&.content = content.to_s
          else
            node.content = content.to_s
          end
          invalidate_binding_wrappers(node)
        rescue ::Leptris::XML::Error => e
          # Detached (parentless) nodes answer the engine's bare
          # "Invalid argument" (issue #401); created-unattached nodes
          # work, so only the failing detachment is re-raised, named.
          raise if node.parent

          raise Moxml::Error,
                "cannot set text content on a detached (parentless) " \
                "node — attach it to a document first (issue #401): " \
                "#{e.message}"
        end

        def cdata_content(node)
          if node.is_a?(AddressNode)
            return ::Leptris::XML::Native.fast_cdata_content(node.address)
          end

          return NN_CONTENT.bind_call(node) if NATIVE_READ_LAYER && node.is_a?(NN)

          node.content
        end

        def set_cdata_content(node, content)
          node = to_binding(node) if NATIVE_READ_LAYER
          node.content = content.to_s
        end

        def comment_content(node)
          if node.is_a?(AddressNode)
            return ::Leptris::XML::Native.fast_comment_content(node.address)
          end

          if NATIVE_READ_LAYER && node.is_a?(NN)
            content = NN_CONTENT.bind_call(node)
            # NativeNode#content answers nil for comment-kind nodes
            # (leptris-ruby#313); the shared-pointer bridge has it.
            return to_binding(node).content if content.nil?

            return content
          end

          node.content
        end

        def set_comment_content(node, content)
          node = to_binding(node) if NATIVE_READ_LAYER
          node.content = content.to_s
        end

        def processing_instruction_content(node)
          # The model's PI content excludes the separating whitespace
          # after the target (Nokogiri semantics; uniform across
          # adapters — TODO.sota/02).
          if NATIVE_READ_LAYER && node.is_a?(NN)
            content = NN_CONTENT.bind_call(node)
            # NativeNode#content answers nil for PI-kind nodes too
            # (leptris-ruby#344 covers comments); bridge for the data.
            return to_binding(node).content.to_s.sub(Moxml::RactorLocal.regexp(/\A\s+/), "") if
              content.nil?

            return content.sub(Moxml::RactorLocal.regexp(/\A\s+/), "")
          end

          node.content.to_s.sub(Moxml::RactorLocal.regexp(/\A\s+/), "")
        end

        def set_processing_instruction_content(node, content)
          node = to_binding(node) if NATIVE_READ_LAYER
          node.data = content.to_s
        end

        def namespace_prefix(namespace)
          # Attr#namespace is the bare URI string in leptris 1.9+ (the
          # C model: a namespace handle IS the URI); attributes carry
          # their prefix on the Attr itself.
          return nil if namespace.is_a?(String)

          namespace.prefix
        end

        def namespace_uri(namespace)
          return namespace if namespace.is_a?(String)

          namespace.href
        end

        def namespace_definitions(element)
          element = to_binding(element) if NATIVE_READ_LAYER
          element.namespace_definitions
        end

        def doctype_name(node)
          node.is_a?(CustomizedLeptris::Doctype) ? node.name : node.root_name
        end

        def doctype_external_id(node)
          node.is_a?(CustomizedLeptris::Doctype) ? node.external_id : node.public_id
        end

        def doctype_system_id(node)
          node.system_id
        end

        def doctype_internal_subset(node)
          return nil if node.is_a?(CustomizedLeptris::Doctype)

          doctype_internal_subset_from_source(node.to_s)
        end

        def entity_markers?(native_document)
          attachments.get(native_document, :entity_markers) == true ||
            attachments.get(native_document, :keep_entity_refs) == true
        end

        # XPath prefers libleptris' native C engine (three orders of
        # magnitude faster than the Ruby engine) for document-context
        # queries, with a conservative gate: the Ruby engine handles
        # element-context evaluation (native relative-context
        # semantics are not contract-verified), variable references,
        # and expressions whose results are attribute nodes (native
        # returns those without name accessors). Both engines resolve
        # expression prefixes against document-declared namespaces.
        # Gate verdicts and compiled handles live in the per-context
        # XPath::ContextCache (bounded LRU); no shared 100-entry LRU
        # caches remain here (moxml-ruby#970).

        def xpath(node, expression, namespaces = {}, context: nil)
          namespaces = normalize_xpath_namespaces(namespaces)
          node = to_binding(node) if NATIVE_READ_LAYER
          native = native_xpath(node, expression, namespaces,
                                context: context)
          return native unless native.nil?

          engine_xpath(node, expression, namespaces, context)
        end

        # Canonical node identity (moxml#311): the native layer and
        # the binding layer hold separate Ruby objects over one C
        # node, and only the native cache carries the tree-walk
        # identity the @parent_node invalidation chain rides on.
        # Resolve binding-layer nodes (xpath results, engine results)
        # to the walked instance when one exists — a memoized
        # children holder implies a prior walk, so a cache miss means
        # no holder exists and the binding node is safe as-is.
        def canonical_native(node)
          return node unless NATIVE_READ_LAYER
          return node if node.is_a?(::Leptris::XML::NativeNode)
          return node unless node.is_a?(::Leptris::XML::Node)

          doc = node.document
          return node if doc.nil?

          # Only a contract-carrying hit is the walked canonical —
          # plain NN twins (entity references, #219 miss-mints) have
          # no Identity class and keep the binding representation.
          hit = doc.native_cache[node.c_ptr.address]
          hit.is_a?(::Moxml::Node) ? hit : node
        end

        def at_xpath(node, expression, namespaces = {}, context: nil)
          namespaces = normalize_xpath_namespaces(namespaces)
          native = native_xpath(node, expression, namespaces,
                                first_only: true, context: context)
          return native unless native.nil?

          result = engine_xpath(node, expression, namespaces, context)
          result.is_a?(Array) || result.is_a?(NodeSet) ? result.first : result
        end

        # Bindings arrive in both spellings (symbol keys are the
        # common Nokogiri idiom); every seam below — the "xmlns"
        # reserved-key check and the native pairs set — is
        # string-keyed (issue #395).
        EMPTY_NAMESPACES = {}.freeze
        private_constant :EMPTY_NAMESPACES

        def normalize_xpath_namespaces(namespaces)
          return namespaces unless namespaces.is_a?(Hash)
          return EMPTY_NAMESPACES if namespaces.empty?

          # String keys are already normalized: the common case (a
          # fresh hash literal per query with the same vocabulary)
          # pays no transform copy.
          strings = true
          namespaces.each_key do |key|
            unless key.is_a?(String)
              strings = false
              break
            end
          end
          return namespaces if strings

          namespaces.transform_keys(&:to_s)
        end

        # @return [Array, Object, nil] native results, or nil when the
        #   query must run on the Ruby engine
        # Expression-intrinsic query verdict stored in the per-context
        # cache: native-engine support, reverse-axis routing, the
        # parent-axis guard, and the compiled handle (nil when
        # compilation fails — cached so a bad expression does not
        # recompile per query).
        def build_xpath_entry(expression)
          native_ok = native_expression?(expression)
          reverse_blocked =
            if expression_uses_reverse_axis?(expression)
              !(PARENT_AXIS_NATIVE &&
                !expression_uses_non_parent_reverse_axis?(expression))
            else
              false
            end
          parent_axis = expression_uses_parent_axis?(expression)
          compiled = begin
            ::Leptris::XML::XPath.compile(expression)
          rescue ::Leptris::XML::XPathError
            nil
          end
          [compiled, native_ok, reverse_blocked, parent_axis].freeze
        end

        def xpath_query_cache(context)
          if context.is_a?(::Moxml::Context)
            context.xpath_cache
          else
            RactorLocal.fetch(:__moxml_leptris_bare_xpath_cache__) do
              Moxml::XPath::ContextCache.new
            end
          end
        end

        def wrap_native_xpath_result(document, result_ptr, first_only:,
                                    context: nil)
          if first_only
            # The single-result seam: nodeset entry 0 materializes
            # and frees in one C dispatch — no NodeSet container, no
            # AutoPointer (leptris-ruby TODO.perf/16). The module
            # object back means a scalar, whose wrap (and free)
            # stays with wrap_xpath_first_result. Identity resolution
            # happens at the at_xpath boundary (bridge_xpath_node).
            return ::Leptris::XML::Searchable.wrap_xpath_first_result(
              document, result_ptr
            )
          end

          # leptris-ruby#529 bulk face: the whole nodeset as an Array
          # of registered natives in ONE crossing — the eager lane
          # below crosses once per row (the scoreboard's iterate-
          # every-result row). Real rows mint through the registered
          # klasses with native-cache identity; attr/sequence rows
          # arrive as the ResultAttr/ResultText wrappers the eager
          # mint produces, so NodeSet's per-row wrap sees one shape
          # and the result contract is unchanged. The face CONSUMES
          # the pointer for nodesets; a non-nodeset result answers
          # nil and leaves the pointer — fall through to the scalar
          # wrap, whose free owns it.
          if BULK_XPATH_ROWS &&
              ::Leptris::XML::FFI.leptris_xpath_result_type(result_ptr) ==
                  ::Leptris::XML::FFI::XPATH_NODESET
            # The one-crossing mint is deferred: a caller that only
            # asks #size never pays for the rows (#527). The holder
            # runs Document#xpath_result_rows_bulk on first read.
            return Moxml::LazyBulkRows.new(document, result_ptr,
                                           context, self)
          end

          # The binding's #to_a mints one Ruby wrapper per result
          # node; hand the native set through so .size/.first stay
          # native-side (LazyNodeSet holds it unmaterialized).
          # Scalars pass through unwrapped-and-unextended.
          result = ::Leptris::XML::Searchable.wrap_xpath_result(
            document, result_ptr
          )
          result.is_a?(::Leptris::XML::NodeSet) ? result.extend(Moxml::LazyNodeSet) : result
        end

        # @return [Array, Object, nil] native results, or nil when the
        #   query must run on the Ruby engine
        def native_xpath(node, expression, namespaces, first_only: false,
                         context: nil)
          # Canonical natives (the #219 unification) are bare TypedData
          # wrappers — no Searchable methods, no document handle for
          # the gates below. The memoized bridge recovers the binding
          # identity; without it every element-context query fell to
          # the Ruby engine (a silent native-path loss since #219).
          if NATIVE_READ_LAYER && node.is_a?(::Leptris::XML::NativeNode)
            node = to_binding(node)
          end
          return nil unless native_context_node?(node)
          # A detached element (no parent) context: evaluating on the
          # native engine builds the document's element index from the
          # detached subtree's document; the index is not invalidated
          # by element renames (leptris_element_set_name gap), leaving
          # later queries stale. The Ruby engine walks the subtree.
          return nil if node.is_a?(::Leptris::XML::Element) && node.parent.nil? &&
            !(node.document && node.document.root.equal?(node))

          # The reserved xmlns prefix (Nokogiri compat: xmlns:name
          # addresses the default namespace) is resolved by the native
          # engine from the binding hash, so a query that carries it
          # and no binding is bound here to the root's default
          # namespace URI. metanorma issues every document-wide query
          # in that spelling without a hash; on the Ruby engine each
          # such query re-sorted its result through the whole-document
          # position index, rebuilt after every mutation of the
          # presentation stage (762 rebuilds on a 2000-formula
          # standard, 52% of its presentation CPU). Empty mappings
          # (xmlns="") select no-namespace elements and stay on the
          # Ruby engine — the C pairs-set rejects empty URIs. A
          # document without a default namespace keeps the expression-
          # keyed gate. Other shapes keep that gate as well.
          namespaces = bind_default_xmlns(node, expression, namespaces)
          xmlns_bound = namespaces.is_a?(Hash) &&
            namespaces["xmlns"].to_s.length.positive? && xmlns_native?

          # Per-context compiled handle + gate verdicts: one plain
          # Hash lookup per query replaces the shared LRU probes
          # (Mutex + LRU touch) for every gate below. Compiled handles
          # are document-independent, so entries stay valid for the
          # context's lifetime.
          cache = xpath_query_cache(context)
          entry = cache.fetch(expression) { build_xpath_entry(expression) }

          return nil unless xmlns_bound || entry[1]
          # Reverse axes answer reverse-ordered from the native
          # engine; route them to the Ruby engine (document order).
          # The parent step is the exception on fixed bindings
          # (PARENT_AXIS_NATIVE): it answers the owner element and
          # the hot consumers are element-context paths (#474).
          return nil if entry[2]

          # The binding reports the root element parentless while moxml
          # roots it at the document, so parent-axis queries from the
          # root element keep the Ruby engine.
          if entry[3] && node.is_a?(::Leptris::XML::Element) &&
              node.document&.root.equal?(node)
            return nil
          end

          # The native engine answers union results in reverse document
          # order when the context node is detached from its document
          # (a remove'd subtree has no document root to order against);
          # route those to the Ruby engine, which sorts by ancestry path.
          return nil if expression.include?("|") &&
            !context_reaches_document?(node)

          compiled = entry[0]
          return nil unless compiled

          document = node.is_a?(::Leptris::XML::Document) ? node : node.document
          # A sibling insertion left the engine index stale; the
          # reference engine walks the live tree (see the guard above).
          return nil if xpath_index_stale?(document)

          # eval_ptrs against raw pointers — the per-call
          # EvaluationContext that #eval builds costs ~2us of Ruby
          # on every query (leptris-ruby TODO.perf/15).
          doc_ptr = node.is_a?(::Leptris::XML::Document) ? node.c_ptr : document.c_ptr
          context_ptr = node.is_a?(::Leptris::XML::Document) ? nil : node.c_ptr

          if namespaces && !namespaces.empty?
            if NATIVE_XPATH_SEAMS && !first_only
              # Namespace-bound evaluation through the compiled
              # handle and the cached pairs set: the same C entry the
              # binding's #eval dispatches to, but the pairs-set
              # pointer is reused (the binding rebuilt the wire key
              # per query) and the result rides the one-crossing bulk
              # row mint like the unbound lane.
              ns_set = cache.ns_set_for(namespaces)
              result_ptr = compiled.eval_ns_ptrs(doc_ptr, context_ptr,
                                                 ns_set)
              return nil if result_ptr.null?

              return wrap_native_xpath_result(document, result_ptr,
                                              first_only: false,
                                              context: context)
            end

            # Namespace-bound evaluation with the binding's Searchable
            # faces (first_only: at_xpath path; non-seam bindings).
            result = if first_only
                       node.at_xpath(expression, namespaces)
                     else
                       compiled.eval(node, namespaces)
                     end
            return case result
                   when ::Leptris::XML::NodeSet
                     first_only ? result.first : result.extend(Moxml::LazyNodeSet)
                   else
                     result
                   end
          end

          unless NATIVE_XPATH_SEAMS
            result = compiled.eval(node)
            return case result
                   when ::Leptris::XML::NodeSet
                     first_only ? result.first : result.extend(Moxml::LazyNodeSet)
                   else
                     result
                   end
          end

          result_ptr = compiled.eval_ptrs(doc_ptr, context_ptr)
          return nil if result_ptr.null?

          wrap_native_xpath_result(document, result_ptr,
                                   first_only: first_only, context: context)
        rescue ::Leptris::XML::XPathError
          # Not supported by the native engine — the Ruby engine is a
          # full XPath 1.0 implementation, including Moxml's syntax
          # errors for invalid expressions.
          nil
        end

        def native_context_node?(node)
          # Parentless elements (iterparse yields) have no document
          # handle for the compiled eval — the Ruby engine owns them.
          return false if node.is_a?(::Leptris::XML::Element) && node.document.nil?

          node.is_a?(::Leptris::XML::Document) ||
            node.is_a?(::Leptris::XML::Element)
        end

        # Whether walking the binding parent chain from +node+ reaches
        # the document root. The binding reports the root element
        # parentless (its parent is nil, not the Document wrapper), so
        # the chain of a connected node ends at the document's root
        # element; a detached subtree's chain ends at its own topmost
        # element instead. Comparing the chain top against the root
        # (by node identity) is what distinguishes the two — comparing
        # against the Document wrapper never matched, which routed
        # every element-context union expression to the Ruby engine
        # (moxml#893).
        def context_reaches_document?(node)
          return true if node.is_a?(::Leptris::XML::Document)

          doc = node.document
          return false if doc.nil?

          current = node
          while (parent = current.parent)
            current = parent
          end
          return true if current.equal?(doc)

          root = doc.root
          return false if root.nil?

          current.equal?(root) || same_node?(current, root)
        end

        # Reverse axes answer in reverse document order from the
        # native engine; XPath path results are document-ordered (the
        # model's order contract — TODO.sota/02, M3), so these
        # expressions route to the Ruby engine, which orders them.
        REVERSE_AXES = %w[ancestor ancestor-or-self preceding
                          preceding-sibling parent].freeze
        # Reverse axes answer reverse-ordered from the native engine
        # (document order is the model's contract), so they route to
        # the Ruby engine — EXCEPT the parent step on bindings
        # serving the fixed engine: 1.9.385 carries leptris#1869
        # (parent-of-attribute names the OWNER element) plus the
        # cross-doc adopt attribute-chain fix, and standoc's svg
        # id cleanup rides `./@id/..` hot (moxml#474).
        PARENT_AXIS_NATIVE = true
        NON_PARENT_REVERSE_AXES = %w[ancestor ancestor-or-self
                                     preceding preceding-sibling].freeze
        REVERSE_AXIS_CACHE = XPath::Cache.shared(:leptris_reverse_axis, 200)
        NON_PARENT_REVERSE_CACHE = XPath::Cache.shared(:leptris_non_parent_reverse, 200)

        def expression_uses_parent_axis?(expression)
          ast = XPath::Parser.parse_with_cache(expression)
          contains_parent_axis?(ast)
        rescue XPath::SyntaxError
          true
        end

        def expression_uses_reverse_axis?(expression)
          ast = XPath::Parser.parse_with_cache(expression)
          contains_reverse_axis?(ast)
        rescue XPath::SyntaxError
          false
        end

        def contains_reverse_axis?(ast)
          # Reverse axes matter for result order only in the result
          # path. Inside a predicate they feed a boolean or positional
          # test that the native engine evaluates with XPath axis
          # semantics (position 1 of ancestor::x is the nearest
          # ancestor), so a predicate subtree never forces the Ruby
          # engine. Without this skip, metanorma's
          # `//xmlns:tag[@attr][not(ancestor-or-self::*[local-name()='svg'])]`
          # and `[not(ancestor::permission or ...)]` ran the interpreter
          # over every node of the document (moxml#893).
          return false if ast.type == :predicate
          return true if ast.type == :parent
          if ast.type == :axis && REVERSE_AXES.include?(ast.children.first)
            return true
          end

          ast.children.any? do |child|
            child.is_a?(XPath::AST::Node) && contains_reverse_axis?(child)
          end
        end

        def expression_uses_non_parent_reverse_axis?(expression)
          ast = XPath::Parser.parse_with_cache(expression)
          contains_non_parent_reverse_axis?(ast)
        rescue XPath::SyntaxError
          true
        end

        def contains_non_parent_reverse_axis?(ast)
          return false if ast.type == :predicate
          if ast.type == :axis && NON_PARENT_REVERSE_AXES.include?(ast.children.first)
            return true
          end
          return false if ast.type == :parent

          ast.children.any? do |child|
            child.is_a?(XPath::AST::Node) &&
              contains_non_parent_reverse_axis?(child)
          end
        end

        def contains_parent_axis?(ast)
          return true if ast.type == :parent
          return true if ast.type == :axis && ast.children.first == "parent"

          ast.children.any? do |child|
            child.is_a?(XPath::AST::Node) && contains_parent_axis?(child)
          end
        end

        # The binding's namespace natives carry no owner element, so
        # namespace-axis steps keep the Ruby engine: its nodes mint
        # per element axis with the owner on the wrapper and answer
        # the parent axis the C engine cannot.
        def contains_namespace_axis?(ast)
          XPath.contains_namespace_axis?(ast)
        end

        # Document-context queries without variable references,
        # attribute-node results, or the nokogiri-compat xmlns:
        # reserved prefix convention.
        def native_expression?(expression)
          ast = XPath::Parser.parse_with_cache(expression)
          return false if ast_contains_type?(ast, :variable)
          # Parenthesized filter predicates position node-sets in
          # document order, not axis order — the native engine
          # applies axis order; the Ruby compiler implements the
          # FilterExpr rule.
          return false if ast_contains_type?(ast, :filter_expr)
          return false if uses_xmlns_prefix?(ast)
          return false if contains_namespace_axis?(ast)
          return false if !PREFIXED_ATTR_PREDICATES_NATIVE && prefixed_attribute_test?(ast)

          # Attribute-node results are native since 1.9.105
          # (leptris-ruby#153: ResultAttr wrappers with name/value);
          # older bindings returned generic Node wrappers whose
          # #name raised, so the Ruby engine owned them.
          return true if selects_attribute_results?(ast)

          !selects_attribute_results?(ast)
        rescue XPath::SyntaxError
          false
        end

        def ast_contains_type?(ast, type)
          return true if ast.type == type

          ast.children.any? do |child|
            child.is_a?(XPath::AST::Node) && ast_contains_type?(child, type)
          end
        end

        # xmlns:name is a nokogiri-compat convention addressing
        # elements in the default namespace; only the Ruby engine
        # implements it.
        # One-time capability probe: does the binding's native engine
        # resolve the reserved xmlns prefix from the namespace hash?
        # Memoized class-level — the answer never changes for an
        # install. Queries that use the reserved prefix are bound to
        # the root's default namespace URI before the gate
        # (bind_default_xmlns) and ride native on a probing binding;
        # a document with no default namespace keeps the Ruby engine,
        # whose reserved-prefix branch matches default-namespace
        # elements.
        def xmlns_native?
          verdict = @xmlns_native
          return verdict unless verdict.nil?

          if RactorLocal.available? && !RactorLocal.main?
            return RactorLocal.fetch(:__moxml_leptris_xmlns_native__) { probe_xmlns_native }
          end

          @xmlns_native = probe_xmlns_native
        end

        def probe_xmlns_native
          probe = parse('<r xmlns="urn:p"><a>1</a></r>', {}, nil)
          raw = to_binding(probe.root.native)
          res = raw.xpath("./xmlns:a", { "xmlns" => "urn:p" })
          list = res.respond_to?(:to_a) ? res.to_a : [res].compact
          list.size == 1 && list.first.text.to_s == "1"
        rescue StandardError
          false
        end

        # Bind the reserved xmlns prefix to the root's default
        # namespace URI when the expression uses it and the caller
        # supplied no binding. The merged hash is only built for
        # xmlns-carrying expressions — a substring test keeps every
        # other query free of the walk.
        def bind_default_xmlns(node, expression, namespaces)
          return namespaces unless expression.include?("xmlns:")
          return namespaces if namespaces.is_a?(Hash) &&
            namespaces["xmlns"].to_s.length.positive?
          return namespaces unless xmlns_native?

          uri = default_namespace_uri(node)
          return namespaces if uri.nil? || uri.empty?

          (namespaces.is_a?(Hash) ? namespaces : {}).merge("xmlns" => uri)
        end

        # The default namespace URI of the context document's root
        # element, or nil when the root carries no default namespace
        # (a prefixed or namespaced root does not answer the reserved
        # xmlns prefix).
        def default_namespace_uri(node)
          doc = node.is_a?(::Leptris::XML::Document) ? node : node.document
          root = doc&.root
          return nil unless root

          ns = root.namespace
          return nil unless ns

          prefix = namespace_prefix(ns)
          return nil if prefix && !prefix.empty?

          namespace_uri(ns)
        end

        def uses_xmlns_prefix?(ast)
          return true if ast.type == :test && ast.value[:namespace] == "xmlns"

          ast.children.any? do |child|
            child.is_a?(XPath::AST::Node) && uses_xmlns_prefix?(child)
          end
        end

        def selects_attribute_results?(ast)
          case ast.type
          when :pipe, :union, :filter_expr
            ast.children.any? { |child| selects_attribute_results?(child) }
          when :absolute_path, :relative_path
            step = ast.children.last
            step = step.children.first if step.type == :step_with_predicates
            step.type == :axis && step.children.first == "attribute"
          else
            false
          end
        end

        # Released native engines 1.9.37–1.9.39 do not match prefixed
        # attribute tests inside predicates (@p:kind='a'); the Ruby
        # engine does. An attribute test is a :test whose parent axis
        # is "attribute"; bare ones (namespace nil) stay native.
        # Retired above PREFIXED_ATTR_PREDICATES_NATIVE (1.9.40+).
        def prefixed_attribute_test?(ast, parent_axis = nil)
          if ast.type == :test && parent_axis == "attribute"
            ns = ast.value[:namespace]
            return true if ns && !ns.empty? && ns != "xmlns"
          end

          axis = ast.children.first if ast.type == :axis

          ast.children.any? do |child|
            child.is_a?(XPath::AST::Node) &&
              prefixed_attribute_test?(child, axis || (child.type == :axis ? nil : parent_axis))
          end
        end

        def engine_xpath(node, expression, namespaces = {}, context = nil)
          unless node.is_a?(Moxml::Node)
            # The caller's context when there is one: a fresh Context per
            # fallback query was paid on every xmlns-prefixed xpath the
            # native engine cannot run (thousands per compile), and the
            # wrappers it minted lived in a context nobody else can see.
            node = Moxml::Node.wrap(node, context || Context.new(:leptris))
          end

          ast = XPath::Parser.parse_with_cache(expression)
          proc = XPath::Compiler.compile_with_cache(ast, namespaces: namespaces)
          result = proc.call(node)

          case result
          when Array, NodeSet
            nodes = result.is_a?(NodeSet) ? result.to_a : result
            # Dedup on the wrappers, not the natives: this binding
            # shares one namespace native per declaration, and a
            # namespace node's identity is its native plus its owner.
            set = NodeSet.new([], node.context)
            nodes.each { |n| set << n }
            unique = set.uniq_by_native
            # Namespace wrappers carry their owner element on the
            # wrapper-side parent link (natives have no owner); returning
            # native nodes here made the caller re-wrap them owner-less,
            # so C14N subset marking and document order lost the owner.
            if unique.any?(Moxml::Namespace)
              unique.mark_document_ordered!
            else
              unique.native_nodes
            end
          else
            result
          end
        end

        def sax_parse(xml, handler)
          bridge = LeptrisSAXBridge.new(handler)
          xml_string = xml.is_a?(IO) || xml.is_a?(::StringIO) ? xml.read : xml.to_s
          # Bulk record drain (leptris#1298):
          # one crossing per document. The handler decides the shape
          # polymorphically — Handler#on_sax_records answers
          # :unhandled, so classic handlers get the exact callback
          # stream replayed from the table; hot loops override and
          # walk the records (nil table = outside the drain subset
          # or pre-1.9.238 binding — callback path).
          table = ::Leptris::XML::SAX::Records.open(xml_string)
          if table
            begin
              return if handler.on_sax_records(table) != :unhandled

              SaxRecordReplay.new(bridge).run(table)
            ensure
              table.free
            end
          else
            ::Leptris::XML::SAX::Parser.new(bridge).parse(xml_string)
          end
        rescue ::Leptris::XML::ParseError, ::Leptris::XML::Error => e
          handler.on_error(Moxml::ParseError.new(e.message))
        end

        # Streaming SAX over an IO-like source: the engine's incremental
        # parser reads the source in 4096-byte chunks and emits events as
        # they parse, so neither the document nor a full input String is
        # materialized. Used by Moxml::Streaming (and #sax_parse_io).
        #
        # @param io [IO, #read] XML source
        # @param handler [Moxml::SAX::Handler] Handler object
        # @return [void]
        def sax_parse_io(io, handler)
          bridge = LeptrisSAXBridge.new(handler)
          ::Leptris::XML::SAX::Parser.new(bridge).parse_io(io)
        rescue ::Leptris::XML::ParseError, ::Leptris::XML::Error => e
          handler.on_error(Moxml::ParseError.new(e.message))
        end

        # The Reader.s streaming face (#582 gap 4): one uniform record
        # surface over the engine.s bulk drain table (leptris#1298) or
        # the callback stream for documents outside the drain subset
        # (nil table - e.g. declaration-bearing documents).
        def reader_records(source)
          xml_string = source.is_a?(IO) || source.is_a?(::StringIO) ? source.read : source.to_s
          ReaderRecordTable.open(xml_string)
        end

        # Embedded contract install (leptris-ruby#808): replace the Ruby
        # children path on the Identity element/text classes with the C
        # hot face (generation-stamped memo, document-stamp validation,
        # bulk slot adoption, prewrapped NodeSet build). Runs once at
        # load, after every helper is defined; the splice-safety probe
        # uses binding faces only. Non-main Ractors skip the class
        # mutation (they never register hot mint classes either).
        def install_embedded_contract!
          return if @embedded_contract_installed
          return if RactorLocal.available? && !RactorLocal.main?
          return unless NATIVE_READ_LAYER
          return unless NN.method_defined?(:contract_prime)

          native_mod = ::Leptris::XML::Native
          return unless native_mod.respond_to?(:define_hot_children)
          return unless children_read_splice_safe?

          native_mod.define_hot_children(Identity::ELEMENT, Moxml::NodeSet,
                                         Moxml::Node)
          native_mod.define_hot_children(Identity::TEXT, Moxml::NodeSet,
                                         Moxml::Node)
          if native_mod.respond_to?(:define_node_set_each) &&
              Moxml::NodeSet.method_defined?(:__each_ruby)
            native_mod.define_node_set_each(Moxml::NodeSet)
          end
          @embedded_contract_installed = true
        end

        private

        # The variable-length \s* gap after \A defeats Onigmo's anchor
        # optimization, forcing a full-buffer scan — 6.5 ms on a 1 MB
        # document without a declaration (the common case). Match a
        # head slice instead; fall back to the full string only when
        # the head is all whitespace (pathological prefixes).
        SOURCE_DECLARATION_RE = /\A\s*<\?xml\b/
        private_constant :SOURCE_DECLARATION_RE

        def record_source_declaration(native_doc, xml_string)
          head = xml_string[0, 256]
          # invalid bytes never reach regexes: named parse errors own
          # malformed input (taxonomy differential, malformed class)
          had = xml_string.valid_encoding? &&
            (head.match?(Moxml::RactorLocal.regexp(SOURCE_DECLARATION_RE)) ||
             (head.match?(Moxml::RactorLocal.regexp(/\A\s*\z/)) &&
              xml_string.match?(Moxml::RactorLocal.regexp(SOURCE_DECLARATION_RE))))
          attachments.set(native_doc, :had_source_declaration, had)
        end
      end

      install_embedded_contract!
    end
  end
end
