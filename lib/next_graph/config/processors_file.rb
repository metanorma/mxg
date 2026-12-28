# frozen_string_literal: true

require "lutaml/model"

module NextGraph
  module Config
    # processors.yml — the processor catalogue.
    class ProcessorsFile < Lutaml::Model::Serializable
      attribute :schema_version, :string
      attribute :id, :string
      attribute :processors, Processor, collection: true

      key_value do
        map "schema_version", to: :schema_version
        map "id", to: :id
        map "processors", to: :processors
      end
    end
  end
end
