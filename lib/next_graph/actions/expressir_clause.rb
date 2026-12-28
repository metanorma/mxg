# frozen_string_literal: true

module NextGraph
  # expressir.clause — convert one Expressir schema model into its
  # Metanorma AsciiDoc clause model, with the schema's tagged remarks and
  # the object anchors it defines.
  class ExpressirClause < GraphProcessAction
    method_name "clause"

    def call
      schema = inputs.fetch("schema")
      content = schema.content or
        raise GraphActionError, "expressir.clause: schema has no content"
      clause = ExpressirSchemaClause.new(content)
      GraphModel.new(id: result_id, kind: process.method.output_kind,
                     content: clause.text, provides: clause.provides,
                     provenance: provenance)
    end
  end
end
