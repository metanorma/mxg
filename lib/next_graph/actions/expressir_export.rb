# frozen_string_literal: true

require "pathname"

module NextGraph
  # expressir.export — export the plain EXPRESS source of every schema in
  # an Expressir collection into a schema set rooted at
  # <step_dir>/plain_schemas, preserving the schema source layout below the
  # configured source root.
  class ExpressirExport < GraphProcessAction
    method_name "export"

    def call
      require "expressir"
      require "fileutils"

      collection = inputs.fetch("collection")
      repository = collection.content or
        raise GraphActionError, "expressir.export: collection has no content"
      source_root = export_source_root(repository)
      root = File.join(step_dir, "plain_schemas")
      children = repository.schemas.map do |schema|
        export_schema(schema, repository, source_root, root)
      end

      GraphModel.new(id: result_id, kind: process.method.output_kind,
                     root: root, content: children, children: children,
                     attributes: GraphRecord.new([["attachment_root", "plain_schemas"]]),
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

    def export_schema(schema, repository, source_root, root)
      source = schema.file || source_path_for(repository, schema)
      relative = relative_export_path(schema, source, source_root)
      out = File.join(root, relative)
      FileUtils.mkdir_p(File.dirname(out))
      content = "#{schema.format(no_remarks: true, keep_untagged_remarks: true)}\n"
      File.write(out, content)

      GraphModel.new(id: "#{result_id}/#{schema.id}",
                     kind: "file:exp", path: out, content: content,
                     attributes: GraphRecord.new([
                                                   ["schema_id", schema.id],
                                                   ["relative_path", relative]
                                                 ]),
                     provenance: provenance)
    end

    def source_path_for(repository, schema)
      file = Array(repository.files).find { |f| Array(f.schemas).include?(schema) }
      file&.path
    end

    def relative_export_path(schema, source, source_root)
      if source_root && source
        absolute = File.expand_path(source)
        root = File.expand_path(source_root)
        if absolute.start_with?("#{root}#{File::SEPARATOR}")
          return absolute.delete_prefix("#{root}#{File::SEPARATOR}")
        end
      end

      if source
        Pathname.new(source).relative_path_from(Pathname.new(File.dirname(source))).to_s
      else
        "#{schema.id}/#{schema.id}.exp"
      end
    end
  end
end
