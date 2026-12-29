# frozen_string_literal: true

module NextGraph
  # lutaml.express — EXPRESS schema source (.exp) → schema model.
  class LutamlExpress < GraphProcessAction
    method_name "express"

    def call
      require "expressir"

      source = inputs.fetch("source")
      path = source.path or
        raise GraphActionError, "lutaml.express: source model has no file"
      repository = Expressir::Express::Parser.from_file(path)
      schema = Array(repository.schemas).first or
        raise GraphActionError, "lutaml.express: no schema in #{path}"
      GraphModel.new(id: result_id, kind: result_kind, content: schema,
                     path: path, provenance: provenance)
    end
  end
end
