# frozen_string_literal: true

module Moxml
  module DTD
    # Local-file resolution for external DTD subsets, external parameter
    # entities and external parsed entities. Relative system identifiers
    # resolve against the base URI of the entity that declared them (the
    # document for the internal subset, the entity's own file for external
    # entities). Network schemes are never fetched; a host may supply a
    # `resolver:` callable returning [content, base_uri] or nil.
    module Resolver
      FILE_URI_PREFIX_RE = /\Afile:\/\/(?:localhost)?/i
      URI_SCHEME_RE = /\A[a-zA-Z][a-zA-Z0-9+.-]*:/
      PERCENT_ESCAPE_RE = /%([0-9A-Fa-f]{2})/

      module_function

      # Returns [decoded_content, resolved_path] or nil when the resource
      # cannot be found/loaded.
      def load(system_id, base_uri, public_id: nil, resolver: nil)
        return nil if system_id.nil? || system_id.to_s.empty?

        if resolver.respond_to?(:call)
          result = resolver.call(system_id.to_s, public_id, base_uri)
          return normalize_custom(result)
        end

        path = resolve_path(system_id.to_s, base_uri)
        return nil unless path && File.file?(path)

        [Moxml::DTD::SourceEncoding.decode(File.binread(path)), path]
      rescue SystemCallError, IOError
        nil
      end

      def normalize_custom(result)
        case result
        when nil then nil
        when Array
          content, path = result
          [content.to_s, path]
        else
          text = result.to_s
          [text, nil]
        end
      end

      def resolve_path(system_id, base_uri)
        id = system_id
        if Moxml::RactorLocal.regexp(FILE_URI_PREFIX_RE).match?(id)
          id = file_uri_path(id)
        elsif !windows_local_path?(id) &&
            Moxml::RactorLocal.regexp(URI_SCHEME_RE).match?(id)
          return nil
        end
        return id if absolute_local_path?(id)

        dir = base_directory(base_uri)
        join_path(id, dir)
      end

      def base_directory(base_uri)
        return Dir.pwd if base_uri.nil? || base_uri.to_s.empty?

        base = base_uri.to_s
        if Moxml::RactorLocal.regexp(FILE_URI_PREFIX_RE).match?(base)
          base = file_uri_path(base)
        elsif !windows_local_path?(base) &&
            Moxml::RactorLocal.regexp(URI_SCHEME_RE).match?(base)
          return Dir.pwd
        end
        return windows_directory(base) if windows_local_path?(base)

        absolute = File.expand_path(base)
        File.directory?(absolute) ? absolute : File.dirname(absolute)
      end

      def file_uri_path(uri)
        path = percent_decode(
          uri.sub(Moxml::RactorLocal.regexp(FILE_URI_PREFIX_RE), ""),
        )
        if path.start_with?("/") && windows_drive_path?(path[1..])
          path[1..]
        else
          path
        end
      end

      def absolute_local_path?(path)
        path.start_with?("/") || windows_local_path?(path)
      end

      def windows_local_path?(path)
        windows_drive_path?(path) || windows_unc_path?(path)
      end

      # A single ASCII letter followed by ':' is a Windows drive
      # designation ("D:/..."), not a URI scheme; treating it as a scheme
      # is what broke external subset resolution on Windows runners.
      def windows_drive_path?(path)
        return false if path.length < 2

        byte = path.getbyte(0)
        letter = byte && (byte.between?(0x41, 0x5A) ||
                          byte.between?(0x61, 0x7A))
        letter && path.getbyte(1) == 0x3A
      end

      def windows_unc_path?(path)
        path.start_with?("\\\\", "//")
      end

      def windows_directory(base)
        normalized = base.tr("\\", "/")
        return normalized if File.directory?(normalized)
        return normalized if normalized.end_with?("/") && normalized.length > 1

        root, rest = windows_root(normalized)
        parts = rest.split("/").reject(&:empty?)
        parts.pop
        dir = parts.join("/")
        if root.empty?
          dir
        elsif dir.empty?
          "#{root}/"
        else
          "#{root}/#{dir}"
        end
      end

      def join_path(id, dir)
        if windows_local_path?(dir) || windows_local_path?(id)
          windows_join(id, dir)
        else
          File.expand_path(id, dir)
        end
      end

      # Drive-relative and UNC paths are resolved lexically so behavior is
      # identical to native Windows File.expand_path and testable on every
      # host platform.
      def windows_join(id, dir)
        relative = id.to_s.tr("\\", "/")
        base = dir.to_s.tr("\\", "/")
        root, rest = windows_root(base)
        combined = "#{rest}/#{relative}"
        segments = []
        combined.split("/").each do |segment|
          next if segment.empty? || segment == "."

          if segment == ".."
            segments.pop if segments.any? && segments.last != ".."
          else
            segments << segment
          end
        end
        root.empty? ? segments.join("/") : "#{root}/#{segments.join('/')}"
      end

      def windows_root(base)
        if windows_drive_path?(base)
          [base[0, 2], base[2..].to_s]
        elsif base.start_with?("//")
          parts = base.split("/").reject(&:empty?)
          root = parts[0, 2].join("/")
          rest_parts = parts[2..] || []
          rest = rest_parts.empty? ? "" : "/#{rest_parts.join('/')}"
          ["//#{root}", rest]
        else
          ["", base]
        end
      end

      def percent_decode(text)
        decoded = text.gsub(
          Moxml::RactorLocal.regexp(PERCENT_ESCAPE_RE),
        ) do
          Regexp.last_match(1).to_i(16).chr
        end
        decoded.force_encoding(Encoding::UTF_8)
        decoded.valid_encoding? ? decoded : text
      end
    end
  end
end
