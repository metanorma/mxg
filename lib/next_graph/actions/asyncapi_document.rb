# frozen_string_literal: true

module NextGraph
  # asyncapi.document — read an AsyncAPI document into the AsyncAPI model
  # through the asyncapi plugin family.
  class AsyncapiDocument < GraphProcessAction
    method_name "document"

    def call
      source = inputs.fetch("source")
      path = source.path or
        raise GraphActionError, "asyncapi.document: source model has no file"
      document = plugin.parse_document(path)
      GraphModel.new(id: result_id, kind: result_kind, content: document,
                     path: path, provenance: provenance)
    rescue LoadError => e
      raise GraphActionError,
            "asyncapi.document: lutaml-asyncapi is not available (#{e.message})"
    end

    private

    def plugin
      NextGraph::Plugins.plugin("asyncapi")
    end
  end
end
