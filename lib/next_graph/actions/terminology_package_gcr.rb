# frozen_string_literal: true

module NextGraph
  # terminology.package-gcr — package the concept dataset into the GCR
  # archive (metadata.yaml, register.yaml, concepts/) consumed by the
  # Glossarist Vocabulary Browser.
  class TerminologyPackageGcr < TerminologyAction
    method_name "package-gcr"

    def call
      concepts = inputs.fetch("concepts")
      register = inputs.fetch("register")
      output = output_directory(default: step_dir)
      paths = Terminology::GcrPackage.new(
        concepts_dir: directory_of(concepts, "concepts dataset"),
        register_file: register_path(register),
        shortname: required_arg("shortname"),
        version: required_arg("version"),
        title: required_arg("title"),
        description: required_arg("description"),
        created_at: parse_time(arg("created_at")),
      ).write(output)

      GraphModel.new(
        id: result_id, kind: result_kind, root: output, path: paths.first,
        content: paths,
        attributes: GraphRecord.new([["archives", paths]]),
        provenance: provenance,
      )
    end

    private

    def register_path(model)
      path = model.path || model.root
      path = File.join(path, "register.yaml") if File.directory?(path)
      path.to_s
    end
  end
end
