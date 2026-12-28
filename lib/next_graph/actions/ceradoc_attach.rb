# frozen_string_literal: true

module NextGraph
  # ceradoc.attach — attach generated attachment models (for example the
  # EXPRESS schema clauses) to a document model at its declared anchor,
  # carrying the attachment's provides and needs into the document scope.
  class CeradocAttach < CeradocDocumentAction
    method_name "attach"

    def call
      document = inputs.fetch("document")
      attachments = Array(inputs.fetch("attachments"))
      needs = (document.needs + attachments.flat_map(&:needs)).uniq do |need|
        [need.reference.class, need.reference.id, need.clause]
      end
      provides = (document.provides + attachments.flat_map(&:provides) +
        document_alias_provides(document.content, document.aliases))
        .uniq do |provide|
          [provide.reference.class, provide.reference.id]
        end
      GraphModel.new(id: result_id, kind: process.method.output_kind,
                     content: document.content, path: document.path,
                     root: document.root, source_path: document.source_path,
                     attributes: document.attributes, aliases: document.aliases,
                     needs: needs, provides: provides,
                     children: [document, *attachments],
                     attach_to: document.attach_to, provenance: provenance)
    end
  end
end
