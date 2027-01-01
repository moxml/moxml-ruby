# frozen_string_literal: true

module Moxml
  # JSON-LD 1.1/1.2 processor face (moxml#1003): blocked on the RDF
  # engine family (leptris/reptirs#1 bootstrap, leptris/reptirs#2
  # JSON-LD 1.1/1.2 processor). The surface is declared so callers get
  # the model's named loud degradation — Moxml::NotImplementedError
  # with `feature: :jsonld` — instead of a missing-constant error, and
  # `Moxml::Formats.capabilities[:jsonld]` reports false.
  #
  # The committed contract once the engine ships: expansion and toRdf
  # follow JSON-LD 1.1/1.2, never fetch a remote document by default
  # (an explicit loader hook is the only route to a context URL), and
  # errors carry the model's format taxonomy with source positions.
  module JSONLD
    # The engine blockers named by every loud refusal.
    BLOCKER = "leptris/reptirs#1 (RDF engine bootstrap) and " \
              "leptris/reptirs#2 (JSON-LD 1.1/1.2 processor)"

    module_function

    # Expands a JSON-LD document to the expanded form. Blocked.
    def expand(_input, **_options)
      raise blocked("JSON-LD expansion")
    end

    # Converts a JSON-LD document to an RDF dataset. Blocked.
    def to_rdf(_input, **_options)
      raise blocked("JSON-LD toRdf")
    end

    def blocked(operation)
      Moxml::NotImplementedError.new(
        "#{operation} requires the engine's JSON-LD 1.1/1.2 processor " \
        "(#{BLOCKER})",
        feature: :jsonld,
      )
    end
  end
end
