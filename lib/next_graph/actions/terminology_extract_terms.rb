# frozen_string_literal: true

module NextGraph
  # terminology.extract-terms — extract every EXPRESS declaration of the
  # schema manifest into Glossarist v3 concept documents under the output
  # directory (the concept dataset the document build and browser consume).
  class TerminologyExtractTerms < TerminologyAction
    method_name "extract-terms"

    def call
      manifest = inputs.fetch("manifest")
      output = arg("out") ? resolve_path(arg("out")) : File.join(step_dir, "concepts")
      collections = Terminology::TermExtractor.new(
        model_path(manifest, "schema manifest"),
        output,
        urn: required_arg("urn"),
        language_code: arg("language_code") || "eng",
        profile: arg("profile") || "iso10303",
        edition: arg("edition"),
        language_codes: arg("language_codes"),
      ).call
      count = collections.sum(&:size)

      GraphModel.new(
        id: result_id, kind: result_kind, root: output, path: output,
        content: collections,
        attributes: GraphRecord.new([
                                      ["concept_count", count],
                                      ["schema_count", collections.size],
                                    ]),
        provenance: provenance,
      )
    end
  end
end
