# frozen_string_literal: true

module NextGraph
  # lutaml.ea-uml — Enterprise Architect UML model (XMI, QEA, LUR) → UML
  # model.
  class LutamlEaUml < GraphProcessAction
    method_name "ea-uml"

    def call
      require "lutaml/model"
      require "lutaml/uml"
      require "ea"

      source = inputs.fetch("source")
      path = source.path or
        raise GraphActionError, "lutaml.ea-uml: source model has no file"
      document = parse_document(path)
      GraphModel.new(id: result_id, kind: result_kind, content: document,
                     path: path, provenance: provenance)
    end

    private

    def parse_document(path)
      if File.extname(path).downcase == ".lur"
        require "lutaml/uml_repository"
        Lutaml::UmlRepository::Repository.from_file(path).document
      else
        Ea.to_uml(path)
      end
    end
  end
end
