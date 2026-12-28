# frozen_string_literal: true

module NextGraph
  # ceradoc.parse — the adoc source file → the ceradoc document model
  # (its include:: directives resolved when resolve_includes is on).
  class CeradocParse < CeradocDocumentAction
    method_name "parse"

    def call
      source = inputs.fetch("source")
      resolved, needs, provides, compile_path, source_path = parse_source_document(source)
      path = source.path
      attributes = source.attributes.merge(
        GraphRecord.new([["source_id", source_target_id(source)]]),
      )
      model = GraphModel.new(id: result_id, kind: process.method.output_kind,
                             content: resolved, path: compile_path,
                             source_path: source_path,
                             attributes: attributes, aliases: source.aliases,
                             needs: needs, provides: provides,
                             provenance: provenance)
      write_report(step_dir, document_report(model, path, resolved, needs, provides))
      model
    end

    private

    def document_report(model, path, resolved, needs, provides)
      GraphRecord.new([
                        ["kind", model.kind],
                        ["source", path],
                        ["element_counts", element_counts(resolved)],
                        ["needs", kind_counts(needs)],
                        ["provides", kind_counts(provides)]
                      ])
    end
  end
end
