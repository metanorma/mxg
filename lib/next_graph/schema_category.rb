# frozen_string_literal: true

module NextGraph
  # Value object mapping a classified schema type to its register/export
  # category.
  #
  # Single source of truth for category identity across the codebase:
  # export directory layout (expressir.export), display prefixes
  # (SchemaNaming.prefixed_name), and register sections all derive from
  # this table. Each category carries:
  #
  #   id        slug used in register sections and export subdirectories
  #   label     human-readable section heading
  #   prefix    prefix used to form display names ("Resource: Topology")
  #   types     schema type symbols that belong to the category
  #   directory export subdirectory name ("." for the output root)
  class SchemaCategory
    attr_reader :id, :label, :prefix, :types, :directory

    def initialize(id:, label:, prefix:, types:, directory:)
      @id = id
      @label = label
      @prefix = prefix
      @types = Array(types).freeze
      @directory = directory
    end

    def member?(type)
      types.include?(type)
    end

    RESOURCES = new(
      id: "resources",
      label: "Resources",
      prefix: "Resource",
      types: [:resource],
      directory: "resources",
    )
    APPLICATION_PROTOCOLS = new(
      id: "application_protocols",
      label: "Application Protocols",
      prefix: "Application Protocol",
      types: [:application_protocol],
      directory: "applications",
    )
    MODULES = new(
      id: "modules",
      label: "Application Modules",
      prefix: "Module",
      types: [:module_arm, :module_mim],
      directory: "modules",
    )
    BUSINESS_OBJECT_MODELS = new(
      id: "business_object_models",
      label: "Business Object Models",
      prefix: "Business Object Model",
      types: [:business_object_model],
      directory: "business_object_models",
    )
    CORE_MODEL = new(
      id: "core_model",
      label: "Core Model",
      prefix: "Core Model",
      types: [:core_model],
      directory: "core_model",
    )
    OTHER = new(
      id: "other",
      label: "Other Schemas",
      prefix: "Schema",
      types: [:standalone],
      directory: ".",
    )

    ALL = [
      RESOURCES,
      APPLICATION_PROTOCOLS,
      MODULES,
      BUSINESS_OBJECT_MODELS,
      CORE_MODEL,
      OTHER,
    ].freeze

    BY_ID = ALL.to_h { |category| [category.id, category] }.freeze

    # The category a classified schema type belongs to; an unknown type
    # falls back to OTHER.
    def self.for_type(type)
      ALL.find { |category| category.member?(type) } || OTHER
    end

    # Look up a category by its slug; unknown ids fall back to OTHER so a
    # profile naming an unknown category still resolves.
    def self.find(id)
      BY_ID.fetch(id.to_s, OTHER)
    end

    # The ordered category list for a schema profile (the register
    # section order: resources before modules).
    def self.for_profile(profile)
      SchemaProfile.fetch(profile).category_ids.map { |id| find(id) }
    end

    # The category of a schema under a profile (default: the ISO 10303
    # profile).
    def self.for_schema(id:, path:, profile: nil)
      type = SchemaProfile.fetch(profile).classify(id: id, path: path)
      for_type(type)
    end
  end
end
