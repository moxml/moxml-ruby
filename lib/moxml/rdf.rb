# frozen_string_literal: true

module Moxml
  # RDF 1.2 dataset face (moxml#1003): blocked on the RDF engine
  # (leptris/reptirs#1 bootstrap, leptris/reptirs#2 RDF dataset model
  # and syntax parsers: N-Quads, N-Triples, Turtle, TriG, RDF/XML,
  # JSON-LD). The surface is declared so callers get the model's named
  # loud degradation — Moxml::NotImplementedError with `feature: :rdf`
  # — instead of a missing-constant error, and
  # `Moxml::Formats.capabilities[:rdf]` reports false.
  #
  # The committed contract once the engine ships: parsing yields the
  # RDF 1.2 dataset model (named graphs, IRIs, blank nodes, literals
  # with language/datatype, RDF-star quoted triples), canonical N-Quads
  # bytes stay canon's RDFC-1.0 lane, and no network fetch happens by
  # default.
  module RDF
    # The engine blockers named by every loud refusal.
    BLOCKER = "leptris/reptirs#1 (RDF engine bootstrap) and " \
              "leptris/reptirs#2 (RDF dataset model and syntax parsers)"

    # The syntax names the face will accept (N-Quads is the canon
    # canonicalization lane's input format).
    FORMATS = %i[nquads ntriples turtle trig rdfxml].freeze

    module_function

    # Parses +input+ in +format+ (:nquads, :ntriples, :turtle, :trig,
    # :rdfxml or :jsonld) to an RDF dataset. Blocked.
    def parse(_input, format: nil, **_options)
      raise blocked("RDF syntax parsing (#{format || 'dataset'})")
    end

    # N-Quads convenience entry (the RDFC-1.0 lane's format). Blocked.
    def parse_nquads(input, **options)
      parse(input, format: :nquads, **options)
    end

    def blocked(operation)
      Moxml::NotImplementedError.new(
        "#{operation} requires the engine's RDF dataset model and " \
        "syntax parsers (#{BLOCKER})",
        feature: :rdf,
      )
    end
  end
end
