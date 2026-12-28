# frozen_string_literal: true

require "lutaml/model"

module NextGraph
  # The kind registry — the information-unit definitions, loaded from
  # models.yml (a file that loads into this model of the kind catalogue):
  # every model kind, keyed by its kind reference. The graph may only carry
  # models and ports of kinds defined here; validate enforces it.
  class GraphKinds < Lutaml::Model::Serializable
    include Enumerable

    attribute :schema_version, :string
    attribute :id, :string
    attribute :kinds, GraphKind, collection: true

    key_value do
      map "schema_version", to: :schema_version
      map "id", to: :id
      map "kinds", to: :kinds
    end

    def self.load(path)
      from_yaml(File.read(path))
    end

    def [](kind)
      Array(kinds).find { |entry| entry.kind == kind }
    end

    def key?(kind)
      !self[kind].nil?
    end

    def each(&block)
      Array(kinds).each(&block)
    end

    def size
      Array(kinds).size
    end
  end
end
