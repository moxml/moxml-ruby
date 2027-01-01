# frozen_string_literal: true

module Moxml
  # ShEx shape expression face (moxml#1004): engine-blocked on the RDF
  # engine family (leptris/reptirs#3 SHACL and ShEx shape parsing,
  # validation and introspection). The surface is declared so callers
  # get the model's named loud degradation — Moxml::NotImplementedError
  # with `feature: :shex` — instead of a missing-constant error.
  #
  # The committed contract once the engine ships: ShExC/ShExJ schema
  # parsing, validation results as structured findings and shape
  # introspection in the Schema IR v1 envelope consumed by canon.
  module ShEx
    # The engine blocker named by every loud refusal.
    BLOCKER = "leptris/reptirs#3 (SHACL and ShEx shape parsing, " \
              "validation and introspection)"

    module_function

    # Parses a ShEx schema. Blocked.
    def parse(_input, **_options)
      raise blocked("ShEx schema parsing")
    end

    # Validates a data graph against a ShEx schema. Blocked.
    def validate(_data, _schema = nil, **_options)
      raise blocked("ShEx validation")
    end

    # Introspects a ShEx schema. Blocked.
    def introspect(_input, **_options)
      raise blocked("ShEx introspection")
    end

    def blocked(operation)
      Moxml::NotImplementedError.new(
        "#{operation} requires the RDF engine's ShEx parser and " \
        "validator (#{BLOCKER})",
        feature: :shex,
      )
    end
  end
end
