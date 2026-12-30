# frozen_string_literal: true

module NextGraph
  module AdhocLml
    # Registers the adhoc output serializations with the existing
    # serializer/artifact registries: the AdhocLmlModel OutputModel
    # definition and the adhoc-json / adhoc-yaml / adhoc-xml artifact
    # kinds (generated from the model declaration, through the compiled
    # lutaml-model class). Additive registration — no engine change.
    module Registration
      OUTPUT_MODEL = "AdhocLmlModel"

      SERIALIZERS = {
        "adhoc-json" => {
          serializer: JsonSerializer,
          serializer_name: "NextGraph::AdhocLml::JsonSerializer",
          description: "Adhoc LML node instances serialized to JSON",
        },
        "adhoc-yaml" => {
          serializer: YamlSerializer,
          serializer_name: "NextGraph::AdhocLml::YamlSerializer",
          description: "Adhoc LML node instances serialized to YAML",
        },
        "adhoc-xml" => {
          serializer: XmlSerializer,
          serializer_name: "NextGraph::AdhocLml::XmlSerializer",
          description: "Adhoc LML node instances serialized to XML",
        },
      }.freeze

      module_function

      def register!
        register_output_model!
        register_artifact_kinds!
        true
      end

      def register_output_model!
        return if OutputModels.lookup(OUTPUT_MODEL)

        OutputModels.register(
          OutputModelDefinition.new(
            name: OUTPUT_MODEL,
            description: "Adhoc LML node documents: user-defined node family instances " \
                         "serialized through their declaration-generated lutaml-model classes",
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
              serializer_name: item[:serializer_name],
              description: item[:description],
              serializer: lambda do |model, asset_files|
                serializer_class.new(model, asset_files: asset_files)
              end,
            )
          )
        end
      end
    end
  end
end
