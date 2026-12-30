# frozen_string_literal: true

module Moxml
  module Catalog
    # Pure-Ruby external DTD subset and external entity resolution.
    #
    # Used when a parse carries a catalog resolver (`Context#parse(...,
    # catalog: resolver)`) or by Moxml::Reference.parse. The external
    # subset named by DOCTYPE PUBLIC/SYSTEM is resolved through the
    # catalog (or, when the catalog has no match, against the document
    # base URI), read through the resolver, and its general entity
    # declarations are folded into the DOCTYPE internal subset so every
    # adapter sees them. External general entities referenced in the
    # document are resolved and spliced with loop and size bounds;
    # parameter entities inside the DTD (- including external modules)
    # are expanded with the same guards.
    #
    # Content fetched from a network location is untrusted with respect
    # to the local filesystem: its declarations are kept separate from
    # local declarations, and a remote system identifier may only
    # resolve to another network location (never a local file).
    class Preprocessor
      MAX_DEPTH = 16
      MAX_EXPANDED_BYTES = 1_048_576
      ENTITY_NAME_RE = /\A[A-Za-z_:][A-Za-z0-9_.:-]*\z/

      Doctype = Struct.new(:name, :public_id, :system_id, :internal_subset,
                           :start_offset, :end_offset, keyword_init: true)
      QUOTE_CHARS = ['"', "'"].freeze
      private_constant :ENTITY_NAME_RE, :Doctype, :QUOTE_CHARS

      def initialize(resolver)
        @resolver = resolver
      end

      # Returns +xml+ with external DTD subset declarations folded in
      # and external entity references resolved. Input without an
      # external reference is returned unchanged.
      def process(xml, base_uri: nil)
        source = xml.to_s
        @base_uri = base_uri ? URIUtils.normalize_location(base_uri) : nil
        @entities = {}
        @parameter_entities = {}
        @external_entities = {}
        @new_external_decls = []
        @remote_entities = {}
        @remote_parameter_entities = {}
        @remote_external_entities = {}
        @remote_new_external_decls = []
        @expanded_bytes = 0
        @expanding_entities = []
        @expanding_parameters = []

        doctype = find_doctype(source)
        return source unless doctype

        internal = doctype.internal_subset.to_s
        scan_dtd(internal, @base_uri, external: false) unless internal.empty?

        has_external_id = !doctype.system_id.nil? ||
          !doctype.public_id.nil?
        load_external_subset(doctype) if has_external_id

        body = source[doctype.end_offset..].to_s
        expanded_body = if @external_entities.empty? &&
            @remote_external_entities.empty?
                          body
                        else
                          expand_body_entities(body)
                        end

        appended = (@new_external_decls + @remote_new_external_decls)
          .map do |(name, declaration)|
            serialize_declaration(name, declaration)
          end.join("\n")

        result = if has_external_id || !appended.empty?
                   merged = merge_internal_subset(internal, appended)
                   doctype_text = build_doctype(doctype.name, merged)
                   prefix = source[0...doctype.start_offset]
                   "#{prefix}#{doctype_text}#{expanded_body}"
                 elsif expanded_body == body
                   source
                 else
                   prefix = source[0...doctype.start_offset]
                   doctype_text =
                     source[doctype.start_offset...doctype.end_offset]
                   "#{prefix}#{doctype_text}#{expanded_body}"
                 end
        result == source ? source : result
      end

      private

      # -- DOCTYPE scanning ---------------------------------------------

      def find_doctype(source)
        pos = 0
        length = source.length
        while pos < length
          if source[pos, 4] == "<!--"
            close = source.index("-->", pos + 4)
            return nil unless close

            pos = close + 3
          elsif source[pos, 2] == "<?"
            close = source.index("?>", pos + 2)
            return nil unless close

            pos = close + 2
          elsif source[pos, 9] == "<!DOCTYPE" &&
              doctype_delimiter?(source[pos + 9])
            return parse_doctype_at(source, pos)
          elsif whitespace?(source[pos])
            pos += 1
          else
            return nil
          end
        end
        nil
      end

      def doctype_delimiter?(char)
        char.nil? || whitespace?(char)
      end

      def parse_doctype_at(source, start)
        pos = start + 9
        pos = skip_whitespace(source, pos)
        name_start = pos
        while pos < source.length && !whitespace?(source[pos]) &&
            source[pos] != "[" && source[pos] != ">"
          pos += 1
        end
        name = source[name_start...pos]
        return nil if name.nil? || name.empty?

        pos = skip_whitespace(source, pos)
        public_id = nil
        system_id = nil
        if keyword_at?(source, pos, "SYSTEM")
          pos = skip_whitespace(source, pos + 6)
          system_id, pos = read_literal(source, pos)
        elsif keyword_at?(source, pos, "PUBLIC")
          pos = skip_whitespace(source, pos + 6)
          public_id, pos = read_literal(source, pos)
          pos = skip_whitespace(source, pos)
          system_id, pos = read_literal(source, pos)
        end
        pos = skip_whitespace(source, pos)

        internal_subset = nil
        if source[pos] == "["
          pos += 1
          subset_start = pos
          subset_end = find_subset_end(source, pos)
          return nil unless subset_end

          internal_subset = source[subset_start...subset_end]
          pos = skip_whitespace(source, subset_end + 1)
        end
        return nil unless source[pos] == ">"

        Doctype.new(
          name: name,
          public_id: public_id,
          system_id: system_id,
          internal_subset: internal_subset,
          start_offset: start,
          end_offset: pos + 1,
        )
      rescue StandardError
        nil
      end

      def find_subset_end(source, pos)
        quote = nil
        length = source.length
        while pos < length
          char = source[pos]
          if quote
            quote = nil if char == quote
          elsif source[pos, 4] == "<!--"
            close = source.index("-->", pos + 4)
            return nil unless close

            pos = close + 3
            next
          elsif QUOTE_CHARS.include?(char)
            quote = char
          elsif char == "]"
            return pos
          end
          pos += 1
        end
        nil
      end

      def keyword_at?(source, pos, word)
        source[pos, word.length] == word &&
          (source[pos + word.length].nil? ||
           whitespace?(source[pos + word.length]))
      end

      def read_literal(source, pos)
        quote = source[pos]
        return [nil, pos] unless ['"', "'"].include?(quote)

        close = source.index(quote, pos + 1)
        return [nil, pos] unless close

        [source[(pos + 1)...close], close + 1]
      end

      def skip_whitespace(source, pos)
        pos += 1 while pos < source.length && whitespace?(source[pos])
        pos
      end

      def whitespace?(char)
        [" ", "\t", "\r", "\n"].include?(char)
      end

      # -- DTD scanning -------------------------------------------------

      def load_external_subset(doctype)
        location = resolve_location(doctype.public_id, doctype.system_id,
                                    @base_uri)
        unless location
          raise CatalogError.new(
            "cannot resolve external DTD subset (public: " \
            "#{doctype.public_id.inspect}, system: " \
            "#{doctype.system_id.inspect})",
            uri: doctype.system_id, reason: :unresolved_dtd,
          )
        end
        if URIUtils.network_uri?(location)
          content = read_remote_location(location, "external DTD subset")
          scan_remote_dtd(content, location, depth: 0)
        else
          content = read_local_location(location, "external DTD subset")
          scan_dtd(content, location, external: true)
        end
      end

      def resolve_location(public_id, system_id, base)
        mapped = @resolver.resolve_external(public_id: public_id,
                                            system_id: system_id)
        return mapped if mapped
        return nil if system_id.nil? || system_id.empty?

        absolute = base ? URIUtils.resolve(system_id, base) : system_id
        if base && absolute && absolute != system_id
          mapped_abs = @resolver.resolve_external(public_id: public_id,
                                                  system_id: absolute)
          return mapped_abs if mapped_abs
        end
        fetchable_location(absolute)
      end

      def read_local_location(location, label)
        @resolver.read_local(location)
      rescue CatalogError => e
        raise CatalogError.new(
          "cannot read #{label} #{location}: #{e.message}",
          uri: location, reason: e.reason || :resource_error,
        )
      end

      def read_remote_location(location, label)
        @resolver.read_remote(location)
      rescue CatalogError => e
        raise CatalogError.new(
          "cannot read #{label} #{location}: #{e.message}",
          uri: location, reason: e.reason || :resource_error,
        )
      end

      def scan_dtd(text, base, external:, depth: 0)
        if depth > MAX_DEPTH
          raise CatalogError.new(
            "DTD parameter entity nesting limit exceeded",
            reason: :resource_error,
          )
        end
        source = text.to_s
        pos = 0
        length = source.length
        while pos < length
          if source[pos, 4] == "<!--"
            close = source.index("-->", pos + 4)
            pos = close ? close + 3 : length
          elsif source[pos, 2] == "<?"
            close = source.index("?>", pos + 2)
            pos = close ? close + 2 : length
          elsif source[pos, 3] == "<!["
            pos = scan_conditional(source, pos, base, external, depth)
          elsif source[pos] == "%"
            match = source[pos..].match(Moxml::RactorLocal.regexp(
                                          /\A%([A-Za-z_:][A-Za-z0-9_.:-]*);/,
                                        ))
            if match
              expand_parameter_entity(match[1], base, external, depth)
              pos += match[0].length
            else
              pos += 1
            end
          elsif source[pos, 2] == "<!" &&
              entity_declaration_at?(source, pos)
            name, declaration, parameter, end_pos =
              parse_entity_declaration(source, pos, base)
            record_entity(name, declaration, parameter, external) if name
            pos = end_pos
          elsif source[pos, 2] == "<!"
            pos = skip_declaration(source, pos + 2)
          else
            pos += 1
          end
        end
      end

      # Remote content is scanned into separate entity tables so a
      # network-fetched DTD can never route a later read to a local
      # file. The scan mirrors +scan_dtd+ by design: sharing the local
      # tables would mix trusted and untrusted declarations.
      def scan_remote_dtd(text, base, depth: 0)
        if depth > MAX_DEPTH
          raise CatalogError.new(
            "DTD parameter entity nesting limit exceeded",
            reason: :resource_error,
          )
        end
        source = text.to_s
        pos = 0
        length = source.length
        while pos < length
          if source[pos, 4] == "<!--"
            close = source.index("-->", pos + 4)
            pos = close ? close + 3 : length
          elsif source[pos, 2] == "<?"
            close = source.index("?>", pos + 2)
            pos = close ? close + 2 : length
          elsif source[pos, 3] == "<!["
            pos = scan_remote_conditional(source, pos, base, depth)
          elsif source[pos] == "%"
            match = source[pos..].match(Moxml::RactorLocal.regexp(
                                          /\A%([A-Za-z_:][A-Za-z0-9_.:-]*);/,
                                        ))
            if match
              expand_remote_parameter_entity(match[1], base, depth)
              pos += match[0].length
            else
              pos += 1
            end
          elsif source[pos, 2] == "<!" &&
              entity_declaration_at?(source, pos)
            name, declaration, parameter, end_pos =
              parse_entity_declaration(source, pos, base)
            record_remote_entity(name, declaration, parameter) if name
            pos = end_pos
          elsif source[pos, 2] == "<!"
            pos = skip_declaration(source, pos + 2)
          else
            pos += 1
          end
        end
      end

      def entity_declaration_at?(source, pos)
        return false unless source[pos, 8] == "<!ENTITY"

        next_char = source[pos + 8]
        !next_char.nil? && whitespace?(next_char)
      end

      def scan_conditional(source, pos, base, external, depth)
        cursor = skip_whitespace(source, pos + 3)
        keyword_start = cursor
        if source[cursor] == "%"
          # A parameter-entity-supplied keyword: resolve it when
          # possible before reading the keyword.
          match = source[cursor..].match(Moxml::RactorLocal.regexp(
                                           /\A%([A-Za-z_:][A-Za-z0-9_.:-]*);/,
                                         ))
          keyword = nil
          cursor_after = cursor
          if match
            pe = @parameter_entities[match[1]]
            keyword = pe[:value].to_s.strip.upcase if pe &&
              pe[:kind] == :internal
            cursor_after = cursor + match[0].length
          end
        else
          cursor += 1 while cursor < source.length &&
              source[cursor].match?(Moxml::RactorLocal.regexp(/[A-Za-z]/))
          keyword = source[keyword_start...cursor].upcase
          cursor_after = cursor
        end
        cursor = skip_whitespace(source, cursor_after)
        return skip_declaration(source, pos + 3) unless source[cursor] == "["

        content_start = cursor + 1
        end_pos = find_conditional_end(source, content_start)
        return source.length unless end_pos

        if keyword == "INCLUDE"
          scan_dtd(source[content_start...end_pos], base, external: external,
                                                          depth: depth)
        end
        end_pos + 3
      end

      def scan_remote_conditional(source, pos, base, depth)
        cursor = skip_whitespace(source, pos + 3)
        keyword_start = cursor
        if source[cursor] == "%"
          match = source[cursor..].match(Moxml::RactorLocal.regexp(
                                           /\A%([A-Za-z_:][A-Za-z0-9_.:-]*);/,
                                         ))
          keyword = nil
          cursor_after = cursor
          if match
            pe = @remote_parameter_entities[match[1]] ||
              @parameter_entities[match[1]]
            keyword = pe[:value].to_s.strip.upcase if pe &&
              pe[:kind] == :internal
            cursor_after = cursor + match[0].length
          end
        else
          cursor += 1 while cursor < source.length &&
              source[cursor].match?(Moxml::RactorLocal.regexp(/[A-Za-z]/))
          keyword = source[keyword_start...cursor].upcase
          cursor_after = cursor
        end
        cursor = skip_whitespace(source, cursor_after)
        return skip_declaration(source, pos + 3) unless source[cursor] == "["

        content_start = cursor + 1
        end_pos = find_conditional_end(source, content_start)
        return source.length unless end_pos

        if keyword == "INCLUDE"
          scan_remote_dtd(source[content_start...end_pos], base,
                          depth: depth)
        end
        end_pos + 3
      end

      def find_conditional_end(source, pos)
        depth = 1
        while pos < source.length
          if source[pos, 3] == "<!["
            depth += 1
            pos += 3
          elsif source[pos, 3] == "]]>"
            depth -= 1
            return pos if depth.zero?

            pos += 3
          else
            pos += 1
          end
        end
        nil
      end

      def parse_entity_declaration(source, start, base)
        pos = start + 8
        pos = skip_whitespace(source, pos)
        parameter = source[pos] == "%"
        pos += 1 if parameter
        pos = skip_whitespace(source, pos)

        name_start = pos
        while pos < source.length && !whitespace?(source[pos]) &&
            source[pos] != ">"
          pos += 1
        end
        name = source[name_start...pos]
        if name.empty?
          return [nil, nil, false, skip_declaration(source, start + 2)]
        end

        pos = skip_whitespace(source, pos)
        if ['"', "'"].include?(source[pos])
          value, pos = read_literal(source, pos)
          end_pos = skip_declaration(source, pos)
          declaration = { kind: :internal, value: value, base: base }
        elsif keyword_at?(source, pos, "SYSTEM") ||
            keyword_at?(source, pos, "PUBLIC")
          declaration, end_pos = parse_external_id(source, pos, base)
        else
          return [nil, nil, false, skip_declaration(source, pos)]
        end
        [name, declaration, parameter, end_pos]
      end

      def parse_external_id(source, pos, base)
        public_id = nil
        system_keyword = keyword_at?(source, pos, "SYSTEM")
        pos = skip_whitespace(source, pos + 6)
        unless system_keyword
          public_id, pos = read_literal(source, pos)
          pos = skip_whitespace(source, pos)
        end
        system_id, pos = read_literal(source, pos)
        pos = skip_whitespace(source, pos)
        unparsed = false
        if keyword_at?(source, pos, "NDATA")
          unparsed = true
          pos = skip_whitespace(source, pos + 5)
          while pos < source.length && !whitespace?(source[pos]) &&
              source[pos] != ">"
            pos += 1
          end
        end
        end_pos = skip_declaration(source, pos)
        [{ kind: :external, public_id: public_id, system_id: system_id,
           base: base, unparsed: unparsed }, end_pos]
      end

      def record_entity(name, declaration, parameter, external)
        if parameter
          return if @parameter_entities.key?(name) ||
            @remote_parameter_entities.key?(name)

          @parameter_entities[name] = declaration
          return
        end
        return if @entities.key?(name) || @remote_entities.key?(name)

        @entities[name] = declaration
        if declaration[:kind] == :internal
          @new_external_decls << [name, declaration] if external
        elsif !declaration[:unparsed]
          @external_entities[name] = declaration
        end
      end

      def record_remote_entity(name, declaration, parameter)
        if parameter
          return if @parameter_entities.key?(name) ||
            @remote_parameter_entities.key?(name)

          @remote_parameter_entities[name] = declaration
          return
        end
        return if @entities.key?(name) || @remote_entities.key?(name)

        @remote_entities[name] = declaration
        if declaration[:kind] == :internal
          @remote_new_external_decls << [name, declaration]
        elsif !declaration[:unparsed]
          @remote_external_entities[name] = declaration
        end
      end

      def skip_declaration(source, pos)
        quote = nil
        while pos < source.length
          char = source[pos]
          if quote
            quote = nil if char == quote
          elsif QUOTE_CHARS.include?(char)
            quote = char
          elsif char == ">"
            return pos + 1
          end
          pos += 1
        end
        pos
      end

      def expand_parameter_entity(name, base, external, depth)
        declaration = @parameter_entities[name]
        return if declaration.nil?
        if @expanding_parameters.include?(name)
          raise CatalogError.new(
            "recursive parameter entity %#{name};",
            reason: :resource_error,
          )
        end

        @expanding_parameters.push(name)
        begin
          if declaration[:kind] == :internal
            scan_dtd(declaration[:value].to_s,
                     declaration[:base] || base,
                     external: external, depth: depth + 1)
          else
            location = entity_location(declaration)
            if URIUtils.network_uri?(location)
              content = read_remote_location(
                location, "parameter entity %#{name};"
              )
              scan_remote_dtd(content, location, depth: depth + 1)
            else
              content = read_local_location(
                location, "parameter entity %#{name};"
              )
              scan_dtd(content, location, external: external,
                                          depth: depth + 1)
            end
          end
        ensure
          @expanding_parameters.pop
        end
      end

      def expand_remote_parameter_entity(name, base, depth)
        declaration = @remote_parameter_entities[name] ||
          @parameter_entities[name]
        return if declaration.nil?
        if @expanding_parameters.include?(name)
          raise CatalogError.new(
            "recursive parameter entity %#{name};",
            reason: :resource_error,
          )
        end

        @expanding_parameters.push(name)
        begin
          if declaration[:kind] == :internal
            scan_remote_dtd(declaration[:value].to_s,
                            declaration[:base] || base, depth: depth + 1)
          else
            location = remote_entity_location(declaration)
            content = read_remote_location(
              location, "parameter entity %#{name};"
            )
            scan_remote_dtd(content, location, depth: depth + 1)
          end
        ensure
          @expanding_parameters.pop
        end
      end

      # -- external entity expansion -----------------------------------

      def expand_body_entities(text, depth = 0)
        if depth > MAX_DEPTH
          raise CatalogError.new(
            "external entity nesting limit exceeded",
            reason: :resource_error,
          )
        end
        source = text.to_s
        out = +""
        pos = 0
        length = source.length
        while pos < length
          if source[pos, 4] == "<!--"
            close = source.index("-->", pos + 4)
            finish = close ? close + 3 : length
            out << source[pos...finish]
            pos = finish
          elsif source[pos, 9] == "<![CDATA["
            close = source.index("]]>", pos + 9)
            finish = close ? close + 3 : length
            out << source[pos...finish]
            pos = finish
          elsif source[pos, 2] == "<?"
            close = source.index("?>", pos + 2)
            finish = close ? close + 2 : length
            out << source[pos...finish]
            pos = finish
          elsif source[pos] == "&"
            amp = expand_entity_reference(source, pos, depth)
            if amp
              out << amp[:text]
              pos = amp[:finish]
            else
              out << source[pos]
              pos += 1
            end
          else
            next_pos = source.index(Moxml::RactorLocal.regexp(/[<&]/),
                                    pos + 1)
            finish = next_pos || length
            out << source[pos...finish]
            pos = finish
          end
        end
        out
      end

      def expand_entity_reference(source, pos, depth)
        semi = source.index(";", pos + 1)
        return nil unless semi

        name = source[(pos + 1)...semi]
        return nil unless name.match?(Moxml::RactorLocal.regexp(ENTITY_NAME_RE))
        return nil unless @external_entities.key?(name) ||
          @remote_external_entities.key?(name)

        { text: expand_entity(name, depth), finish: semi + 1 }
      end

      def expand_entity(name, depth)
        if @external_entities.key?(name)
          expand_local_entity(name, depth)
        elsif @remote_external_entities.key?(name)
          expand_remote_entity(name, depth)
        else
          "&#{name};"
        end
      end

      def expand_local_entity(name, depth)
        check_entity_depth!(depth)
        declaration = @external_entities[name]
        return "&#{name};" unless declaration
        if @expanding_entities.include?(name)
          raise CatalogError.new(
            "recursive external entity &#{name};",
            reason: :resource_error,
          )
        end

        location = entity_location(declaration)
        content = if URIUtils.network_uri?(location)
                    read_remote_location(location,
                                         "external entity &#{name};")
                  else
                    read_local_location(location,
                                        "external entity &#{name};")
                  end
        expand_entity_content(name, content, depth)
      end

      def expand_remote_entity(name, depth)
        check_entity_depth!(depth)
        declaration = @remote_external_entities[name]
        return "&#{name};" unless declaration
        if @expanding_entities.include?(name)
          raise CatalogError.new(
            "recursive external entity &#{name};",
            reason: :resource_error,
          )
        end

        location = remote_entity_location(declaration)
        content = read_remote_location(location, "external entity &#{name};")
        expand_entity_content(name, content, depth)
      end

      def expand_entity_content(name, content, depth)
        @expanded_bytes += content.bytesize
        if @expanded_bytes > MAX_EXPANDED_BYTES
          raise CatalogError.new(
            "external entity expansion limit exceeded",
            reason: :resource_error,
          )
        end

        @expanding_entities.push(name)
        begin
          expand_body_entities(content, depth + 1)
        ensure
          @expanding_entities.pop
        end
      end

      def check_entity_depth!(depth)
        return unless depth > MAX_DEPTH

        raise CatalogError.new(
          "external entity nesting limit exceeded",
          reason: :resource_error,
        )
      end

      def entity_location(declaration)
        system_id = declaration[:system_id]
        public_id = declaration[:public_id]
        mapped = @resolver.resolve_external(public_id: public_id,
                                            system_id: system_id)
        return mapped if mapped
        if system_id.nil? || system_id.empty?
          raise CatalogError.new(
            "cannot resolve external entity (public: #{public_id.inspect})",
            reason: :resource_error,
          )
        end

        base = declaration[:base]
        absolute = base ? URIUtils.resolve(system_id, base) : system_id
        if base && absolute && absolute != system_id
          mapped_abs = @resolver.resolve_external(public_id: public_id,
                                                  system_id: absolute)
          return mapped_abs if mapped_abs
        end
        location = fetchable_location(absolute)
        unless location
          raise CatalogError.new(
            "cannot resolve external entity (system: #{system_id.inspect})",
            uri: system_id, reason: :resource_error,
          )
        end
        location
      end

      def remote_entity_location(declaration)
        system_id = declaration[:system_id]
        public_id = declaration[:public_id]
        mapped = @resolver.resolve_external(public_id: public_id,
                                            system_id: system_id)
        return mapped if mapped && URIUtils.network_uri?(mapped)

        raise remote_local_access_error(mapped, system_id) if mapped
        if system_id.nil? || system_id.empty?
          raise CatalogError.new(
            "cannot resolve external entity (public: #{public_id.inspect})",
            reason: :resource_error,
          )
        end

        base = declaration[:base]
        absolute = base ? URIUtils.resolve(system_id, base) : system_id
        if base && absolute && absolute != system_id
          mapped_abs = @resolver.resolve_external(public_id: public_id,
                                                  system_id: absolute)
          if mapped_abs
            return mapped_abs if URIUtils.network_uri?(mapped_abs)

            raise remote_local_access_error(mapped_abs, system_id)
          end
        end
        unless URIUtils.network_uri?(absolute)
          raise remote_local_access_error(absolute, system_id)
        end

        absolute
      end

      def remote_local_access_error(location, system_id)
        CatalogError.new(
          "remote content may not resolve local resource " \
          "#{location.inspect} (system: #{system_id.inspect})",
          uri: system_id, reason: :local_file_disabled,
        )
      end

      # Only file and http(s) locations can be read; an unmapped URN
      # or other scheme is an unresolved reference.
      def fetchable_location(location)
        return nil if location.nil?
        return location if URIUtils.file_uri?(location)
        return location if URIUtils.network_uri?(location)

        return nil if URIUtils.has_scheme?(location)

        URIUtils.path_to_file_uri(File.expand_path(location))
      end

      # -- DOCTYPE rebuilding ------------------------------------------

      def merge_internal_subset(internal, appended)
        parts = []
        original = internal.to_s.strip
        parts << original unless original.empty?
        parts << appended unless appended.to_s.empty?
        parts.join("\n")
      end

      def build_doctype(name, merged_internal)
        if merged_internal.empty?
          "<!DOCTYPE #{name}>"
        else
          "<!DOCTYPE #{name} [\n#{merged_internal}\n]>"
        end
      end

      def serialize_declaration(name, declaration)
        value = declaration[:value].to_s
        delimiter = if value.include?('"') && !value.include?("'")
                      "'"
                    else
                      '"'
                    end
        escaped = delimiter == '"' ? value.gsub('"', "&#34;") : value.gsub("'", "&#39;")
        "<!ENTITY #{name} #{delimiter}#{escaped}#{delimiter}>"
      end
    end
  end
end
