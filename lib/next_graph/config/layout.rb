# frozen_string_literal: true

require "lutaml/model"

module NextGraph
  module Config
    # A layout declaration of the composed build spec (#15): the strategy
    # mapping view entries to output envelopes (one-entry-per-route,
    # one-entry-per-file, grouped, single-publication) and its path template.
    class Layout < Lutaml::Model::Serializable
      include Originated

      attribute :name, :string
      attribute :strategy, :string
      attribute :group_by, :string
      attribute :path_template, :string

      key_value do
        map "name", to: :name
        map "strategy", to: :strategy
        map "group_by", to: :group_by
        map "path_template", to: :path_template
      end
    end
  end
end
