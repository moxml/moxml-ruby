# frozen_string_literal: true

module Moxml
  module Catalog
    # One catalog entry of a parsed catalog document. +type+ names the
    # OASIS XML Catalogs 1.1 entry kind; +match+ is the normalized
    # comparison value (systemId, systemIdStartString, publicId, ...);
    # +value+ is the absolutized target (uri, rewritePrefix, catalog).
    # +prefer+ is the effective prefer value in force where the entry
    # occurred (nil when no ancestor catalog/group declared one).
    Entry = Struct.new(:type, :match, :value, :prefer, :order,
                       keyword_init: true)

    # A parsed OASIS XML Catalogs 1.1 catalog entry file. Resolution
    # semantics live in Moxml::Catalog::Resolver; this object only
    # carries the flattened, normalized entries in document order.
    class Document
      CATALOG_NS = "urn:oasis:names:tc:entity:xmlns:xml:catalog"
      ENTRY_TYPES = %i[
        system rewrite_system system_suffix public
        rewrite_uri uri uri_suffix
        delegate_system delegate_public delegate_uri next_catalog
      ].freeze
      EMPTY = [].freeze
      private_constant :EMPTY

      ENTRY_SHAPES = Moxml::RactorLocal.shareable(
        {
          "system" => [:system, "systemId", "uri", :uri],
          "rewriteSystem" => [:rewrite_system, "systemIdStartString",
                              "rewritePrefix", :prefix],
          "systemSuffix" => [:system_suffix, "systemIdSuffix", "uri", :uri],
          "public" => [:public, "publicId", "uri", :uri],
          "rewriteURI" => [:rewrite_uri, "uriStartString",
                           "rewritePrefix", :prefix],
          "uri" => [:uri, "name", "uri", :uri],
          "uriSuffix" => [:uri_suffix, "uriSuffix", "uri", :uri],
          "delegateSystem" => [:delegate_system, "systemIdStartString",
                               "catalog", :uri],
          "delegatePublic" => [:delegate_public, "publicIdStartString",
                               "catalog", :uri],
          "delegateURI" => [:delegate_uri, "uriStartString",
                            "catalog", :uri],
          "nextCatalog" => [:next_catalog, nil, "catalog", :uri],
        }.freeze,
      )

      private_constant :ENTRY_SHAPES

      attr_reader :uri, :entries

      # Parses +source+ (catalog XML) into a Document whose base URI
      # is +uri+. Returns nil when the source is not well-formed or is
      # not a catalog in the OASIS catalog namespace (the resolver
      # ignores such resources per XML Catalogs 1.1 §8).
      def self.parse(source, uri: nil)
        new(source, uri: uri)
      rescue StandardError
        nil
      end

      def initialize(source, uri: nil)
        @uri = uri
        @entries = []
        @order = 0
        document = Moxml::Reference.parse(source.to_s)
        root = document.root
        raise ArgumentError, "not a catalog" unless root
        raise ArgumentError, "not a catalog" unless catalog_root?(root)

        base = uri
        root_base = attribute_value(root, "xml:base")
        base = URIUtils.resolve(root_base, base) if root_base && !root_base.empty?
        prefer = parse_prefer(attribute_value(root, "prefer"))
        walk(root, base, prefer)
        @entries.freeze
      end

      def entries_of(type)
        @by_type ||= ENTRY_TYPES.to_h do |type|
          [type, @entries.select { |entry| entry.type == type }.freeze]
        end
        @by_type[type] || EMPTY
      end

      private

      def catalog_root?(root)
        return false unless root.local_name == "catalog"

        namespace_of(root) == CATALOG_NS
      end

      def namespace_of(node)
        prefix = node.name.include?(":") ? node.name.split(":", 2)[0] : nil
        bindings = {}
        chain = []
        current = node
        while current
          chain.unshift(current)
          current = current.parent
        end
        chain.each do |element|
          element.attributes.each do |(name, value)|
            if name == "xmlns"
              bindings[""] = value
            elsif name.start_with?("xmlns:")
              bindings[name.delete_prefix("xmlns:")] = value
            end
          end
        end
        bindings[prefix || ""]
      end

      def walk(parent, base, prefer)
        parent.children.each do |child|
          next unless child.element?
          next unless namespace_of(child) == CATALOG_NS

          child_base = attribute_value(child, "xml:base")
          base_for_child = if child_base && !child_base.empty?
                             URIUtils.resolve(child_base, base)
                           else
                             base
                           end
          child_prefer = parse_prefer(attribute_value(child, "prefer")) || prefer
          case child.local_name
          when "group", "catalog"
            # An embedded catalog element behaves like a group.
            walk(child, base_for_child, child_prefer)
          else
            add_entry(child, base_for_child, child_prefer)
          end
        end
      end

      def add_entry(node, base, prefer)
        type, match_key, value_key, value_kind =
          ENTRY_SHAPES[node.local_name]
        return unless type

        match = match_key ? attribute_value(node, match_key) : nil
        if match_key && (match.nil? || match.empty?)
          return
        end

        raw_value = attribute_value(node, value_key)
        return if raw_value.nil? || raw_value.empty?

        value = absolutize(raw_value, base, value_kind)
        return if value.nil?

        match_value = match_key ? normalize_match(type, match) : nil
        @entries << Entry.new(
          type: type,
          match: match_value,
          value: value,
          prefer: prefer,
          order: @order,
        )
        @order += 1
      end

      def normalize_match(type, match)
        case type
        when :public
          public_identifier(match)
        when :delegate_public
          if URIUtils.publicid_urn?(match)
            URIUtils.unwrap_publicid_urn(match)
          else
            URIUtils.normalize_public_id(match)
          end
        else
          URIUtils.normalize_uri(match)
        end
      end

      def public_identifier(value)
        if URIUtils.publicid_urn?(value)
          URIUtils.unwrap_publicid_urn(value)
        else
          URIUtils.normalize_public_id(value)
        end
      end

      def absolutize(value, base, kind)
        str = value.to_s
        return str if base.nil? || base.empty?

        resolved = URIUtils.resolve(str, base)
        return resolved unless resolved.nil?
        return nil if kind == :uri && str.empty?

        str
      end

      def parse_prefer(value)
        case value.to_s.strip
        when "public" then :public
        when "system" then :system
        end
      end

      def attribute_value(node, name)
        pair = node.attributes.find do |(key, _)|
          key == name || node.local_name_of(key) == name
        end
        pair && pair[1]
      end
    end
  end
end
