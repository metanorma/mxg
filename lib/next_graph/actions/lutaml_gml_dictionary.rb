# frozen_string_literal: true

module NextGraph
  # lutaml.gml-dictionary — GML dictionary → GML dictionary model.
  class LutamlGmlDictionary < GraphProcessAction
    method_name "gml-dictionary"

    # Older GML dictionaries declare the GML namespace without the 3.2
    # path; the plugin's dictionary reader normalizes it so the model
    # parses.
    GML_NAMESPACE = 'xmlns:gml="http://www.opengis.net/gml"'
    GML_32_NAMESPACE = 'xmlns:gml="http://www.opengis.net/gml/3.2"'

    def call
      require "ogc/gml"

      source = inputs.fetch("source")
      path = source.path or
        raise GraphActionError, "lutaml.gml-dictionary: source model has no file"
      xml = File.read(path, encoding: "UTF-8").gsub(GML_NAMESPACE,
                                                    GML_32_NAMESPACE)
      dictionary = Ogc::Gml::Dictionary.from_xml(xml)
      GraphModel.new(id: result_id, kind: result_kind, content: dictionary,
                     path: path, provenance: provenance)
    end
  end
end
