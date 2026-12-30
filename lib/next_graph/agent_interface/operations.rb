# frozen_string_literal: true

module NextGraph
  module AgentInterface
    # The result of one operation execution: the typed Result, its raw
    # diagnostics (GraphDiagnostic or Agent::DiagnosticRecord) and the
    # artifact receipts of artifacts the operation produced.
    class OperationResult
      attr_reader :result, :diagnostics, :artifacts

      def initialize(result: nil, diagnostics: [], artifacts: [])
        @result = result || Result.new
        @diagnostics = Array(diagnostics)
        @artifacts = Array(artifacts)
      end
    end

    # The pluggable operation interface of the agent interface service:
    # an operation declares its name, version, description, required
    # scope, whether it mutates and whether it is deterministic, and
    # answers a Request with an OperationResult.
    class Operation
      OPERATION_NAME = nil
      VERSION = "1"
      DESCRIPTION = ""
      SCOPE = nil
      MUTATING = false
      DETERMINISTIC = true

      def capability
        Capability.new(
          name: self.class::OPERATION_NAME,
          version: self.class::VERSION,
          description: self.class::DESCRIPTION,
          scope: self.class::SCOPE,
          mutating: self.class::MUTATING,
          deterministic: self.class::DETERMINISTIC,
        )
      end

      def call(_request, _context)
        raise NotImplementedError, "#{self.class}#call is not implemented"
      end

      protected

      def failure(message, code: "mxg:interface/invalid-request",
                  params: nil, remediation: nil)
        OperationResult.new(
          diagnostics: [
            AgentInterface.error_diagnostic(
              message, code: code, params: params, remediation: remediation,
            ),
          ],
        )
      end

      def configuration_missing(name)
        failure(
          "service has no #{name} configured for this operation",
          code: "mxg:interface/configuration-missing",
          params: { "configuration" => name.to_s },
        )
      end

      # delegate to the #46 NextGraph::Agent operations and map the typed
      # Agent::Response into this interface's Result
      def agent_call(attributes)
        response = Agent.execute(Agent::Request.new(**attributes))
        OperationResult.new(
          result: Result.new(
            nodes: response.nodes,
            changes: response.changes,
            output_model: response.output_model,
            pin: response.pin,
          ),
          diagnostics: response.diagnostics,
        )
      end

      def archive_summary(manifest, valid:)
        return ArchiveSummary.new(valid: valid) if manifest.nil?

        ArchiveSummary.new(
          snapshot_id: manifest.snapshot_id,
          created_at: manifest.created_at,
          previous_digest: manifest.previous_snapshot_digest,
          digest: manifest.digest,
          lineage_sha256: manifest.lineage_sha256,
          valid: valid,
          models: Array(manifest.models).map do |model|
            ArchiveModelSummary.new(
              id: model.id, kind: model.kind, format: model.format,
              sha256: model.sha256,
            )
          end,
          artifacts: Array(manifest.artifacts).map do |artifact|
            ArchiveArtifactSummary.new(
              id: artifact.id, kind: artifact.kind,
              checksum: artifact.checksum, renderer: artifact.renderer,
              models: Array(artifact.model_ids),
              files: Array(artifact.files).map(&:path),
            )
          end,
        )
      end
    end

    # The operation registry: registers operations by name and renders the
    # deterministic capabilities document. The default registry ships the
    # M4 agent operations plus the validate, signed package, federation
    # and archive operations.
    class Registry
      attr_reader :service_name

      def self.default(service_name: "mxg")
        new(service_name: service_name)
      end

      def self.default_operations
        [
          CapabilitiesOperation,
          ResolveOperation,
          QueryOperation,
          DiffOperation,
          EvaluateOperation,
          ValidateOperation,
          PackageVerifyOperation,
          PackageSignOperation,
          FederationResolveOperation,
          ArchiveVerifyOperation,
          ArchiveRerenderOperation,
        ]
      end

      def initialize(operations: nil, service_name: "mxg")
        @service_name = service_name.to_s
        @operations = {}
        Array(operations.nil? ? self.class.default_operations : operations)
          .each { |operation| register(operation) }
      end

      def register(operation)
        instance = operation.is_a?(Class) ? operation.new : operation
        unless instance.is_a?(Operation)
          raise ArgumentError,
                "operations must be AgentInterface::Operation classes or instances, " \
                "got #{operation.inspect}"
        end

        name = instance.capability.name.to_s
        if name.empty?
          raise Error.new(
            "operation #{instance.class} declares no OPERATION_NAME",
            code: "mxg:interface/invalid-operation",
          )
        end

        @operations[name] = instance
        instance
      end

      def operation(name)
        @operations[name.to_s]
      end

      def names
        @operations.keys.sort
      end

      def operations
        @operations.values.sort_by { |instance| instance.capability.name.to_s }
      end

      def capabilities
        Capabilities.new(
          protocol_version: PROTOCOL_VERSION,
          service: service_name,
          operations: operations.map(&:capability),
        )
      end
    end

    # capabilities — list the operations, scopes, mutating and determinism
    # flags of the service. Public (no scope required).
    class CapabilitiesOperation < Operation
      OPERATION_NAME = "capabilities"
      VERSION = "1"
      DESCRIPTION = "List the operations, required scopes and determinism flags of the service."
      SCOPE = nil
      MUTATING = false
      DETERMINISTIC = true

      def call(_request, context)
        OperationResult.new(
          result: Result.new(capabilities: context.registry.capabilities),
        )
      end
    end

    # resolve — resolve a node by address, id or alias, or resolve a
    # revision pin, through the #46 Agent resolve operation.
    class ResolveOperation < Operation
      OPERATION_NAME = "resolve"
      VERSION = "1"
      DESCRIPTION = "Resolve a node by address, id or alias, or a revision pin."
      SCOPE = "graph:read"

      def call(request, _context)
        return failure("resolve requires a graph snapshot") if request.graph.nil?
        if request.pin.nil? && request.target.to_s.empty?
          return failure("resolve requires a target or a revision pin")
        end

        agent_call(
          operation: "resolve", target: request.target, pin: request.pin,
          graph: request.graph,
        )
      end
    end

    # query — select nodes with a typed projection Query through the #46
    # Agent query operation.
    class QueryOperation < Operation
      OPERATION_NAME = "query"
      VERSION = "1"
      DESCRIPTION = "Select graph nodes with a typed projection query."
      SCOPE = "graph:read"

      def call(request, _context)
        return failure("query requires a graph snapshot") if request.graph.nil?
        return failure("query requires a typed projection query") if request.query.nil?

        agent_call(operation: "query", query: request.query, graph: request.graph)
      end
    end

    # diff — compare two graph snapshots through the #46 Agent diff
    # operation.
    class DiffOperation < Operation
      OPERATION_NAME = "diff"
      VERSION = "1"
      DESCRIPTION = "Compare two graph snapshots by stable address and variant."
      SCOPE = "graph:read"

      def call(request, _context)
        if request.before_graph.nil? || request.after_graph.nil?
          return failure("diff requires before and after graph snapshots")
        end

        agent_call(
          operation: "diff", before_graph: request.before_graph,
          after_graph: request.after_graph,
        )
      end
    end

    # evaluate — evaluate a projection Definition to its OutputModel
    # summary through the #46 Agent evaluate operation.
    class EvaluateOperation < Operation
      OPERATION_NAME = "evaluate"
      VERSION = "1"
      DESCRIPTION = "Evaluate a projection definition over a graph snapshot."
      SCOPE = "graph:evaluate"

      def call(request, _context)
        return failure("evaluate requires a graph snapshot") if request.graph.nil?
        return failure("evaluate requires a projection definition") if request.definition.nil?

        agent_call(
          operation: "evaluate", definition: request.definition,
          parameters: request.parameters || {}, profiles: request.profiles || {},
          graph: request.graph,
        )
      end
    end

    # validate — run a conformance test kit over the graph nodes, observed
    # evidence and requirement/test/evidence/modality nodes through
    # ConformanceRunner, reporting per-requirement status.
    class ValidateOperation < Operation
      OPERATION_NAME = "validate"
      VERSION = "1"
      DESCRIPTION = "Validate a graph against a conformance test kit and evidence."
      SCOPE = "conformance:run"

      def call(request, _context)
        return failure("validate requires a graph snapshot") if request.graph.nil?
        return failure("validate requires a conformance kit") if request.kit.nil?

        run = ConformanceRunner.new(kit: request.kit).run(
          evidence: Array(request.evidence),
          nodes: Array(request.graph.nodes),
          now: Time.at(0).utc,
        )
        summary = ConformanceSummary.new(
          kit_id: run.kit_id,
          status: run.status,
          requirements: run.statuses.map do |status|
            RequirementOutcome.new(
              requirement_id: status.requirement.id,
              title: status.requirement.title,
              conformance_class: status.requirement.conformance_class,
              modality: status.requirement.modality,
              status: status.status,
              tests: status.tests.map do |test_status|
                TestOutcome.new(
                  test: test_status.test.id,
                  evaluator: test_status.test.evaluator_id,
                  outcome: test_status.outcome,
                  evidence: test_status.evidence&.id,
                  detail: test_status.detail,
                )
              end,
            )
          end,
        )
        OperationResult.new(
          result: Result.new(conformance: summary),
          diagnostics: run.diagnostics,
        )
      end
    end

    # package.verify — verify a signed data package offline against the
    # service trust policy via SignedPackage.
    class PackageVerifyOperation < Operation
      OPERATION_NAME = "package.verify"
      VERSION = "1"
      DESCRIPTION = "Verify a signed data package offline against the trust policy."
      SCOPE = "package:read"

      def call(request, context)
        if request.root.to_s.empty?
          return failure("package.verify requires a package root directory")
        end

        policy = context.trust_policy
        return configuration_missing("trust_policy") if policy.nil?

        verification = SignedPackage.verify(request.root, trust_policy: policy)
        manifest = verification.manifest
        summary = PackageSummary.new(
          package_id: manifest&.package_id,
          manifest_digest: manifest&.digest,
          payload_sha256: manifest&.payload_sha256,
          lineage_sha256: manifest&.lineage_sha256,
          entry_count: manifest ? Array(manifest.entries).size : nil,
          key_id: verification.signature&.key_id,
          algorithm: verification.signature&.algorithm,
          signed_at: verification.signature&.signed_at,
          valid: verification.valid?,
        )
        OperationResult.new(
          result: Result.new(package: summary),
          diagnostics: verification.diagnostics,
        )
      end
    end

    # package.sign — sign a package directory with the service signer via
    # SignedPackage (writes the signature envelope and lineage file).
    class PackageSignOperation < Operation
      OPERATION_NAME = "package.sign"
      VERSION = "1"
      DESCRIPTION = "Sign a package directory with the service signer."
      SCOPE = "package:write"
      MUTATING = true
      DETERMINISTIC = false

      def call(request, context)
        if request.root.to_s.empty?
          return failure("package.sign requires a package root directory")
        end

        signer = context.signer
        return configuration_missing("signer") if signer.nil?

        package = SignedPackage.sign_directory(
          request.root,
          signer: signer,
          package_id: request.package_id.to_s.empty? ? nil : request.package_id,
          lineage_records: Array(request.lineage_records),
          signed_at: request.signed_at.to_s.empty? ? context.now : request.signed_at,
        )
        manifest = package.manifest
        summary = PackageSummary.new(
          package_id: manifest.package_id,
          manifest_digest: manifest.digest,
          payload_sha256: manifest.payload_sha256,
          lineage_sha256: manifest.lineage_sha256,
          entry_count: Array(manifest.entries).size,
          key_id: package.signature.key_id,
          algorithm: package.signature.algorithm,
          signed_at: package.signature.signed_at,
        )
        artifact = ArtifactReceipt.new(
          artifact_id: manifest.package_id,
          kind: "signed-package",
          checksum: manifest.digest,
          output: File.expand_path(request.root),
          models: Array(manifest.entries).map(&:path),
          lineage_sha256: manifest.lineage_sha256,
        )
        OperationResult.new(
          result: Result.new(package: summary),
          artifacts: [artifact],
        )
      end
    end

    # federation.resolve — resolve an external identifier across the
    # service vocabulary federation via Federation::VocabularyFederation.
    class FederationResolveOperation < Operation
      OPERATION_NAME = "federation.resolve"
      VERSION = "1"
      DESCRIPTION = "Resolve an external identifier through the vocabulary federation."
      SCOPE = "federation:read"

      def call(request, context)
        if request.identifier.to_s.empty?
          return failure("federation.resolve requires an identifier")
        end

        federation = context.federation
        return configuration_missing("federation") if federation.nil?

        resolution = federation.resolve(
          request.identifier,
          vocabulary: request.vocabulary.to_s.empty? ? nil : request.vocabulary,
          edition: request.edition.to_s.empty? ? nil : request.edition,
        )
        vocabulary = resolution.vocabulary.to_s
        summary = FederationSummary.new(
          identifier: resolution.identifier,
          status: resolution.status.to_s,
          vocabulary: vocabulary.empty? ? nil : vocabulary,
          source: resolution.source&.id,
          record: resolution.record,
          records: resolution.records,
        )
        OperationResult.new(
          result: Result.new(federation: summary),
          diagnostics: resolution.diagnostics,
        )
      end
    end

    # archive.verify — verify an archive snapshot offline against the
    # service trust policy via Archive::Verifier.
    class ArchiveVerifyOperation < Operation
      OPERATION_NAME = "archive.verify"
      VERSION = "1"
      DESCRIPTION = "Verify a signed archive snapshot offline against the trust policy."
      SCOPE = "archive:read"

      def call(request, context)
        if request.root.to_s.empty?
          return failure("archive.verify requires a snapshot root directory")
        end

        policy = context.trust_policy
        return configuration_missing("trust_policy") if policy.nil?

        verification = Archive.verify(request.root, trust_policy: policy)
        OperationResult.new(
          result: Result.new(
            archive: archive_summary(verification.manifest,
                                     valid: verification.valid?),
          ),
          diagnostics: verification.diagnostics,
        )
      end
    end

    # archive.re_render — verify a snapshot, re-render its artifacts from
    # the archived model payloads through Archive::ReRenderer into
    # output_dir and report the checksum/lineage integrity with artifact
    # receipts.
    class ArchiveRerenderOperation < Operation
      OPERATION_NAME = "archive.re_render"
      VERSION = "1"
      DESCRIPTION = "Re-render an archive snapshot's artifacts from its archived models."
      SCOPE = "archive:write"
      MUTATING = true
      DETERMINISTIC = true

      def call(request, context)
        if request.root.to_s.empty?
          return failure("archive.re_render requires a snapshot root directory")
        end
        if request.output_dir.to_s.empty?
          return failure("archive.re_render requires an output directory")
        end

        policy = context.trust_policy
        return configuration_missing("trust_policy") if policy.nil?

        snapshot = Archive.load(request.root, trust_policy: policy)
        result = Archive.re_render(
          snapshot: snapshot, output_dir: request.output_dir,
          renderers: context.renderers,
        )
        diagnostics = []
        unless result.matches?
          diagnostics << AgentInterface.error_diagnostic(
            "re-rendered artifacts do not match the archived checksums",
            code: "mxg:interface/rerender-mismatch",
          )
        end
        unless result.lineage_intact?
          diagnostics << AgentInterface.error_diagnostic(
            "archived lineage digests are not intact",
            code: "mxg:interface/lineage-broken",
          )
        end

        summary = RerenderSummary.new(
          snapshot_id: snapshot.snapshot_id,
          digest: snapshot.digest,
          matches: result.matches?,
          lineage_intact: result.lineage_intact?,
          artifacts: result.artifacts.map do |rendered|
            RenderedArtifactSummary.new(
              artifact_id: rendered.artifact.id,
              checksum: rendered.checksum,
              matches: rendered.matches?,
              output: rendered.output_root,
              lineage_sha256: rendered.lineage&.sha256,
              models: Array(rendered.artifact.model_ids),
            )
          end,
        )
        receipts = result.artifacts.map do |rendered|
          ArtifactReceipt.new(
            artifact_id: rendered.artifact.id,
            kind: rendered.artifact.kind,
            checksum: rendered.checksum,
            output: rendered.output_root,
            models: Array(rendered.artifact.model_ids),
            lineage_sha256: rendered.lineage&.sha256,
            matches: rendered.matches?,
          )
        end
        OperationResult.new(
          result: Result.new(rerender: summary),
          diagnostics: diagnostics,
          artifacts: receipts,
        )
      end
    end
  end
end
