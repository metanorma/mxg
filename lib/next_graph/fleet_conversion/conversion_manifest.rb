# frozen_string_literal: true

require "lutaml/model"

module NextGraph
  module FleetConversion
    # The fleet conversion manifest: the flavors and tastes to convert to
    # data packages, their package/config mappings, and the mn-samples
    # repositories that could not be mapped to any discovered target.
    class ConversionManifest < Lutaml::Model::Serializable
      attribute :schema_version, :string, default: FleetConversion::SCHEMA_VERSION
      attribute :targets, Target, collection: true, default: -> { [] }
      attribute :unmapped_samples, SampleMapping, collection: true, default: -> { [] }

      key_value do
        map "schema_version", to: :schema_version
        map "targets", to: :targets
        map "unmapped_samples", to: :unmapped_samples
      end

      def self.load(path)
        from_json(File.read(path))
      end

      def target(id)
        Array(targets).find { |target| target.id.to_s == id.to_s }
      end

      def ids
        Array(targets).map(&:id).map(&:to_s)
      end

      def report
        {
          "schema_version" => schema_version,
          "targets" => Array(targets).map(&:report),
          "unmapped_samples" => Array(unmapped_samples).map(&:report),
        }
      end
    end
  end
end
