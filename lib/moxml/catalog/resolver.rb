# frozen_string_literal: true

module Moxml
  module Catalog
    # OASIS XML Catalogs 1.1 resolver.
    #
    #   resolver = Moxml::Catalog::Resolver.new(catalogs: ["catalog.xml"])
    #   resolver.resolve_external(
    #     public_id: "-//OASIS//DTD DocBook XML V4.1.2//EN",
    #     system_id: "docbookx.dtd",
    #   ) # => "file:///.../docbookx.dtd"
    #   resolver.resolve_uri("http://www.example.com/schema.xsd")
    #   resolver.read("file:///.../docbookx.dtd")
    #
    # The catalog list defaults to the whitespace-separated paths in
    # the `XML_CATALOG_FILES` environment variable when +catalogs+ is
    # nil. Entries are resolved per XML Catalogs 1.1 §7: system
    # identifiers try system, rewriteSystem, systemSuffix, delegateSystem
    # in that order; public identifiers try public then delegatePublic
    # (respecting prefer when a system identifier is also present);
    # URI references try uri, rewriteURI, uriSuffix, delegateURI;
    # nextCatalog catalogs are examined after the current catalog.
    #
    # A resolver built with a ParsePolicy inherits the untrusted-document
    # profile's posture: catalogs are off, no local file and no network
    # access is performed.
    class Resolver
      DEFAULT_PREFER = :public
      PREFERS = %i[public system].freeze
      MAX_DELEGATION_DEPTH = 16
      NETWORK_SCHEMES = %w[http https].freeze
      MAX_REDIRECTS = 5
      private_constant :PREFERS, :NETWORK_SCHEMES, :MAX_REDIRECTS

      attr_reader :prefer, :catalog_locations

      def initialize(catalogs: nil, catalog_files: nil, paths: nil, # rubocop:disable Metrics/ParameterLists
                     catalog_path: nil, catalog: nil,
                     prefer: nil, no_network: true,
                     allow_local_files: true, env: true, policy: nil,
                     cache: true)
        catalogs = catalog_files if catalogs.nil?
        catalogs = paths if catalogs.nil?
        catalogs = catalog_path if catalogs.nil?
        catalogs = catalog if catalogs.nil?
        @prefer = normalize_prefer(prefer) || DEFAULT_PREFER
        @no_network = no_network ? true : false
        @allow_local_files = allow_local_files ? true : false
        @cache = cache ? true : false
        @policy = policy.nil? ? nil : ParsePolicy.resolve(policy)
        @disabled = !@policy.nil?
        if @disabled
          @no_network = true
          @allow_local_files = false
        end
        @catalog_locations = normalize_catalogs(catalogs, env)
        @preloaded = {}
        @catalog_locations.each do |location|
          next unless location.is_a?(Document)

          @preloaded[location_key(location)] = location
        end
      end

      def disabled?
        @disabled
      end

      def no_network?
        @no_network
      end

      def allow_local_files?
        @allow_local_files
      end

      # A copy of this resolver under +policy+ (the untrusted-document
      # profile makes catalogs and external access inert). With nil
      # the resolver is returned unchanged.
      def with_policy(policy)
        return self if policy.nil?

        self.class.new(
          catalogs: @catalog_locations,
          prefer: @prefer,
          no_network: @no_network,
          allow_local_files: @allow_local_files,
          env: false,
          cache: @cache,
          policy: policy,
        )
      end

      # Local filesystem paths of the catalog files backing this
      # resolver (for engines that accept a catalog path directly).
      def catalog_paths
        @catalog_locations.filter_map do |location|
          next if location.is_a?(Document)

          URIUtils.to_path(location)
        end
      end

      # Resolves an external identifier. Returns the mapped URI or nil
      # when the catalogs have no match.
      def resolve_external(public_id: nil, system_id: nil)
        return nil if disabled?

        pub = normalize_public_input(public_id)
        sys = normalize_system_input(system_id)
        return nil if pub.nil? && sys.nil?

        resolve_external_list(@catalog_locations, pub, sys, @prefer, {},
                              MAX_DELEGATION_DEPTH)
      end

      # Resolves a system identifier; +public_id+ is considered per the
      # prefer rule.
      def resolve_system(system_id, public_id: nil)
        resolve_external(public_id: public_id, system_id: system_id)
      end

      # Resolves a public identifier; +system_id+ is considered per the
      # prefer rule.
      def resolve_public(public_id, system_id: nil)
        resolve_external(public_id: public_id, system_id: system_id)
      end

      # Resolves either a URI reference (+uri:+) through the URI
      # resolution rules or an external identifier (+public_id:+ /
      # +system_id:+) through the external identifier rules.
      def resolve(uri: nil, public_id: nil, system_id: nil, base_uri: nil)
        return resolve_uri(uri, base_uri: base_uri) unless uri.nil?

        resolve_external(public_id: public_id, system_id: system_id)
      end

      alias catalogs catalog_locations

      # Resolves a URI reference. A relative reference is tried as
      # given first, then (when +base_uri+ is supplied) in its absolute
      # form, per XML Catalogs 1.1 §7.2.1. A urn:publicid: URI is
      # unwrapped and resolved as a public identifier.
      def resolve_uri(uri, base_uri: nil)
        return nil if disabled? || uri.nil?

        ref = uri.to_s
        return nil if ref.empty?

        if URIUtils.publicid_urn?(ref)
          return resolve_public(URIUtils.unwrap_publicid_urn(ref))
        end

        result = resolve_uri_list(@catalog_locations, ref, {},
                                  MAX_DELEGATION_DEPTH)
        return result if result
        return nil if base_uri.nil? || URIUtils.absolute_reference?(ref)

        absolute = URIUtils.resolve(ref, base_uri)
        return nil if absolute.nil? || absolute == ref

        resolve_uri_list(@catalog_locations, absolute, {},
                         MAX_DELEGATION_DEPTH)
      end
      alias resolve_href resolve_uri
      alias resolve_uri_reference resolve_uri

      alias resolve_system_identifier resolve_system
      alias resolve_public_identifier resolve_public

      # Reads the resource at +location+ (a file: URI, plain path or
      # http(s) URI) honouring the local-file and network posture.
      # Raises Moxml::CatalogError on refusal or I/O failure.
      def read(location)
        raise disabled_error(location) if disabled?

        str = location.to_s
        if str.empty?
          raise CatalogError.new("empty resource location",
                                 uri: str, reason: :resource_error)
        end
        if !windows_path?(str) && URIUtils.has_scheme?(str) &&
            !URIUtils.file_uri?(str)
          scheme = str.split(":", 2)[0].downcase
          unless NETWORK_SCHEMES.include?(scheme)
            raise CatalogError.new(
              "unsupported URI scheme '#{scheme}' for #{str}",
              uri: str, reason: :unsupported_scheme,
            )
          end
          read_network(str)
        else
          read_file(str)
        end
      end

      # Reads a local resource (a file: URI or filesystem path) through
      # the local-file policy. Raises Moxml::CatalogError on refusal or
      # I/O failure.
      def read_local(location)
        raise disabled_error(location) if disabled?

        str = location.to_s
        if !windows_path?(str) && URIUtils.has_scheme?(str) &&
            !URIUtils.file_uri?(str)
          raise CatalogError.new(
            "unsupported local resource scheme for #{str}",
            uri: str, reason: :unsupported_scheme,
          )
        end
        read_file(str)
      end

      # Reads a remote resource over http(s) through the network policy.
      # Raises Moxml::CatalogError on refusal or I/O failure.
      def read_remote(location)
        raise disabled_error(location) if disabled?

        str = location.to_s
        unless URIUtils.network_uri?(str)
          raise CatalogError.new(
            "unsupported remote resource scheme for #{str}",
            uri: str, reason: :unsupported_scheme,
          )
        end
        read_network(str)
      end

      private

      def normalize_prefer(value)
        return nil if value.nil?

        pref = value.to_sym
        unless PREFERS.include?(pref)
          raise ArgumentError,
                "prefer must be :public or :system (got #{value.inspect})"
        end
        pref
      end

      def normalize_catalogs(catalogs, env)
        list = catalogs
        if list.nil?
          list = if env
                   env_catalog_list
                 else
                   []
                 end
        end
        list = [list] unless list.is_a?(Array)
        list.compact.map { |entry| normalize_catalog_location(entry) }
          .reject { |entry| entry.is_a?(String) && entry.empty? }
      end

      def env_catalog_list
        raw = ENV.fetch("XML_CATALOG_FILES", nil)
        return [] if raw.nil?

        raw.split(Moxml::RactorLocal.regexp(/[ \t\r\n]+/)).reject(&:empty?)
      end

      def normalize_catalog_location(value)
        return value if value.is_a?(Document)

        str = value.to_s
        return str if URIUtils.has_scheme?(str)

        URIUtils.path_to_file_uri(File.expand_path(str))
      end

      def normalize_public_input(value)
        return nil if value.nil?

        str = value.to_s
        return nil if str.strip.empty?

        if URIUtils.publicid_urn?(str)
          URIUtils.unwrap_publicid_urn(str)
        else
          URIUtils.normalize_public_id(str)
        end
      end

      def normalize_system_input(value)
        return nil if value.nil?

        str = value.to_s
        return nil if str.empty?

        URIUtils.normalize_uri(str)
      end

      def location_key(location)
        return location if location.is_a?(Document)

        URIUtils.canonical_location(location)
      end

      def load_catalog(location)
        return nil if disabled?
        return location if location.is_a?(Document)

        preloaded = @preloaded[location_key(location)]
        return preloaded if preloaded

        loader = lambda do
          source = begin
            read(location)
          rescue CatalogError
            nil
          end
          source && Document.parse(source, uri: location)
        end
        if @cache
          Cache.fetch(location) { loader.call }
        else
          loader.call
        end
      end

      # -- external identifier resolution (XML Catalogs 1.1 §7.1.2) ----

      def resolve_external_list(locations, public_id, system_id, prefer,
                                visited, depth)
        return nil if depth.negative?

        list = locations.dup
        index = 0
        while index < list.length
          location = list[index]
          index += 1
          key = location_key(location)
          next if visited[key]

          visited[key] = true
          document = load_catalog(location)
          next unless document

          if system_id
            result = resolve_external_system(document, system_id,
                                             prefer, visited, depth)
            return result unless result == :continue
          end

          if public_id
            result = resolve_external_public(document, public_id,
                                             system_id, prefer,
                                             visited, depth)
            return result unless result == :continue
          end

          index = insert_next_catalogs(document, list, index, visited)
        end
        nil
      end

      # Returns the resolved URI, :continue when the stage did not match,
      # or nil when delegation failed (resolution then stops).
      def resolve_external_system(document, system_id, prefer, visited, depth)
        exact = document.entries_of(:system)
          .find { |entry| entry.match == system_id }
        return exact.value if exact

        rewrite = best_prefix_match(document.entries_of(:rewrite_system),
                                    system_id)
        if rewrite
          return rewrite.value + system_id[rewrite.match.length..].to_s
        end

        suffix = best_suffix_match(document.entries_of(:system_suffix),
                                   system_id)
        return suffix.value if suffix

        delegates = document.entries_of(:delegate_system)
          .select { |entry| system_id.start_with?(entry.match) }
        unless delegates.empty?
          return resolve_delegates(delegates, nil, system_id, prefer,
                                   visited, depth)
        end

        :continue
      end

      def resolve_external_public(document, public_id, system_id, prefer,
                                  visited, depth)
        eligible = public_eligible(system_id, prefer)
        exact = document.entries_of(:public)
          .find { |entry| entry.match == public_id && eligible.call(entry) }
        return exact.value if exact

        delegates = document.entries_of(:delegate_public)
          .select do |entry|
            eligible.call(entry) && public_id.start_with?(entry.match)
          end
        unless delegates.empty?
          return resolve_delegates(delegates, public_id, nil, prefer,
                                   visited, depth)
        end

        :continue
      end

      def public_eligible(system_id, default_prefer)
        return lambda { |_entry| true } if system_id.nil?

        lambda do |entry|
          (entry.prefer || default_prefer) == :public
        end
      end

      def resolve_delegates(entries, public_id, system_id, prefer,
                            visited, depth)
        return nil if depth.zero?

        sorted = entries.each_with_index
          .sort_by { |entry, idx| [-entry.match.length, idx] }
          .map(&:first)
        resolve_external_list(sorted.map(&:value), public_id, system_id,
                              prefer, visited, depth - 1)
      end

      # -- URI resolution (XML Catalogs 1.1 §7.2.2) --------------------

      def resolve_uri_list(locations, uri_reference, visited, depth)
        return nil if depth.negative?

        target = URIUtils.normalize_uri(uri_reference)
        list = locations.dup
        index = 0
        while index < list.length
          location = list[index]
          index += 1
          key = location_key(location)
          next if visited[key]

          visited[key] = true
          document = load_catalog(location)
          next unless document

          exact = document.entries_of(:uri)
            .find { |entry| entry.match == target }
          return exact.value if exact

          rewrite = best_prefix_match(document.entries_of(:rewrite_uri),
                                      target)
          if rewrite
            return rewrite.value + target[rewrite.match.length..].to_s
          end

          suffix = best_suffix_match(document.entries_of(:uri_suffix),
                                     target)
          return suffix.value if suffix

          delegates = document.entries_of(:delegate_uri)
            .select { |entry| target.start_with?(entry.match) }
          unless delegates.empty?
            return resolve_uri_delegates(delegates, uri_reference,
                                         visited, depth)
          end

          index = insert_next_catalogs(document, list, index, visited)
        end
        nil
      end

      def resolve_uri_delegates(entries, uri_reference, visited, depth)
        return nil if depth.zero?

        sorted = entries.each_with_index
          .sort_by { |entry, idx| [-entry.match.length, idx] }
          .map(&:first)
        resolve_uri_list(sorted.map(&:value), uri_reference, visited,
                         depth - 1)
      end

      def best_prefix_match(entries, target)
        matches = entries.select { |entry| target.start_with?(entry.match) }
        return nil if matches.empty?

        matches.each_with_index
          .max_by { |entry, idx| [entry.match.length, -idx] }
          .first
      end

      def best_suffix_match(entries, target)
        matches = entries.select { |entry| target.end_with?(entry.match) }
        return nil if matches.empty?

        matches.each_with_index
          .max_by { |entry, idx| [entry.match.length, -idx] }
          .first
      end

      def insert_next_catalogs(document, list, index, visited)
        next_catalogs = document.entries_of(:next_catalog)
        return index if next_catalogs.empty?

        inserted = 0
        next_catalogs.each do |entry|
          next if visited[location_key(entry.value)]

          list.insert(index + inserted, entry.value)
          inserted += 1
        end
        index
      end

      # -- resource loading -------------------------------------------

      def read_file(location)
        unless @allow_local_files
          raise CatalogError.new(
            "local file access is disabled for #{location}",
            uri: location.to_s, reason: :local_file_disabled,
          )
        end
        path = if URIUtils.file_uri?(location)
                 URIUtils.file_uri_to_path(URIUtils.strip_fragment(location))
               else
                 location.to_s
               end
        File.read(path)
      rescue CatalogError
        raise
      rescue StandardError => e
        raise CatalogError.new(
          "cannot read local resource #{path || location}: #{e.message}",
          uri: location.to_s, reason: :resource_error,
        )
      end

      def read_network(location)
        if @no_network
          raise CatalogError.new(
            "network access is disabled for #{location}",
            uri: location.to_s, reason: :network_disabled,
          )
        end
        require "net/http"
        require "uri"
        body = fetch_network(location.to_s, MAX_REDIRECTS)
        body.force_encoding(Encoding::UTF_8)
        body.valid_encoding? ? body : body.b
      rescue CatalogError
        raise
      rescue StandardError => e
        raise CatalogError.new(
          "cannot fetch remote resource #{location}: #{e.message}",
          uri: location.to_s, reason: :resource_error,
        )
      end

      def fetch_network(location, redirects)
        uri = ::URI.parse(URIUtils.strip_fragment(location))
        unless %w[http https].include?(uri.scheme.to_s.downcase)
          raise CatalogError.new(
            "refusing redirect to unsupported scheme #{uri.scheme.inspect}",
            uri: location, reason: :unsupported_scheme,
          )
        end
        http = ::Net::HTTP.new(uri.host, uri.port)
        http.use_ssl = uri.scheme.downcase == "https"
        http.open_timeout = 10
        http.read_timeout = 30
        response = http.request(::Net::HTTP::Get.new(uri))
        case response
        when ::Net::HTTPRedirection
          if redirects <= 0
            raise CatalogError.new(
              "too many redirects fetching #{location}",
              uri: location, reason: :resource_error,
            )
          end
          target = response["location"].to_s
          fetch_network(URIUtils.resolve(target, location),
                        redirects - 1)
        when ::Net::HTTPSuccess
          response.body.to_s
        else
          raise CatalogError.new(
            "HTTP #{response.code} fetching #{location}",
            uri: location, reason: :resource_error,
          )
        end
      end

      def windows_path?(str)
        URIUtils.drive_path?(str)
      end

      def disabled_error(location)
        CatalogError.new(
          "catalog access is disabled by the parse policy " \
          "(untrusted-document profile)",
          uri: location.to_s, reason: :policy_disabled,
        )
      end
    end
  end
end
