# frozen_string_literal: true

module NextGraph
  # expressir.jsonschema — project an Expressir collection into JSON Schema
  # 2020-12: one document per schema under its category directory, or
  # (with corpus) one combined corpus document embedding each schema as a
  # `$id`-bearing resource.
  class ExpressirJsonschema < GraphProcessAction
    method_name "jsonschema"

    def call
      collection = inputs.fetch("collection")
      repository = collection.content or
        raise GraphActionError,
              "expressir.jsonschema: collection has no content"
      urn = process.args["urn"]
      corpus = ExpressCorpus::Corpus.from_repositories([repository])
      root = File.join(step_dir, "jsonschema")
      written = ExpressCorpus::Export.new(
        corpus: corpus, output_dir: root, profile: action_profile
      ).write_jsonschema(urn: urn, corpus: process.args["corpus"] == true)
      children = written.map { |file| file_model(file) }
      GraphModel.new(id: result_id, kind: result_kind,
                     root: root, content: children, children: children,
                     attributes: GraphRecord.new([
                                                   ["attachment_root", "jsonschema"]
                                                 ]),
                     provenance: provenance)
    rescue ExpressCorpus::Error => e
      raise GraphActionError, "expressir.jsonschema: #{e.message}"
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
