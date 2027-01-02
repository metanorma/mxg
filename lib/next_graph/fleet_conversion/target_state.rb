# frozen_string_literal: true

require "lutaml/model"

module NextGraph
  module FleetConversion
    # The signature facts of a converted package: whether the envelope and
    # manifest integrity hold at the recorded state, the signing key and
    # algorithm, the signing time, the signed manifest digest and the
    # payload checksum.
    class TargetSignature < Lutaml::Model::Serializable
      attribute :valid, :boolean
      attribute :key_id, :string
      attribute :algorithm, :string
      attribute :signed_at, :string
      attribute :manifest_digest, :string
      attribute :payload_sha256, :string
      attribute :lineage_sha256, :string

      key_value do
        map "valid", to: :valid
        map "key_id", to: :key_id
        map "algorithm", to: :algorithm
        map "signed_at", to: :signed_at
        map "manifest_digest", to: :manifest_digest
        map "payload_sha256", to: :payload_sha256
        map "lineage_sha256", to: :lineage_sha256
      end

      def valid?
        valid == true
      end

      def to_report
        {
          "valid" => valid?,
          "key_id" => key_id,
          "algorithm" => algorithm,
          "signed_at" => signed_at,
          "manifest_digest" => manifest_digest,
          "payload_sha256" => payload_sha256,
          "lineage_sha256" => lineage_sha256,
        }.compact
      end
    end

    # The conversion status of one target package: its overall status, the
    # package directory and checksum, the signature facts and the per-step
    # states.
    class TargetState < Lutaml::Model::Serializable
      attribute :id, :string
      attribute :kind, :string
      attribute :status, :string, default: "pending"
      attribute :detail, :string
      attribute :package_path, :string
      attribute :package_checksum, :string
      attribute :signature, TargetSignature
      attribute :steps, StepState, collection: true, default: -> { [] }

      key_value do
        map "id", to: :id
        map "kind", to: :kind
        map "status", to: :status
        map "detail", to: :detail
        map "package_path", to: :package_path
        map "package_checksum", to: :package_checksum
        map "signature", to: :signature
        map "steps", to: :steps
      end

      def step(name)
        Array(steps).find { |item| item.name.to_s == name.to_s }
      end

      def complete?
        status.to_s == "complete"
      end

      def failed?
        status.to_s == "failed"
      end

      def signed?
        signature.is_a?(TargetSignature) && signature.valid?
      end

      def completed_steps
        Array(steps).count(&:done?)
      end

      def total_steps
        Array(steps).size
      end

      def completion
        return 0 if total_steps.zero?

        (completed_steps * 100 / total_steps)
      end

      def report
        {
          "id" => id,
          "kind" => kind,
          "status" => status,
          "detail" => detail,
          "package_path" => package_path,
          "package_checksum" => package_checksum,
          "signed" => signed?,
          "signature" => signature&.to_report,
          "completed_steps" => completed_steps,
          "total_steps" => total_steps,
          "completion" => completion,
          "steps" => Array(steps).map(&:report),
        }.compact
      end
    end
  end
end
