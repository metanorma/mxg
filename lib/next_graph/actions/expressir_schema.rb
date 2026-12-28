# frozen_string_literal: true

module NextGraph
  # expressir.schema — find one schema in the Expressir collection by id
  # and expose it as a typed schema model.
  class ExpressirSchema < GraphProcessAction
    method_name "schema"

    def call
      collection = inputs.fetch("collection")
      repository = collection.content or
        raise GraphActionError, "expressir.schema: collection has no content"
      schema_id = process.args["schema_id"]
      schema = repository.schemas.find { |candidate| candidate.id == schema_id }
      unless schema
        raise GraphActionError, "expressir.schema: schema #{schema_id.inspect} not found in collection"
      end

      GraphModel.new(id: result_id, kind: process.method.output_kind,
                     content: schema, provenance: provenance)
    end
  end
end
