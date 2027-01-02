# frozen_string_literal: true

module NextGraph
  # The terminology processor (#78/#79): the ISO 10303-2 concept dataset
  # pipeline and its distribution surface — schema manifest generation,
  # concept extraction, register generation, translation overlay, URN
  # artifact resolution, GCR packaging and the part2 gates.
  class TerminologyProcessor < Processor
    processor_name "terminology"
    actions TerminologyGenerateSchemas, TerminologyExtractTerms,
            TerminologyGenerateRegister, TerminologyIngestTranslations,
            TerminologyResolve, TerminologyPackageGcr, TerminologyDatasetGate,
            TerminologyTermReferenceGate
  end
end
