# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "tmpdir"

RSpec.describe "RegistryEvidenceSource" do
  def build_package(dir, id:, version:)
    FileUtils.mkdir_p(File.join(dir, "ladl"))
    FileUtils.mkdir_p(File.join(dir, "outputs", "site"))
    File.write(File.join(dir, "ladl", "#{id}.lml"), "label style\n")
    File.write(File.join(dir, "outputs", "site", "site.yaml"),
               "base_url: https://example.org/#{id}\n")
    package = NextGraph::FlavorPackage.new(
      schema_version: "1",
      id: id,
      version: version,
      name: id.upcase,
      authors: ["Metanorma"],
      license: "CC0",
      lifecycle: "active",
      capabilities: ["metanorma"],
      declarations: NextGraph::FlavorDeclarations.new(
        ladl: "ladl", site: "outputs/site",
      ),
      provenance: NextGraph::FlavorProvenance.new(
        source: "gem", gem: "metanorma-#{id}", version: version,
        path: "data/#{id}",
      ),
    )
    File.write(File.join(dir, "flavor.yaml"), package.to_yaml)
    dir
  end

  def registry_with_package(dir, id: "iho", version: "1.0.0")
    source = build_package(File.join(dir, "source"), id: id, version: version)
    registry = NextGraph::PackageRegistry.new(File.join(dir, "registry"))
    [registry, registry.publish(source)]
  end

  def kit_for(checksum)
    NextGraph::ConformanceRunner::Kit.new(
      id: "kit-registry",
      title: "Registry release conformance",
      modalities: [
        NextGraph::ConformanceRunner::Modality.new(id: "evaluation"),
      ],
      requirements: [
        NextGraph::ConformanceRunner::Requirement.new(
          id: "req-release", modality: "evaluation",
        ),
      ],
      tests: [
        NextGraph::ConformanceRunner::Test.new(
          id: "test-status", requirement_id: "req-release",
          evaluator: "status",
        ),
        NextGraph::ConformanceRunner::Test.new(
          id: "test-digest", requirement_id: "req-release",
          evaluator: "artifact-digest", input: "sha256:#{checksum}",
        ),
      ],
    )
  end

  it "emits passing registry evidence and satisfies a scheduled conformance run" do
    Dir.mktmpdir("mxg-registry-conformance") do |dir|
      registry, entry = registry_with_package(dir)
      source = NextGraph::ConformanceRunner::RegistryEvidenceSource.new(
        registry: registry, id: "iho", version: "1.0.0",
        produced_at: "2026-12-30T01:00:00Z",
      )
      conformance_kit = kit_for(entry.checksum)

      evidence = source.evidence_for(kit: conformance_kit)
      expect(evidence.map(&:test_id)).to eq(%w[test-status test-digest])
      expect(evidence.map(&:status)).to eq(%w[pass pass])
      expect(evidence.map(&:artifact_sha256)).to eq([entry.checksum, entry.checksum])
      expect(evidence.map(&:artifact_path)).to eq(
        %w[packages/iho/1.0.0 packages/iho/1.0.0]
      )
      expect(evidence.map(&:produced_by)).to eq(%w[package-registry package-registry])
      expect(evidence.map(&:produced_at)).to eq(
        %w[2026-12-30T01:00:00Z 2026-12-30T01:00:00Z]
      )
      expect(source.diagnostics).to eq([])
      expect(source.evidence_for(kit: nil)).to eq([])

      schedule = NextGraph::ConformanceRunner::Schedule.new(
        id: "s-registry", kit_id: "kit-registry", every_seconds: 3600,
      )
      service = NextGraph::ConformanceRunner::Service.new(
        kits: [conformance_kit], schedules: [schedule],
        evidence_source: source,
      )
      runs = service.tick(now: Time.utc(2026, 12, 30, 2, 0, 0))
      expect(runs.size).to eq(1)
      expect(runs.first).to be_conformant
      expect(service.state_for("s-registry").last_status).to eq("conformant")
    end
  end

  it "reports failing evidence with the observed checksum when the payload is tampered" do
    Dir.mktmpdir("mxg-registry-conformance") do |dir|
      registry, entry = registry_with_package(dir)
      tampered = File.join(registry.package_dir("iho", "1.0.0"), "ladl", "iho.lml")
      File.write(tampered, "tampered\n")

      source = NextGraph::ConformanceRunner::RegistryEvidenceSource.new(
        registry: registry, id: "iho",
      )
      conformance_kit = kit_for(entry.checksum)
      evidence = source.evidence_for(kit: conformance_kit)
      expect(evidence.map(&:status)).to eq(%w[fail fail])
      expect(evidence.first.artifact_sha256).not_to eq(entry.checksum)

      run = NextGraph::ConformanceRunner.new(kit: conformance_kit).run(
        evidence: evidence, now: Time.utc(2026, 12, 30, 2, 0, 0),
      )
      expect(run).not_to be_conformant
      expect(run.requirement_status("req-release").tests.map(&:outcome))
        .to eq(%w[fail fail])
    end
  end

  it "records resolution diagnostics and yields no evidence for a missing package" do
    Dir.mktmpdir("mxg-registry-conformance") do |dir|
      registry = NextGraph::PackageRegistry.new(File.join(dir, "registry"))
      source = NextGraph::ConformanceRunner::RegistryEvidenceSource.new(
        registry: registry, id: "missing",
      )
      conformance_kit = kit_for("0" * 64)
      expect(source.evidence_for(kit: conformance_kit)).to eq([])
      expect(source.diagnostics.map(&:code)).to eq(["mxg:registry/not-found"])

      run = NextGraph::ConformanceRunner.new(kit: conformance_kit).run(
        evidence: source.evidence_for(kit: conformance_kit),
      )
      expect(run.requirement_status("req-release").tests.map(&:outcome))
        .to eq(%w[missing missing])
      expect(run).not_to be_conformant
    end
  end
end
