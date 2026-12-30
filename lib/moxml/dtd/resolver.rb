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
        if id.start_with?("file://")
          id = percent_decode(id.sub(Moxml::RactorLocal.regexp(%r{\Afile://(?:localhost)?}), ""))
        elsif id.match?(Moxml::RactorLocal.regexp(/\A[a-zA-Z][a-zA-Z0-9+.-]*:/))
          return nil
        end
        return id if id.start_with?("/")

        dir = base_directory(base_uri)
        File.expand_path(id, dir)
      end

      def base_directory(base_uri)
        return Dir.pwd if base_uri.nil? || base_uri.to_s.empty?

        base = base_uri.to_s
        if base.start_with?("file://")
          base = percent_decode(base.sub(Moxml::RactorLocal.regexp(%r{\Afile://(?:localhost)?}), ""))
        elsif base.match?(Moxml::RactorLocal.regexp(/\A[a-zA-Z][a-zA-Z0-9+.-]*:/))
          return Dir.pwd
        end
        absolute = File.expand_path(base)
        File.directory?(absolute) ? absolute : File.dirname(absolute)
      end

      def percent_decode(text)
        decoded = text.gsub(Moxml::RactorLocal.regexp(/%([0-9A-Fa-f]{2})/)) do
          Regexp.last_match(1).to_i(16).chr
        end
        decoded.force_encoding(Encoding::UTF_8)
        decoded.valid_encoding? ? decoded : text
      end
    end
  end
end
