# frozen_string_literal: true

module NextGraph
  # EdoxenModelProvider — thin binding over the real Edoxen library
  # (Edoxen::DecisionCollection and friends, all LutaML models).
  class EdoxenModelProvider < ModelProvider
    class << self
      def provider_name
        "edoxen"
      end

      def kinds
        ["edoxen:decision-collection@1"]
      end

      def model_class(kind)
        require "edoxen"

        case kind
        when "edoxen:decision-collection@1"
          Edoxen::DecisionCollection
        else
          raise GraphResolutionError, "edoxen provider has no model for kind #{kind}"
        end
      end

      def load_collection(path)
        model_class("edoxen:decision-collection@1").from_yaml(File.read(path))
      end

      def load_collections(root)
        paths = Dir.glob(File.join(root, "**", "*.{yaml,yml}")).sort
        collections = paths.filter_map do |path|
          collection = load_collection(path)
          [path, collection] unless collection.decisions.empty?
        end
        collections.sort_by do |path, collection|
          [collection.metadata&.date.to_s, path]
        end.map(&:last)
      end

      def load_root(_kind, root)
        load_collections(root)
      end
    end
  end
end
