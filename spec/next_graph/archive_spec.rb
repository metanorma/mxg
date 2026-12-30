# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "json"
require "tmpdir"

RSpec.describe NextGraph::Archive do
  def write(path, content)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, content)
    path
  end

  def write_policy(path, key_id: "k1", secret: "secret-1",
                   valid_from: nil, valid_until: nil, revoked: nil,
                   allowed_algorithms: ["hmac-sha256"])
    lines = [
      'schema_version: "1"',
      "require_signature: true",
      "allowed_algorithms: [#{allowed_algorithms.join(', ')}]",
      "keys:",
      "  - key_id: #{key_id}",
      "    algorithm: hmac-sha256",
      "    key: #{secret}",
      "    owner: archive-test",
    ]
    lines << "    valid_from: #{valid_from}" if valid_from
    lines << "    valid_until: #{valid_until}" if valid_until
    lines << "    revoked: #{revoked}" unless revoked.nil?
    File.write(path, "#{lines.join("\n")}\n")
    NextGraph::SignedPackage::TrustPolicy.load_file(path)
  end

  def signer(key_id: "k1", secret: "secret-1")
    NextGraph::SignedPackage::HmacSigner.new(key_id: key_id, secret: secret)
  end

  def create_snapshot(root, source_dir:, payload: "semantic-model-content",
                      now: Time.utc(2026, 12, 30, 10, 0, 0), previous: nil,
                      lineage: :default, artifact_id: "report",
                      signer: signer(), model_ids: ["doc-1"],
                      renderer: nil)
    write(File.join(source_dir, "report.txt"), payload)
    model = NextGraph::GraphModel.new(id: "doc-1", kind: "file:adoc", content: payload)
    artifact = NextGraph::GraphArtifact.new(
      id: artifact_id, kind: "file:text", destination: "out",
      root: source_dir, files: ["report.txt"], model: model, output: nil,
    )
    records =
      if lineage == :default
        [{
          "artifact" => { "id" => artifact_id, "checksum" => artifact.checksum },
          "inputs" => [{ "target" => "doc-1" }],
        }]
      else
        lineage
      end
    described_class.create(
      root: root,
      signer: signer,
      models: [model],
      artifacts: [
        described_class.capture_artifact(artifact, model_ids: model_ids,
                                         renderer: renderer),
      ],
      lineage: records,
      previous: previous,
      now: now,
    )
  end

  it "creates and verifies a signed archive snapshot offline" do
    Dir.mktmpdir("mxg-archive") do |tmp|
      policy = write_policy(File.join(tmp, "trust.yaml"))
      payload = "semantic-model-content"
      source_dir = File.join(tmp, "source")
      root = File.join(tmp, "snapshot")
      snapshot = create_snapshot(root, source_dir: source_dir, payload: payload)

      expect(snapshot.snapshot_id).to start_with("snapshot-")
      expect(snapshot.manifest.schema_version).to eq("1")
      expect(snapshot.created_at).to eq("2026-12-30T10:00:00Z")
      expect(snapshot.previous_digest).to be_nil
      expect(snapshot.signature.key_id).to eq("k1")
      expect(snapshot.signature.signed_at).to eq("2026-12-30T10:00:00Z")

      model_entry = snapshot.manifest.models.first
      expect(model_entry.id).to eq("doc-1")
      expect(model_entry.kind).to eq("file:adoc")
      expect(model_entry.format).to eq("text")
      expect(model_entry.path).to start_with("models/doc-1-")
      expect(model_entry.sha256).to eq(Digest::SHA256.hexdigest(payload))
      expect(model_entry.size).to eq(payload.bytesize)

      artifact_entry = snapshot.manifest.artifacts.first
      expect(artifact_entry.id).to eq("report")
      expect(artifact_entry.kind).to eq("file:text")
      expect(artifact_entry.destination).to eq("out")
      expect(artifact_entry.model_ids).to eq(["doc-1"])
      expect(artifact_entry.renderer).to eq("model-payload")
      expect(artifact_entry.files.map(&:path)).to eq(["report.txt"])
      expect(artifact_entry.checksum)
        .to eq(Digest::SHA256.hexdigest("report.txt: #{Digest::SHA256.hexdigest(payload)}"))

      lineage_entry = snapshot.manifest.lineage.first
      expect(lineage_entry.artifact_id).to eq("report")
      expect(lineage_entry.path).to start_with("lineage/report-")
      expect(snapshot.manifest.lineage_sha256)
        .to eq(NextGraph::GraphCanonical.digest(snapshot.manifest.lineage.map(&:to_hash)))

      expect(File.file?(File.join(root, "mxg-archive.json"))).to eq(true)
      expect(File.file?(File.join(root, model_entry.path))).to eq(true)

      verification = described_class.verify(root, trust_policy: policy)
      expect(verification).to be_valid
      expect(verification.diagnostics).to be_empty
      expect(verification.manifest.snapshot_id).to eq(snapshot.snapshot_id)

      loaded = described_class.load(root, trust_policy: policy)
      expect(loaded.snapshot_id).to eq(snapshot.snapshot_id)
      expect(loaded.digest).to eq(snapshot.digest)
      expect(loaded.read_model(model_entry)).to eq(payload)
      expect(loaded.read_artifact_file(artifact_entry, artifact_entry.files.first))
        .to eq(payload)
      records = loaded.lineage_records("report")
      expect(records["artifact"]["id"]).to eq("report")

      report = loaded.to_report
      expect(report["snapshot"]).to eq(snapshot.snapshot_id)
      expect(report["digest"]).to eq(snapshot.digest)
      expect(report["lineage_sha256"]).to eq(snapshot.manifest.lineage_sha256)
    end
  end

  it "captures graph models, nodes and artifacts as archive sources" do
    node = NextGraph::NodeContract.new(
      id: "c1", kind: "clause", family: "document", address: "anchor:c1",
      title: "Clause", content_hash: "h1",
    )
    from_node = described_class.capture_model(node)
    expect(from_node.format).to eq("canonical-json")
    expect(JSON.parse(from_node.payload)["address"]).to eq("anchor:c1")

    pin = NextGraph::Projection::RevisionPin.new(address: "anchor:c1", edition: "2026")
    from_lutaml = described_class.capture_model(
      NextGraph::GraphModel.new(id: "pin-1", kind: "file:yaml", content: pin),
    )
    expect(from_lutaml.format).to eq("lutaml-yaml")
    expect(from_lutaml.payload).to include("address: anchor:c1")

    record_content = NextGraph::GraphRecord.from("id" => "r1", "kind" => "record")
    from_record = described_class.capture_model(
      NextGraph::GraphModel.new(id: "rec-1", kind: "file:yaml", content: record_content),
    )
    expect(from_record.format).to eq("canonical-json")
    expect(JSON.parse(from_record.payload)["id"]).to eq("r1")

    nested = NextGraph::GraphModel.new(
      id: "doc-1", kind: "file:adoc", content: [
        NextGraph::GraphObject.new(id: "c1", kind: "clause",
                                   attributes: NextGraph::GraphRecord.from("title" => "C")),
      ],
    )
    from_children = described_class.capture_model(nested)
    expect(from_children.format).to eq("canonical-json")
    expect(JSON.parse(from_children.payload).first["id"]).to eq("c1")

    source = described_class::ModelSource.new(id: "m", kind: "file:text", payload: "p")
    expect(described_class.capture_model(source)).to equal(source)
    expect { described_class.capture_model(Object.new) }
      .to raise_error(ArgumentError, /cannot archive model/)

    artifact = NextGraph::GraphArtifact.new(
      id: "a", kind: "file:text", destination: "out", root: "/tmp",
      files: ["x.txt"], model: nil, output: nil,
    )
    artifact_source = described_class.capture_artifact(
      artifact, model_ids: ["m"], renderer: "custom",
    )
    expect(artifact_source.id).to eq("a")
    expect(artifact_source.model_ids).to eq(["m"])
    expect(artifact_source.renderer).to eq("custom")
    expect { described_class.capture_artifact(Object.new) }
      .to raise_error(ArgumentError, /cannot archive artifact/)

    lineage_source = described_class.capture_lineage(artifact_id: "a", record: { "x" => 1 })
    expect(lineage_source.artifact_id).to eq("a")
  end

  it "fails verification when the archived model, artifact or lineage is tampered" do
    Dir.mktmpdir("mxg-archive") do |tmp|
      policy = write_policy(File.join(tmp, "trust.yaml"))
      payload = "semantic-model-content"

      model_root = File.join(tmp, "model-tamper")
      snapshot = create_snapshot(model_root, source_dir: File.join(tmp, "src-model"),
                                 payload: payload)
      model_path = File.join(model_root, snapshot.manifest.models.first.path)
      File.write(model_path, payload.upcase)
      tampered_marker = described_class.verify(model_root, trust_policy: policy)
      expect(tampered_marker).to be_failed
      expect(tampered_marker.errors.map(&:code)).to include("mxg:archive/model-tampered")
      expect { described_class.load(model_root, trust_policy: policy) }
        .to raise_error(NextGraph::Archive::Error) do |error|
          expect(error.diagnostics.map(&:code)).to include("mxg:archive/model-tampered")
        end

      artifact_root = File.join(tmp, "artifact-tamper")
      artifact_snapshot = create_snapshot(artifact_root,
                                          source_dir: File.join(tmp, "src-artifact"),
                                          payload: payload)
      artifact = artifact_snapshot.manifest.artifacts.first
      artifact_path = File.join(artifact_root, artifact.path, artifact.files.first.path)
      File.write(artifact_path, payload.upcase)
      tampered_artifact = described_class.verify(artifact_root, trust_policy: policy)
      expect(tampered_artifact).to be_failed
      expect(tampered_artifact.errors.map(&:code))
        .to include("mxg:archive/artifact-tampered")

      lineage_root = File.join(tmp, "lineage-tamper")
      lineage_snapshot = create_snapshot(lineage_root,
                                         source_dir: File.join(tmp, "src-lineage"),
                                         payload: payload)
      lineage_path = File.join(lineage_root, lineage_snapshot.manifest.lineage.first.path)
      File.write(lineage_path, "#{File.read(lineage_path)} ")
      tampered_lineage = described_class.verify(lineage_root, trust_policy: policy)
      expect(tampered_lineage).to be_failed
      expect(tampered_lineage.errors.map(&:code))
        .to include("mxg:archive/lineage-tampered")
    end
  end

  it "fails verification when the manifest is tampered, malformed, missing or has extra files" do
    Dir.mktmpdir("mxg-archive") do |tmp|
      policy = write_policy(File.join(tmp, "trust.yaml"))
      root = File.join(tmp, "snapshot")
      create_snapshot(root, source_dir: File.join(tmp, "source"))
      manifest_path = File.join(root, "mxg-archive.json")
      original = File.read(manifest_path)

      data = JSON.parse(original)
      data["manifest"]["snapshot_id"] = "tampered"
      File.write(manifest_path, JSON.pretty_generate(data))
      tampered = described_class.verify(root, trust_policy: policy)
      expect(tampered).to be_failed
      codes = tampered.errors.map(&:code)
      expect(codes).to include("mxg:archive/signed-digest-mismatch")
      expect(codes).to include("mxg:archive/signature-invalid")

      File.write(manifest_path, "{not json")
      malformed = described_class.verify(root, trust_policy: policy)
      expect(malformed.errors.map(&:code)).to include("mxg:archive/manifest-malformed")

      File.write(manifest_path, original)
      File.write(File.join(root, "extra.txt"), "surprise")
      extra = described_class.verify(root, trust_policy: policy)
      expect(extra.errors.map(&:code)).to include("mxg:archive/unexpected-file")

      empty_root = File.join(tmp, "empty")
      FileUtils.mkdir_p(empty_root)
      missing = described_class.verify(empty_root, trust_policy: policy)
      expect(missing.errors.map(&:code)).to include("mxg:archive/manifest-missing")
    end
  end

  it "enforces the trust policy keys for archive signatures" do
    Dir.mktmpdir("mxg-archive") do |tmp|
      policy = write_policy(File.join(tmp, "trust.yaml"))
      root = File.join(tmp, "snapshot")
      create_snapshot(root, source_dir: File.join(tmp, "source"))

      wrong_secret = write_policy(File.join(tmp, "wrong.yaml"), secret: "other-secret")
      expect(described_class.verify(root, trust_policy: wrong_secret).errors.map(&:code))
        .to include("mxg:archive/signature-invalid")

      unknown_key = write_policy(File.join(tmp, "unknown.yaml"), key_id: "k9")
      expect(described_class.verify(root, trust_policy: unknown_key).errors.map(&:code))
        .to include("mxg:archive/unknown-key")

      revoked = write_policy(File.join(tmp, "revoked.yaml"), revoked: true)
      expect(described_class.verify(root, trust_policy: revoked).errors.map(&:code))
        .to include("mxg:archive/key-revoked")

      not_allowed = write_policy(File.join(tmp, "algos.yaml"),
                                 allowed_algorithms: ["ed25519"])
      expect(described_class.verify(root, trust_policy: not_allowed).errors.map(&:code))
        .to include("mxg:archive/algorithm-not-allowed")
    end
  end

  it "validates signatures long-term against key validity windows and verifies snapshot chains" do
    Dir.mktmpdir("mxg-archive") do |tmp|
      policy = write_policy(File.join(tmp, "trust.yaml"),
                            valid_from: "2026-01-01T00:00:00Z",
                            valid_until: "2026-06-01T00:00:00Z")
      early = File.join(tmp, "early")
      create_snapshot(early, source_dir: File.join(tmp, "src-early"),
                      now: Time.utc(2026, 3, 1, 0, 0, 0))
      expect(described_class.verify(early, trust_policy: policy)).to be_valid

      late = File.join(tmp, "late")
      create_snapshot(late, source_dir: File.join(tmp, "src-late"),
                      now: Time.utc(2026, 7, 1, 0, 0, 0))
      expect(described_class.verify(late, trust_policy: policy).errors.map(&:code))
        .to include("mxg:archive/key-not-valid-at-signing")

      t1 = Time.utc(2026, 12, 30, 10, 0, 0)
      chain_policy = write_policy(File.join(tmp, "chain-trust.yaml"))
      root1 = File.join(tmp, "s1")
      root2 = File.join(tmp, "s2")
      root3 = File.join(tmp, "s3")
      s1 = create_snapshot(root1, source_dir: File.join(tmp, "src1"), now: t1)
      s2 = create_snapshot(root2, source_dir: File.join(tmp, "src2"),
                           now: t1 + 60, previous: s1)
      s3 = create_snapshot(root3, source_dir: File.join(tmp, "src3"),
                           now: t1 + 120, previous: s2)
      expect(s2.previous_digest).to eq(s1.digest)
      expect(s3.previous_digest).to eq(s2.digest)

      chain = described_class.verify_chain([root1, root2, root3],
                                           trust_policy: chain_policy)
      expect(chain).to be_valid
      expect(chain.snapshots.map(&:snapshot_id))
        .to eq([s1.snapshot_id, s2.snapshot_id, s3.snapshot_id])
      expect(chain.to_report["valid"]).to eq(true)

      broken = described_class.verify_chain([root1, root3], trust_policy: chain_policy)
      expect(broken).not_to be_valid
      expect(broken.diagnostics.map(&:code)).to include("mxg:archive/chain-broken")

      incomplete = described_class.verify_chain([root2], trust_policy: chain_policy)
      expect(incomplete).not_to be_valid
      expect(incomplete.diagnostics.map(&:code)).to include("mxg:archive/chain-incomplete")

      reversed = described_class.verify_chain([root2, root1], trust_policy: chain_policy)
      expect(reversed).not_to be_valid
      codes = reversed.diagnostics.map(&:code)
      expect(codes).to include("mxg:archive/chain-broken")
      expect(codes).to include("mxg:archive/chain-timestamp")

      expect do
        create_snapshot(File.join(tmp, "s4"), source_dir: File.join(tmp, "src4"),
                        now: t1 - 1, previous: s1)
      end.to raise_error(NextGraph::Archive::Error) do |error|
        expect(error.code).to eq("mxg:archive/chain-timestamp")
      end

      expect do
        create_snapshot(root1, source_dir: File.join(tmp, "src1"), now: t1)
      end.to raise_error(NextGraph::Archive::Error) do |error|
        expect(error.code).to eq("mxg:archive/immutable")
      end

      model_path = File.join(root1, s1.manifest.models.first.path)
      File.write(model_path, "semantic-model-content".upcase)
      tampered_chain = described_class.verify_chain([root1, root2],
                                                    trust_policy: chain_policy)
      expect(tampered_chain).not_to be_valid
    end
  end

  it "re-renders archived artifacts from the stored model without the original sources" do
    Dir.mktmpdir("mxg-archive") do |tmp|
      policy = write_policy(File.join(tmp, "trust.yaml"))
      payload = "semantic-model-content"
      root = File.join(tmp, "snapshot")
      create_snapshot(root, source_dir: File.join(tmp, "source"), payload: payload)
      snapshot = described_class.load(root, trust_policy: policy)

      output_dir = File.join(tmp, "rendered")
      result = described_class.re_render(snapshot: snapshot, output_dir: output_dir)

      expect(result.matches?).to eq(true)
      expect(result.lineage_intact?).to eq(true)
      expect(result.artifacts.size).to eq(1)
      rendered = result.artifacts.first
      expect(rendered.artifact.id).to eq("report")
      expect(rendered.matches?).to eq(true)
      expect(rendered.checksum).to eq(snapshot.artifact_entry("report").checksum)
      expect(rendered.lineage.artifact_id).to eq("report")
      expect(rendered.output_root).to eq(File.join(output_dir, "report"))
      expect(File.read(File.join(output_dir, "report", "report.txt"))).to eq(payload)
      expect(result.to_report["matches"]).to eq(true)
      expect(result.to_report["lineage_intact"]).to eq(true)

      expect { described_class.re_render(snapshot: "not a snapshot", output_dir: output_dir) }
        .to raise_error(ArgumentError, /Snapshot/)
    end
  end

  it "re-renders through a pluggable renderer and rejects unknown renderers" do
    upcase_renderer_class = Class.new(NextGraph::Archive::Renderer) do
      def id
        "spec-upcase"
      end

      def render(artifact:, models:)
        first = Array(artifact.files).first
        path = first.is_a?(NextGraph::Archive::ArchivedFile) ? first.path : first.to_s
        content = Array(models).map(&:payload).join.upcase
        NextGraph::Archive::RenderedArtifact.new(
          artifact_id: artifact.id,
          files: [NextGraph::Archive::RenderedFile.new(path: path, content: content)],
        )
      end
    end

    Dir.mktmpdir("mxg-archive") do |tmp|
      policy = write_policy(File.join(tmp, "trust.yaml"))
      payload = "semantic-model-content"
      source_dir = File.join(tmp, "source")
      write(File.join(source_dir, "upper.txt"), payload.upcase)
      model = NextGraph::GraphModel.new(id: "doc-1", kind: "file:adoc", content: payload)
      artifact_source = described_class::ArtifactSource.new(
        id: "upper", kind: "file:text", destination: "out", root: source_dir,
        files: ["upper.txt"], model_ids: ["doc-1"], renderer: "spec-upcase",
      )
      root = File.join(tmp, "snapshot")
      described_class.create(
        root: root,
        signer: signer,
        models: [model],
        artifacts: [artifact_source],
        lineage: [{ "artifact" => { "id" => "upper" }, "inputs" => [] }],
        now: Time.utc(2026, 12, 30, 10, 0, 0),
      )
      snapshot = described_class.load(root, trust_policy: policy)
      registry = described_class::RendererRegistry.new(
        renderers: [
          described_class::ModelPayloadRenderer.new,
          upcase_renderer_class.new,
        ],
      )
      expect(registry.ids).to eq(%w[model-payload spec-upcase])
      output_dir = File.join(tmp, "rendered")
      result = described_class.re_render(
        snapshot: snapshot, output_dir: output_dir, renderers: registry,
      )
      expect(result.matches?).to eq(true)
      expect(File.read(File.join(output_dir, "upper", "upper.txt")))
        .to eq(payload.upcase)

      unknown_root = File.join(tmp, "unknown-renderer")
      write(File.join(source_dir, "report.txt"), payload)
      described_class.create(
        root: unknown_root,
        signer: signer,
        models: [model],
        artifacts: [
          described_class::ArtifactSource.new(
            id: "report", kind: "file:text", destination: "out", root: source_dir,
            files: ["report.txt"], model_ids: ["doc-1"], renderer: "missing-renderer",
          ),
        ],
        lineage: [],
        now: Time.utc(2026, 12, 30, 10, 0, 0),
      )
      loaded_unknown = described_class.load(unknown_root, trust_policy: policy)
      expect do
        described_class.re_render(
          snapshot: loaded_unknown, output_dir: File.join(tmp, "rendered-2"),
          renderers: registry,
        )
      end.to raise_error(NextGraph::Archive::Error) do |error|
        expect(error.code).to eq("mxg:archive/unknown-renderer")
      end

      tamper_root = File.join(tmp, "lineage-intact")
      snapshot_tamper = create_snapshot(tamper_root,
                                        source_dir: File.join(tmp, "src-tamper"),
                                        payload: payload)
      loaded_tamper = described_class.load(tamper_root, trust_policy: policy)
      lineage_path = File.join(tamper_root,
                               loaded_tamper.manifest.lineage.first.path)
      File.write(lineage_path, "#{File.read(lineage_path)} ")
      tampered_result = described_class.re_render(
        snapshot: loaded_tamper, output_dir: File.join(tmp, "rendered-3"),
      )
      expect(tampered_result.matches?).to eq(true)
      expect(tampered_result.lineage_intact?).to eq(false)
    end
  end

  it "validates archive creation inputs and supports snapshots without lineage" do
    Dir.mktmpdir("mxg-archive") do |tmp|
      policy = write_policy(File.join(tmp, "trust.yaml"))
      payload = "semantic-model-content"
      root = File.join(tmp, "no-lineage")
      snapshot = create_snapshot(root, source_dir: File.join(tmp, "source"),
                                 payload: payload, lineage: [])
      expect(snapshot.manifest.lineage).to eq([])
      expect(snapshot.manifest.lineage_sha256).to be_nil
      expect(described_class.verify(root, trust_policy: policy)).to be_valid
      loaded = described_class.load(root, trust_policy: policy)
      result = described_class.re_render(
        snapshot: loaded, output_dir: File.join(tmp, "rendered"),
      )
      expect(result.matches?).to eq(true)
      expect(result.lineage_intact?).to eq(true)

      source_dir = File.join(tmp, "source-missing")
      FileUtils.mkdir_p(source_dir)
      write(File.join(source_dir, "report.txt"), payload)
      model = NextGraph::GraphModel.new(id: "doc-1", kind: "file:adoc", content: payload)
      expect do
        described_class.create(
          root: File.join(tmp, "missing-artifact"),
          signer: signer,
          models: [model],
          artifacts: [
            described_class::ArtifactSource.new(
              id: "report", kind: "file:text", destination: "out",
              root: source_dir, files: ["not-there.txt"],
              model_ids: ["doc-1"],
            ),
          ],
          now: Time.utc(2026, 12, 30, 10, 0, 0),
        )
      end.to raise_error(NextGraph::Archive::Error) do |error|
        expect(error.code).to eq("mxg:archive/artifact-missing")
      end

      expect do
        described_class.create(
          root: File.join(tmp, "unknown-model"),
          signer: signer,
          models: [model],
          artifacts: [
            described_class::ArtifactSource.new(
              id: "report", kind: "file:text", destination: "out",
              root: source_dir, files: ["report.txt"],
              model_ids: ["missing-model"],
            ),
          ],
          now: Time.utc(2026, 12, 30, 10, 0, 0),
        )
      end.to raise_error(NextGraph::Archive::Error) do |error|
        expect(error.code).to eq("mxg:archive/unknown-model-reference")
      end

      expect do
        described_class.create(
          root: File.join(tmp, "duplicate-models"),
          signer: signer,
          models: [model, model],
          now: Time.utc(2026, 12, 30, 10, 0, 0),
        )
      end.to raise_error(NextGraph::Archive::Error) do |error|
        expect(error.code).to eq("mxg:archive/duplicate-id")
      end

      expect do
        described_class.create(
          root: File.join(tmp, "bad-signer"),
          signer: Object.new,
        )
      end.to raise_error(ArgumentError, /Signer/)
    end
  end

  it "renders multiple models into one artifact file with the default renderer" do
    artifact = NextGraph::Archive::ArchivedArtifact.new(
      id: "combined", kind: "file:text", destination: "out",
      checksum: "", path: "artifacts/combined",
      files: [NextGraph::Archive::ArchivedFile.new(path: "combined.txt")],
    )
    model_a = NextGraph::Archive::ArchivedModel.new(id: "a", kind: "file:text",
                                                    format: "text", path: "models/a.txt")
    model_b = NextGraph::Archive::ArchivedModel.new(id: "b", kind: "file:text",
                                                    format: "text", path: "models/b.txt")
    models = [
      NextGraph::Archive::ModelContent.new(model: model_a, payload: "one\n"),
      NextGraph::Archive::ModelContent.new(model: model_b, payload: "two\n"),
    ]
    rendered = NextGraph::Archive::ModelPayloadRenderer.new.render(
      artifact: artifact, models: models,
    )
    expect(rendered.files.map(&:path)).to eq(["combined.txt"])
    expect(rendered.files.first.content).to eq("one\ntwo\n")
    expect(rendered.matches?(artifact)).to eq(false)
  end
end
