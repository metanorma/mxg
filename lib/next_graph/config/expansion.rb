# frozen_string_literal: true

require "lutaml/model"

module NextGraph
  module Config
    # An expansion of a component over member descriptor ids. For each
    # member, an instance id equals the member id; component input ports
    # bind either from shared `bind` values or from child targets
    # `<member>/<port>`.
    class Expansion < Lutaml::Model::Serializable
      include Originated

      attribute :id, :string
      attribute :component, :string
      attribute :members, :string, collection: true, initialize_empty: true
      attribute :bind, :hash

      key_value do
        map "id", to: :id
        map "component", to: :component
        map "members", to: :members
        map "bind", to: :bind
      end
    end
  end
end
