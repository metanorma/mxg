# frozen_string_literal: true

module NextGraph
  # lutaml.jsonschema — JSON Schema → JSON Schema dialect model.
  class LutamlJsonschema < GraphProcessAction
    method_name "jsonschema"

    def call
      require "lutaml/jsonschema"

      source = inputs.fetch("source")
      path = source.path or
        raise GraphActionError, "lutaml.jsonschema: source model has no file"
      schema_set = ::Lutaml::Jsonschema::SchemaSet.load_from_files(path)
      schema = schema_set.schemas.values.first or
        raise GraphActionError, "lutaml.jsonschema: no schema in #{path}"
      GraphModel.new(id: result_id, kind: result_kind, content: schema,
                     path: path, provenance: provenance)
    end
  end
end
