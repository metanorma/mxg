# frozen_string_literal: true

module NextGraph
  # terminology.ingest-translations — overlay translated localized-concept
  # entries onto a concept dataset (fields provided win, omitted fields
  # keep the source-language content, new languages get the UUIDv5 id).
  class TerminologyIngestTranslations < TerminologyAction
    method_name "ingest-translations"

    def call
      concepts = inputs.fetch("concepts")
      translations = inputs.fetch("translations")
      concepts_dir = directory_of(concepts, "concepts dataset")
      output_dir = arg("out") ? resolve_path(arg("out")) : concepts_dir
      applied = Terminology::TranslationIngester.new(
        concepts_dir: concepts_dir,
        translations: model_path(translations, "translations file"),
        output_dir: output_dir,
      ).ingest

      GraphModel.new(
        id: result_id, kind: result_kind, root: output_dir, path: output_dir,
        content: applied,
        attributes: GraphRecord.new([
                                      ["applied_count", applied.values.sum(&:size)],
                                      ["concept_count", applied.size],
                                    ]),
        provenance: provenance,
      )
    end
  end
end
