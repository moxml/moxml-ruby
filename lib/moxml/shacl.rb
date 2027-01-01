# frozen_string_literal: true

module Moxml
  # SHACL shape face (moxml#1004): engine-blocked on the RDF engine
  # family (leptris/reptirs#3 SHACL and ShEx shape parsing, validation
  # and introspection). The surface is declared so callers get the
  # model's named loud degradation — Moxml::NotImplementedError with
  # `feature: :shacl` — instead of a missing-constant error.
  #
  # The committed contract once the engine ships: shape parsing (node
  # and property shapes, targets, paths, cardinality, constraints),
  # validation results as structured findings (focus node, path,
  # constraint component, severity, message) and shape introspection
  # in the Schema IR v1 envelope consumed by canon.
  module SHACL
    # The engine blocker named by every loud refusal.
    BLOCKER = "leptris/reptirs#3 (SHACL and ShEx shape parsing, " \
              "validation and introspection)"

    module_function

    # Parses a SHACL shapes graph. Blocked.
    def parse(_input, **_options)
      raise blocked("SHACL shape parsing")
    end

    # Validates a data graph against a shapes graph. Blocked.
    def validate(_data, _shapes = nil, **_options)
      raise blocked("SHACL validation")
    end

    # Introspects a SHACL shapes graph. Blocked.
    def introspect(_input, **_options)
      raise blocked("SHACL shape introspection")
    end

    def blocked(operation)
      Moxml::NotImplementedError.new(
        "#{operation} requires the RDF engine's SHACL shape parser " \
        "and validator (#{BLOCKER})",
        feature: :shacl,
      )
    end
  end
end
