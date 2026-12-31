# frozen_string_literal: true

module NextGraph
  module Interop
    # Registers the interop outputs with the existing registries: the
    # InteropModel OutputModel definition, the artifact kinds
    # (interop-jsonld, interop-turtle, interop-ntriples) and the
    # `interop-map` derive transform. Additive registration — no engine
    # change.
    module Registration
      OUTPUT_MODEL = "InteropModel"

      SERIALIZERS = {
        "interop-jsonld" => {
          serializer: JsonLdSerializer,
          serializer_name: "NextGraph::Interop::JsonLdSerializer",
          media_type: "application/ld+json",
          description: "Interop RDF output as JSON-LD (declarative SKOS/QUDT/OM/ODRL/CITO mappings)",
        },
        "interop-turtle" => {
          serializer: TurtleSerializer,
          serializer_name: "NextGraph::Interop::TurtleSerializer",
          media_type: "text/turtle",
          description: "Interop RDF output as deterministic prefixed Turtle",
        },
        "interop-ntriples" => {
          serializer: NTriplesSerializer,
          serializer_name: "NextGraph::Interop::NTriplesSerializer",
          media_type: "application/n-triples",
          description: "Interop RDF output as deterministic N-Triples",
        },
      }.freeze

      module_function

      def register!
        register_output_model!
        register_artifact_kinds!
        register_serializer_bindings!
        register_transform!
        true
      end

      def register_output_model!
        return if OutputModels.lookup(OUTPUT_MODEL)

        OutputModels.register(
          OutputModelDefinition.new(
            name: OUTPUT_MODEL,
            description: "Interop projection OutputModel: mapped resources, RDF triples " \
                         "and vocabulary prefixes rendered as JSON-LD/Turtle/N-Triples",
            model_kinds: [],
            serializers: SERIALIZERS.values.map { |item| item[:serializer_name] },
          )
        )
      end

      def register_artifact_kinds!
        SERIALIZERS.each do |name, item|
          next if ArtifactKinds.lookup(name)

          serializer_class = item[:serializer]
          ArtifactKinds.register(
            ArtifactKind.new(
              name: name,
              output_model: OUTPUT_MODEL,
              profile_kind: "interop",
              serializer_name: item[:serializer_name],
              description: item[:description],
              serializer: lambda do |model, asset_files|
                serializer_class.new(model, asset_files: asset_files)
              end,
            )
          )
        end
      end

      # the OutputModel → serializer registry bindings of the interop output
      # model: every serializer the InteropModel definition names resolves
      # through the registry
      def register_serializer_bindings!
        SERIALIZERS.each do |name, item|
          next if OutputModels::SerializerRegistry.lookup(item[:serializer_name])

          serializer_class = item[:serializer]
          OutputModels::SerializerRegistry.register(
            name: item[:serializer_name],
            output_model: OUTPUT_MODEL,
            format: name,
            aliases: [name],
            artifact_kinds: [name],
            media_type: item[:media_type],
            description: item[:description],
            serializer: lambda do |model, **options|
              serializer_class.new(model,
                                   asset_files: options[:asset_files] || {})
            end,
          )
        end
      end

      def register_transform!
        return if Projection::Transforms.lookup(Transform::NAME)

        Projection::Transforms.register(Transform::NAME, Transform)
      end
    end
  end
end
