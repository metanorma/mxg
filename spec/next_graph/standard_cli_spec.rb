# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "json"
require "stringio"
require "tmpdir"

RSpec.describe NextGraph::StandardCommand do
  let(:collection) { Metanorma::Document::Collection }

  CLI_DEFINITION_YAML = <<~YAML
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

  CLI_KIT_YAML = <<~YAML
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

  CLI_EVIDENCE_PASS = <<~YAML
    schema_version: "1"
    evidence:
      - id: ev-standard
        test: test-graph
        requirement: req-graph
        status: pass
        produced_at: "2027-01-01T00:00:00Z"
  YAML

  CLI_EVIDENCE_FAIL = <<~YAML
    schema_version: "1"
    evidence:
      - id: ev-standard
        test: test-graph
        requirement: req-graph
        status: fail
        produced_at: "2027-01-01T00:00:00Z"
  YAML

  def collection_node(id:, kind:, title:, canonical:, content_hash: nil)
    collection::InformationNode.new(
      id: id, kind: kind, title: title,
      identity: collection::Identity.new(
        canonical: canonical, content_hash: content_hash || "hash-#{id}",
      ),
      variant: collection::Variant.new(
        edition: "1.0", locale: "en", language: "en", script: "Latn",
        stage: "in-force",
      ),
      metadata: {},
    )
  end

  def relation(type, from, to, role: nil)
    collection::Relation.new(type: type, from: from, to: to, order: 1,
                             role: role)
  end

  def graph_snapshot(include_clause_2: true, revise: false)
    nodes = [
      collection_node(id: "pub-en", kind: "publication", title: "Demo",
                      canonical: "urn:collection:demo"),
      collection_node(id: "edition-1-en", kind: "edition",
                      title: "Edition 1.0",
                      canonical: "urn:collection:demo#edition:1.0"),
      collection_node(id: "sec-1-en", kind: "section", title: "Section 1",
                      canonical: "urn:collection:demo#section:1"),
      collection_node(
        id: "clause-1-en", kind: "clause",
        title: revise ? "Clause 1 (revised)" : "Clause 1",
        canonical: "urn:collection:demo#clause:1",
        content_hash: revise ? "c1-v2" : "c1-v1",
      ),
    ]
    relations = [
      relation("contains", "pub-en", "edition-1-en", role: "edition"),
      relation("contains", "edition-1-en", "sec-1-en", role: "section"),
      relation("contains", "sec-1-en", "clause-1-en", role: "clause"),
    ]
    if include_clause_2
      nodes << collection_node(id: "clause-2-en", kind: "clause",
                               title: "Clause 2",
                               canonical: "urn:collection:demo#clause:2",
                               content_hash: "c2-v1")
      relations << relation("contains", "sec-1-en", "clause-2-en",
                            role: "clause")
    else
      nodes << collection_node(id: "clause-3-en", kind: "clause",
                               title: "Clause 3",
                               canonical: "urn:collection:demo#clause:3",
                               content_hash: "c3-v1")
      relations << relation("contains", "sec-1-en", "clause-3-en",
                            role: "clause")
    end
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
          material: material, owner: "standard-cli",
          valid_from: "2026-01-01T00:00:00Z",
          valid_until: "2027-12-31T00:00:00Z",
        ),
      ],
    )
  end

  def write_file(root, relative, content)
    path = File.join(root, relative)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, content)
    path
  end

  def run_cli(*args)
    original = $stdout
    $stdout = StringIO.new
    error = nil
    begin
      NextGraph::CLI.start(args)
    rescue StandardError => e
      error = e
    end
    [$stdout.string, error]
  ensure
    $stdout = original
  end

  def setup_files(dir)
    {
      graph1: write_file(dir, "graph-v1.json", graph_snapshot.to_json),
      graph2: write_file(dir, "graph-v2.json",
                         graph_snapshot(include_clause_2: false,
                                        revise: true).to_json),
      definition: write_file(dir, "definition.yml", CLI_DEFINITION_YAML),
      kit: write_file(dir, "kit.yml", CLI_KIT_YAML),
      evidence_pass: write_file(dir, "evidence-pass.yml", CLI_EVIDENCE_PASS),
      evidence_fail: write_file(dir, "evidence-fail.yml", CLI_EVIDENCE_FAIL),
      query: write_file(dir, "query.yml", "kind: section\n"),
      policy: write_file(dir, "trust-policy.yml", trust_policy.to_yaml),
      wrong_policy: write_file(dir, "wrong-policy.yml",
                               trust_policy(material: "wrong").to_yaml),
      registry: File.join(dir, "registry"),
    }
  end

  it "publishes, updates, resolves, lists and diffs living-standard editions" do
    Dir.mktmpdir("mxg-standard-cli") do |dir|
      files = setup_files(dir)
      output, error = run_cli(
        "standard", "publish", files[:graph1],
        "--id", "demo-standard", "--version", "1.0.0",
        "--registry", files[:registry],
        "--trust-policy", files[:policy],
        "--name", "Demo standard",
        "--definition", files[:definition], "--kit", files[:kit],
        "--published-at", "2027-01-01T00:00:00Z", "--json",
      )
      expect(error).to be_nil
      published = JSON.parse(output)
      expect(published).to include(
        "id" => "demo-standard", "version" => "1.0.0",
        "name" => "Demo standard", "valid" => true,
        "definition" => true, "kit" => true,
        "key_id" => "standard-key", "algorithm" => "hmac-sha256",
        "signed_at" => "2027-01-01T00:00:00Z",
        "nodes" => 5, "relations" => 4,
      )
      expect(published["changes"]).to include(
        "added" => 5, "removed" => 0, "modified" => 0, "changed" => true,
      )
      expect(published["graph_sha256"]).to match(/\A[0-9a-f]{64}\z/)

      output, error = run_cli(
        "standard", "update", files[:graph2],
        "--id", "demo-standard", "--version", "1.1.0",
        "--registry", files[:registry],
        "--trust-policy", files[:policy],
        "--published-at", "2027-02-01T00:00:00Z", "--json",
      )
      expect(error).to be_nil
      updated = JSON.parse(output)
      expect(updated).to include(
        "version" => "1.1.0", "previous_version" => "1.0.0",
        "valid" => true,
      )
      expect(updated["changes"]).to include(
        "from_version" => "1.0.0", "to_version" => "1.1.0",
        "added" => 1, "removed" => 1, "modified" => 2,
      )
      impact = updated["changes"]["impacts"].find do |item|
        item["node_id"] == "clause-1-en"
      end
      expect(impact["impacted"].map { |item| item["id"] }).to include(
        "sec-1-en", "edition-1-en", "pub-en",
      )

      output, error = run_cli(
        "standard", "resolve", "demo-standard",
        "--registry", files[:registry],
        "--trust-policy", files[:policy],
        "--version", "^1.0.0", "--json",
      )
      expect(error).to be_nil
      resolved = JSON.parse(output)
      expect(resolved).to include(
        "version" => "1.1.0", "valid" => true,
        "previous_version" => "1.0.0",
      )

      output, error = run_cli(
        "standard", "resolve", "demo-standard",
        "--registry", files[:registry], "--trust-policy", files[:policy],
      )
      expect(error).to be_nil
      expect(output).to include("standard resolved demo-standard@1.1.0")
      expect(output).to include("changes: added=1 removed=1 modified=2")

      output, error = run_cli(
        "standard", "versions", "demo-standard",
        "--registry", files[:registry], "--json",
      )
      expect(error).to be_nil
      versions = JSON.parse(output)
      expect(versions["versions"].map { |row| row["version"] })
        .to eq(%w[1.0.0 1.1.0])
      expect(versions["versions"].last).to include(
        "signed" => true, "lifecycle" => "active",
        "published_at" => "2027-02-01T00:00:00Z",
        "previous_version" => "1.0.0",
      )

      output, error = run_cli(
        "standard", "diff", "demo-standard",
        "--registry", files[:registry],
        "--trust-policy", files[:policy],
        "--from", "1.0.0", "--to", "1.1.0", "--json",
      )
      expect(error).to be_nil
      diff = JSON.parse(output)
      expect(diff).to include(
        "from_version" => "1.0.0", "to_version" => "1.1.0",
        "added" => 1, "removed" => 1, "modified" => 2,
      )
      expect(diff["events"].map { |event| event["node_id"] })
        .to include("clause-1-en", "clause-2-en", "clause-3-en")

      output, error = run_cli(
        "standard", "diff", "demo-standard",
        "--registry", files[:registry],
        "--trust-policy", files[:policy],
        "--from", "1.0.0", "--to", "1.1.0",
      )
      expect(error).to be_nil
      expect(output).to include("changes 1.0.0 -> 1.1.0: added=1 removed=1 modified=2")

      output, error = run_cli(
        "standard", "resolve", "demo-standard",
        "--registry", files[:registry],
        "--trust-policy", files[:wrong_policy], "--json",
      )
      expect(error).to be_a(NextGraph::SignedPackage::Error)
      expect(error.diagnostics.map(&:code))
        .to include("mxg:package/signature-invalid")

      _output, error = run_cli(
        "standard", "resolve", "unknown-standard",
        "--registry", files[:registry], "--trust-policy", files[:policy],
      )
      expect(error).to be_a(NextGraph::PackageRegistry::Error)
      expect(error.code).to eq("mxg:registry/not-found")
    end
  end

  it "queries, evaluates and validates a resolved living standard" do
    Dir.mktmpdir("mxg-standard-cli-ops") do |dir|
      files = setup_files(dir)
      _output, error = run_cli(
        "standard", "publish", files[:graph1],
        "--id", "demo-standard", "--version", "1.0.0",
        "--registry", files[:registry],
        "--trust-policy", files[:policy],
        "--definition", files[:definition], "--kit", files[:kit],
        "--published-at", "2027-01-01T00:00:00Z",
      )
      expect(error).to be_nil

      output, error = run_cli(
        "standard", "query", "demo-standard",
        "--registry", files[:registry], "--trust-policy", files[:policy],
        "--query", files[:query], "--json",
      )
      expect(error).to be_nil
      queried = JSON.parse(output)
      expect(queried["status"]).to eq("ok")
      expect(queried["nodes"].map { |node| node["id"] }).to eq(["sec-1-en"])

      output, error = run_cli(
        "standard", "evaluate", "demo-standard",
        "--registry", files[:registry], "--trust-policy", files[:policy],
        "--param", "edition=1.0", "--json",
      )
      expect(error).to be_nil
      evaluated = JSON.parse(output)
      expect(evaluated["status"]).to eq("ok")
      expect(evaluated["output_model"]).not_to be_nil
      expect(evaluated["output_model"]["emissions"].map { |item| item["kind"] })
        .to include("site-static")

      output, error = run_cli(
        "standard", "evaluate", "demo-standard",
        "--registry", files[:registry], "--trust-policy", files[:policy],
      )
      expect(error).to be_nil
      expect(output).to include("evaluate: status=ok")

      output, error = run_cli(
        "standard", "validate", "demo-standard",
        "--registry", files[:registry], "--trust-policy", files[:policy],
        "--evidence", files[:evidence_pass], "--json",
      )
      expect(error).to be_nil
      validated = JSON.parse(output)
      expect(validated).to include("kit" => "kit-standard",
                                   "status" => "conformant")
      expect(validated["requirements"].first).to include(
        "id" => "req-graph", "status" => "pass",
      )

      output, error = run_cli(
        "standard", "validate", "demo-standard",
        "--registry", files[:registry], "--trust-policy", files[:policy],
        "--evidence", files[:evidence_pass],
      )
      expect(error).to be_nil
      expect(output).to include("validate: conformant (kit kit-standard")

      output, error = run_cli(
        "standard", "validate", "demo-standard",
        "--registry", files[:registry], "--trust-policy", files[:policy],
        "--evidence", files[:evidence_fail], "--json",
      )
      expect(error).to be_a(NextGraph::LivingStandard::Error)
      expect(error.code).to eq("mxg:standard/nonconformant")
      failing = JSON.parse(output)
      expect(failing["status"]).to eq("nonconformant")
      expect(failing["requirements"].first)
        .to include("id" => "req-graph", "status" => "fail")
    end
  end
end
