# frozen_string_literal: true

require "pathname"
require "uri"

module Moxml
  module Catalog
    # URI, file-path and identifier helpers shared by the XML Catalog
    # resolver, the external-reference preprocessor and XInclude.
    #
    # Normalization follows OASIS XML Catalogs 1.1 §6.2-§6.4:
    # public identifiers collapse whitespace and unwrap RFC 3151
    # `urn:publicid:` URNs; system identifiers and URI references
    # percent-escape the disallowed US-ASCII and non-ASCII characters.
    module URIUtils
      SCHEME_RE = /\A[A-Za-z][A-Za-z0-9+.-]*:/
      DRIVE_PATH_RE = /\A[A-Za-z]:[\\\/]/
      NETWORK_SCHEMES = %w[http https].freeze
      DISALLOWED_ASCII_BYTES = [
        0x22, 0x3C, 0x3E, 0x5C, 0x5E, 0x60, 0x7B, 0x7C, 0x7D
      ].freeze
      DISALLOWED_URI_RE = /[\x00-\x20"<>\\^`{|}\x7F]/n
      PATH_SAFE_RE = %r{\A[A-Za-z0-9\-._~/:@!$&'()*+,;=]\z}
      PUBLICID_PREFIX = "urn:publicid:"
      XML_WHITESPACE_RE = /[ \t\r\n]+/
      private_constant :DISALLOWED_ASCII_BYTES, :DISALLOWED_URI_RE,
                       :PATH_SAFE_RE, :PUBLICID_PREFIX, :XML_WHITESPACE_RE

      module_function

      # True when +value+ starts with a URI scheme (including "file:").
      # A Windows drive-letter path ("D:/..." / "D:\...") is a
      # filesystem path, not a URI scheme.
      def has_scheme?(value)
        str = value.to_s
        return false if drive_path?(str)

        Moxml::RactorLocal.regexp(SCHEME_RE).match?(str)
      end

      def drive_path?(value)
        Moxml::RactorLocal.regexp(DRIVE_PATH_RE).match?(value.to_s)
      end

      def file_uri?(value)
        value.to_s.match?(Moxml::RactorLocal.regexp(/\Afile:/i))
      end

      def network_uri?(value)
        str = value.to_s
        return false if drive_path?(str)

        match = Moxml::RactorLocal.regexp(SCHEME_RE).match(str)
        !match.nil? &&
          NETWORK_SCHEMES.include?(match[0].chomp(":").downcase)
      end

      def absolute_reference?(value)
        has_scheme?(value) || value.to_s.start_with?("//")
      end

      # OASIS XML Catalogs 1.1 §6.3: percent-escape the disallowed
      # characters of a system identifier / URI reference. Existing
      # % escapes, '#', '%', '[' and ']' are left alone.
      def normalize_uri(value)
        return nil if value.nil?

        str = value.to_s
        return str if str.ascii_only? &&
          !str.match?(Moxml::RactorLocal.regexp(DISALLOWED_URI_RE))

        out = +""
        str.each_byte do |byte|
          out << if disallowed_uri_byte?(byte)
                   format("%%%02X", byte)
                 else
                   byte.chr
                 end
        end
        out
      end

      def disallowed_uri_byte?(byte)
        byte >= 0x80 || byte <= 0x20 || byte == 0x7F ||
          DISALLOWED_ASCII_BYTES.include?(byte)
      end

      # OASIS XML Catalogs 1.1 §6.2: collapse whitespace runs to one
      # space and trim.
      def normalize_public_id(value)
        return nil if value.nil?

        value.to_s
          .gsub(Moxml::RactorLocal.regexp(XML_WHITESPACE_RE), " ")
          .strip
      end

      def publicid_urn?(value)
        value.to_s.match?(Moxml::RactorLocal.regexp(/\Aurn:publicid:/i))
      end

      # OASIS XML Catalogs 1.1 §6.4 / RFC 3151: decode the
      # `urn:publicid:` form back to the ISO 8879 public identifier.
      def unwrap_publicid_urn(value)
        str = value.to_s
        return str unless publicid_urn?(str)

        body = str.sub(Moxml::RactorLocal.regexp(/\Aurn:publicid:/i), "")
        out = +""
        index = 0
        length = body.length
        while index < length
          char = body[index]
          case char
          when "+"
            out << " "
          when ":"
            out << "//"
          when ";"
            out << "::"
          when "%"
            hex = body[index + 1, 2]
            if hex&.match?(Moxml::RactorLocal.regexp(/\A[0-9A-Fa-f]{2}\z/))
              out << hex.to_i(16).chr(Encoding::UTF_8)
              index += 2
            else
              out << char
            end
          else
            out << char
          end
          index += 1
        end
        normalize_public_id(out)
      rescue RangeError
        normalize_public_id(out)
      end

      # Resolves +reference+ against +base+ (RFC 3986/2398). A base
      # without a scheme is treated as a filesystem path (a directory
      # if it ends with a slash or exists as one). Returns the
      # reference unchanged when no base is available.
      def resolve(reference, base = nil)
        return nil if reference.nil?

        ref = reference.to_s
        return ref if ref.empty? || absolute_reference?(ref)
        return ref if base.nil? || base.to_s.empty?

        base_uri = normalize_base_uri(base)
        begin
          ::URI.join(base_uri, normalize_uri(ref)).to_s
        rescue ::URI::Error, ArgumentError
          resolve_fallback(ref, base_uri)
        end
      end

      def normalize_base_uri(base)
        str = base.to_s
        return str if has_scheme?(str)

        trailing = str.end_with?("/") ||
          (!File::ALT_SEPARATOR.nil? && str.end_with?(File::ALT_SEPARATOR))
        abs = File.expand_path(str)
        uri = path_to_file_uri(abs)
        if (trailing || File.directory?(abs)) && !uri.end_with?("/")
          "#{uri}/"
        else
          uri
        end
      end

      def resolve_fallback(ref, base_uri)
        if file_uri?(base_uri)
          base_path = file_uri_to_path(base_uri)
          base_dir = base_path.end_with?("/") ? base_path : File.dirname(base_path)
          path_to_file_uri(File.expand_path(ref, base_dir))
        else
          ref
        end
      end

      # Absolute file:// URI for a local filesystem path.
      def path_to_file_uri(path)
        str = path.to_s
        str = str.tr("\\", "/") if File::ALT_SEPARATOR
        abs = File.expand_path(str)
        abs = abs.tr("\\", "/") if File::ALT_SEPARATOR
        escaped = escape_path(abs)
        if abs.start_with?("//")
          "file:#{escaped}"
        elsif abs.start_with?("/")
          "file://#{escaped}"
        else
          "file:///#{escaped}"
        end
      end

      # Percent-encodes a raw filesystem path (leaves '/' separators).
      def escape_path(path)
        path.to_s.each_byte.map do |byte|
          char = byte.chr
          if byte < 0x80 && Moxml::RactorLocal.regexp(PATH_SAFE_RE).match?(char)
            char
          else
            format("%%%02X", byte)
          end
        end.join
      end

      # Local filesystem path for a file: URI (nil for other schemes).
      def file_uri_to_path(uri)
        return nil unless file_uri?(uri)

        rest = uri.to_s.sub(Moxml::RactorLocal.regexp(/\Afile:/i), "")
        rest = rest.split("#", 2).first.to_s
        rest = rest.split("?", 2).first.to_s
        if rest.start_with?("//")
          authority, path = rest[2..].split("/", 2)
          path = "/#{path}" unless path.nil? || path.start_with?("/")
          path = path.to_s
          if authority && !authority.empty? && authority != "localhost" &&
              !authority.match?(Moxml::RactorLocal.regexp(/\A[A-Za-z]:\z/))
            decoded = decode_percent(path)
            return "//#{authority}#{decoded}"
          end

          decoded = decode_percent(path)
        else
          decoded = decode_percent(rest)
        end
        if File::ALT_SEPARATOR
          decoded = decoded.sub(Moxml::RactorLocal.regexp(/\A\/([A-Za-z]:)/), '\1')
        end
        decoded
      end

      def decode_percent(str)
        out = str.to_s.b.gsub(Moxml::RactorLocal.regexp(/%([0-9A-Fa-f]{2})/)) do
          ::Regexp.last_match(1).to_i(16).chr
        end
        out.force_encoding(Encoding::UTF_8)
      end

      # Path for a file: URI or a plain path; nil for remote schemes.
      def to_path(location)
        str = location.to_s
        if file_uri?(str)
          file_uri_to_path(str)
        elsif !has_scheme?(str)
          File.expand_path(str)
        end
      end

      # A stable comparison key for loop detection and caching:
      # file URIs canonicalize through realpath when the file exists.
      def canonical_location(location)
        str = location.to_s.split("#", 2).first.to_s
        if file_uri?(str)
          path = file_uri_to_path(str)
          begin
            path_to_file_uri(File.realpath(path))
          rescue StandardError
            begin
              path_to_file_uri(File.expand_path(path))
            rescue StandardError
              str
            end
          end
        elsif !has_scheme?(str)
          begin
            path_to_file_uri(File.realpath(str))
          rescue StandardError
            str
          end
        else
          str
        end
      end

      def strip_fragment(uri)
        uri.to_s.split("#", 2).first.to_s
      end

      # Normalizes a base/location to an absolute URI: URI-shaped
      # strings pass through; filesystem paths become file:// URIs.
      def normalize_location(uri)
        return nil if uri.nil?

        str = uri.to_s
        return str if str.empty? || has_scheme?(str)

        path_to_file_uri(File.expand_path(str))
      end

      # Base URI of an element in the XML Base sense: the document
      # base with every ancestor xml:base (and the element's own)
      # applied in order.
      def base_uri_for(element, document_base)
        chain = []
        node = element
        while node&.element?
          chain.unshift(node)
          node = node.respond_to?(:parent) ? node.parent : nil
        end
        base = document_base
        chain.each do |el|
          value = el["xml:base"]
          next if value.nil? || value.empty?

          base = resolve(value, base)
        end
        base
      end

      # XML-escape an attribute value for serialized markup.
      def escape_attr(value)
        value.to_s
          .gsub("&", "&amp;")
          .gsub('"', "&quot;")
          .gsub("<", "&lt;")
          .gsub(">", "&gt;")
      end

      # A URI reference for +target+ relative to +base+ when both are
      # file URIs (the compact xml:base fixup form); otherwise +target+
      # itself.
      def relative_reference(target, base)
        return target if base.nil? || base.to_s.empty?
        return target unless file_uri?(target) && file_uri?(base)

        target_path = file_uri_to_path(target).to_s
        trailing = target_path.end_with?("/")
        target_path = target_path.chomp("/")
        base_path = file_uri_to_path(base).to_s
        base_dir = if base_path.end_with?("/")
                     base_path
                   else
                     File.dirname(base_path)
                   end
        rel = Pathname.new(target_path)
          .relative_path_from(Pathname.new(base_dir.chomp("/"))).to_s
        rel = rel.tr("\\", "/")
        rel = "#{rel}/" if trailing && !rel.end_with?("/")
        escape_path(rel)
      rescue StandardError
        target
      end

      # True when +target+ already names the same base URI as +base+
      # (comparing canonical locations).
      def same_location?(target, base)
        return false if target.nil? || base.nil?

        canonical_location(target) == canonical_location(base)
      end
    end
  end
end
