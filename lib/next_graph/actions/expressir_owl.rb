# frozen_string_literal: true

module NextGraph
  # expressir.owl — project an Expressir collection into OWL/Turtle: one
  # ontology per schema under its category directory, or (with corpus) the
  # combined corpus ontology plus the schema ontologies it imports.
  class ExpressirOwl < GraphProcessAction
    method_name "owl"

    def call
      collection = inputs.fetch("collection")
      repository = collection.content or
        raise GraphActionError, "expressir.owl: collection has no content"
      urn = process.args["urn"].to_s
      raise GraphActionError, "expressir.owl: urn is required" if urn.empty?

      corpus = ExpressCorpus::Corpus.from_repositories([repository])
      root = File.join(step_dir, "owl")
      written = ExpressCorpus::Export.new(
        corpus: corpus, output_dir: root, profile: action_profile
      ).write_owl(urn: urn, corpus: process.args["corpus"] == true)
      children = written.map { |file| file_model(file) }
      GraphModel.new(id: result_id, kind: result_kind,
                     root: root, content: children, children: children,
                     attributes: GraphRecord.new([["attachment_root", "owl"]]),
                     provenance: provenance)
    rescue ExpressCorpus::Error => e
      raise GraphActionError, "expressir.owl: #{e.message}"
    end

    private

    def action_profile
      profile = process.args["profile"].to_s
      profile.empty? ? "iso10303" : profile
    end

    def file_model(file)
      GraphModel.new(id: "#{result_id}/#{file.relative_path}",
                     kind: file.kind, path: file.path, content: file.content,
                     attributes: GraphRecord.new([
                                                   ["relative_path", file.relative_path]
                                                 ]),
                     provenance: provenance)
    end
  end
end
