# frozen_string_literal: true

module Moxml
  module Adapter
    # Adapter over the magnus 0.9.5 native Rust extension (moxml-rs).
    #
    # The opt-in registry entry (:native): every class method delegates to
    # the typed-data handles of `Moxml::Native`, so `Moxml.new(:native)`
    # and `Moxml.parse(xml, adapter: :native)` run the standard Ruby
    # processing model on the Rust engine. When the compiled extension is
    # absent the class still loads; `Moxml::Native.available?` is false
    # and entry points raise `Moxml::Native::NotBuiltError` with build
    # instructions.
    class Native < Base
      XSLT_SUPPORTED = true
      XSD_SUPPORTED = true
      RELAXNG_SUPPORTED = true

      class << self
        def ensure_built!
          return if ::Moxml::Native.available?

          raise ::Moxml::Native::NotBuiltError, ::Moxml::Native::BUILD_HINT
        end

        def attachments
          Moxml::NativeAttachment.for(:native)
        end

        # Engine capability report (#493 shape): the versions plus the
        # faces this adapter serves, frozen and Ractor-shareable.
        def capabilities
          ensure_built!
          @capabilities ||= Moxml::RactorLocal.shareable({
            binding_version: ::Moxml::Native.version,
            engine_version: ::Moxml::Native.moxml_rs_version,
            digest: true,
            xsd: true,
            relaxng: true,
            xslt: true,
            schematron: true,
            dtd: true,
            signature: true,
            byte_offset: true,
            source_span: true,
            css: true,
            html: true,
          }.freeze)
        end

        # ---- capability flags -------------------------------------------

        def serialization_applies_encoding?
          false
        end

        def bare_set_qname_safe?
          true
        end

        def bare_get_qname_safe?
          true
        end

        def native_identity_stable?
          true
        end

        def element_indent_supported?
          true
        end

        def native_at_xpath?
          true
        end

        def add_child_returns_native?
          true
        end

        def add_sibling_returns_inserted?
          false
        end

        def wrappers_recyclable?
          false
        end

        def patches_children?
          false
        end

        def expanded_attr_reads?
          true
        end

        def entity_bearing?(_native, _doc = nil)
          false
        end

        def entity_markers?(_native_document)
          false
        end

        def mark_entity_markers(_native_document); end

        def register_document_state(_native_document, _context); end

        def serialize_generation
          0
        end

        def namespace_resolves_runtime_declarations?
          true
        end

        def free_document(_native)
          nil
        end

        # Subtree digest (issue #173, leptris#869) delegates to the
        # engine's content-defined Merkle digest (`Document::node_digest`
        # since moxml-rs 0.1.31). Nodes without an arena handle
        # (documents, attributes, namespaces, doctypes, declarations)
        # answer nil, matching the adapter contract.
        def digest(node, drop_ws_text: false)
          ensure_built!
          return nil unless node.is_a?(::Moxml::Native::Node)

          node.digest(drop_ws_text: drop_ws_text)
        rescue ::Moxml::Native::Error => e
          translate_error(e)
        end

        # moxml-rs 0.1.31 ParseConfig hooks: the native parse face
        # accepts catalog:, resolve_external:, xinclude: and
        # untrusted_profile: directly instead of Ruby-side catalog
        # preprocessing and XInclude processing.
        def parse_config_supported?
          true
        end

        def xades_supported?
          true
        end

        def xades_sign(document_native, key, profile: :xades_b_b, **options)
          ensure_built!
          ::Moxml::Native::XAdES.sign(
            document_native, key, profile: profile,
                                  **native_xades_sign_options(options)
          )
        rescue ::Moxml::Native::SignatureError => e
          raise Moxml::Signature::SignatureKeyError, e.message
        end

        def xades_verify(document_native, key = nil, **options)
          ensure_built!
          ::Moxml::Native::XAdES.verify(
            document_native, key, **native_xades_verify_options(options)
          )
        rescue ::Moxml::Native::SignatureError => e
          raise Moxml::Signature::SignatureKeyError, e.message
        end

        def xades_renew_digests(document_native, **options)
          ensure_built!
          ::Moxml::Native::XAdES.renew_digests(
            document_native, **native_xades_renew_options(options)
          )
        end

        def xades_verify_renewed_digests(document_native, **options)
          ensure_built!
          ::Moxml::Native::XAdES.verify_renewed_digests(
            document_native, **native_xades_renewed_verify_options(options)
          )
        end

        # moxml-rs 0.1.31 CompileOptions hooks: the native XSD file/set
        # and XSLT compile faces accept the OASIS XML Catalog resolver
        # (and XSLT a base URI) directly instead of Ruby-side
        # composition.
        def xsd_compile_options?
          true
        end

        def xslt_compile_options?
          true
        end

        def xslt_result_documents_supported?
          true
        end

        def xslt_extension_functions_supported?
          true
        end

        def xslt_typed_extension_functions_supported?
          true
        end

        def sax_event_family_supported?(_family)
          true
        end

        def native_remove_namespaces(_node)
          nil
        end

        def set_document_base_uri(native_document, uri)
          native_document.base_uri = uri if native_document.respond_to?(:base_uri=)
        end

        def same_node?(one, other)
          return one.same_node?(other) if one.respond_to?(:same_node?)
          return one.equal?(other) if one.is_a?(String) || one.is_a?(Symbol)

          one == other
        end

        def translate_error(error, expression: nil)
          case error
          when ::Moxml::Native::ParseError
            raise Moxml::ParseError.new(error.message)
          when ::Moxml::Native::XPathError
            raise Moxml::XPathError.new(error.message, expression: expression,
                                                       adapter: "Native")
          when ::Moxml::Native::CatalogError
            message = error.message
            raise Moxml::CatalogError.new(
              message,
              reason: native_error_reason(message),
              uri: native_error_location(message),
            )
          when ::Moxml::Native::XIncludeError
            message = error.message
            raise Moxml::XIncludeError.new(
              message,
              reason: native_error_reason(message),
              href: native_error_location(message),
            )
          when ::Moxml::Native::XadesError
            raise Moxml::Signature::XAdES::Error, error.message
          when ::Moxml::Native::SignatureError
            raise Moxml::Signature::SignatureKeyError, error.message
          when ::Moxml::Native::XsltError
            raise Moxml::XsltError, error.message
          when ::Moxml::Native::XsdError
            raise Moxml::XSD::SchemaError.new(error.message,
                                              findings: [error.message])
          when ::Moxml::Native::NotBuiltError
            raise
          else
            raise Moxml::Error, error.message
          end
        end

        # Native catalog/XInclude error messages lead with the engine
        # reason token (`unresolved_dtd: ...`) and end with the offending
        # location in parentheses; recover the structured attributes for
        # the facade error classes.
        def native_error_reason(message)
          match = Moxml::RactorLocal.regexp(/\A([a-z][a-z_]*):/)
            .match(message.to_s)
          match&.[](1)&.to_sym
        end

        def native_error_location(message)
          match = Moxml::RactorLocal.regexp(/\s\(([^()]*)\)\z/)
            .match(message.to_s)
          match&.[](1)
        end

        # ---- parsing ----------------------------------------------------

        def parse(xml, options = {}, context = nil)
          ensure_built!
          ctx = context || Context.new(:native)
          native = ::Moxml::Native.parse(xml.to_s, **native_parse_options(options))
          Wrappers::Document.new(native, ctx)
        rescue ::Moxml::Native::Error => e
          translate_error(e)
        end

        def parse_html(html, options = {}, context = nil)
          ensure_built!
          ctx = context || Context.new(:native)
          source = html.respond_to?(:read) ? html.read : html.to_s
          mode = options[:mode].to_s == "html4" ? "html4" : "whatwg"
          native = ::Moxml::Native.parse_html(
            source,
            mode: mode,
            scripting: options[:scripting] == true,
          )
          Wrappers::Document.new(native, ctx)
        rescue ::Moxml::Native::Error => e
          translate_error(e)
        end

        def parse_html_fragment(html, context_tag = :body, _context = nil,
                                scripting: false)
          ensure_built!
          ::Moxml::Native.parse_html_fragment(
            html.to_s,
            context_tag: context_tag.to_s,
            scripting: scripting == true,
          )
        rescue ::Moxml::Native::Error => e
          translate_error(e)
        end

        def fragment_children(native_fragment)
          native_fragment.children.to_a
        end

        def serialize_fragment(native_fragment)
          native_fragment.to_html
        rescue ::Moxml::Native::Error => e
          translate_error(e)
        end

        def parse_fragment(xml, _context = nil, host: nil, **options) # rubocop:disable Lint/UnusedMethodArgument
          ensure_built!
          ::Moxml::Native.parse_fragment(xml.to_s).nodes.to_a
        rescue ::Moxml::Native::Error => e
          translate_error(e)
        end

        def native_parse_options(options)
          out = {
            allow_doctype: options.fetch(:allow_doctype, true),
            strict: options.fetch(:strict, true),
          }
          out[:recover] = options[:recover] if options.key?(:recover)
          out[:max_depth] = options[:max_depth] if options[:max_depth]
          if options[:max_entity_expansion]
            out[:max_entity_expansion] = options[:max_entity_expansion]
          end
          out[:huge] = options[:huge] if options.key?(:huge)
          out[:entity_mode] = options[:entity_mode] if options[:entity_mode]
          out[:base_uri] = options[:base_uri] if options[:base_uri]
          if options.key?(:allow_external_references)
            out[:allow_external_references] =
              options[:allow_external_references]
          end
          if options[:catalog]
            out[:catalog] = native_resolver_for(options[:catalog])
          end
          if options.key?(:resolve_external)
            out[:resolve_external] = options[:resolve_external] ? true : false
          end
          if options.key?(:xinclude)
            out[:xinclude] = options[:xinclude] ? true : false
          end
          if options.key?(:untrusted_profile)
            out[:untrusted_profile] =
              options[:untrusted_profile] ? true : false
          end
          if options[:entities].is_a?(Hash)
            out[:entities] =
              options[:entities].transform_keys(&:to_s).transform_values(&:to_s)
          end
          out
        end

        # ---- serialization ----------------------------------------------

        def serialize(node, options = {})
          opts = {}
          opts[:no_declaration] = options[:no_declaration] if options.key?(:no_declaration)
          opts[:declaration] = options[:declaration] if options.key?(:declaration)
          opts[:expand_empty] = options[:expand_empty] if options.key?(:expand_empty)
          indent = options[:indent].to_i
          opts[:indent] = indent if indent.positive?
          opts[:indent_text] = options[:indent_text] if options[:indent_text].is_a?(String)
          if node.is_a?(::Moxml::Native::Document)
            include_decl =
              if options.key?(:declaration)
                options[:declaration] == true
              else
                options[:no_declaration] == false
              end
            opts[:xml_declaration] = true if include_decl && !node.has_declaration?
          end
          result = node.to_xml(**opts)
          # Leptris/Nokogiri document serialization terminates with a
          # newline; moxml-rs's writer returns the bare markup.
          if node.is_a?(::Moxml::Native::Document) && !result.empty? &&
              !result.end_with?("\n")
            result = "#{result}\n"
          end
          result
        rescue ::Moxml::Native::Error => e
          translate_error(e)
        end

        def serialize_html(node, options = {})
          ensure_built!
          unless node.is_a?(::Moxml::Native::Document)
            raise Moxml::AdapterError.new(
              "HTML serialization requires a document node on the native adapter",
              adapter: name,
              operation: "serialize_html",
            )
          end
          opts = {}
          indent = options[:indent].to_i
          opts[:indent] = indent if indent.positive?
          node.to_html(**opts)
        rescue ::Moxml::Native::Error => e
          translate_error(e)
        end

        def serialize_xhtml(node, options = {})
          ensure_built!
          unless node.is_a?(::Moxml::Native::Document)
            raise Moxml::AdapterError.new(
              "XHTML serialization requires a document node on the native adapter",
              adapter: name,
              operation: "serialize_xhtml",
            )
          end
          opts = {}
          indent = options[:indent].to_i
          opts[:indent] = indent if indent.positive?
          node.to_xhtml(**opts)
        rescue ::Moxml::Native::Error => e
          translate_error(e)
        end

        def native_inclusive10(native)
          return nil unless native.is_a?(::Moxml::Native::Document) ||
            native.is_a?(::Moxml::Native::Node)

          native.canonicalize(with_comments: false)
        rescue ::Moxml::Native::Error
          nil
        end

        # ---- document creation / native factories ------------------------

        def create_document(_native_doc = nil)
          ensure_built!
          ::Moxml::Native::Document.empty
        end

        def create_fragment
          ensure_built!
          ::Moxml::Native::Document.empty
        end

        def doc_handle(owner_doc)
          if owner_doc.is_a?(::Moxml::Native::Document)
            owner_doc
          else
            ::Moxml::Native::Document.empty
          end
        end

        def create_native_element(name, owner_doc = nil)
          ensure_built!
          doc_handle(owner_doc).create_element(name.to_s)
        end

        def create_native_text(content, owner_doc = nil)
          ensure_built!
          doc_handle(owner_doc).create_text(content.to_s)
        end

        def create_native_cdata(content, owner_doc = nil)
          ensure_built!
          doc_handle(owner_doc).create_cdata(content.to_s)
        end

        def create_native_comment(content, owner_doc = nil)
          ensure_built!
          doc_handle(owner_doc).create_comment(content.to_s)
        end

        def create_native_processing_instruction(target, content)
          ensure_built!
          ::Moxml::Native::Document.empty
            .create_processing_instruction(target.to_s, content.to_s)
        end

        def create_native_entity_reference(name, owner_doc = nil)
          ensure_built!
          doc_handle(owner_doc).create_entity_reference(name.to_s)
        end

        def create_native_doctype(name, external_id, system_id)
          ensure_built!
          ::Moxml::Native::Document.empty
            .create_doctype(name.to_s, external_id, system_id)
        end

        def create_native_declaration(version, encoding, standalone)
          ensure_built!
          ::Moxml::Native::Document.empty
            .create_declaration(version, encoding, standalone)
        end

        def create_native_namespace(element, prefix, uri)
          element.declare_namespace(prefix, uri.to_s)
        end

        def remove_namespace_definition(element, prefix)
          element.remove_namespace(prefix)
          nil
        end

        # Single-crossing construction face: create + attach + attributes.
        def add_element_full(parent, name, attrs)
          return nil unless parent.is_a?(::Moxml::Native::Node)

          parent.add_element(name.to_s, attrs || {})
        rescue ::Moxml::Native::Error => e
          translate_error(e)
        end

        # ---- DOM reads ---------------------------------------------------

        def node_type(node)
          case node
          when ::Moxml::Native::Document then :document
          when ::Moxml::Native::Node then node.node_type
          else :unknown
          end
        end

        def node_name(node)
          node.is_a?(::Moxml::Native::Document) ? "document" : node.name
        end

        def set_node_name(node, name)
          node.name = name.to_s
          node
        end

        def children(node)
          node.children.to_a
        end

        def element_children(node)
          node.children.to_a.select { |child| node_type(child) == :element }
        end

        def replace_children(node, new_children)
          node.replace_children(new_children.to_a)
          node
        end

        def parent(node)
          return nil if node.is_a?(::Moxml::Native::Document)

          node.parent
        end

        def next_sibling(node)
          return nil if node.is_a?(::Moxml::Native::Document)

          node.next_sibling
        end

        def previous_sibling(node)
          return nil if node.is_a?(::Moxml::Native::Document)

          node.previous_sibling
        end

        def document(node)
          case node
          when ::Moxml::Native::Document then node
          when ::Moxml::Native::Node then node.document
          end
        end

        def root(node)
          case node
          when ::Moxml::Native::Document then node.root
          when ::Moxml::Native::Node then node.document.root
          end
        end

        def line_number(node)
          node.respond_to?(:line_number) ? node.line_number : nil
        end

        def attribute_element(attr)
          attr.parent
        end

        def set_attribute(element, name, value)
          element.set_attribute(name.to_s, value.to_s)
        rescue ::Moxml::Native::Error => e
          translate_error(e)
        end

        def get_attribute(element, name)
          name = name.to_s
          if name.include?(":")
            element.attribute_node(name)
          else
            element.attribute_ns(nil, name)
          end
        end

        def get_attribute_value(element, name)
          get_attribute(element, name)&.value
        end

        def bare_attr_value(element, name)
          element.bare_attribute(name.to_s)
        end

        def expanded_attr_value(element, uri, local)
          element.attribute_ns(uri, local.to_s)&.value
        end

        def remove_attribute(element, name)
          element.remove_attribute(name.to_s)
        end

        def attributes(element)
          element.attribute_nodes.to_a
        end

        def attribute_pairs(element)
          element.attribute_pairs.map do |name, value|
            [name.include?(":") ? name.split(":", 2)[1] : name, value]
          end
        end

        def attribute_name(attr)
          return attr.qualified_name if attr.parent.nil?

          attr.name
        end

        def attribute_qualified_name(attr)
          attr.qualified_name
        end

        def add_child(parent, child)
          if parent.is_a?(::Moxml::Native::Document)
            parent.add_child(child)
            return child
          end
          target = adopt_for(parent, child)
          parent.add_child(target)
          target
        rescue ::Moxml::Native::Error => e
          translate_error(e)
        end

        def adopt_for(parent, child)
          parent_doc = parent.respond_to?(:document) ? parent.document : nil
          child_doc = child.respond_to?(:document) ? child.document : nil
          return child if parent_doc.nil? || child_doc.nil?
          return child if parent_doc.same_node?(child_doc)

          parent_doc.import_node(child)
        end

        def add_previous_sibling(node, sibling)
          target = adopt_for(node, sibling)
          node.add_previous_sibling(target)
        rescue ::Moxml::Native::Error => e
          translate_error(e)
        end

        def add_next_sibling(anchor, node)
          target = adopt_for(anchor, node)
          anchor.add_next_sibling(target)
        rescue ::Moxml::Native::Error => e
          translate_error(e)
        end

        def remove(node)
          return node if node.is_a?(::Moxml::Native::Document)

          node.remove
        rescue ::Moxml::Native::Error => e
          translate_error(e)
        end

        def replace(node, new_node)
          target = adopt_for(node, new_node)
          node.replace_with(target)
          target
        rescue ::Moxml::Native::Error => e
          translate_error(e)
        end

        def set_root(document, element)
          document.set_root(element)
          element
        end

        def adopt_root(_document, _element)
          nil
        end

        def text_content(node)
          node.text
        rescue ::Moxml::Native::Error => e
          translate_error(e)
        end

        def inner_text(node)
          if node.respond_to?(:raw_content)
            node.raw_content
          else
            node.text
          end
        rescue ::Moxml::Native::Error => e
          translate_error(e)
        end

        def set_text_content(node, content)
          node.set_content(content.to_s)
        rescue ::Moxml::Native::Error => e
          translate_error(e)
        end

        def cdata_content(node)
          node.text
        end

        def set_cdata_content(node, content)
          node.set_content(content.to_s)
        end

        def comment_content(node)
          node.text
        end

        def set_comment_content(node, content)
          node.set_content(content.to_s)
        end

        def processing_instruction_target(node)
          node.name
        end

        def processing_instruction_content(node)
          node.text
        end

        def set_processing_instruction_content(node, content)
          node.set_content(content.to_s)
        end

        def entity_reference_name(node)
          node.name
        end

        def duplicate_node(node)
          node.duplicate
        end

        def inner_xml(node)
          node.inner_xml
        rescue ::Moxml::Native::Error => e
          translate_error(e)
        end

        # ---- declarations / doctypes ------------------------------------

        def declaration_attribute(declaration, attr_name)
          declaration.declaration_attribute(attr_name.to_s)
        end

        def set_declaration_attribute(declaration, attr_name, value)
          declaration.set_declaration_attribute(attr_name.to_s, value)
          value
        end

        def has_declaration?(native_doc, wrapper)
          if native_doc.is_a?(::Moxml::Native::Document)
            native_doc.has_declaration? || wrapper.has_xml_declaration
          else
            wrapper.has_xml_declaration
          end
        end

        def remove_declaration(native_doc)
          native_doc.remove_declaration if native_doc.is_a?(::Moxml::Native::Document)
          nil
        end

        def doctype_name(node)
          node.doctype_name
        end

        def doctype_external_id(node)
          node.doctype_external_id
        end

        def doctype_system_id(node)
          node.doctype_system_id
        end

        def doctype_internal_subset(node)
          node.doctype_internal_subset
        end

        # ---- namespaces ---------------------------------------------------

        def namespace(element)
          element.namespace_node
        end

        def namespace_prefix(namespace)
          namespace.prefix
        end

        def namespace_uri(namespace)
          namespace.uri
        end

        def namespace_definitions(element)
          element.namespace_declaration_nodes.to_a
        end

        def in_scope_namespaces(element)
          element.in_scope_namespace_nodes.to_a
        end

        def set_namespace(element, namespace)
          return element if namespace.nil?

          prefix = namespace.prefix
          local = element.name.split(":", 2).last
          qualified = prefix && !prefix.to_s.empty? ? "#{prefix}:#{local}" : local
          element.set_name(qualified)
          element
        rescue ::Moxml::Native::Error => e
          translate_error(e)
        end

        def rebind_default_subtree(_element, _namespace); end

        def remove_namespace_native(element, prefix)
          element.remove_namespace(prefix)
        end

        # ---- diagnostics / source positions -------------------------------

        def parse_diagnostics(native_document)
          return [] unless native_document.respond_to?(:parse_diagnostics)

          native_document.parse_diagnostics
        end

        def parse_errors(native_document)
          return [] unless native_document.respond_to?(:parse_errors)

          native_document.parse_errors
        end

        def source_position(node)
          return nil if node.is_a?(::Moxml::Native::Document)
          return nil unless node.respond_to?(:source_position)

          node.source_position
        rescue ::Moxml::Native::Error
          nil
        end

        def byte_offset(node)
          return nil if node.is_a?(::Moxml::Native::Document)
          return nil unless node.respond_to?(:byte_offset)

          node.byte_offset
        rescue ::Moxml::Native::Error
          nil
        end

        def source_span(node)
          return nil if node.is_a?(::Moxml::Native::Document)
          return nil unless node.respond_to?(:source_span)

          node.source_span
        rescue ::Moxml::Native::Error
          nil
        end

        def plan_rows(native, &block)
          return nil unless native.respond_to?(:plan_rows)
          return nil unless block

          native.plan_rows.each(&block)
          true
        rescue ::Moxml::Native::Error
          nil
        end

        # ---- XPath ----------------------------------------------------------

        def xpath(node, expression, namespaces = nil, context: nil) # rubocop:disable Lint/UnusedMethodArgument
          result = node.xpath(expression.to_s, namespaces)
          result.is_a?(::Moxml::Native::NodeSet) ? result.to_a : result
        rescue ::Moxml::Native::Error => e
          translate_error(e, expression: expression.to_s)
        end

        def at_xpath(node, expression, namespaces = nil, context: nil) # rubocop:disable Lint/UnusedMethodArgument
          node.at_xpath(expression.to_s, namespaces)
        rescue ::Moxml::Native::Error => e
          translate_error(e, expression: expression.to_s)
        end

        def native_xpath(expression, namespaces = nil, variables: nil,
                         functions: nil)
          ensure_built!
          ::Moxml::Native.parse("<moxml/>").xpath(
            expression, namespaces, variables: variables, functions: functions
          )
        end

        # ---- SAX / iterparse ------------------------------------------------

        def sax_parse(xml, handler)
          ensure_built!
          events = ::Moxml::Native::SAX.events(xml.to_s)
          handler.on_start_document
          events.each do |event|
            case event[:type]
            when "start_element"
              handler.on_start_element(
                event[:name], event[:attributes] || {}, event[:namespaces] || {}
              )
            when "end_element"
              handler.on_end_element(event[:name])
            when "characters"
              handler.on_characters(event[:text].to_s)
            when "cdata"
              handler.on_cdata(event[:text].to_s)
            when "comment"
              handler.on_comment(event[:text].to_s)
            when "processing_instruction"
              handler.on_processing_instruction(event[:target].to_s,
                                                event[:data].to_s)
            end
          end
          handler.on_end_document
        rescue ::Moxml::Native::ParseError => e
          handler.on_error(Moxml::ParseError.new(e.message))
        rescue ::Moxml::Native::Error => e
          translate_error(e)
        end

        def sax_parse_io(io, handler)
          sax_parse(io.respond_to?(:read) ? io.read : io.to_s, handler)
        end

        def iterparse(xml, mode = :top_level, context = nil, &block)
          ensure_built!
          raise ArgumentError, "iterparse requires a block" unless block

          ctx = context || Context.new(:native)
          ::Moxml::Native::Reader.iterparse_each(xml.to_s, mode: mode.to_sym) do |node|
            yield(::Moxml::Node.wrap(node, ctx))
          end
        rescue ::Moxml::Native::Error => e
          translate_error(e)
        end

        def iterparse_file(path, mode = :top_level, context = nil, &block)
          ensure_built!
          raise ArgumentError, "iterparse_file requires a block" unless block

          ctx = context || Context.new(:native)
          ::Moxml::Native::Reader.iterparse_file_each(
            path.to_s, mode: mode.to_sym
          ) do |node|
            yield(::Moxml::Node.wrap(node, ctx))
          end
        rescue ::Moxml::Native::Error => e
          translate_error(e)
        end

        # The streaming record table behind Moxml::Reader (#582 gap 4):
        # one row per element start / text node in pre-order, with parent
        # indices for depth and synthesized end markers.
        def reader_records(source)
          ensure_built!
          xml = if source.respond_to?(:read)
                  source.read
                else
                  source.to_s
                end
          ::Moxml::Native::Reader.records(xml)
        rescue ::Moxml::Native::Error => e
          translate_error(e)
        end

        # ---- XSD --------------------------------------------------------------

        def xsd_compile(schema_source)
          ensure_built!
          ::Moxml::Native::Xsd.compile(schema_source.to_s)
        rescue ::Moxml::Native::XsdError => e
          raise Moxml::XSD::SchemaError.new(e.message, findings: [e.message])
        end

        # Bridges a Moxml::Catalog::Resolver (or accepted catalog option)
        # to the native engine resolver used by the 0.1.31 CompileOptions
        # catalog hooks. Preloaded Moxml::Catalog::Document catalogs have
        # no native builder face yet and fall back to Ruby composition in
        # Context.
        def native_resolver_for(catalog)
          return nil if catalog.nil?
          return catalog if catalog.is_a?(::Moxml::Native::Resolver)

          resolver = ::Moxml::Catalog.resolve(catalog)
          catalogs = []
          resolver.catalog_locations.each do |location|
            if location.is_a?(::Moxml::Catalog::Document)
              raise ArgumentError,
                    "preloaded catalog documents are not supported by the " \
                    "native compile resolver; use a catalog file or URI"
            end
            catalogs << location.to_s
          end
          options = {
            catalogs: catalogs,
            prefer: resolver.prefer,
            no_network: resolver.no_network?,
            allow_local_files: resolver.allow_local_files?,
          }
          options[:policy] = :untrusted if resolver.disabled?
          ::Moxml::Native::Resolver.new(**options)
        end

        # Engine catalog graph preparation (moxml-rs 0.1.31
        # `Catalog::Composition`): resolves xs:include/import/etc through
        # the catalog and writes the rewritten graph to a private temp
        # directory. Context feeds the rewritten root to SchemaCheck and
        # compiles it through the engine; the returned PreparedXsd keeps
        # the temp graph alive until the caller drops it.
        def xsd_prepare_catalog(inputs, catalog:)
          ensure_built!
          composition = ::Moxml::Native::Catalog::Composition.new(
            native_resolver_for(catalog),
          )
          composition.prepare_xsd(Array(inputs).map(&:to_s))
        rescue ::Moxml::Native::CatalogError => e
          raise Moxml::CatalogError, e.message
        end

        def xsd_compile_file(path, catalog: nil)
          ensure_built!
          if catalog
            ::Moxml::Native::Xsd.compile_file(
              path.to_s, catalog: native_resolver_for(catalog)
            )
          else
            ::Moxml::Native::Xsd.compile_file(path.to_s)
          end
        rescue ::Moxml::Native::CatalogError => e
          translate_error(e)
        rescue ::Moxml::Native::XsdError => e
          raise Moxml::XSD::SchemaError.new(e.message, findings: [e.message])
        end

        def xsd_compile_set(paths, catalog: nil)
          ensure_built!
          if catalog
            ::Moxml::Native::Xsd.compile_set(
              paths.map(&:to_s), catalog: native_resolver_for(catalog)
            )
          else
            ::Moxml::Native::Xsd.compile_set(paths.map(&:to_s))
          end
        rescue ::Moxml::Native::CatalogError => e
          translate_error(e)
        rescue ::Moxml::Native::XsdError => e
          raise Moxml::XSD::SchemaError.new(e.message, findings: [e.message])
        end

        def xsd_handle_match?(handle)
          handle.is_a?(::Moxml::Native::XsdSchema)
        end

        def xsd_declarations(handle)
          handle.declarations
        end

        def xsd_compile_error(_xsd_handle)
          nil
        end

        def xsd_release(handle)
          handle.release
        end

        def xsd_version(handle)
          handle.version
        end

        def xsd_simple_valid?(handle, type_name, lexical)
          handle.simple_valid?(type_name.to_s, lexical.to_s)
        end

        # Content-model-only check (moxml-rs 0.1.31 `Schema::content_valid`):
        # the engine reads child local names and effective namespaces; the
        # facade passes Moxml node wrappers, so bridge them to
        # [local_name, namespace_uri] pairs. Unknown top-level element
        # declarations raise ArgumentError like the leptris binding.
        def xsd_content_valid?(handle, element_name, children)
          ensure_built!
          pairs = children.to_a.map do |child|
            [child.name.to_s, child.namespace_uri]
          end
          result = handle.content_valid(element_name.to_s, pairs)
          if result.nil?
            raise ArgumentError,
                  "#{element_name.inspect} is not a top-level element declaration"
          end
          result
        rescue ::Moxml::Native::XsdError => e
          raise Moxml::XSD::SchemaError.new(e.message, findings: [e.message])
        end

        def xsd_validate(handle, native_document)
          handle.validate(native_document).map do |row|
            Moxml::XSD::ValidationError.new(
              message: row[:message],
              line: row[:line],
              column: row[:column],
              path: row[:path],
            )
          end
        rescue ::Moxml::Native::XsdError => e
          raise Moxml::XSD::SchemaError.new(e.message, findings: [e.message])
        end

        # ---- RELAX NG -----------------------------------------------------------

        def relaxng_compile(schema_source)
          ensure_built!
          ::Moxml::Native::RelaxNg.compile(schema_source.to_s)
        rescue ::Moxml::Native::RelaxNgError => e
          raise Moxml::Error, e.message
        end

        def relaxng_compile_file(path)
          ensure_built!
          ::Moxml::Native::RelaxNg.compile_file(path.to_s)
        rescue ::Moxml::Native::RelaxNgError => e
          raise Moxml::Error, e.message
        end

        def relaxng_valid?(handle, native_document)
          handle.valid?(native_document)
        end

        def relaxng_validate_errors(handle, native_document)
          handle.validate_errors(native_document).map do |row|
            { line: row[:line], column: row[:column], message: row[:message] }
          end
        rescue ::Moxml::Native::RelaxNgError => e
          raise Moxml::Error, e.message
        end

        # ---- XSLT -----------------------------------------------------------------

        def xslt_compile(sheet_source, base_uri: nil, catalog: nil)
          ensure_built!
          if base_uri || catalog
            options = {}
            options[:base_uri] = base_uri if base_uri
            options[:catalog] = native_resolver_for(catalog) if catalog
            ::Moxml::Native::Stylesheet.compile_with_options(
              sheet_source.to_s, **options
            )
          else
            ::Moxml::Native::Stylesheet.compile(sheet_source.to_s)
          end
        rescue ::Moxml::Native::CatalogError => e
          translate_error(e)
        rescue ::Moxml::Native::XsltError => e
          raise Moxml::XsltError, "stylesheet compile failed: #{e.message}"
        end

        def xslt_apply_string(sheet, document_native, params, documents: nil,
                              functions: nil, typed_functions: nil)
          options = { params: xslt_params(params) }
          options[:documents] = documents if documents
          native_functions = native_xslt_functions(functions)
          options[:functions] = native_functions if native_functions
          native_typed = native_xslt_typed_functions(typed_functions)
          options[:typed_functions] = native_typed if native_typed
          sheet.apply_to_string(document_native, **options)
        rescue ::Moxml::Native::XsltError => e
          raise Moxml::XsltError, "transform failed: #{e.message}"
        end

        def xslt_apply_document(sheet, document_native, params, functions: nil,
                                typed_functions: nil)
          options = { params: xslt_params(params) }
          native_functions = native_xslt_functions(functions)
          options[:functions] = native_functions if native_functions
          native_typed = native_xslt_typed_functions(typed_functions)
          options[:typed_functions] = native_typed if native_typed
          sheet.apply_to(document_native, **options)
        rescue ::Moxml::Native::XsltError => e
          raise Moxml::XsltError, "transform failed: #{e.message}"
        end

        # Converts facade extension functions (array-argument callbacks
        # with String returns) into the native transform-scoped
        # registration shape (flat-argument callables + arity).
        def native_xslt_functions(functions)
          return nil if functions.nil? || functions.empty?

          functions.each_with_object({}) do |(name, fn), out|
            callable =
              if fn.is_a?(Moxml::XSLT::ExtensionFunction) ||
                  fn.respond_to?(:invoke)
                ->(*args) { fn.invoke(args) }
              else
                fn
              end
            spec = { "callable" => callable }
            if fn.respond_to?(:arity) && !fn.arity.nil?
              spec["arity"] = fn.arity
            end
            out[name.to_s] = spec
          end
        end

        # Converts facade TypedExtensionFunction declarations into the
        # native binding's spec Hashes (namespace_uri/local_name/callback/
        # arity/init).
        def native_xslt_typed_functions(functions)
          return nil if functions.nil? || functions.empty?

          functions.values.map do |fn|
            fn.is_a?(Moxml::XSLT::TypedExtensionFunction) ? fn.to_h : fn
          end
        end

        # ---- schema-aware and streaming XSLT ---------------------------

        def xslt_capabilities
          ensure_built!
          ::Moxml::Native.xslt_capabilities
        end

        def xslt_schema_aware_supported?
          true
        end

        def xslt_schema_aware?(sheet)
          sheet.is_schema_aware?
        end

        def xslt_streaming_supported?
          true
        end

        def xslt_compile_schema_aware(schema_source, stylesheet_source,
                                      base_uri: nil, xsd11: false, resolver: nil,
                                      catalog: nil)
          ensure_built!
          if base_uri || xsd11 || resolver || catalog
            options = {}
            options[:base_uri] = base_uri if base_uri
            options[:xsd11] = true if xsd11
            options[:resolver] = resolver if resolver
            options[:catalog] = native_resolver_for(catalog) if catalog
            ::Moxml::Native::SchemaAwareStylesheet.compile_with_options(
              stylesheet_source.to_s, **options
            )
          else
            ::Moxml::Native::SchemaAwareStylesheet.compile(
              schema_source.to_s, stylesheet_source.to_s
            )
          end
        rescue ::Moxml::Native::CatalogError => e
          translate_error(e)
        rescue ::Moxml::Native::XsltError => e
          raise Moxml::XsltError, "schema-aware compile failed: #{e.message}"
        end

        def xslt_validate_source(sheet, document_native, mode)
          sheet.validate_source(document_native, mode: mode)
        rescue ::Moxml::Native::XsltError => e
          raise Moxml::XsltError, e.message
        end

        def xslt_apply_stream(sheet, source, require_streamable: false,
                              output_chunk: nil, capture_limit: nil)
          options = {}
          options[:require_streamable] = true if require_streamable
          options[:output_chunk] = output_chunk if output_chunk
          options[:capture_limit] = capture_limit if capture_limit
          if source.is_a?(String)
            sheet.apply_stream(source, **options)
          else
            sheet.apply_to_writer(source, **options)
          end
        rescue ::Moxml::Native::XsltError => e
          raise Moxml::XsltError, "streaming transform failed: #{e.message}"
        end

        # The facade hands XSLT params as the flat quoted list
        # (XSLT.quote_params); the native Stylesheet takes name => value
        # pairs with raw values.
        # ---- native XAdES option shaping ------------------------------

        def native_xades_sign_options(options)
          out = {}
          %i[certificate chain key_info validation_certificates
             timestamp_provider archive_timestamp_provider].each do |key|
            value = options[key]
            next if value.nil?

            out[key] =
              if key == :key_info
                native_xades_key_info(value)
              else
                value
              end
          end
          %i[signature_id signed_properties_id qualifying_properties_id
             unsigned_properties_id certificate_uri certificate_digest_method
             canonicalization_method digest_method signature_method
             reference_uri].each do |key|
            out[key] = options[key] unless options[key].nil?
          end
          unless options[:signing_time].nil?
            out[:signing_time] = native_xades_signing_time(options[:signing_time])
          end
          signature_context = options[:signature_context]
          if signature_context.nil?
            params = options[:signature_method_parameters]
            if params.is_a?(Hash)
              signature_context = params[:signature_context] ||
                params["signature_context"]
            end
          end
          out[:signature_context] = signature_context unless signature_context.nil?
          if options.key?(:transforms) && !options[:transforms].nil?
            out[:transforms] = Array(options[:transforms]).map do |transform|
              transform.respond_to?(:algorithm) ? transform.algorithm : transform.to_s
            end
          end
          if options.key?(:crls) && !options[:crls].nil?
            out[:crls] = Array(options[:crls]).map { |crl| native_xades_crl_der(crl) }
          end
          if options.key?(:ocsp_responses) && !options[:ocsp_responses].nil?
            out[:ocsp_responses] = Array(options[:ocsp_responses]).map do |response|
              native_xades_ocsp_der(response)
            end
          end
          out
        end

        def native_xades_verify_options(options)
          out = {}
          %i[profile tsa_certificates certificates signature_id].each do |key|
            out[key] = options[key] unless options[key].nil?
          end
          out
        end

        def native_xades_renew_options(options)
          out = {}
          %i[digest_method canonicalization_method id signature_id resolver].each do |key|
            out[key] = options[key] unless options[key].nil?
          end
          out
        end

        def native_xades_renewed_verify_options(options)
          out = {}
          %i[signature_id resolver].each do |key|
            out[key] = options[key] unless options[key].nil?
          end
          out
        end

        def native_xades_signing_time(value)
          if value.is_a?(String)
            value
          elsif value.respond_to?(:utc) && value.respond_to?(:strftime)
            value.utc.strftime("%Y-%m-%dT%H:%M:%SZ")
          else
            value.to_s
          end
        end

        def native_xades_crl_der(value)
          return value.to_der if !value.is_a?(String) && value.respond_to?(:to_der)
          return value.to_s.b unless defined?(::OpenSSL::X509::CRL)

          ::OpenSSL::X509::CRL.new(value.to_s).to_der
        end

        def native_xades_ocsp_der(value)
          return value.to_der if !value.is_a?(String) && value.respond_to?(:to_der)
          return value.to_s.b unless defined?(::OpenSSL::OCSP::Response)

          ::OpenSSL::OCSP::Response.new(value.to_s).to_der
        end

        def native_xades_key_info(key_info)
          return key_info unless key_info.is_a?(::Moxml::Signature::Model::KeyInfo)

          out = {}
          out[:id] = key_info.id unless key_info.id.nil?
          out[:key_name] = key_info.key_name unless key_info.key_name.nil?
          if (x509 = key_info.x509_data)
            data = {}
            %i[certificates crls subject_name subject_key_id].each do |field|
              value = x509.public_send(field)
              data[field] = value unless value.nil? || (value.respond_to?(:empty?) && value.empty?)
            end
            if x509.issuer_serial
              data[:issuer_serial] = {
                issuer_name: x509.issuer_serial.issuer_name,
                serial_number: x509.issuer_serial.serial_number,
              }
            end
            if x509.digests && !x509.digests.empty?
              data[:digests] = x509.digests.map do |digest|
                { algorithm: digest.algorithm, digest: digest.digest }
              end
            end
            data[:certificates] = data[:certificates].map(&:to_s) if data[:certificates]
            data[:crls] = data[:crls].map(&:to_s) if data[:crls]
            out[:x509_data] = data
          end
          if (key_value = key_info.key_value)
            kv = {}
            if (rsa = key_value.rsa_key_value)
              kv[:rsa_key_value] = { modulus: rsa.modulus, exponent: rsa.exponent }
            end
            if (dsa = key_value.dsa_key_value)
              kv[:dsa_key_value] = {
                p: dsa.p, q: dsa.q, g: dsa.g, y: dsa.y,
                j: dsa.j, seed: dsa.seed, pgen_counter: dsa.pgen_counter
              }.compact
            end
            if (ec = key_value.ec_key_value)
              kv[:ec_key_value] = {
                named_curve_uri: ec.named_curve_uri,
                public_key: ec.public_key,
              }.compact
            end
            out[:key_value] = kv unless kv.empty?
          end
          out
        end

        def xslt_params(params)
          return {} if params.nil? || params.empty?

          if params.is_a?(Hash)
            return params.transform_keys(&:to_s).transform_values(&:to_s)
          end

          params.each_slice(2).to_h do |name, value|
            [name.to_s, unquote_xslt_param(value.to_s)]
          end
        end

        def unquote_xslt_param(value)
          return value unless value.length >= 2 &&
            value.start_with?("'") && value.end_with?("'")

          value[1..-2].gsub("'\\''", "'")
        end
      end
    end
  end
end
