# frozen_string_literal: true

require "digest/sha2"

module Moxml
  module Streaming
    # SAX handler that renders Inclusive C14N 1.0 output incrementally.
    #
    # The canonical form matches {Moxml::C14n.canonicalize} for a whole
    # document: namespace declarations are rendered where the in-scope
    # binding changes from the parent element (default first, prefixes
    # sorted), attributes sort by (namespace URI, local name), empty
    # elements expand to start/end pairs, text/attribute values escape
    # per C14N §2.4, comments are omitted unless +with_comments+,
    # processing instructions are preserved, and document-level
    # comments/PIs are separated by single newlines (with no trailing
    # newline).
    #
    # Memory is bounded by the open-element namespace scope stack and
    # a fixed output staging buffer (+buffer_size+, default 16 KiB);
    # the document and canonical output are never accumulated (unless
    # the caller asks for the String form by omitting +sink+/+digest+).
    class C14nWriter < Moxml::SAX::Handler
      XML_URI = "http://www.w3.org/XML/1998/namespace"
      DEFAULT_BUFFER_SIZE = 16_384

      # Canonical bytes produced so far.
      attr_reader :bytes_written

      # @param sink [#write, #<<, nil] streaming canonical destination
      # @param with_comments [Boolean] include comment nodes
      # @param digest [Boolean] feed canonical bytes to SHA-256
      # @param buffer_size [Integer] output staging buffer threshold
      def initialize(sink: nil, with_comments: false, digest: false,
                     buffer_size: DEFAULT_BUFFER_SIZE)
        super()
        @sink = validate_sink(sink)
        @with_comments = with_comments
        @digest = digest ? Digest::SHA256.new : nil
        @output = sink.nil? && !digest ? +"" : nil
        @buffer_size = [buffer_size.to_i, 1].max
        @buffer = +""
        @bytes_written = 0
        @last_byte = nil
        @pending_newline = false
        @depth = 0
        @scope_stack = [{ "xml" => XML_URI }.freeze]
        @encoder = Moxml::C14n::CharacterEncoder.new
        @finished = false
      end

      # The accumulated canonical String when neither +sink+ nor
      # +digest+ was requested; +nil+ otherwise.
      attr_reader :output

      # The lowercase hex SHA-256 digest when +digest: true+.
      def hexdigest
        raise ArgumentError, "hexdigest requires digest: true" unless @digest

        @digest.hexdigest
      end

      # Flushes the staging buffer and discards any deferred document
      # separator newline. Idempotent.
      def finish
        return self if @finished

        @finished = true
        @pending_newline = false
        flush_buffer
        self
      end

      def on_start_document
        nil
      end

      def on_end_document
        finish
      end

      def on_start_element(name, attributes = {}, namespaces = {})
        flush_pending_newline if @depth.zero?
        parent = @scope_stack.last
        declared = {}
        (namespaces || {}).each do |prefix, uri|
          declared[normalize_prefix(prefix)] = uri.to_s
        end
        scope = parent.merge(declared)

        write("<")
        write(name.to_s)
        render_namespaces(parent, scope)
        render_attributes(scope, attributes)
        write(">")

        @scope_stack.push(scope)
        @depth += 1
      end

      def on_end_element(name)
        @depth -= 1
        write("</")
        write(name.to_s)
        write(">")
        @scope_stack.pop if @scope_stack.length > 1
      end

      def on_characters(text)
        return if @depth.zero? || text.nil? || text.empty?

        write(@encoder.encode_text(text))
      end

      def on_cdata(text)
        on_characters(text)
      end

      def on_comment(text)
        return unless @with_comments

        document_level = @depth.zero?
        before_document_node if document_level
        write("<!--")
        write(text.to_s)
        write("-->")
        finish_document_node if document_level
      end

      def on_processing_instruction(target, data)
        target_s = target.to_s
        return if target_s.casecmp("xml").zero?

        document_level = @depth.zero?
        before_document_node if document_level
        write("<?")
        write(target_s)
        data_s = data.to_s
        unless data_s.empty?
          write(" ")
          write(data_s)
        end
        write("?>")
        finish_document_node if document_level
      end

      private

      def validate_sink(sink)
        return nil if sink.nil?
        return sink if sink.respond_to?(:write) || sink.respond_to?(:<<)

        raise ArgumentError, "sink must respond to #write or #<<"
      end

      def normalize_prefix(prefix)
        prefix.nil? ? "" : prefix.to_s
      end

      def render_namespaces(parent, scope)
        scope.keys.sort_by(&:to_s).each do |prefix|
          uri = scope[prefix]
          next if prefix == "xml" && uri == XML_URI
          next if parent.key?(prefix) && parent[prefix] == uri
          # C14N 1.0 omits an empty default namespace declaration when
          # no non-empty default namespace is in scope: xmlns="" is
          # only the undeclaration of an inherited non-empty default.
          next if prefix.empty? && uri.empty? &&
            (parent[""].nil? || parent[""].empty?)

          write(" xmlns")
          write(":#{prefix}") unless prefix.empty?
          write('="')
          write(@encoder.encode_attribute(uri))
          write('"')
        end
      end

      def render_attributes(scope, attributes)
        entries = (attributes || {}).map do |qname, value|
          qname_s = qname.to_s
          prefix, local = split_qname(qname_s)
          namespace_uri = if prefix.nil?
                            nil
                          elsif prefix == "xml"
                            XML_URI
                          else
                            scope[prefix]
                          end
          [namespace_uri.to_s, local, qname_s, value.to_s]
        end
        entries.sort_by! { |uri, local, _qname, _value| [uri, local] }
        entries.each do |_uri, _local, qname_s, value|
          write(" ")
          write(qname_s)
          write('="')
          write(@encoder.encode_attribute(value))
          write('"')
        end
      end

      def split_qname(qname)
        idx = qname.index(":")
        idx ? [qname[0...idx], qname[(idx + 1)..]] : [nil, qname]
      end

      def before_document_node
        flush_pending_newline
        write("\n") if @bytes_written.positive? && @last_byte != 10
      end

      def finish_document_node
        @pending_newline = true
      end

      def flush_pending_newline
        return unless @pending_newline

        @pending_newline = false
        write("\n")
      end

      def write(str)
        return if str.nil? || str.empty?

        @buffer << str
        @bytes_written += str.bytesize
        @last_byte = str.getbyte(-1)
        flush_buffer if @buffer.bytesize >= @buffer_size
      end

      def flush_buffer
        return if @buffer.empty?

        chunk = @buffer
        @buffer = +""
        @digest&.update(chunk)
        if @sink
          if @sink.respond_to?(:write)
            @sink.write(chunk)
          else
            @sink << chunk
          end
        end
        @output&.<<(chunk)
      end
    end
  end
end
