# frozen_string_literal: true

module NextGraph
  # expressir.collection — parse an EXPRESS schema manifest into the
  # Expressir repository (the collection of schemas the manifest declares).
  class ExpressirCollection < GraphProcessAction
    method_name "collection"

    def call
      require "expressir"

      manifest = inputs.fetch("manifest")
      path = manifest.path or raise GraphActionError, "expressir.collection: manifest has no file"
      schema_manifest = Expressir::SchemaManifest.from_file(path)
      paths = schema_manifest.schemas.map { |entry| entry.path.to_s }
      repository = if paths.empty?
                     Expressir::Model::Repository.new
                   else
                     Expressir::Express::Parser.from_files(paths)
                   end
      GraphModel.new(id: result_id, kind: process.method.output_kind,
                     content: repository, path: path, provenance: provenance)
    end
  end
end
