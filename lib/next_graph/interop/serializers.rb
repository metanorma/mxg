# frozen_string_literal: true

require "json"

module NextGraph
  module Interop
    # The JSON-LD serializer: renders an interop OutputModel as a JSON-LD
    # document (a @context built from the prefixes actually used and a
    # @graph of sorted node objects with @id, @type and property arrays).
    class JsonLdSerializer
      attr_reader :model, :asset_files

      def initialize(model, asset_files: {})
        @model = model
        @asset_files = asset_files || {}
      end

      def emit
        JSON.pretty_generate(document) + "\n"
      end

      def document
        vocabularies = @model.vocabularies || {}
        used = used_iris
        context = Terms.used_prefixes(used, vocabularies).to_h do |prefix|
          [prefix, vocabularies[prefix]]
        end
        {
          "@context" => context,
          "@graph" => @model.resources.map { |resource| node_for(resource, vocabularies) },
        }
      end

      private

      def used_iris
        @model.resources.flat_map do |resource|
          resource.types + resource.triples.flat_map do |triple|
            [triple.predicate, triple.object.iri? ? nil : triple.object.datatype].compact
          end
        end
      end

      def node_for(resource, vocabularies)
        node = { "@id" => resource.iri }
        unless resource.types.empty?
          node["@type"] = resource.types.map { |type| Terms.curie(type, vocabularies) }
        end
        properties = resource.triples.group_by(&:predicate).map do |predicate, triples|
          key = Terms.curie(predicate, vocabularies)
          values = triples.map { |triple| object_value(triple.object, vocabularies) }
          [key, values.size == 1 ? values.first : values]
        end
        properties.sort_by(&:first).each { |key, value| node[key] = value }
        node
      end

      def object_value(object, vocabularies)
        if object.iri?
          return { "@id" => object.iri }
        end

        if object.language
          { "@value" => object.value, "@language" => object.language }
        elsif object.datatype
          { "@value" => object.value, "@type" => Terms.curie(object.datatype, vocabularies) }
        else
          object.value
        end
      end
    end

    # The Turtle serializer: deterministic prefixed Turtle with one block
    # per resource (a types, then predicates sorted, values comma-joined).
    class TurtleSerializer
      attr_reader :model, :asset_files

      def initialize(model, asset_files: {})
        @model = model
        @asset_files = asset_files || {}
      end

      def emit
        vocabularies = @model.vocabularies || {}
        used = Terms.used_prefixes(used_iris, vocabularies)
        lines = used.map { |prefix| "@prefix #{prefix}: <#{vocabularies[prefix]}> ." }
        blocks = @model.resources.filter_map { |resource| resource_turtle(resource, vocabularies) }
        lines << "" unless lines.empty? || blocks.empty?
        lines.concat(blocks)
        lines.empty? ? "" : "#{lines.join("\n")}\n"
      end

      private

      def used_iris
        @model.resources.flat_map do |resource|
          resource.types + resource.triples.flat_map do |triple|
            if triple.object.iri?
              [triple.predicate, triple.object.iri]
            else
              [triple.predicate, triple.object.datatype].compact
            end
          end
        end
      end

      def resource_turtle(resource, vocabularies)
        statements = []
        unless resource.types.empty?
          statements << ["a", resource.types.map { |type| term(type, vocabularies) }]
        end
        resource.triples.group_by(&:predicate).each do |predicate, triples|
          values = triples.map { |triple| object_turtle(triple.object, vocabularies) }
          statements << [term(predicate, vocabularies), values]
        end
        return nil if statements.empty?

        body = statements.map do |predicate, values|
          "#{predicate} #{values.join(', ')}"
        end
        "<#{resource.iri}> #{body.join(" ;\n    ")} ."
      end

      def term(iri, vocabularies)
        curie = Terms.curie(iri, vocabularies)
        curie == iri.to_s ? "<#{iri}>" : curie
      end

      def object_turtle(object, vocabularies)
        if object.iri?
          return term(object.iri, vocabularies)
        end

        text = %("#{escape_literal(object.value)}")
        text += "@#{object.language}" if object.language
        text += "^^#{term(object.datatype, vocabularies)}" if object.datatype
        text
      end

      def escape_literal(value)
        value.to_s
             .gsub(/["\\]/) { |character| "\\#{character}" }
             .gsub("\n", "\\n")
             .gsub("\r", "\\r")
             .gsub("\t", "\\t")
      end
    end

    # The N-Triples serializer: deterministic sorted statements with full
    # IRIs (including the explicit rdf:type statements).
    class NTriplesSerializer
      RDF_TYPE = "http://www.w3.org/1999/02/22-rdf-syntax-ns#type"

      attr_reader :model, :asset_files

      def initialize(model, asset_files: {})
        @model = model
        @asset_files = asset_files || {}
      end

      def emit
        lines = []
        @model.resources.each do |resource|
          resource.types.each do |type|
            lines << "<#{resource.iri}> <#{RDF_TYPE}> <#{type}> ."
          end
          resource.triples.each do |triple|
            lines << "#{iri_term(triple.subject)} #{iri_term(triple.predicate)} " \
                     "#{object_term(triple.object)} ."
          end
        end
        lines.sort!
        lines.empty? ? "" : "#{lines.join("\n")}\n"
      end

      private

      def iri_term(iri)
        "<#{iri}>"
      end

      def object_term(object)
        if object.iri?
          return iri_term(object.iri)
        end

        text = %("#{escape_literal(object.value)}")
        text += "@#{object.language}" if object.language
        text += "^^#{iri_term(object.datatype)}" if object.datatype
        text
      end

      def escape_literal(value)
        value.to_s
             .gsub(/["\\]/) { |character| "\\#{character}" }
             .gsub("\n", "\\n")
             .gsub("\r", "\\r")
             .gsub("\t", "\\t")
      end
    end
  end
end
