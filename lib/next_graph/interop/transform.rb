# frozen_string_literal: true

module NextGraph
  module Interop
    # The `interop-map` derive transform of the projection language: runs
    # the interop evaluator over the selected entries with the mapping
    # definition passed as data (`parameters: {mapping: …}`) and attaches
    # each entry's mapped resource (subject IRI, target types, triples) as
    # the derived `interop` value. Invalid mappings raise ArgumentError,
    # which the projection evaluator reports as a typed diagnostic.
    class Transform
      NAME = "interop-map"
      PARAMETERS = %w[mapping].freeze

      attr_reader :definition

      def initialize(parameters: {})
        raw = parameters["mapping"]
        raw = parameters[:mapping] if raw.nil?
        raise ArgumentError, "interop-map: missing mapping parameter" if raw.nil?

        @definition = Definition.coerce(raw)
      rescue ArgumentError => e
        raise ArgumentError, "interop-map: #{e.message}"
      end

      def apply(entries, _context)
        result = Evaluator.new(definition: @definition, entries: entries).evaluate
        unless result.valid?
          messages = result.diagnostics.select(&:error?).map(&:message)
          raise ArgumentError, "interop-map: #{messages.join('; ')}"
        end

        by_source = {}
        result.output_model.resources.each do |resource|
          resource.source_ids.each { |id| by_source[id] = resource }
        end
        entries.each do |entry|
          resource = by_source[entry.id]
          next if resource.nil?

          entry.set_derived("interop", {
            "iri" => resource.iri,
            "types" => resource.types,
            "triples" => resource.triples.map(&:report),
          })
        end
        entries
      end
    end
  end
end
