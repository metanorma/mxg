# frozen_string_literal: true

require "pathname"

module NextGraph
  # metanorma.preprocess-documents — expand every document in a
  # metanorma:document-set@1 through the real Metanorma/LutaML
  # preprocessors bound to the graph's Expressir collection.
  class MetanormaPreprocessDocuments < GraphProcessAction
    method_name "preprocess-documents"

    # The staged-figure contract identity: preprocess-documents records the
    # figure copies it staged (snapshots for cached-upstream compiles), so
    # an entry produced before the record existed is re-preprocessed (#131).
    def self.cache_variant(_workspace)
      StagedFigures::CACHE_VARIANT
    end

    def call
      documents = inputs.fetch("documents")
      collection = ExpressirCollection.rehydrate(inputs.fetch("collection")) or
        raise GraphActionError, "metanorma.preprocess-documents: collection has no content"
      children = Array(documents.children)
      raise GraphActionError, "metanorma.preprocess-documents: document set is empty" if children.empty?

      preprocessor = MetanormaDocumentPreprocessor.new(collection: collection)
      output_children = children.map do |child|
        relative = relative_path(child, documents)
        out = File.join(step_dir, relative)
        original_path = child.path
        base_dir = if process.args["base_dir"]
                     File.expand_path(process.args["base_dir"], workspace.sample)
                   else
                     File.dirname(original_path)
                   end
        schema_id = child.attributes["schema_id"]
        text = preprocess_child(preprocessor, child, collection, out, base_dir)
        copy_sidecars(child.path, out) unless schema_id
        GraphModel.new(id: "#{result_id}/#{child.id}",
                       kind: child.kind, path: out, content: text,
                       attributes: child.attributes, aliases: child.aliases,
                       needs: child.needs, provides: child.provides,
                       provenance: provenance)
      end

      provides = output_children.flat_map(&:provides).uniq do |provide|
        [provide.reference.class, provide.reference.namespace, provide.reference.id]
      end
      GraphModel.new(id: result_id, kind: result_kind,
                     root: step_dir, content: output_children,
                     children: output_children,
                     provides: provides,
                     attributes: documents.attributes,
                     aliases: documents.aliases,
                     provenance: provenance)
    end

    private

    def copy_sidecars(source, out)
      require "fileutils"
      dir = File.dirname(source)
      return unless File.directory?(dir)

      Dir.children(dir).each do |name|
        next if name == File.basename(source)

        src = File.join(dir, name)
        next unless File.file?(src)

        dest = File.join(File.dirname(out), name)
        FileUtils.mkdir_p(File.dirname(dest))
        FileUtils.cp(src, dest)
      end
    end

    def preprocess_child(preprocessor, child, collection, out, base_dir)
      schema_id = child.attributes["schema_id"]
      path = workspace.prepared_source(child.path)
      unless schema_id
        return preprocessor.preprocess(path, out_path: out, base_dir: base_dir)
      end

      require "expressir"
      schema = Array(collection.schemas).find { |candidate| candidate.id == schema_id }
      unless schema
        return preprocessor.preprocess(path, out_path: out, base_dir: base_dir)
      end

      filtered = Expressir::Model::Repository.new(schemas: [schema])
      MetanormaDocumentPreprocessor.new(collection: filtered)
        .preprocess(path, out_path: out, base_dir: base_dir)
    end

    def relative_path(child, documents)
      if documents.root && child.path
        Pathname.new(child.path).relative_path_from(Pathname.new(documents.root)).to_s
      else
        child.attributes["relative_path"] ||
          "#{child.attributes["schema_id"]}/#{File.basename(child.path)}"
      end
    end
  end
end
