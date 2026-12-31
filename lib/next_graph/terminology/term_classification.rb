# frozen_string_literal: true

module NextGraph
  module Terminology
    # Term-extractor-specific classification of an EXPRESS schema: bridges
    # the schema profile classification (NextGraph::SchemaProfile) and the
    # Glossarist labels the TermExtractor emits — the domain string
    # ("application module" / "resource") that goes into a concept's
    # +domain+ field, and the entity-type URN term used in generated
    # concept definitions.
    class TermClassification
      attr_reader :type, :domain_label, :entity_term, :entity_display

      def initialize(type:, domain_label:, entity_term:, entity_display:)
        @type = type
        @domain_label = domain_label
        @entity_term = entity_term
        @entity_display = entity_display
        freeze
      end

      def domain_for(schema_id)
        "#{domain_label}: #{schema_id}"
      end

      BY_TYPE = {
        :resource => new(
          type: :resource,
          domain_label: "resource",
          entity_term: "express-language.entity_data_type",
          entity_display: "entity data type",
        ),
        :application_protocol => new(
          type: :application_protocol,
          domain_label: "application protocol",
          entity_term: "express-language.entity_data_type",
          entity_display: "entity data type",
        ),
        :module_arm => new(
          type: :module_arm,
          domain_label: "application module",
          entity_term: "general.application_object",
          entity_display: "application object",
        ),
        :module_mim => new(
          type: :module_mim,
          domain_label: "application module",
          entity_term: "express-language.entity_data_type",
          entity_display: "entity data type",
        ),
        :business_object_model => new(
          type: :business_object_model,
          domain_label: "resource",
          entity_term: "express-language.entity_data_type",
          entity_display: "entity data type",
        ),
        :core_model => new(
          type: :core_model,
          domain_label: "resource",
          entity_term: "express-language.entity_data_type",
          entity_display: "entity data type",
        ),
        :standalone => new(
          type: :standalone,
          domain_label: "resource",
          entity_term: "express-language.entity_data_type",
          entity_display: "entity data type",
        ),
      }.freeze

      def self.for_schema(id:, path:, profile: nil)
        type = SchemaProfile.fetch(profile).classify(id: id, path: path)
        BY_TYPE.fetch(type) do
          raise Error, "no term classification for type #{type.inspect}"
        end
      end
    end
  end
end
