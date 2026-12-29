# frozen_string_literal: true

module Moxml
  module Compat
    module Nokogiri
      module XML
        # Document wrapper. Owns the wrapper identity cache so repeated
        # traversals return the same wrapper object for the same Moxml
        # node; holds the parse diagnostics exposed through #errors.
        class Document < Node
          attr_reader :errors

          class << self
            def parse(source, url = nil, encoding = nil, options = nil,
                      **kwargs, &block)
              Moxml::Compat::Nokogiri.XML(source, url, encoding, options,
                                          **kwargs, &block)
            end
          end

          # Document.new (no argument) is Nokogiri's empty document.
          def initialize(moxml_doc = nil, errors: [])
            @wrappers = {}.compare_by_identity
            moxml_doc ||= empty_moxml_document
            unless Moxml::Document === moxml_doc
              raise ArgumentError,
                    "Document.new expects a Moxml::Document " \
                    "(got #{moxml_doc.class})"
            end

            super(moxml_doc, self)
            @errors = Array(errors)
          end

          def document
            self
          end

          def parent
            nil
          end

          def root
            moxml_root = @moxml.root
            moxml_root && wrap(moxml_root)
          end

          def root=(node)
            @moxml.root = node.is_a?(Node) ? node.to_moxml : node
            node
          end

          def html?
            false
          end

          def base_uri
            @moxml.base_uri
          end

          def url
            @moxml.url
          end

          def to_html(options = {})
            @moxml.to_html(options)
          end

          def to_xhtml(options = {})
            @moxml.to_xhtml(options)
          end

          def create_element(name, content = nil)
            element = @moxml.create_element(name.to_s)
            element.content = content.to_s unless content.nil?
            wrap(element)
          end

          def create_text_node(text)
            wrap(@moxml.create_text(text.to_s))
          end
          alias create_text create_text_node

          def create_comment(comment)
            wrap(@moxml.create_comment(comment.to_s))
          end

          def create_cdata(content)
            wrap(@moxml.create_cdata(content.to_s))
          end

          def create_processing_instruction(target, content = nil)
            wrap(@moxml.create_processing_instruction(target.to_s,
                                                      content.to_s))
          end

          # The wrapper for an Moxml node, cached by native identity.
          # Compat wrappers pass through unchanged. Internal to the shim.
          def wrap(moxml_node)
            return nil if moxml_node.nil?
            return moxml_node if moxml_node.is_a?(Node)
            return self if moxml_node.node_type == :document

            native = moxml_node.native
            @wrappers[native] ||= build_wrapper(moxml_node)
          end

          private

          def empty_moxml_document
            Moxml::Compat::Nokogiri::Parser
              .create_context(strict: false)
              .create_document
          end

          def build_wrapper(moxml_node)
            klass =
              case moxml_node.node_type
              when :element then Element
              when :text then Text
              when :cdata then CData
              when :comment then Comment
              when :processing_instruction then ProcessingInstruction
              when :attribute then Attribute
              else Node
              end
            klass.new(moxml_node, self)
          end
        end
      end
    end
  end
end
