# frozen_string_literal: true

require "lutaml/model"

module NextGraph
  module Config
    # A data-source entry of input.yml — the data declaration: its id (the
    # target name), its model kind, its location (file: or root:), its
    # config attributes and its citation aliases.
    class DataSource < Lutaml::Model::Serializable
      include Originated

      attribute :id, :string
      attribute :file, :string
      attribute :root, :string
      attribute :kind, :string
      attribute :attach_to, :string
      attribute :config_attributes, :hash
      attribute :aliases, :string, collection: true

      key_value do
        map "id", to: :id
        map "file", to: :file
        map "root", to: :root
        map "kind", to: :kind
        map "attach_to", to: :attach_to
        map "attributes", to: :config_attributes
        map "aliases", to: :aliases
      end
    end
  end
end
