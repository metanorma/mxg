# frozen_string_literal: true

module NextGraph
  module Interop
    # The built-in standard vocabularies an interop mapping may reference
    # without re-declaring them. A mapping's own vocabularies override any
    # default with the same prefix (mappings are data; these are the
    # registry defaults).
    module Vocabularies
      DEFAULT_NAMESPACES = {
        "rdf" => "http://www.w3.org/1999/02/22-rdf-syntax-ns#",
        "rdfs" => "http://www.w3.org/2000/01/rdf-schema#",
        "xsd" => "http://www.w3.org/2001/XMLSchema#",
        "owl" => "http://www.w3.org/2002/07/owl#",
        "dcterms" => "http://purl.org/dc/terms/",
        "skos" => "http://www.w3.org/2004/02/skos/core#",
        "qudt" => "http://qudt.org/schema/qudt/",
        "om" => "http://www.ontology-of-units-of-measure.org/resource/om-2/",
        "odrl" => "http://www.w3.org/ns/odrl/2/",
        "cito" => "http://purl.obolibrary.org/obo/CITO_",
        "specif" => "https://specif.de/v1.2/",
      }.freeze

      module_function

      # prefix → namespace for the standard vocabularies
      def defaults
        DEFAULT_NAMESPACES.dup
      end

      def namespaces_for(declared)
        declared.each_with_object(defaults) do |vocabulary, map|
          prefix = vocabulary.prefix.to_s
          next if prefix.empty? || vocabulary.namespace.to_s.empty?

          map[prefix] = vocabulary.namespace.to_s
        end
      end
    end
  end
end
