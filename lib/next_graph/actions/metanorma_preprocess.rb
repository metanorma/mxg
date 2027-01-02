# frozen_string_literal: true

module NextGraph
  # metanorma.preprocess — expand the document's LutaML/EXPRESS and
  # data2text template blocks through the real Metanorma/LutaML plugin
  # preprocessors, bound to the graph's Expressir collection, producing the
  # concrete AsciiDoc document model.
  class MetanormaPreprocess < GraphProcessAction
    method_name "preprocess"

    # The staged-figure contract identity: preprocess records the figure
    # copies it staged (snapshots for cached-upstream compiles), so an
    # entry produced before the record existed is re-preprocessed (#131).
    def self.cache_variant(_workspace)
      StagedFigures::CACHE_VARIANT
    end

    def call
      document = inputs.fetch("document")
      original_path = document.path or
        raise GraphActionError, "metanorma.preprocess: document has no file"
      path = workspace.prepared_source(original_path)
      collection = ExpressirCollection.rehydrate(inputs.fetch("collection")) or
        raise GraphActionError, "metanorma.preprocess: collection has no content"
      base_dir = if process.args["base_dir"]
                   File.expand_path(process.args["base_dir"], workspace.sample)
                 else
                   File.dirname(original_path)
                 end
      out = File.join(step_dir, File.basename(original_path))
      preprocessor = MetanormaDocumentPreprocessor.new(collection: collection)
      text = preprocessor.preprocess(path, out_path: out, base_dir: base_dir)
      source_id = document.attributes["source_id"].to_s
      source_id = document.id.to_s if source_id.empty?
      attributes = document.attributes.merge(
        GraphRecord.new([["source_id", source_id]]),
      )

      GraphModel.new(id: result_id, kind: result_kind,
                     content: text, path: out, source_path: original_path,
                     attributes: attributes, aliases: document.aliases,
                     provenance: provenance)
    end
  end
end
