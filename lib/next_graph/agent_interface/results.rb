# frozen_string_literal: true

require "lutaml/model"

module NextGraph
  module AgentInterface
    # One test outcome of a conformance requirement: the test, evaluator,
    # outcome (pass / fail / error / missing), evidence id and detail.
    class TestOutcome < Lutaml::Model::Serializable
      attribute :test, :string
      attribute :evaluator, :string
      attribute :outcome, :string
      attribute :evidence, :string
      attribute :detail, :string

      key_value do
        map "test", to: :test
        map "evaluator", to: :evaluator
        map "outcome", to: :outcome
        map "evidence", to: :evidence
        map "detail", to: :detail
      end
    end

    # One requirement outcome of a conformance run: the requirement
    # identity/class/modality, the status (pass / fail / incomplete) and
    # its test outcomes.
    class RequirementOutcome < Lutaml::Model::Serializable
      attribute :requirement_id, :string
      attribute :title, :string
      attribute :conformance_class, :string
      attribute :modality, :string
      attribute :status, :string
      attribute :tests, TestOutcome, collection: true, default: -> { [] }

      key_value do
        map "requirement", to: :requirement_id
        map "title", to: :title
        map "class", to: :conformance_class
        map "modality", to: :modality
        map "status", to: :status
        map "tests", to: :tests
      end
    end

    # The typed conformance validation result of the `validate` operation:
    # the kit, the overall conformance status and the per-requirement
    # outcomes.
    class ConformanceSummary < Lutaml::Model::Serializable
      attribute :kit_id, :string
      attribute :status, :string
      attribute :requirements, RequirementOutcome, collection: true,
                                                   default: -> { [] }

      key_value do
        map "kit", to: :kit_id
        map "status", to: :status
        map "requirements", to: :requirements
      end

      def conformant?
        status.to_s == "conformant"
      end

      def requirement_status(id)
        requirements.find { |item| item.requirement_id.to_s == id.to_s }
      end
    end

    # The signed package summary of `package.verify` / `package.sign`.
    class PackageSummary < Lutaml::Model::Serializable
      attribute :package_id, :string
      attribute :manifest_digest, :string
      attribute :payload_sha256, :string
      attribute :lineage_sha256, :string
      attribute :entry_count, :integer
      attribute :key_id, :string
      attribute :algorithm, :string
      attribute :signed_at, :string
      attribute :valid, :boolean

      key_value do
        map "package_id", to: :package_id
        map "manifest_digest", to: :manifest_digest
        map "payload_sha256", to: :payload_sha256
        map "lineage_sha256", to: :lineage_sha256
        map "entry_count", to: :entry_count
        map "key_id", to: :key_id
        map "algorithm", to: :algorithm
        map "signed_at", to: :signed_at
        map "valid", to: :valid
      end
    end

    # The federated identifier resolution summary of `federation.resolve`.
    class FederationSummary < Lutaml::Model::Serializable
      attribute :identifier, :string
      attribute :status, :string
      attribute :vocabulary, :string
      attribute :source, :string
      attribute :record, Federation::Record
      attribute :records, Federation::Record, collection: true,
                                               default: -> { [] }

      key_value do
        map "identifier", to: :identifier
        map "status", to: :status
        map "vocabulary", to: :vocabulary
        map "source", to: :source
        map "record", to: :record
        map "records", to: :records
      end

      def resolved?
        status.to_s == "resolved"
      end
    end

    # One archived model of an archive snapshot summary.
    class ArchiveModelSummary < Lutaml::Model::Serializable
      attribute :id, :string
      attribute :kind, :string
      attribute :format, :string
      attribute :sha256, :string

      key_value do
        map "id", to: :id
        map "kind", to: :kind
        map "format", to: :format
        map "sha256", to: :sha256
      end
    end

    # One archived artifact of an archive snapshot summary.
    class ArchiveArtifactSummary < Lutaml::Model::Serializable
      attribute :id, :string
      attribute :kind, :string
      attribute :checksum, :string
      attribute :renderer, :string
      attribute :models, :string, collection: true, default: -> { [] }
      attribute :files, :string, collection: true, default: -> { [] }

      key_value do
        map "id", to: :id
        map "kind", to: :kind
        map "checksum", to: :checksum
        map "renderer", to: :renderer
        map "models", to: :models
        map "files", to: :files
      end
    end

    # The archive snapshot summary of `archive.verify`.
    class ArchiveSummary < Lutaml::Model::Serializable
      attribute :snapshot_id, :string
      attribute :created_at, :string
      attribute :previous_digest, :string
      attribute :digest, :string
      attribute :lineage_sha256, :string
      attribute :valid, :boolean
      attribute :models, ArchiveModelSummary, collection: true,
                                              default: -> { [] }
      attribute :artifacts, ArchiveArtifactSummary, collection: true,
                                                     default: -> { [] }

      key_value do
        map "snapshot", to: :snapshot_id
        map "created_at", to: :created_at
        map "previous_digest", to: :previous_digest
        map "digest", to: :digest
        map "lineage_sha256", to: :lineage_sha256
        map "valid", to: :valid
        map "models", to: :models
        map "artifacts", to: :artifacts
      end
    end

    # One re-rendered artifact of `archive.re_render`.
    class RenderedArtifactSummary < Lutaml::Model::Serializable
      attribute :artifact_id, :string
      attribute :checksum, :string
      attribute :matches, :boolean
      attribute :output, :string
      attribute :lineage_sha256, :string
      attribute :models, :string, collection: true, default: -> { [] }

      key_value do
        map "artifact", to: :artifact_id
        map "checksum", to: :checksum
        map "matches", to: :matches
        map "output", to: :output
        map "lineage_sha256", to: :lineage_sha256
        map "models", to: :models
      end
    end

    # The re-render summary of `archive.re_render`: whether every
    # re-rendered artifact matched the archived checksum and whether the
    # lineage digests stayed intact.
    class RerenderSummary < Lutaml::Model::Serializable
      attribute :snapshot_id, :string
      attribute :digest, :string
      attribute :matches, :boolean
      attribute :lineage_intact, :boolean
      attribute :artifacts, RenderedArtifactSummary, collection: true,
                                                     default: -> { [] }

      key_value do
        map "snapshot", to: :snapshot_id
        map "digest", to: :digest
        map "matches", to: :matches
        map "lineage_intact", to: :lineage_intact
        map "artifacts", to: :artifacts
      end
    end

    # The typed result payload of a response: the fields of the operation's
    # outcome (agent node views / changes / OutputModel summary / pin,
    # conformance summary, package summary, federation summary, archive
    # summaries or the capabilities document).
    class Result < Lutaml::Model::Serializable
      attribute :nodes, Agent::NodeView, collection: true, default: -> { [] }
      attribute :changes, Agent::Change, collection: true, default: -> { [] }
      attribute :output_model, Agent::OutputModelSummary
      attribute :pin, Projection::RevisionPin
      attribute :conformance, ConformanceSummary
      attribute :package, PackageSummary
      attribute :federation, FederationSummary
      attribute :archive, ArchiveSummary
      attribute :rerender, RerenderSummary
      attribute :capabilities, Capabilities

      key_value do
        map "nodes", to: :nodes
        map "changes", to: :changes
        map "output_model", to: :output_model
        map "pin", to: :pin
        map "conformance", to: :conformance
        map "package", to: :package
        map "federation", to: :federation
        map "archive", to: :archive
        map "rerender", to: :rerender
        map "capabilities", to: :capabilities
      end
    end
  end
end
