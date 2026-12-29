# frozen_string_literal: true

module NextGraph
  # openapi.document — read an OpenAPI document into the OpenAPI model.
  class OpenapiDocument < GraphProcessAction
    method_name "document"

    def call
      require "lutaml/openapi"

      source = inputs.fetch("source")
      path = source.path or
        raise GraphActionError, "openapi.document: source model has no file"
      document = ::Lutaml::Openapi.parse(File.read(path, encoding: "UTF-8"))
      GraphModel.new(id: result_id, kind: result_kind, content: document,
                     path: path, provenance: provenance)
    end
  end
end
