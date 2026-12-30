# frozen_string_literal: true

module NextGraph
  # Interop projections (#44): declarative mappings from the projection
  # OutputModel to external vocabularies — RDF/JSON-LD/Turtle/N-Triples,
  # SKOS concepts, QUDT/OM units, ODRL/CITO/SPECIF statements, URN/DOI
  # identifiers and federated external identifiers. Mappings are data
  # (lutaml-model declarations, round-trippable through YAML/JSON); the
  # evaluator is pure and deterministic. Interop outputs are artifact kinds
  # of the projection language (interop-jsonld, interop-turtle,
  # interop-ntriples) and the `interop-map` derive transform is callable
  # from a projection definition.
  module Interop
    autoload :Vocabularies,      "next_graph/interop/vocabularies"
    autoload :KindPattern,       "next_graph/interop/mapping"
    autoload :Vocabulary,        "next_graph/interop/mapping"
    autoload :PropertyMapping,   "next_graph/interop/mapping"
    autoload :KindMapping,       "next_graph/interop/mapping"
    autoload :AddressTranslation, "next_graph/interop/mapping"
    autoload :StemRule,          "next_graph/interop/mapping"
    autoload :UnitMapping,       "next_graph/interop/mapping"
    autoload :LocaleMapping,     "next_graph/interop/mapping"
    autoload :LocalePolicy,      "next_graph/interop/mapping"
    autoload :IdentifierMinting, "next_graph/interop/mapping"
    autoload :FederationHook,    "next_graph/interop/mapping"
    autoload :Definition,        "next_graph/interop/definition"
    autoload :Diagnostics,       "next_graph/interop/diagnostics"
    autoload :Terms,             "next_graph/interop/output_model"
    autoload :IriTerm,           "next_graph/interop/output_model"
    autoload :Literal,           "next_graph/interop/output_model"
    autoload :Triple,            "next_graph/interop/output_model"
    autoload :Resource,          "next_graph/interop/output_model"
    autoload :OutputModel,       "next_graph/interop/output_model"
    autoload :Result,            "next_graph/interop/output_model"
    autoload :Validator,         "next_graph/interop/validator"
    autoload :Evaluator,         "next_graph/interop/evaluator"
    autoload :JsonLdSerializer,  "next_graph/interop/serializers"
    autoload :TurtleSerializer,  "next_graph/interop/serializers"
    autoload :NTriplesSerializer, "next_graph/interop/serializers"
    autoload :Transform,         "next_graph/interop/transform"
    autoload :Emission,          "next_graph/interop/emitter"
    autoload :Emitter,           "next_graph/interop/emitter"
    autoload :Registration,      "next_graph/interop/registration"

    FORMATS = {
      "json-ld" => JsonLdSerializer,
      "jsonld" => JsonLdSerializer,
      "json_ld" => JsonLdSerializer,
      "turtle" => TurtleSerializer,
      "ttl" => TurtleSerializer,
      "ntriples" => NTriplesSerializer,
      "n-triples" => NTriplesSerializer,
      "nt" => NTriplesSerializer,
    }.freeze

    class << self
      # evaluate the interop mapping over a projection result/output model
      # (or explicit entries)
      def evaluate(projection: nil, definition:, entries: nil, output_model: nil)
        Evaluator.new(
          definition: definition, projection: projection, entries: entries,
          output_model: output_model
        ).evaluate
      end

      # alias: map a projection (Result / OutputModel / entries) through an
      # interop definition
      def map(projection, definition:)
        evaluate(projection: projection, definition: definition)
      end

      # serialize an interop OutputModel/Result to bytes
      def emit(model, format: "json-ld", asset_files: {})
        output_model = model.is_a?(Result) ? model.output_model : model
        serializer_for(format).new(output_model, asset_files: asset_files).emit
      end

      # the pipeline/executor-facing emission API: evaluate a mapping over a
      # projection result/OutputModel and emit through the registered interop
      # artifact kinds
      def emitter(projection: nil, definition:, entries: nil, output_model: nil)
        Emitter.new(
          projection: projection, definition: definition, entries: entries,
          output_model: output_model
        )
      end

      # evaluate and emit one interop artifact (an Emission with bytes,
      # checksum, diagnostics and lineage)
      def emit_artifact(projection: nil, definition:, kind: "interop-jsonld",
                        asset_files: {}, entries: nil, output_model: nil)
        emitter(
          projection: projection, definition: definition, entries: entries,
          output_model: output_model
        ).emit(kind: kind, asset_files: asset_files)
      end

      def serializer_for(format)
        klass = FORMATS[format.to_s.downcase]
        return klass unless klass.nil?

        raise ArgumentError,
              "unknown interop output format #{format.inspect} " \
              "(supported: #{FORMATS.keys.sort.join(', ')})"
      end

      # register the interop output model, artifact kinds and transform
      def register!
        Registration.register!
      end
    end

    # register on load so projection definitions can declare interop emit
    # kinds and the interop-map derive transform without extra setup
    Registration.register!
  end
end
