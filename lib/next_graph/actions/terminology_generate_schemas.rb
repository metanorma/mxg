# frozen_string_literal: true

module NextGraph
  # terminology.generate-schemas — build an EXPRESS schema manifest from a
  # Metanorma site manifest (collection manifests → sibling schemas.yaml),
  # with an optional exclusion pattern for Long Form expansions. The
  # generation is the shared NextGraph::SchemaManifestGenerator (#109);
  # this action exposes it as a typed concept-dataset pipeline step.
  class TerminologyGenerateSchemas < TerminologyAction
    method_name "generate-schemas"

    def call
      Terminology.ensure_ready!
      site_manifest = inputs.fetch("site_manifest")
      output = arg("out") ? resolve_path(arg("out")) : File.join(step_dir, "schemas.yaml")
      path = NextGraph::SchemaManifestGenerator.new(
        model_path(site_manifest, "site manifest"),
        output,
        exclude_paths: arg("exclude_paths"),
      ).generate
      manifest = Expressir::SchemaManifest.from_file(path)

      GraphModel.new(
        id: result_id, kind: result_kind, path: path, content: manifest,
        attributes: GraphRecord.new([["schema_count", manifest.schemas.size]]),
        provenance: provenance,
      )
    end
  end
end
