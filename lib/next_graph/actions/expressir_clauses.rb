# frozen_string_literal: true

module NextGraph
  # expressir.clauses — convert every schema in an Expressir collection
  # into one Metanorma AsciiDoc clause model.
  class ExpressirClauses < GraphProcessAction
    method_name "clauses"

    def call
      collection = inputs.fetch("collection")
      repository = collection.content or
        raise GraphActionError, "expressir.clauses: collection has no content"
      clauses = repository.schemas.map { |schema| ExpressirSchemaClause.new(schema) }
      text = clauses.map(&:text).join("\n\n")
      provides = clauses.flat_map(&:provides).uniq do |provide|
        [provide.reference.class, provide.reference.id]
      end
      GraphModel.new(id: result_id, kind: process.method.output_kind,
                     content: text, provides: provides, provenance: provenance)
    end
  end
end
