# frozen_string_literal: true

module NextGraph
  # expressir.export — export the EXPRESS source of every schema in an
  # Expressir collection into a schema set rooted at
  # <step_dir>/plain_schemas. The export directory layout is driven by the
  # schema profile and its category table (SchemaCategory): each schema
  # lands in <category directory>/<source parent directory>/<source
  # basename>, e.g. resources/topology_schema/topology_schema.exp or
  # applications/ap_gizmo/ap_gizmo_arm.exp. Standalone schemas (the
  # generic and IFC profiles) keep the export root.
  #
  # Options: `annotations` keeps the remarks/comments (the annotated form),
  # `jobs` bounds the per-schema export worker pool, `zip` packages the
  # exported tree as <root>.zip, and `cache_dir` (or SUMA_SCHEMA_CACHE_DIR)
  # reuses generated output through the content-addressed SchemaCache.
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
      cache = schema_cache
      items = export_items(repository, source_root, profile)
      pool = WorkerPool.new(size: export_jobs)
      children = pool.map(items) do |item|
        export_schema(item, root, profile, cache)
      end
      create_zip(root) if process.args["zip"] == true

      GraphModel.new(id: result_id, kind: result_kind,
                     root: root, content: children, children: children,
                     attributes: GraphRecord.new([
                                                   ["attachment_root", "plain_schemas"],
                                                   ["profile", profile.id],
                                                   ["schema_cache_hits", cache.hits],
                                                   ["schema_cache_misses", cache.misses],
                                                 ]),
                     provenance: provenance)
    end

    private

    def schema_cache
      dir = process.args["cache_dir"]
      dir = File.expand_path(dir, workspace.sample) if dir
      SchemaCache.build(cache_dir: dir)
    end

    def export_jobs
      jobs = process.args["jobs"] || workspace.build_options.jobs
      jobs.nil? ? 1 : Integer(jobs)
    end

    def annotations?
      process.args["annotations"] == true
    end

    # The per-schema export work items: the schema, its source path, its
    # profile category and its output path below the export root.
    def export_items(repository, source_root, profile)
      repository.schemas.map do |schema|
        source = schema.file || source_path_for(repository, schema)
        category = SchemaCategory.for_schema(id: schema.id, path: source,
                                             profile: profile)
        {
          schema: schema,
          source: source,
          category: category,
          relative: relative_export_path(schema, source, category),
        }
      end
    end

    def export_source_root(repository)
      arg = process.args["source_root"]
      return nil unless arg

      path = File.expand_path(arg, workspace.sample)
      return path if File.directory?(path)

      workspace.resolve_data_path(arg)
    end

    def export_schema(item, root, profile, cache)
      schema = item[:schema]
      source = item[:source]
      category = item[:category]
      relative = item[:relative]
      out = File.join(root, relative)
      FileUtils.mkdir_p(File.dirname(out))
      content = schema_content(schema, source, cache)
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

    # The exported text: the annotated or plain form, reused from the
    # schema cache when the source is unchanged.
    def schema_content(schema, source, cache)
      source_text = source_text(source)
      if source_text && cache.persistent?
        cached = cache.fetch(source_text, annotations: annotations?)
        return cached unless cached.nil?
      end

      content = "#{format_schema(schema)}\n"
      if source_text && cache.persistent?
        cache.store(source_text, annotations: annotations?, content: content)
      end
      content
    end

    def format_schema(schema)
      if annotations?
        schema.format(no_remarks: false)
      else
        schema.format(no_remarks: true, keep_untagged_remarks: true)
      end
    end

    def source_text(source)
      return nil if source.nil? || !File.file?(source.to_s)

      File.read(source.to_s, encoding: "UTF-8")
    rescue SystemCallError
      nil
    end

    def create_zip(root)
      require "zip"

      zip_path = "#{root}.zip"
      File.delete(zip_path) if File.exist?(zip_path)
      Zip::File.open(zip_path, create: true) do |zipfile|
        Dir.glob(File.join(root, "**", "*")).sort.each do |file|
          next if File.directory?(file)

          relative = file.delete_prefix("#{root}#{File::SEPARATOR}")
          zipfile.add(relative, file)
        end
      end
      zip_path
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
