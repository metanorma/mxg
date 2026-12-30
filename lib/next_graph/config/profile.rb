# frozen_string_literal: true

require "lutaml/model"

module NextGraph
  module Config
    # A build profile reference of the composed build spec (#15): the
    # profile name, kind (site / theme / pdf / document), version, source and
    # options. This is a build profile reference only: the `document` kind
    # names the build profile of a document layout, and is distinct from the
    # Metanorma flavor document profile (the Metanorma document scheme,
    # which belongs to the Selagraph/Ceradoc layer and is parsed there).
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
