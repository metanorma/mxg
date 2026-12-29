# frozen_string_literal: true

module NextGraph
  # lutaml.ea-xmi — Enterprise Architect XMI export → UML model.
  class LutamlEaXmi < GraphProcessAction
    method_name "ea-xmi"

    def call
      require "lutaml/model"
      require "lutaml/uml"
      require "ea"
      require "ea/xmi"

      source = inputs.fetch("source")
      path = source.path or
        raise GraphActionError, "lutaml.ea-xmi: source model has no file"
      document = Ea::Xmi::Parser.parse(path)
      GraphModel.new(id: result_id, kind: result_kind, content: document,
                     path: path, provenance: provenance)
    end
  end
end
