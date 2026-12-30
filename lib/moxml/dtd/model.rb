# frozen_string_literal: true

module Moxml
  module DTD
    # Where a declaration or finding came from: 1-based line/column in the
    # containing DTD entity, and the file name for external resources.
    Location = Struct.new(:line, :column, :file, keyword_init: true) do
      def self.from(line:, column:, file: nil)
        new(line: line, column: column, file: file)
      end
    end

    # One element type declaration.
    class ElementDecl
      attr_reader :name, :content_type, :model, :mixed_names, :location,
                  :external

      def initialize(name:, content_type:, model: nil, mixed_names: [],
                     location: nil, external: false)
        @name = name
        @content_type = content_type
        @model = model
        @mixed_names = mixed_names.freeze
        @location = location
        @external = external
      end
    end

    # One attribute definition (effective first binding).
    class AttDef
      TOKENIZED_TYPES = %i[
        id idref idrefs entity entities nmtoken nmtokens notation enumeration
      ].freeze

      attr_reader :element, :name, :type, :enumeration, :default_kind,
                  :default_value, :location, :external
      attr_accessor :normalized_default

      def initialize(element:, name:, type:, enumeration: nil,
                     default_kind: :implied, default_value: nil,
                     location: nil, external: false) # rubocop:disable Metrics/ParameterLists
        @element = element
        @name = name
        @type = type
        @enumeration = enumeration&.freeze
        @default_kind = default_kind
        @default_value = default_value
        @location = location
        @external = external
      end

      def tokenized?
        TOKENIZED_TYPES.include?(type)
      end

      def default?
        %i[fixed default].include?(default_kind)
      end

      def fixed?
        default_kind == :fixed
      end
    end

    # One general or parameter entity declaration.
    class EntityDecl
      attr_reader :name, :parameter, :value, :external_entity, :system_id,
                  :public_id, :ndata, :location, :origin_external, :base_uri

      def initialize(name:, parameter: false, value: nil,
                     external_entity: false, system_id: nil,
                     public_id: nil, ndata: nil, location: nil,
                     origin_external: false, base_uri: nil) # rubocop:disable Metrics/ParameterLists
        @name = name
        @parameter = parameter
        @value = value
        @external_entity = external_entity
        @system_id = system_id
        @public_id = public_id
        @ndata = ndata
        @location = location
        @origin_external = origin_external
        @base_uri = base_uri
      end

      def external?
        external_entity
      end

      def unparsed?
        !ndata.nil?
      end
    end

    # One notation declaration.
    class NotationDecl
      attr_reader :name, :system_id, :public_id, :location, :external

      def initialize(name:, system_id: nil, public_id: nil, location: nil,
                     external: false)
        @name = name
        @system_id = system_id
        @public_id = public_id
        @location = location
        @external = external
      end
    end

    # The DTD's declaration tables and parse findings. Declarations are
    # first-binding-wins across the internal subset and the external
    # subset (the internal subset is parsed first).
    class Model
      attr_reader :elements, :attributes, :entities, :parameter_entities,
                  :notations, :findings
      attr_accessor :doctype_name, :public_id, :system_id,
                    :internal_subset, :external_subset, :external_subset_path,
                    :doctype_location

      def initialize
        @elements = {}
        @attributes = {}
        @entities = {}
        @parameter_entities = {}
        @notations = {}
        @findings = []
      end

      def element(name)
        @elements[name]
      end

      def attributes_for(name)
        @attributes[name] || {}
      end

      def add_finding(finding)
        @findings << finding
        finding
      end
    end
  end
end
