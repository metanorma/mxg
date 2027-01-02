# frozen_string_literal: true

module NextGraph
  # openapi.document — read an OpenAPI document into the OpenAPI model
  # through the openapi plugin family.
  class OpenapiDocument < GraphProcessAction
    method_name "document"

    def call
      source = inputs.fetch("source")
      path = source.path or
        raise GraphActionError, "openapi.document: source model has no file"
      document = plugin.parse_document(path)
      GraphModel.new(id: result_id, kind: result_kind, content: document,
                     path: path, provenance: provenance)
    rescue LoadError => e
      raise GraphActionError,
            "openapi.document: lutaml-openapi is not available (#{e.message})"
    end

    private

    def plugin
      NextGraph::Plugins.plugin("openapi")
    end
  end
end
