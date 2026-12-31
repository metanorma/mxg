# frozen_string_literal: true

module NextGraph
  # expressir.export — export the plain EXPRESS source of every schema in
  # an Expressir collection into a schema set rooted at
  # <step_dir>/plain_schemas. The export directory layout is driven by the
  # schema profile and its category table (SchemaCategory): each schema
  # lands in <category directory>/<source parent directory>/<source
  # basename>, e.g. resources/topology_schema/topology_schema.exp or
  # applications/ap_gizmo/ap_gizmo_arm.exp. Standalone schemas (the
  # generic and IFC profiles) keep the export root.
  class ExpressirExport < GraphProcessAction
    method_name "export"

    def call
      require "expressir"
      require "fileutils"

      collection = inputs.fetch("collection")
      repository = collection.content or
        raise GraphActionError, "expressir.export: collection has no content"
      source_root = export_source_root(repository)
      profile = SchemaProfile.fetch(process.args["profile"])
      root = File.join(step_dir, "plain_schemas")
      children = repository.schemas.map do |schema|
        export_schema(schema, repository, source_root, root, profile)
      end

      GraphModel.new(id: result_id, kind: result_kind,
                     root: root, content: children, children: children,
                     attributes: GraphRecord.new([
                                                   ["attachment_root", "plain_schemas"],
                                                   ["profile", profile.id]
                                                 ]),
                     provenance: provenance)
    end

    private

    def export_source_root(repository)
      arg = process.args["source_root"]
      return nil unless arg

      path = File.expand_path(arg, workspace.sample)
      return path if File.directory?(path)

      workspace.resolve_data_path(arg)
    end

    def export_schema(schema, repository, source_root, root, profile)
      source = schema.file || source_path_for(repository, schema)
      category = SchemaCategory.for_schema(id: schema.id, path: source,
                                           profile: profile)
      relative = relative_export_path(schema, source, category)
      out = File.join(root, relative)
      FileUtils.mkdir_p(File.dirname(out))
      content = "#{schema.format(no_remarks: true, keep_untagged_remarks: true)}\n"
      File.write(out, content)

      GraphModel.new(id: "#{result_id}/#{schema.id}",
                     kind: "file:exp", path: out, content: content,
                     attributes: GraphRecord.new([
                                                   ["schema_id", schema.id],
                                                   ["relative_path", relative],
                                                   ["category", category.id],
                                                   ["display_name",
                                                    SchemaNaming.display_name(schema.id, profile: profile)]
                                                 ]),
                     provenance: provenance)
    end

    def source_path_for(repository, schema)
      file = Array(repository.files).find { |f| Array(f.schemas).include?(schema) }
      file&.path
    end

    def relative_export_path(schema, source, category)
      basename = source ? File.basename(source) : "#{schema.id}.exp"
      parent = source ? File.basename(File.dirname(source)) : schema.id
      parts = []
      parts << category.directory unless category.directory == "."
      parts << parent if parent && !parent.empty? && parent != "." && parent != File::SEPARATOR
      parts << basename
      File.join(*parts)
    end
  end
end
