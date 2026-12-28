# frozen_string_literal: true

module NextGraph
  # expressir.parse — parse an EXPRESS source file into the EXPRESS schema
  # model through Expressir.
  class ExpressirParse < GraphProcessAction
    method_name "parse"

    def call
      require "expressir"

      source = inputs.fetch("source")
      path = source.path or raise GraphActionError, "expressir.parse: source has no file"
      repository = Expressir::Express::Parser.from_file(path)
      schema = repository.schemas.first or
        raise GraphActionError, "expressir.parse: no schema in #{path}"
      GraphModel.new(id: result_id, kind: process.method.output_kind,
                     content: schema, path: path, provenance: provenance)
    end
  end
end
