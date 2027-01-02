# frozen_string_literal: true

require "digest"
require "json"
require "time"
require "fileutils"
require "lutaml/model"

module NextGraph
  # Archival permanence (#57): the semantic model plus its signed lineage
  # is the preservation artifact. An archive snapshot directory holds:
  #
  #   mxg-archive.json        signed manifest envelope (manifest + signature)
  #   models/<...>            the preserved semantic model payloads
  #   artifacts/<id>/<...>    the artifacts as produced (checksummed)
  #   lineage/<...>.json      the artifact lineage records (#18)
  #
  # The manifest lists every model, artifact and lineage entry with its
  # SHA-256 and size, the lineage digest, the previous snapshot's manifest
  # digest (lineage chain) and the snapshot creation time; the signature
  # (SignedPackage) covers the manifest. Verification is offline and
  # reports typed GraphDiagnostic findings; trust policy key validity is
  # evaluated at the signature's signing time, so archived signatures stay
  # valid after key expiry (long-term validation). `ChainVerifier` checks a
  # chronological chain of snapshots (previous digests and timestamps).
  #
  # `ReRenderer` re-renders every artifact from the archived model
  # payloads alone (through a pluggable `Renderer`, default
  # `ModelPayloadRenderer`) without consulting the original sources, and
  # reports whether the re-rendered artifacts match the archived checksums
  # with the lineage digests intact.
  module Archive
    SCHEMA_VERSION = "1"
    MANIFEST_FILENAME = "mxg-archive.json"

    class Error < GraphError
      DEFAULT_CODE = "mxg:archive/error"
    end

    # An archived semantic model entry: its id, kind, payload format, the
    # payload path inside the snapshot, its checksum and size.
    class ArchivedModel < Lutaml::Model::Serializable
      attribute :id, :string
      attribute :kind, :string
      attribute :format, :string
      attribute :path, :string
      attribute :sha256, :string
      attribute :size, :integer

      key_value do
        map "id", to: :id
        map "kind", to: :kind
        map "format", to: :format
        map "path", to: :path
        map "sha256", to: :sha256
        map "size", to: :size
      end

      def to_report
        {
          "id" => id,
          "kind" => kind,
          "format" => format,
          "path" => path,
          "sha256" => sha256,
          "size" => size,
        }.compact
      end
    end

    # One file of an archived artifact.
    class ArchivedFile < Lutaml::Model::Serializable
      attribute :path, :string
      attribute :sha256, :string
      attribute :size, :integer

      key_value do
        map "path", to: :path
        map "sha256", to: :sha256
        map "size", to: :size
      end
    end

    # An archived artifact: its id, kind, destination, the files'
    # checksums and the artifact checksum, its directory path inside the
    # snapshot, its input model ids and the renderer id used to re-render
    # it.
    class ArchivedArtifact < Lutaml::Model::Serializable
      attribute :id, :string
      attribute :kind, :string
      attribute :destination, :string
      attribute :checksum, :string
      attribute :path, :string
      attribute :files, ArchivedFile, collection: true
      attribute :model_ids, :string, collection: true
      attribute :renderer, :string

      key_value do
        map "id", to: :id
        map "kind", to: :kind
        map "destination", to: :destination
        map "checksum", to: :checksum
        map "path", to: :path
        map "files", to: :files
        map "model_ids", to: :model_ids
        map "renderer", to: :renderer
      end

      def to_report
        {
          "id" => id,
          "kind" => kind,
          "destination" => destination,
          "checksum" => checksum,
          "path" => path,
          "files" => Array(files).map(&:to_hash),
          "models" => Array(model_ids),
          "renderer" => renderer,
        }.compact
      end
    end

    # One archived lineage record file entry.
    class ArchivedLineage < Lutaml::Model::Serializable
      attribute :artifact_id, :string
      attribute :path, :string
      attribute :sha256, :string
      attribute :size, :integer

      key_value do
        map "artifact", to: :artifact_id
        map "path", to: :path
        map "sha256", to: :sha256
        map "size", to: :size
      end
    end

    # The archive snapshot manifest: the snapshot id, creation timestamp,
    # previous snapshot digest (lineage chain), the archived models,
    # artifacts, lineage entries and their digest.
    class Manifest < Lutaml::Model::Serializable
      attribute :schema_version, :string
      attribute :snapshot_id, :string
      attribute :created_at, :string
      attribute :previous_snapshot_digest, :string
      attribute :models, ArchivedModel, collection: true
      attribute :artifacts, ArchivedArtifact, collection: true
      attribute :lineage, ArchivedLineage, collection: true
      attribute :lineage_sha256, :string

      key_value do
        map "schema_version", to: :schema_version
        map "snapshot_id", to: :snapshot_id
        map "created_at", to: :created_at
        map "previous_snapshot_digest", to: :previous_snapshot_digest
        map "models", to: :models
        map "artifacts", to: :artifacts
        map "lineage", to: :lineage
        map "lineage_sha256", to: :lineage_sha256
      end

      # canonical digest of the manifest: what the signature covers and
      # what the next snapshot's previous_snapshot_digest names
      def digest
        GraphCanonical.digest(to_hash)
      end
    end

    # The archive signature envelope: the manifest and the signature over
    # its canonical bytes.
    class Envelope < Lutaml::Model::Serializable
      attribute :schema_version, :string
      attribute :manifest, Manifest
      attribute :signature, SignedPackage::Signature

      key_value do
        map "schema_version", to: :schema_version
        map "manifest", to: :manifest
        map "signature", to: :signature
      end
    end

    # A semantic model to preserve: its id, kind, serialized payload bytes
    # and payload format ("text", "lutaml-yaml", "canonical-json").
    class ModelSource
      attr_reader :id, :kind, :payload, :format

      def initialize(id:, kind:, payload:, format: "text")
        @id = id.to_s
        @kind = kind.to_s
        @payload = payload.to_s
        @format = format.to_s
      end
    end

    # An artifact to preserve: its id/kind/destination, the root directory
    # its files are read from, the file paths relative to that root, the
    # input model ids and the renderer id to re-render it.
    class ArtifactSource
      attr_reader :id, :kind, :destination, :root, :files, :model_ids, :renderer

      def initialize(id:, kind:, destination:, root:, files: [],
                     model_ids: [], renderer: nil)
        @id = id.to_s
        @kind = kind.to_s
        @destination = destination.to_s
        @root = root.to_s
        @files = Array(files)
        @model_ids = Array(model_ids).map(&:to_s)
        @renderer = renderer
      end
    end

    # A lineage record to preserve: the artifact it belongs to and the
    # canonicalizable lineage record (a GraphLineage record).
    class LineageSource
      attr_reader :artifact_id, :record

      def initialize(artifact_id:, record:)
        @artifact_id = artifact_id.to_s
        @record = record
      end
    end

    # A verified archive snapshot loaded from its directory.
    class Snapshot
      attr_reader :root, :manifest, :signature, :envelope

      def initialize(root:, manifest:, signature: nil, envelope: nil)
        @root = root
        @manifest = manifest
        @signature = signature
        @envelope = envelope
      end

      def snapshot_id
        manifest.snapshot_id
      end

      def digest
        manifest.digest
      end

      def created_at
        manifest.created_at
      end

      def previous_digest
        manifest.previous_snapshot_digest
      end

      def models
        Array(manifest.models)
      end

      def artifacts
        Array(manifest.artifacts)
      end

      def lineage
        Array(manifest.lineage)
      end

      def model_entry(id)
        models.find { |model| model.id.to_s == id.to_s }
      end

      def artifact_entry(id)
        artifacts.find { |artifact| artifact.id.to_s == id.to_s }
      end

      def lineage_for(artifact_id)
        lineage.find { |entry| entry.artifact_id.to_s == artifact_id.to_s }
      end

      def read_model(model_entry)
        File.binread(File.join(root, model_entry.path.to_s))
      end

      def read_lineage(lineage_entry)
        File.read(File.join(root, lineage_entry.path.to_s))
      end

      def read_artifact_file(artifact_entry, file_entry)
        File.binread(File.join(root, artifact_entry.path.to_s, file_entry.path.to_s))
      end

      # the preserved lineage record of an artifact (parsed GraphRecord)
      def lineage_records(artifact_id)
        entry = lineage_for(artifact_id)
        return nil unless entry

        GraphRecord.from(JSON.parse(read_lineage(entry)))
      end

      def to_report
        {
          "snapshot" => snapshot_id,
          "created_at" => created_at,
          "previous" => previous_digest,
          "models" => models.map(&:to_report),
          "artifacts" => artifacts.map(&:to_report),
          "lineage" => lineage.map(&:to_hash),
          "lineage_sha256" => manifest.lineage_sha256,
          "digest" => digest,
        }.compact
      end
    end

    # The result of verifying an archive snapshot directory.
    class Verification
      attr_reader :status, :diagnostics, :manifest, :signature, :root, :snapshot

      def initialize(status:, diagnostics: [], manifest: nil, signature: nil,
                     root: nil, snapshot: nil)
        @status = status
        @diagnostics = Array(diagnostics)
        @manifest = manifest
        @signature = signature
        @root = root
        @snapshot = snapshot
      end

      def valid?
        status == :valid
      end

      def failed?
        !valid?
      end

      def errors
        diagnostics.select(&:error?)
      end

      def warnings
        diagnostics.select(&:warning?)
      end

      def to_report
        {
          "status" => status.to_s,
          "valid" => valid?,
          "snapshot" => manifest&.snapshot_id,
          "digest" => manifest&.digest,
          "diagnostics" => diagnostics.map do |diagnostic|
            {
              "severity" => diagnostic.severity,
              "code" => diagnostic.code,
              "message" => diagnostic.message,
            }
          end,
        }
      end
    end

    # The result of verifying a chronological chain of archive snapshots.
    class ChainVerification
      attr_reader :verifications, :diagnostics

      def initialize(verifications: [], diagnostics: [])
        @verifications = Array(verifications)
        @diagnostics = Array(diagnostics)
      end

      def valid?
        verifications.all?(&:valid?) && diagnostics.none?(&:error?)
      end

      def failed?
        !valid?
      end

      def snapshots
        verifications.map(&:snapshot).compact
      end

      def to_report
        {
          "valid" => valid?,
          "snapshots" => verifications.map(&:to_report),
          "chain" => diagnostics.map do |diagnostic|
            {
              "severity" => diagnostic.severity,
              "code" => diagnostic.code,
              "message" => diagnostic.message,
            }
          end,
        }
      end
    end

    # A model with its payload loaded for re-rendering.
    class ModelContent
      attr_reader :model, :payload

      def initialize(model:, payload:)
        @model = model
        @payload = payload.to_s
      end

      def id
        model.id
      end

      def kind
        model.kind
      end

      def format
        model.format
      end
    end

    # One file produced by a renderer.
    class RenderedFile
      attr_reader :path, :content

      def initialize(path:, content:)
        @path = path.to_s
        @content = content.to_s
      end

      def sha256
        Digest::SHA256.hexdigest(content)
      end

      def size
        content.bytesize
      end
    end

    # The files produced by rendering one artifact.
    class RenderedArtifact
      attr_reader :artifact_id, :files

      def initialize(artifact_id:, files: [])
        @artifact_id = artifact_id.to_s
        @files = Array(files).map do |file|
          unless file.is_a?(RenderedFile)
            raise ArgumentError, "rendered files must be Archive::RenderedFile, got #{file.class}"
          end

          file
        end
      end

      def checksum
        lines = files.sort_by(&:path).map { |file| "#{file.path}: #{file.sha256}" }
        Digest::SHA256.hexdigest(lines.join("\n"))
      end

      def matches?(artifact)
        artifact.is_a?(ArchivedArtifact) &&
          checksum == artifact.checksum.to_s &&
          files.map(&:path).sort == Array(artifact.files).map(&:path).sort
      end
    end

    # The pluggable archive renderer interface: render an archived
    # artifact from its archived models alone, returning a
    # RenderedArtifact. Implementations are registered by id in a
    # RendererRegistry.
    class Renderer
      def id
        raise NotImplementedError, "#{self.class}#id is not implemented"
      end

      def render(artifact:, models:)
        raise NotImplementedError, "#{self.class}#render is not implemented"
      end
    end

    # The built-in renderer: re-renders each artifact file from the
    # preserved model payloads (one file receives the joined payloads of
    # the artifact's models; an artifact with as many files as models
    # maps them in order).
    class ModelPayloadRenderer < Renderer
      ID = "model-payload"

      def id
        ID
      end

      def render(artifact:, models:)
        paths = Array(artifact.files).map do |file|
          file.is_a?(ArchivedFile) ? file.path.to_s : file.to_s
        end
        contents = Array(models).map(&:payload)
        files =
          if paths.size == 1 && contents.any?
            [RenderedFile.new(path: paths.first, content: contents.join)]
          elsif paths.size == contents.size && paths.any?
            paths.zip(contents).map do |path, content|
              RenderedFile.new(path: path, content: content)
            end
          else
            raise Error.new(
              "renderer #{ID} cannot map #{contents.size} models to #{paths.size} artifact files",
              code: "mxg:archive/render-mismatch",
            )
          end
        RenderedArtifact.new(artifact_id: artifact.id, files: files)
      end
    end

    # The renderer registry: renderers registered by id.
    class RendererRegistry
      def initialize(renderers: [])
        @renderers = {}
        Array(renderers).each { |renderer| register(renderer) }
      end

      def register(renderer)
        unless renderer.is_a?(Renderer)
          raise ArgumentError, "renderers must be Archive::Renderer, got #{renderer.class}"
        end

        @renderers[renderer.id.to_s] = renderer
        renderer
      end

      def for(id)
        @renderers[id.to_s]
      end

      def ids
        @renderers.keys.sort
      end
    end

    # The re-rendered result of one archived artifact.
    class RenderedArtifactResult
      attr_reader :artifact, :rendered, :output_root, :matched, :lineage

      def initialize(artifact:, rendered:, output_root:, matched:, lineage: nil)
        @artifact = artifact
        @rendered = rendered
        @output_root = output_root
        @matched = matched == true
        @lineage = lineage
      end

      def matches?
        matched
      end

      def checksum
        rendered.checksum
      end

      def to_report
        {
          "artifact" => artifact.id,
          "checksum" => rendered.checksum,
          "matches" => matches?,
          "output" => output_root,
          "files" => rendered.files.map do |file|
            { "path" => file.path, "sha256" => file.sha256, "size" => file.size }
          end,
          "lineage" => lineage ? { "artifact" => lineage.artifact_id, "sha256" => lineage.sha256 } : nil,
        }.compact
      end
    end

    # The result of re-rendering a snapshot: every artifact's rendered
    # result and the lineage integrity check.
    class RerenderResult
      attr_reader :snapshot, :artifacts

      def initialize(snapshot:, artifacts: [])
        @snapshot = snapshot
        @artifacts = Array(artifacts)
      end

      def matches?
        artifacts.all?(&:matches?)
      end

      # the preserved lineage digests still match their files and the
      # manifest's lineage digest
      def lineage_intact?
        entries = snapshot.lineage
        declared = snapshot.manifest.lineage_sha256.to_s
        return declared.empty? if entries.empty?

        recomputed = GraphCanonical.digest(entries.map(&:to_hash))
        return false unless recomputed == declared

        entries.all? do |entry|
          full = File.join(snapshot.root, entry.path.to_s)
          File.file?(full) &&
            GraphCanonical.file_sha256(full) == entry.sha256.to_s
        end
      end

      def to_report
        {
          "snapshot" => snapshot.snapshot_id,
          "matches" => matches?,
          "lineage_intact" => lineage_intact?,
          "artifacts" => artifacts.map(&:to_report),
        }
      end
    end

    # The archive creator: writes a signed, immutable snapshot directory.
    class Creator
      attr_reader :signer

      def initialize(signer:)
        unless signer.is_a?(SignedPackage::Signer)
          raise ArgumentError,
                "signer must be a SignedPackage::Signer, got #{signer.class}"
        end

        @signer = signer
      end

      def create(root:, models: [], artifacts: [], lineage: [],
                 previous: nil, now: Time.now.utc, snapshot_id: nil)
        root = File.expand_path(root)
        manifest_path = File.join(root, MANIFEST_FILENAME)
        if File.file?(manifest_path)
          raise Error.new(
            "archive snapshot #{root} already has #{MANIFEST_FILENAME}; snapshots are immutable",
            code: "mxg:archive/immutable",
          )
        end

        time = coerce_time(now)
        model_sources = normalize_models(models)
        artifact_sources = normalize_artifacts(artifacts)
        lineage_sources = normalize_lineage(lineage)
        validate_unique_ids!(model_sources, artifact_sources, lineage_sources)

        archived_model_ids = model_sources.map(&:id)
        artifact_sources.each do |artifact|
          Array(artifact.model_ids).each do |model_id|
            next if archived_model_ids.include?(model_id.to_s)

            raise Error.new(
              "artifact #{artifact.id.inspect} references unarchived model #{model_id.inspect}",
              code: "mxg:archive/unknown-model-reference",
            )
          end
        end
        lineage_sources.each do |lineage_source|
          next if artifact_sources.any? { |artifact| artifact.id == lineage_source.artifact_id }

          raise Error.new(
            "lineage record references unarchived artifact #{lineage_source.artifact_id.inspect}",
            code: "mxg:archive/unknown-artifact-reference",
          )
        end

        previous_snapshot = previous.is_a?(Snapshot) ? previous : nil
        previous_digest_value = previous_digest(previous)
        if previous_snapshot
          previous_created = coerce_time(previous_snapshot.created_at)
          if time < previous_created
            raise Error.new(
              "snapshot timestamp #{time.iso8601} precedes the previous snapshot #{previous_snapshot.snapshot_id.inspect} (#{previous_created.iso8601})",
              code: "mxg:archive/chain-timestamp",
            )
          end
        end

        FileUtils.mkdir_p(root)
        archived_models = model_sources.map { |source| write_model(root, source) }
        archived_artifacts = artifact_sources.map { |source| write_artifact(root, source) }
        archived_lineage = lineage_sources.map { |source| write_lineage(root, source) }
        lineage_sha256 =
          if archived_lineage.empty?
            nil
          else
            GraphCanonical.digest(archived_lineage.map(&:to_hash))
          end

        manifest = Manifest.new(
          schema_version: SCHEMA_VERSION,
          snapshot_id: snapshot_id.to_s.empty? ? nil : snapshot_id.to_s,
          created_at: time.iso8601,
          previous_snapshot_digest: previous_digest_value,
          models: archived_models,
          artifacts: archived_artifacts,
          lineage: archived_lineage,
          lineage_sha256: lineage_sha256,
        )
        if manifest.snapshot_id.to_s.empty?
          manifest.snapshot_id = "snapshot-#{manifest.digest[0, 16]}"
        end
        signature = SignedPackage.sign_payload(
          SignedPackage.canonical_bytes(manifest),
          signer: signer,
          signed_at: time,
        )
        envelope = Envelope.new(
          schema_version: SCHEMA_VERSION,
          manifest: manifest,
          signature: signature,
        )
        File.write(manifest_path, SignedPackage.envelope_json(envelope))
        Snapshot.new(root: root, manifest: manifest, signature: signature,
                     envelope: envelope)
      end

      private

      def coerce_time(value)
        case value
        when Time then value.getutc
        when String then Time.iso8601(value).getutc
        else raise ArgumentError, "invalid archive time #{value.inspect}"
        end
      rescue ArgumentError
        raise ArgumentError, "invalid archive time #{value.inspect}"
      end

      def normalize_models(models)
        Array(models).map { |item| Archive.capture_model(item) }
      end

      def normalize_artifacts(artifacts)
        Array(artifacts).map do |item|
          case item
          when ArtifactSource then item
          when GraphArtifact
            ArtifactSource.new(
              id: item.id, kind: item.kind, destination: item.destination,
              root: item.root, files: item.files,
            )
          else
            raise ArgumentError,
                  "artifacts must be GraphArtifact or Archive::ArtifactSource, got #{item.class}"
          end
        end
      end

      def normalize_lineage(records)
        Array(records).map do |item|
          case item
          when LineageSource then item
          when GraphRecord, Hash
            record = item.is_a?(GraphRecord) ? item : GraphRecord.from(item)
            artifact = record["artifact"]
            artifact_id = artifact.is_a?(GraphRecord) ? artifact["id"] : artifact
            if artifact_id.to_s.empty?
              raise ArgumentError, "lineage record must carry its artifact id"
            end

            LineageSource.new(artifact_id: artifact_id, record: item)
          else
            raise ArgumentError,
                  "lineage records must be Archive::LineageSource or GraphLineage records, got #{item.class}"
          end
        end
      end

      def validate_unique_ids!(models, artifacts, lineage)
        duplicates = models.map(&:id).tally.select { |_, count| count > 1 }.keys
        raise Error.new("duplicate model ids #{duplicates.inspect}", code: "mxg:archive/duplicate-id") if duplicates.any?

        duplicates = artifacts.map(&:id).tally.select { |_, count| count > 1 }.keys
        raise Error.new("duplicate artifact ids #{duplicates.inspect}", code: "mxg:archive/duplicate-id") if duplicates.any?

        duplicates = lineage.map(&:artifact_id).tally.select { |_, count| count > 1 }.keys
        raise Error.new("duplicate lineage records for artifacts #{duplicates.inspect}", code: "mxg:archive/duplicate-id") if duplicates.any?
      end

      def previous_digest(previous)
        return nil if previous.nil?
        return previous.manifest.digest if previous.is_a?(Snapshot)
        return previous.to_s if previous.is_a?(String)

        raise ArgumentError,
              "previous must be an Archive::Snapshot, a manifest digest string, or nil"
      end

      def write_model(root, source)
        safe = source.id.gsub(/[^A-Za-z0-9._-]+/, "_")
        extension = case source.format
                    when "lutaml-yaml" then ".yaml"
                    when "canonical-json" then ".json"
                    else ".txt"
                    end
        relative = "models/#{safe}-#{Digest::SHA256.hexdigest(source.id)[0, 8]}#{extension}"
        full = File.join(root, relative)
        FileUtils.mkdir_p(File.dirname(full))
        payload = source.payload.to_s
        File.binwrite(full, payload)
        ArchivedModel.new(
          id: source.id,
          kind: source.kind,
          format: source.format,
          path: relative,
          sha256: Digest::SHA256.hexdigest(payload),
          size: payload.bytesize,
        )
      end

      def write_artifact(root, source)
        directory = "artifacts/#{safe_id(source.id)}"
        base = File.join(root, directory)
        files = Array(source.files).map do |item|
          relative = item.is_a?(ArchivedFile) ? item.path.to_s : item.to_s
          unless Archive.safe_relative_path?(relative)
            raise Error.new(
              "artifact #{source.id.inspect} file path #{relative.inspect} is not a safe relative path",
              code: "mxg:archive/invalid-path",
            )
          end

          source_path = File.join(source.root.to_s, relative)
          unless File.file?(source_path)
            raise Error.new(
              "artifact #{source.id.inspect} file #{relative.inspect} is missing under #{source.root}",
              code: "mxg:archive/artifact-missing",
            )
          end

          content = File.binread(source_path)
          destination = File.join(base, relative)
          FileUtils.mkdir_p(File.dirname(destination))
          File.binwrite(destination, content)
          ArchivedFile.new(
            path: relative,
            sha256: Digest::SHA256.hexdigest(content),
            size: content.bytesize,
          )
        end.sort_by(&:path)

        ArchivedArtifact.new(
          id: source.id,
          kind: source.kind,
          destination: source.destination,
          checksum: Archive.artifact_checksum(files),
          path: directory,
          files: files,
          model_ids: Array(source.model_ids).map(&:to_s),
          renderer: source.renderer.to_s.empty? ? ModelPayloadRenderer::ID : source.renderer.to_s,
        )
      end

      def write_lineage(root, source)
        relative = "lineage/#{safe_id(source.artifact_id)}.json"
        content = GraphCanonical.json(source.record)
        full = File.join(root, relative)
        FileUtils.mkdir_p(File.dirname(full))
        File.write(full, content)
        ArchivedLineage.new(
          artifact_id: source.artifact_id,
          path: relative,
          sha256: Digest::SHA256.hexdigest(content),
          size: content.bytesize,
        )
      end

      def safe_id(id)
        value = id.to_s.gsub(/[^A-Za-z0-9._-]+/, "_")
        "#{value}-#{Digest::SHA256.hexdigest(id.to_s)[0, 8]}"
      end
    end

    # The archive verifier: checks the manifest envelope, the signature
    # against the trust policy, every model/artifact/lineage file digest
    # and size, the artifact and lineage checksums, and unexpected files.
    class Verifier
      attr_reader :trust_policy

      def initialize(trust_policy:)
        raise ArgumentError, "trust_policy is required" if trust_policy.nil?

        @trust_policy = trust_policy
      end

      def verify(root)
        root = File.expand_path(root)
        diagnostics = []
        path = File.join(root, MANIFEST_FILENAME)
        unless File.file?(path)
          diagnostics << Archive.diagnostic(
            "archive manifest #{MANIFEST_FILENAME} is missing",
            code: "mxg:archive/manifest-missing",
          )
          return Verification.new(status: :invalid, diagnostics: diagnostics,
                                  root: root)
        end

        envelope = parse_envelope(path, diagnostics)
        unless envelope
          return Verification.new(status: :invalid, diagnostics: diagnostics,
                                  root: root)
        end

        manifest = envelope.manifest
        if manifest.nil?
          diagnostics << Archive.diagnostic(
            "archive manifest is missing from the envelope",
            code: "mxg:archive/manifest-missing",
          )
          return Verification.new(status: :invalid, diagnostics: diagnostics,
                                  root: root)
        end

        validate_manifest(root, manifest, diagnostics)
        diagnostics.concat(verify_signature(envelope, manifest))
        status = diagnostics.any?(&:error?) ? :invalid : :valid
        snapshot =
          if status == :valid
            Snapshot.new(root: root, manifest: manifest,
                         signature: envelope.signature, envelope: envelope)
          end
        Verification.new(
          status: status, diagnostics: diagnostics, manifest: manifest,
          signature: envelope.signature, root: root, snapshot: snapshot,
        )
      end

      def load(root)
        verification = verify(root)
        unless verification.valid?
          first = verification.errors.first
          error = Error.new(
            "archive verification failed: " \
            "#{verification.errors.map(&:message).join('; ')}",
            code: first&.code || Error.default_code,
          )
          error.diagnostics = verification.errors
          raise error
        end
        verification.snapshot
      end

      private

      def parse_envelope(path, diagnostics)
        data = JSON.parse(File.read(path))
        Envelope.from_hash(data)
      rescue JSON::ParserError, TypeError, ArgumentError => e
        diagnostics << Archive.diagnostic(
          "archive manifest #{MANIFEST_FILENAME} is malformed: #{e.message}",
          code: "mxg:archive/manifest-malformed",
        )
        nil
      end

      def verify_signature(envelope, manifest)
        diagnostics = []
        signature = envelope.signature
        diagnostics.concat(
          SignedPackage.verify_signature(
            signature: signature,
            bytes: SignedPackage.canonical_bytes(manifest),
            trust_policy: trust_policy,
            code_prefix: "mxg:archive",
            channel: "archive",
          ),
        )
        diagnostics.concat(timestamp_order(manifest, signature))
        diagnostics
      end

      def timestamp_order(manifest, signature)
        return [] if signature.nil?

        created = SignedPackage.parse_timestamp(manifest.created_at)
        signed = SignedPackage.parse_timestamp(signature.signed_at)
        return [] if created.nil? || signed.nil?
        return [] if signed >= created

        [Archive.diagnostic(
          "signature timestamp #{signature.signed_at} precedes the snapshot " \
          "creation time #{manifest.created_at}",
          code: "mxg:archive/timestamp-order",
        )]
      end

      def validate_manifest(root, manifest, diagnostics)
        if manifest.schema_version.to_s != SCHEMA_VERSION
          diagnostics << Archive.diagnostic(
            "unsupported archive schema_version #{manifest.schema_version.inspect}",
            code: "mxg:archive/schema-version",
            severity: GraphDiagnostic::WARNING,
          )
        end
        if SignedPackage.parse_timestamp(manifest.created_at).nil?
          diagnostics << Archive.diagnostic(
            "snapshot created_at #{manifest.created_at.inspect} is not a valid ISO-8601 time",
            code: "mxg:archive/timestamp-invalid",
          )
        end

        expected_files = []
        model_ids = []
        models = Array(manifest.models)
        validate_duplicates(models.map(&:id), "model", diagnostics)
        models.each do |model|
          model_ids << model.id.to_s
          relative = model.path.to_s
          expected_files << relative
          unless Archive.safe_relative_path?(relative)
            diagnostics << Archive.diagnostic(
              "archived model #{model.id.inspect} path #{relative.inspect} is not a safe relative path",
              code: "mxg:archive/invalid-path",
            )
            next
          end

          full = File.join(root, relative)
          unless File.file?(full)
            diagnostics << Archive.diagnostic(
              "archived model #{model.id.inspect} payload #{relative.inspect} is missing",
              code: "mxg:archive/model-missing",
            )
            next
          end
          size = File.size(full)
          if model.size && model.size.to_i != size
            diagnostics << Archive.diagnostic(
              "archived model #{model.id.inspect} payload size #{size} does not match manifest #{model.size}",
              code: "mxg:archive/model-size-mismatch",
            )
          end
          sha = GraphCanonical.file_sha256(full)
          next if model.sha256.to_s == sha

          diagnostics << Archive.diagnostic(
            "archived model #{model.id.inspect} payload checksum #{sha} does not match manifest #{model.sha256}",
            code: "mxg:archive/model-tampered",
            remediation: "the archived model payload was modified after archiving",
          )
        end

        artifacts = Array(manifest.artifacts)
        artifact_ids = []
        validate_duplicates(artifacts.map(&:id), "artifact", diagnostics)
        artifacts.each do |artifact|
          artifact_ids << artifact.id.to_s
          base = artifact.path.to_s
          unless Archive.safe_relative_path?(base)
            diagnostics << Archive.diagnostic(
              "archived artifact #{artifact.id.inspect} path #{base.inspect} is not a safe relative path",
              code: "mxg:archive/invalid-path",
            )
            next
          end

          file_entries = Array(artifact.files)
          file_entries.each do |file_entry|
            relative = file_entry.path.to_s
            expected_files << File.join(base, relative)
            unless Archive.safe_relative_path?(relative)
              diagnostics << Archive.diagnostic(
                "archived artifact #{artifact.id.inspect} file path #{relative.inspect} is not a safe relative path",
                code: "mxg:archive/invalid-path",
              )
              next
            end

            full = File.join(root, base, relative)
            unless File.file?(full)
              diagnostics << Archive.diagnostic(
                "archived artifact #{artifact.id.inspect} file #{relative.inspect} is missing",
                code: "mxg:archive/artifact-missing",
              )
              next
            end
            if file_entry.size && file_entry.size.to_i != File.size(full)
              diagnostics << Archive.diagnostic(
                "archived artifact #{artifact.id.inspect} file #{relative.inspect} size does not match manifest",
                code: "mxg:archive/artifact-size-mismatch",
              )
            end
            sha = GraphCanonical.file_sha256(full)
            unless file_entry.sha256.to_s == sha
              diagnostics << Archive.diagnostic(
                "archived artifact #{artifact.id.inspect} file #{relative.inspect} checksum does not match manifest",
                code: "mxg:archive/artifact-tampered",
                remediation: "the archived artifact was modified after archiving",
              )
            end
          end

          recomputed = Archive.artifact_checksum(file_entries)
          unless artifact.checksum.to_s == recomputed
            diagnostics << Archive.diagnostic(
              "archived artifact #{artifact.id.inspect} checksum does not match its files",
              code: "mxg:archive/artifact-checksum-mismatch",
            )
          end
          Array(artifact.model_ids).each do |model_id|
            next if model_ids.include?(model_id.to_s)

            diagnostics << Archive.diagnostic(
              "archived artifact #{artifact.id.inspect} references unknown model #{model_id.inspect}",
              code: "mxg:archive/unknown-model-reference",
            )
          end
        end

        lineage_entries = Array(manifest.lineage)
        validate_duplicates(lineage_entries.map(&:artifact_id), "lineage", diagnostics)
        lineage_entries.each do |lineage_entry|
          relative = lineage_entry.path.to_s
          expected_files << relative
          unless Archive.safe_relative_path?(relative)
            diagnostics << Archive.diagnostic(
              "archived lineage path #{relative.inspect} is not a safe relative path",
              code: "mxg:archive/invalid-path",
            )
            next
          end
          unless artifact_ids.include?(lineage_entry.artifact_id.to_s)
            diagnostics << Archive.diagnostic(
              "archived lineage record references unknown artifact #{lineage_entry.artifact_id.inspect}",
              code: "mxg:archive/unknown-artifact-reference",
            )
          end

          full = File.join(root, relative)
          unless File.file?(full)
            diagnostics << Archive.diagnostic(
              "archived lineage file #{relative.inspect} is missing",
              code: "mxg:archive/lineage-missing",
            )
            next
          end
          if lineage_entry.size && lineage_entry.size.to_i != File.size(full)
            diagnostics << Archive.diagnostic(
              "archived lineage file #{relative.inspect} size does not match manifest",
              code: "mxg:archive/lineage-size-mismatch",
            )
          end
          sha = GraphCanonical.file_sha256(full)
          next if lineage_entry.sha256.to_s == sha

          diagnostics << Archive.diagnostic(
            "archived lineage file #{relative.inspect} checksum does not match manifest",
            code: "mxg:archive/lineage-tampered",
          )
        end

        declared_lineage = manifest.lineage_sha256.to_s
        if lineage_entries.empty?
          unless declared_lineage.empty?
            diagnostics << Archive.diagnostic(
              "lineage checksum is declared but no lineage entries are present",
              code: "mxg:archive/lineage-checksum-mismatch",
            )
          end
        else
          computed_lineage = GraphCanonical.digest(lineage_entries.map(&:to_hash))
          unless declared_lineage == computed_lineage
            diagnostics << Archive.diagnostic(
              "lineage checksum #{declared_lineage.inspect} does not match the lineage entries #{computed_lineage}",
              code: "mxg:archive/lineage-checksum-mismatch",
            )
          end
        end

        GraphCanonical.directory_files(root).each do |relative|
          next if relative == MANIFEST_FILENAME
          next if expected_files.include?(relative)

          diagnostics << Archive.diagnostic(
            "unexpected file #{relative.inspect} is not part of the archive snapshot",
            code: "mxg:archive/unexpected-file",
          )
        end
      end

      def validate_duplicates(ids, label, diagnostics)
        duplicates = ids.map(&:to_s).tally.select { |_, count| count > 1 }.keys
        return if duplicates.empty?

        diagnostics << Archive.diagnostic(
          "duplicate #{label} ids #{duplicates.inspect} in the archive manifest",
          code: "mxg:archive/duplicate-id",
        )
      end
    end

    # Verifies a chronological chain of archive snapshots: each snapshot
    # verified on its own, then its previous_snapshot_digest matched to
    # the preceding manifest digest and its timestamps checked
    # non-decreasing.
    class ChainVerifier
      def initialize(trust_policy:)
        @verifier = Verifier.new(trust_policy: trust_policy)
      end

      def verify(roots)
        verifications = Array(roots).map { |root| @verifier.verify(root) }
        diagnostics = []
        previous = nil
        verifications.each do |verification|
          manifest = verification.manifest
          next unless manifest

          if previous.nil?
            unless manifest.previous_snapshot_digest.to_s.empty?
              diagnostics << Archive.diagnostic(
                "snapshot #{manifest.snapshot_id.inspect} references a previous snapshot not included in the chain",
                code: "mxg:archive/chain-incomplete",
              )
            end
          else
            verify_link(previous, verification, diagnostics)
          end
          previous = verification
        end
        ChainVerification.new(verifications: verifications,
                              diagnostics: diagnostics)
      end

      private

      def verify_link(previous, current, diagnostics)
        manifest = current.manifest
        expected = previous.manifest.digest
        actual = manifest.previous_snapshot_digest.to_s
        if actual != expected
          diagnostics << Archive.diagnostic(
            "snapshot #{manifest.snapshot_id.inspect} previous digest #{actual.inspect} " \
            "does not match the preceding snapshot #{expected}",
            code: "mxg:archive/chain-broken",
          )
        end

        current_created = SignedPackage.parse_timestamp(manifest.created_at)
        previous_created = SignedPackage.parse_timestamp(previous.manifest.created_at)
        if current_created && previous_created && current_created < previous_created
          diagnostics << Archive.diagnostic(
            "snapshot #{manifest.snapshot_id.inspect} creation time precedes its predecessor",
            code: "mxg:archive/chain-timestamp",
          )
        end

        current_signed = SignedPackage.parse_timestamp(current.signature&.signed_at)
        previous_signed = SignedPackage.parse_timestamp(previous.signature&.signed_at)
        if current_signed && previous_signed && current_signed < previous_signed
          diagnostics << Archive.diagnostic(
            "snapshot #{manifest.snapshot_id.inspect} signature timestamp precedes its predecessor",
            code: "mxg:archive/chain-timestamp",
          )
        end
      end
    end

    # The archive re-renderer: loads the archived model payloads from a
    # verified snapshot and re-renders each artifact through its registered
    # renderer into output_dir, without consulting the original sources.
    class ReRenderer
      attr_reader :renderers

      def initialize(renderers: nil)
        @renderers = renderers || Archive.renderers
      end

      def re_render(snapshot:, output_dir:)
        unless snapshot.is_a?(Snapshot)
          raise ArgumentError, "snapshot must be an Archive::Snapshot, got #{snapshot.class}"
        end

        output_dir = File.expand_path(output_dir)
        results = Array(snapshot.artifacts).map do |artifact|
          unless Archive.safe_relative_path?(artifact.id.to_s)
            raise Error.new(
              "artifact id #{artifact.id.inspect} is not a safe output path",
              code: "mxg:archive/invalid-path",
            )
          end

          renderer_id = artifact.renderer.to_s.empty? ? ModelPayloadRenderer::ID : artifact.renderer.to_s
          renderer = renderers.for(renderer_id)
          unless renderer
            raise Error.new(
              "no archive renderer is registered for #{renderer_id.inspect}",
              code: "mxg:archive/unknown-renderer",
            )
          end

          models = Array(artifact.model_ids).map do |model_id|
            entry = snapshot.model_entry(model_id)
            unless entry
              raise Error.new(
                "artifact #{artifact.id.inspect} references missing archived model #{model_id.inspect}",
                code: "mxg:archive/unknown-model-reference",
              )
            end

            ModelContent.new(model: entry, payload: snapshot.read_model(entry))
          end
          rendered = renderer.render(artifact: artifact, models: models)
          artifact_output = File.join(output_dir, artifact.id.to_s)
          rendered.files.each do |file|
            unless Archive.safe_relative_path?(file.path)
              raise Error.new(
                "renderer #{renderer.id.inspect} produced unsafe path #{file.path.inspect}",
                code: "mxg:archive/invalid-path",
              )
            end

            full = File.join(artifact_output, file.path)
            FileUtils.mkdir_p(File.dirname(full))
            File.binwrite(full, file.content)
          end
          RenderedArtifactResult.new(
            artifact: artifact,
            rendered: rendered,
            output_root: artifact_output,
            matched: rendered.matches?(artifact),
            lineage: snapshot.lineage_for(artifact.id),
          )
        end
        RerenderResult.new(snapshot: snapshot, artifacts: results)
      end
    end

    class << self
      def create(root:, signer:, models: [], artifacts: [], lineage: [],
                 previous: nil, now: Time.now.utc, snapshot_id: nil)
        Creator.new(signer: signer).create(
          root: root, models: models, artifacts: artifacts, lineage: lineage,
          previous: previous, now: now, snapshot_id: snapshot_id,
        )
      end

      def verify(root, trust_policy:)
        Verifier.new(trust_policy: trust_policy).verify(root)
      end

      def load(root, trust_policy:)
        Verifier.new(trust_policy: trust_policy).load(root)
      end

      def verify_chain(roots, trust_policy:)
        ChainVerifier.new(trust_policy: trust_policy).verify(roots)
      end

      def re_render(snapshot:, output_dir:, renderers: nil)
        ReRenderer.new(renderers: renderers).re_render(
          snapshot: snapshot, output_dir: output_dir,
        )
      end

      # capture a semantic model (GraphModel / GraphObject, NodeContract or
      # an Archive::ModelSource) as a preserved model source
      def capture_model(model)
        case model
        when ModelSource then model
        when GraphModel, GraphObject
          payload, format = serialize_content(model)
          ModelSource.new(id: model.id, kind: model.kind, payload: payload,
                          format: format)
        when NodeContract
          ModelSource.new(
            id: model.id, kind: model.kind,
            payload: GraphCanonical.json(model.to_report),
            format: "canonical-json",
          )
        else
          raise ArgumentError,
                "cannot archive model #{model.class}: expected GraphModel, GraphObject, NodeContract or Archive::ModelSource"
        end
      end

      # capture a GraphArtifact (or an Archive::ArtifactSource)
      def capture_artifact(artifact, model_ids: [], renderer: nil)
        case artifact
        when ArtifactSource then artifact
        when GraphArtifact
          ArtifactSource.new(
            id: artifact.id, kind: artifact.kind,
            destination: artifact.destination, root: artifact.root,
            files: artifact.files, model_ids: model_ids, renderer: renderer,
          )
        else
          raise ArgumentError,
                "cannot archive artifact #{artifact.class}: expected GraphArtifact or Archive::ArtifactSource"
        end
      end

      # capture a lineage record (a GraphLineage#record_for record) for an
      # artifact
      def capture_lineage(artifact_id:, record:)
        LineageSource.new(artifact_id: artifact_id, record: record)
      end

      def renderers
        @renderers ||= RendererRegistry.new(renderers: [ModelPayloadRenderer.new])
      end

      def artifact_checksum(file_entries)
        lines = Array(file_entries).sort_by { |entry| entry.path.to_s }.map do |entry|
          "#{entry.path}: #{entry.sha256}"
        end
        Digest::SHA256.hexdigest(lines.join("\n"))
      end

      def safe_relative_path?(path)
        text = path.to_s
        return false if text.empty? || text.start_with?("/")

        parts = text.split("/")
        parts.none? { |part| part.empty? || part == "." || part == ".." }
      end

      def diagnostic(message, code:, severity: GraphDiagnostic::ERROR,
                     params: nil, remediation: nil)
        GraphDiagnostic.new(
          severity: severity, message: message, code: code,
          channel: "archive", params: params, remediation: remediation,
        )
      end

      private

      def serialize_content(model)
        content = model.content
        if content.is_a?(String)
          [content, "text"]
        elsif defined?(Lutaml::Model::Serializable) &&
              content.is_a?(Lutaml::Model::Serializable)
          [content.to_yaml, "lutaml-yaml"]
        elsif content.is_a?(Array) &&
              content.all? { |child| child.is_a?(GraphObject) }
          records = content.map do |child|
            {
              "id" => child.id.to_s,
              "kind" => child.kind.to_s,
              "attributes" => GraphCanonical.value(child.attributes),
            }
          end
          [GraphCanonical.json(records), "canonical-json"]
        elsif content.is_a?(Hash) || content.is_a?(GraphRecord)
          [GraphCanonical.json(content), "canonical-json"]
        else
          report = {
            "id" => model.id.to_s,
            "kind" => model.kind.to_s,
            "attributes" => GraphCanonical.value(model.attributes),
          }
          [GraphCanonical.json(report), "canonical-json"]
        end
      end
    end
  end
end
