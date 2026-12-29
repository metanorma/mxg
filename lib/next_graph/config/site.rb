# frozen_string_literal: true

require "lutaml/model"

module NextGraph
  module Config
    # A static redirect of the site block: from → to with status.
    class Redirect < Lutaml::Model::Serializable
      attribute :from, :string
      attribute :to, :string
      attribute :status, :integer

      key_value do
        map "from", to: :from
        map "to", to: :to
        map "status", to: :status
      end
    end

    # The site block of the composed build spec (#15): base URL, start
    # route, routing policy, redirects, metadata and search settings.
    class Site < Lutaml::Model::Serializable
      include Originated

      attribute :base_url, :string
      attribute :base_path, :string
      attribute :start_route, :string
      attribute :routing_policy, :hash
      attribute :redirects, Redirect, collection: true
      attribute :nav_override, :string
      attribute :search, :hash
      attribute :feeds, :hash
      attribute :metadata, :hash
      attribute :edit_url, :string

      key_value do
        map "base_url", to: :base_url
        map "base_path", to: :base_path
        map "start_route", to: :start_route
        map "routing_policy", to: :routing_policy
        map "redirects", to: :redirects
        map "nav_override", to: :nav_override
        map "search", to: :search
        map "feeds", to: :feeds
        map "metadata", to: :metadata
        map "edit_url", to: :edit_url
      end
    end
  end
end
