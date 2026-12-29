# frozen_string_literal: true

require "lutaml/model"

module NextGraph
  module Config
    # A profile reference of the composed build spec (#15): the profile name,
    # kind (site / theme / pdf / document), version, source and options.
    class Profile < Lutaml::Model::Serializable
      include Originated

      attribute :name, :string
      attribute :kind, :string
      attribute :version, :string
      attribute :source, :string
      attribute :options, :hash

      key_value do
        map "name", to: :name
        map "kind", to: :kind
        map "version", to: :version
        map "source", to: :source
        map "options", to: :options
      end
    end
  end
end
