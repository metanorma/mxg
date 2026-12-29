# frozen_string_literal: true

module NextGraph
  # lutaml.xsd — XML Schema → XSD schema model.
  class LutamlXsd < GraphProcessAction
    method_name "xsd"

    def call
      require "lutaml/model"
      require "lutaml/xml/schema"

      source = inputs.fetch("source")
      path = source.path or
        raise GraphActionError, "lutaml.xsd: source model has no file"
      schema = ::Lutaml::Xml::Schema::Xsd.parse(
        File.read(path, encoding: "UTF-8"),
        location: File.dirname(path),
      )
      GraphModel.new(id: result_id, kind: result_kind, content: schema,
                     path: path, provenance: provenance)
    end
  end
end
