# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "json"
require "tmpdir"

RSpec.describe NextGraph::LivingStandard do
  let(:collection) { Metanorma::Document::Collection }

  DEFINITION_YAML = <<~YAML
    schema_version: "1"
    name: demo-sections
    parameters:
      - {name: edition, type: string, default: "1.0"}
    select:
      kind: section
      ancestor_kinds: [edition]
    compose:
      order: spine
    emit:
      - kind: site-static
        destination: _site
        path_template: "{ancestor_path}/{slug}.html"
  YAML

  KIT_YAML = <<~YAML
    schema_version: "1"
    id: kit-standard
    title: Living standard conformance
    modalities:
      - id: evaluation
        name: Evaluation
        description: Observed evaluation of the published graph
    requirements:
      - id: req-graph
        title: Published graph is conformant
        class: baseline
        statement: The graph query result matches the expected address.
        modality: evaluation
    tests:
      - id: test-graph
        requirement: req-graph
        kit: kit-standard
        evaluator: status
  YAML

  def collection_node(id:, kind:, title:, canonical:, edition: "1.0",
                      content_hash: nil, metadata: {}, aliases: [])
    collection::InformationNode.new(
      id: id, kind: kind, title: title,
      identity: collection::Identity.new(
        canonical: canonical, aliases: aliases,
        content_hash: content_hash || "hash-#{id}",
      ),
      variant: collection::Variant.new(
        edition: edition, locale: "en", language: "en", script: "Latn",
        stage: "in-force",
      ),
      metadata: metadata,
    )
  end

  def collection_relation(type, from, to, order: 1, role: nil)
    collection::Relation.new(type: type, from: from, to: to, order: order,
                             role: role)
  end

  def snapshot_v1
    nodes = [
      collection_node(id: "pub-en", kind: "publication", title: "Demo",
                      canonical: "urn:collection:demo"),
      collection_node(id: "edition-1-en", kind: "edition",
                      title: "Edition 1.0",
                      canonical: "urn:collection:demo#edition:1.0"),
      collection_node(id: "sec-1-en", kind: "section", title: "Section 1",
                      canonical: "urn:collection:demo#section:1"),
      collection_node(id: "clause-1-en", kind: "clause", title: "Clause 1",
                      canonical: "urn:collection:demo#clause:1",
                      content_hash: "c1-v1"),
      collection_node(id: "clause-2-en", kind: "clause", title: "Clause 2",
                      canonical: "urn:collection:demo#clause:2",
                      content_hash: "c2-v1"),
    ]
    relations = [
      collection_relation("contains", "pub-en", "edition-1-en",
                          role: "edition"),
      collection_relation("contains", "edition-1-en", "sec-1-en",
                          role: "section"),
      collection_relation("contains", "sec-1-en", "clause-1-en",
                          role: "clause"),
      collection_relation("contains", "sec-1-en", "clause-2-en",
                          role: "clause"),
    ]
    NextGraph::Agent::GraphSnapshot.from_graph(
      collection::Graph.new(nodes: nodes, relations: relations,
                            metadata: { "collection" => "demo" }),
      name: "Demo standard",
    )
  end

  def snapshot_v2
    nodes = [
      collection_node(id: "pub-en", kind: "publication", title: "Demo",
                      canonical: "urn:collection:demo"),
      collection_node(id: "edition-1-en", kind: "edition",
                      title: "Edition 1.0",
                      canonical: "urn:collection:demo#edition:1.0"),
      collection_node(id: "sec-1-en", kind: "section", title: "Section 1",
                      canonical: "urn:collection:demo#section:1"),
      collection_node(id: "clause-1-en", kind: "clause",
                      title: "Clause 1 (revised)",
                      canonical: "urn:collection:demo#clause:1",
                      content_hash: "c1-v2"),
      collection_node(id: "clause-3-en", kind: "clause", title: "Clause 3",
                      canonical: "urn:collection:demo#clause:3",
                      content_hash: "c3-v1"),
    ]
    relations = [
      collection_relation("contains", "pub-en", "edition-1-en",
                          role: "edition"),
      collection_relation("contains", "edition-1-en", "sec-1-en",
                          role: "section"),
      collection_relation("contains", "sec-1-en", "clause-1-en",
                          role: "clause"),
      collection_relation("contains", "sec-1-en", "clause-3-en",
                          role: "clause"),
    ]
    NextGraph::Agent::GraphSnapshot.from_graph(
      collection::Graph.new(nodes: nodes, relations: relations,
                            metadata: { "collection" => "demo" }),
      name: "Demo standard",
    )
  end

  def trust_policy(material: "standard-secret")
    NextGraph::SignedPackage::TrustPolicy.new(
      schema_version: "1",
      require_signature: true,
      allowed_algorithms: ["hmac-sha256"],
      keys: [
        NextGraph::SignedPackage::TrustedKey.new(
          key_id: "standard-key", algorithm: "hmac-sha256",
          material: material, owner: "standard-test",
          valid_from: "2026-01-01T00:00:00Z",
          valid_until: "2027-12-31T00:00:00Z",
        ),
      ],
    )
  end

  def signer
    NextGraph::SignedPackage::HmacSigner.new(
      key_id: "standard-key", secret: "standard-secret",
    )
  end

  let(:definition) { NextGraph::Projection::Definition.from_yaml(DEFINITION_YAML) }
  let(:kit) { NextGraph::ConformanceRunner::Kit.from_yaml(KIT_YAML) }
  let(:query) { NextGraph::Projection::Query.from_hash("kind" => "section") }

  def manifest_of(publication)
    publication.manifest.to_report
  end

  def evidence(status: "pass")
    NextGraph::ConformanceRunner::Evidence.new(
      id: "ev-standard", test_id: "test-graph", requirement_id: "req-graph",
      status: status, produced_at: "2027-01-01T00:00:00Z",
    )
  end

  it "publishes, signs and resolves a versioned living standard with its definition and kit" do
    Dir.mktmpdir("mxg-standard") do |dir|
      registry = NextGraph::PackageRegistry.new(File.join(dir, "registry"))
      publication = described_class.publish(
        snapshot: snapshot_v1, id: "demo-standard", version: "1.0.0",
        signer: signer, trust_policy: trust_policy, registry: registry,
        name: "Demo standard", published_at: "2027-01-01T00:00:00Z",
        definition: definition, kit: kit,
      )

      expect(publication.id).to eq("demo-standard")
      expect(publication.version).to eq("1.0.0")
      expect(publication.signed?).to be(true)
      expect(publication.key_id).to eq("standard-key")
      expect(publication.algorithm).to eq("hmac-sha256")
      expect(publication.signed_at).to eq("2027-01-01T00:00:00Z")
      expect(publication.package_paths).to include(
        "graph.json", "publication.json", "changes.json",
        "definition.yaml", "kit.yml", "mxg-lineage.json",
      )
      expect(publication.snapshot.nodes.map(&:id)).to eq(
        %w[pub-en edition-1-en sec-1-en clause-1-en clause-2-en],
      )
      manifest = manifest_of(publication)
      expect(manifest).to include(
        "id" => "demo-standard",
        "version" => "1.0.0",
        "name" => "Demo standard",
        "published_at" => "2027-01-01T00:00:00Z",
        "nodes" => 5,
        "relations" => 4,
        "definition_file" => "definition.yaml",
        "kit_file" => "kit.yml",
        "graph_file" => "graph.json",
      )
      expect(manifest["graph_sha256"]).to match(/\A[0-9a-f]{64}\z/)
      expect(manifest["changes_sha256"]).to match(/\A[0-9a-f]{64}\z/)
      expect(manifest["lineage_sha256"]).to match(/\A[0-9a-f]{64}\z/)
      expect(manifest["previous_version"]).to be_nil
      expect(publication.definition.name).to eq("demo-sections")
      expect(publication.kit.id).to eq("kit-standard")

      changes = publication.changes
      expect(changes.from_version).to be_nil
      expect(changes.to_version).to eq("1.0.0")
      expect(changes.added.map(&:node_id)).to match_array(
        %w[pub-en edition-1-en sec-1-en clause-1-en clause-2-en],
      )
      expect(changes.removed).to eq([])
      expect(changes.modified).to eq([])
      clause_impact = changes.impacts.find do |item|
        item.node_id == "clause-1-en"
      end
      expect(clause_impact.impacted.map(&:id)).to eq(
        %w[sec-1-en edition-1-en pub-en],
      )

      release = registry.resolve("demo-standard")
      expect(release.entry.version).to eq("1.0.0")
      expect(release.entry.kind).to eq("graph")
      expect(release.entry.signed).to be(true)
      expect(registry.verify("demo-standard", trust_policy: trust_policy))
        .to be_valid

      resolved = described_class.resolve(
        registry: registry, id: "demo-standard", trust_policy: trust_policy,
      )
      expect(resolved.version).to eq("1.0.0")
      expect(resolved.signed?).to be(true)
      expect(resolved.snapshot.nodes.map(&:id)).to eq(
        publication.snapshot.nodes.map(&:id),
      )
      expect(resolved.definition.name).to eq("demo-sections")
      expect(resolved.kit.id).to eq("kit-standard")
      expect(resolved.changes.added.size).to eq(5)
      expect(resolved.to_report).to include(
        "id" => "demo-standard", "version" => "1.0.0",
        "valid" => true, "definition" => true, "kit" => true,
        "nodes" => 5, "relations" => 4,
      )

      loaded = NextGraph::SignedPackage.load(
        resolved.root, trust_policy: trust_policy,
      )
      expect(loaded.package_id).to eq("demo-standard@1.0.0")
      expect(loaded.lineage_records.first["package"])
        .to eq("demo-standard@1.0.0")
      expect(loaded.lineage_records.first["graph_sha256"])
        .to eq(manifest["graph_sha256"])
    end
  end

  it "updates a standard with a new edition, change stream and impact analysis" do
    Dir.mktmpdir("mxg-standard-update") do |dir|
      registry = NextGraph::PackageRegistry.new(File.join(dir, "registry"))
      first = described_class.publish(
        snapshot: snapshot_v1, id: "demo-standard", version: "1.0.0",
        signer: signer, trust_policy: trust_policy, registry: registry,
        name: "Demo standard", published_at: "2027-01-01T00:00:00Z",
        definition: definition, kit: kit,
      )
      second = described_class.update(
        snapshot: snapshot_v2, id: "demo-standard", version: "1.1.0",
        signer: signer, trust_policy: trust_policy, registry: registry,
        published_at: "2027-02-01T00:00:00Z",
      )

      expect(second.version).to eq("1.1.0")
      second_manifest = manifest_of(second)
      expect(second_manifest["previous_version"]).to eq("1.0.0")
      expect(second_manifest["previous_manifest_digest"])
        .to eq(first.manifest_digest)
      expect(second_manifest["published_at"]).to eq("2027-02-01T00:00:00Z")
      expect(second.key_id).to eq("standard-key")

      changes = second.changes
      expect(changes.from_version).to eq("1.0.0")
      expect(changes.to_version).to eq("1.1.0")
      expect(changes.added.map(&:node_id)).to eq(["clause-3-en"])
      expect(changes.removed.map(&:node_id)).to eq(["clause-2-en"])
      expect(changes.modified.map(&:node_id)).to match_array(
        %w[clause-1-en sec-1-en],
      )
      modified = changes.modified.find { |event| event.node_id == "clause-1-en" }
      expect(modified.changed_fields).to include("title", "content_hash")
      expect(modified.before_hash).to eq("c1-v1")
      expect(modified.after_hash).to eq("c1-v2")
      section_change = changes.modified.find { |event| event.node_id == "sec-1-en" }
      expect(section_change.changed_fields).to include("relations")

      impact = changes.impacts.find { |item| item.node_id == "clause-1-en" }
      expect(impact).not_to be_nil
      expect(impact.change_type).to eq("modified")
      expect(impact.impacted.map(&:id)).to eq(
        %w[sec-1-en edition-1-en pub-en],
      )
      expect(impact.impacted.map(&:distance)).to eq([1, 2, 3])
      expect(impact.impacted.map(&:relation_type).uniq).to eq(["contains"])

      removed_impact = changes.impacts.find { |item| item.node_id == "clause-2-en" }
      expect(removed_impact.change_type).to eq("removed")
      expect(removed_impact.impacted.map(&:id)).to include(
        "sec-1-en", "edition-1-en", "pub-en",
      )
      added_impact = changes.impacts.find { |item| item.node_id == "clause-3-en" }
      expect(added_impact.impacted.map(&:id)).to include("sec-1-en")

      loaded = NextGraph::SignedPackage.load(
        second.root, trust_policy: trust_policy,
      )
      lineage = loaded.lineage_records.first
      expect(lineage["action"]).to eq("publish")
      expect(lineage["package"]).to eq("demo-standard@1.1.0")
      expect(lineage["version"]).to eq("1.1.0")
      expect(lineage["previous_version"]).to eq("1.0.0")
      expect(lineage["previous_manifest_digest"])
        .to eq(first.manifest_digest)
      expect(lineage["published_at"]).to eq("2027-02-01T00:00:00Z")
      expect(lineage["inputs"].first["target"]).to eq("demo-standard@1.0.0")
      expect(loaded.manifest.lineage_sha256)
        .to eq(second_manifest["lineage_sha256"])

      versions = described_class.versions(registry: registry,
                                          id: "demo-standard")
      expect(versions.map { |row| row["version"] }).to eq(%w[1.0.0 1.1.0])
      expect(versions.last).to include(
        "version" => "1.1.0", "signed" => true,
        "published_at" => "2027-02-01T00:00:00Z",
        "nodes" => 5, "relations" => 4, "previous_version" => "1.0.0",
      )
      expect(versions.first["previous_version"]).to be_nil

      latest = described_class.resolve(
        registry: registry, id: "demo-standard", trust_policy: trust_policy,
      )
      expect(latest.version).to eq("1.1.0")
      constrained = described_class.resolve(
        registry: registry, id: "demo-standard", version: "^1.0.0",
        trust_policy: trust_policy,
      )
      expect(constrained.version).to eq("1.1.0")
      pinned = described_class.resolve(
        registry: registry, id: "demo-standard", version: "1.0.0",
        trust_policy: trust_policy,
      )
      expect(pinned.version).to eq("1.0.0")

      diff = described_class.diff(
        registry: registry, id: "demo-standard", from: "1.0.0",
        to: "1.1.0", trust_policy: trust_policy,
      )
      expect(diff.added.map(&:node_id)).to eq(["clause-3-en"])
      expect(diff.removed.map(&:node_id)).to eq(["clause-2-en"])
      expect(diff.modified.map(&:node_id)).to match_array(
        %w[clause-1-en sec-1-en],
      )
      expect(diff.to_report).to include(
        "from_version" => "1.0.0", "to_version" => "1.1.0",
        "changed" => true, "added" => 1, "removed" => 1, "modified" => 2,
      )
    end
  end

  it "queries, evaluates and validates a resolved publication" do
    Dir.mktmpdir("mxg-standard-ops") do |dir|
      registry = NextGraph::PackageRegistry.new(File.join(dir, "registry"))
      publication = described_class.publish(
        snapshot: snapshot_v1, id: "demo-standard", version: "1.0.0",
        signer: signer, trust_policy: trust_policy, registry: registry,
        name: "Demo standard", published_at: "2027-01-01T00:00:00Z",
        definition: definition, kit: kit,
      )

      queried = described_class.query(publication, query)
      expect(queried.status).to eq("ok")
      expect(queried.nodes.map(&:id)).to eq(["sec-1-en"])

      evaluated = described_class.evaluate(publication)
      expect(evaluated.status).to eq("ok")
      expect(evaluated.output_model).not_to be_nil
      expect(evaluated.output_model.emissions.map(&:kind))
        .to include("site-static")
      route_paths = evaluated.output_model.emissions.flat_map do |emission|
        emission.routes.map(&:path)
      end
      expect(route_paths.any? { |path| path.end_with?("sec-1-en.html") })
        .to be(true)

      run = described_class.validate(publication, evidence: [evidence])
      expect(run.status).to eq("conformant")
      expect(run.to_report).to include("kit" => "kit-standard",
                                       "status" => "conformant")

      failing = described_class.validate(publication,
                                         evidence: [evidence(status: "fail")])
      expect(failing.status).to eq("nonconformant")

      missing = described_class.evaluate(
        publication,
        definition: NextGraph::Projection::Definition.from_yaml(<<~YAML),
          schema_version: "1"
          name: empty
          select: {kind: clause}
        YAML
      )
      expect(missing.status).to eq("ok")
    end
  end

  it "publishes to a packages root and reports missing definition/kit" do
    Dir.mktmpdir("mxg-standard-packages") do |dir|
      packages_root = File.join(dir, "packages")
      publication = described_class.publish(
        snapshot: snapshot_v1, id: "bare-standard", version: "2.0.0",
        signer: signer, trust_policy: trust_policy,
        packages_root: packages_root, published_at: "2027-01-01T00:00:00Z",
      )
      expect(publication.root).to eq(
        File.join(File.expand_path(packages_root), "bare-standard", "2.0.0"),
      )
      expect(File.file?(File.join(publication.root, "graph.json"))).to be(true)
      expect(File.file?(File.join(
        publication.root, NextGraph::SignedPackage::ENVELOPE_FILENAME,
      ))).to be(true)
      expect(publication.to_report).to include(
        "definition" => false, "kit" => false, "valid" => true,
      )
      bare_manifest = manifest_of(publication)
      expect(bare_manifest["definition_file"]).to be_nil
      expect(bare_manifest["kit_file"]).to be_nil

      expect { described_class.evaluate(publication) }
        .to raise_error(NextGraph::LivingStandard::Error) do |error|
          expect(error.code).to eq("mxg:standard/missing-definition")
        end
      expect { described_class.validate(publication) }
        .to raise_error(NextGraph::LivingStandard::Error) do |error|
          expect(error.code).to eq("mxg:standard/missing-kit")
        end

      expect do
        described_class.publish(
          snapshot: snapshot_v2, id: "bare-standard", version: "2.0.0",
          signer: signer, trust_policy: trust_policy,
          packages_root: packages_root, published_at: "2027-02-01T00:00:00Z",
        )
      end.to raise_error(NextGraph::LivingStandard::Error) do |error|
        expect(error.code).to eq("mxg:standard/version-exists")
      end
    end
  end

  it "rejects tampered payloads, wrong trust policies and unknown standards" do
    Dir.mktmpdir("mxg-standard-verify") do |dir|
      registry = NextGraph::PackageRegistry.new(File.join(dir, "registry"))
      described_class.publish(
        snapshot: snapshot_v1, id: "demo-standard", version: "1.0.0",
        signer: signer, trust_policy: trust_policy, registry: registry,
        published_at: "2027-01-01T00:00:00Z",
      )

      wrong = trust_policy(material: "wrong-secret")
      expect do
        described_class.resolve(registry: registry, id: "demo-standard",
                                trust_policy: wrong)
      end.to raise_error(NextGraph::SignedPackage::Error) do |error|
        expect(error.message).to include("verification failed")
        expect(error.diagnostics.map(&:code))
          .to include("mxg:package/signature-invalid")
      end

      graph_path = File.join(registry.package_dir("demo-standard", "1.0.0"),
                             "graph.json")
      File.write(graph_path, "#{File.read(graph_path)} ")
      expect do
        described_class.resolve(registry: registry, id: "demo-standard",
                                trust_policy: trust_policy)
      end.to raise_error(NextGraph::SignedPackage::Error) do |error|
        expect(error.diagnostics.map(&:code))
          .to include("mxg:package/entry-digest-mismatch")
      end

      expect do
        described_class.update(
          snapshot: snapshot_v2, id: "unknown-standard", version: "1.0.0",
          signer: signer, trust_policy: trust_policy, registry: registry,
        )
      end.to raise_error(NextGraph::LivingStandard::Error) do |error|
        expect(error.code).to eq("mxg:standard/not-found")
      end
      expect { described_class.versions(registry: registry, id: "unknown") }
        .to raise_error(NextGraph::LivingStandard::Error) do |error|
          expect(error.code).to eq("mxg:standard/not-found")
        end

      expect do
        described_class.publish(
          snapshot: snapshot_v1, id: "demo-standard", version: "1.0.0",
          signer: nil, trust_policy: trust_policy, registry: registry,
        )
      end.to raise_error(NextGraph::LivingStandard::Error) do |error|
        expect(error.code).to eq("mxg:standard/missing-signer")
      end
      expect do
        described_class.publish(
          snapshot: snapshot_v1, id: "demo-standard", version: "1.0.0",
          signer: signer, trust_policy: nil, registry: registry,
        )
      end.to raise_error(NextGraph::LivingStandard::Error) do |error|
        expect(error.code).to eq("mxg:standard/missing-trust-policy")
      end
    end
  end
end
