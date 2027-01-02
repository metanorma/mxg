# frozen_string_literal: true

module NextGraph
  # terminology.resolve — resolve schema/element tech: URNs, term: concept
  # URNs and the dataset URN to canonical JSON + static HTML artifacts at
  # URN-derived paths.
  class TerminologyResolve < TerminologyAction
    method_name "resolve"

    def call
      manifest = inputs.fetch("manifest")
      output = output_directory(default: step_dir)
      concepts = inputs["concepts"]
      register = inputs["register"]
      resolver = Terminology::UrnResolver.new(
        manifest_file: model_path(manifest, "schema manifest"),
        urn: arg("urn"),
        concepts_dir: concepts && dir_or_nil(concepts),
        register_file: register && file_or_nil(register),
      )
      count = resolver.write(output)

      GraphModel.new(
        id: result_id, kind: result_kind, root: output, path: output,
        content: resolver.artifacts,
        attributes: GraphRecord.new([["urn_count", count]]),
        provenance: provenance,
      )
    end

    private

    def dir_or_nil(model)
      [model.root, model.path].compact.map(&:to_s).find do |path|
        File.directory?(path)
      end
    end

    def file_or_nil(model)
      path = model.path || model.root
      return nil if path.to_s.empty?

      path = File.join(path, "register.yaml") if File.directory?(path)
      path.to_s
    end
  end
end
