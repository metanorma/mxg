# frozen_string_literal: true

module NextGraph
  # asyncapi.document — read an AsyncAPI document into the AsyncAPI model.
  class AsyncapiDocument < GraphProcessAction
    method_name "document"

    def call
      begin
        require "lutaml/asyncapi"
      rescue LoadError => e
        raise GraphActionError,
              "asyncapi.document: lutaml-asyncapi is not available (#{e.message})"
      end

      source = inputs.fetch("source")
      path = source.path or
        raise GraphActionError, "asyncapi.document: source model has no file"
      document = ::Lutaml::Asyncapi.parse(File.read(path, encoding: "UTF-8"))
      GraphModel.new(id: result_id, kind: result_kind, content: document,
                     path: path, provenance: provenance)
    end
  end
end
