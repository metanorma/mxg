# frozen_string_literal: true

module NextGraph
  # terminology.generate-register — generate the hierarchical register.yaml
  # (Glossarist::DatasetRegister) from the schema manifest.
  class TerminologyGenerateRegister < TerminologyAction
    method_name "generate-register"

    def call
      manifest = inputs.fetch("manifest")
      output = output_directory(default: step_dir)
      register = Terminology::RegisterManifestGenerator.new(
        model_path(manifest, "schema manifest"),
        output,
        urn: required_arg("urn"),
        id: required_arg("id"),
        ref: required_arg("ref"),
        language_code: arg("language_code") || "eng",
        owner: arg("owner") || Terminology::RegisterManifestGenerator::DEFAULT_OWNER,
        profile: arg("profile") || "iso10303",
        year: arg("year"),
        supersedes: arg("supersedes"),
        edition: arg("edition"),
      ).generate

      GraphModel.new(
        id: result_id, kind: result_kind,
        path: File.join(output, "register.yaml"),
        root: output, content: register,
        attributes: GraphRecord.new([
                                      ["section_count", register.sections.size],
                                    ]),
        provenance: provenance,
      )
    end
  end
end
