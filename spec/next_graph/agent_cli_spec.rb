# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "json"
require "stringio"
require "tmpdir"

RSpec.describe "agent CLI operations (#46)" do
  let(:collection) { Metanorma::Document::Collection }

  def node(id:, kind:, title:, canonical:, edition: "4.10.0", locale: "en",
           metadata: {}, aliases: [], content_hash: nil)
    collection::InformationNode.new(
      id: id, kind: kind, title: title,
      identity: collection::Identity.new(
        canonical: canonical, aliases: aliases,
        content_hash: content_hash || "hash-#{id}",
      ),
      variant: collection::Variant.new(
        edition: edition, locale: locale, language: locale, script: "Latn",
        stage: "in-force",
      ),
      metadata: metadata,
    )
  end

  def relation(type, from, to, order: 1, role: nil)
    collection::Relation.new(type: type, from: from, to: to, order: order,
                             role: role)
  end

  let(:nodes) do
    [
      node(id: "demo-en", kind: "publication", title: "Demo",
           canonical: "urn:collection:demo", aliases: ["demo"],
           content_hash: "hash-publication"),
      node(id: "section-1-en", kind: "section", title: "Section 1",
           canonical: "urn:collection:demo#section:1", edition: "4.10.0",
           metadata: { "anchor" => "section-1-en" }),
      node(id: "section-1-old-en", kind: "section", title: "Section 1",
           canonical: "urn:collection:demo#section:1", edition: "4.9.0",
           metadata: { "anchor" => "section-1-old-en" }),
    ]
  end

  let(:relations) do
    [
      relation("contains", "demo-en", "section-1-en", order: 1, role: "section"),
      relation("contains", "demo-en", "section-1-old-en", order: 2,
               role: "section"),
    ]
  end

  let(:graph) do
    collection::Graph.new(
      nodes: nodes, relations: relations,
      metadata: { "collection" => "demo" },
    )
  end

  let(:snapshot) { NextGraph::Agent::GraphSnapshot.from_graph(graph) }

  def write(dir, relative, content)
    path = File.join(dir, relative)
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

  def run_json(*args)
    output, error = run_cli(*args)
    [JSON.parse(output), error]
  end

  describe "mxg resolve" do
    it "resolves a node and prints the typed response JSON" do
      Dir.mktmpdir("mxg-agent") do |dir|
        graph_path = write(dir, "graph.json", snapshot.to_json)

        document, error = run_json("resolve", graph_path, "demo")

        expect(error).to be_nil
        expect(document["operation"]).to eq("resolve")
        expect(document["status"]).to eq("resolved")
        expect(document["nodes"].first["id"]).to eq("demo-en")
        expect(document["nodes"].first["address"]).to eq("urn:collection:demo")
      end
    end

    it "reports an unresolved target with a deterministic failure" do
      Dir.mktmpdir("mxg-agent") do |dir|
        graph_path = write(dir, "graph.json", snapshot.to_json)

        document, error = run_json("resolve", graph_path, "missing")

        expect(error).to be_a(NextGraph::AgentError)
        expect(error.code).to eq("mxg:agent/resolve-unresolved")
        expect(document["status"]).to eq("unresolved")
        expect(document["diagnostics"].first["code"])
          .to eq("mxg:agent/resolve-unresolved")
      end
    end

    it "resolves a revision pin and reports stale and mismatched pins" do
      Dir.mktmpdir("mxg-agent") do |dir|
        graph_path = write(dir, "graph.json", snapshot.to_json)
        pin_path = write(dir, "pin.json", JSON.generate(
          "address" => "urn:collection:demo", "edition" => "4.10.0",
          "content_hash" => "hash-publication"
        ))

        document, error = run_json("resolve", graph_path, "ignored",
                                   "--pin", pin_path)
        expect(error).to be_nil
        expect(document["status"]).to eq("resolved")
        expect(document["nodes"].first["id"]).to eq("demo-en")
        expect(document["pin"]["address"]).to eq("urn:collection:demo")

        stale_path = write(dir, "stale.json", JSON.generate(
          "address" => "urn:collection:demo", "edition" => "4.10.0",
          "content_hash" => "old"
        ))
        stale_document, stale_error = run_json("resolve", graph_path, "ignored",
                                               "--pin", stale_path)
        expect(stale_error).to be_nil
        expect(stale_document["status"]).to eq("stale")
        expect(stale_document["diagnostics"].first["code"])
          .to eq("mxg:revision/pin-stale")

        mismatch_path = write(dir, "mismatch.json", JSON.generate(
          "address" => "urn:collection:demo", "edition" => "4.9.0"
        ))
        mismatch_document, mismatch_error = run_json(
          "resolve", graph_path, "ignored", "--pin", mismatch_path
        )
        expect(mismatch_error).to be_a(NextGraph::AgentError)
        expect(mismatch_error.code).to eq("mxg:revision/pin-edition-mismatch")
        expect(mismatch_document["status"]).to eq("edition-mismatch")
      end
    end

    it "reports an unreadable graph as a JSON error response with exit failure" do
      document, error = run_json("resolve", "/nonexistent/graph.json", "demo")

      expect(error).to be_a(NextGraph::AgentError)
      expect(error.code).to eq("mxg:agent/invalid-graph")
      expect(document["status"]).to eq("error")
      expect(document["diagnostics"].first["code"])
        .to eq("mxg:agent/invalid-graph")
    end
  end

  describe "mxg query" do
    it "runs an inline typed query and a query file" do
      Dir.mktmpdir("mxg-agent") do |dir|
        graph_path = write(dir, "graph.json", snapshot.to_json)

        document, error = run_json(
          "query", graph_path, '{"kind":"section","edition":"4.10.0"}'
        )
        expect(error).to be_nil
        expect(document["status"]).to eq("ok")
        expect(document["nodes"].map { |item| item["id"] })
          .to eq(["section-1-en"])

        query_path = write(dir, "query.yml", <<~YAML)
          kind: section
          edition: "4.9.0"
          predicates:
            - {field: metadata.anchor, operator: contains, value: section-1}
        YAML
        file_document, file_error = run_json("query", graph_path, query_path)
        expect(file_error).to be_nil
        expect(file_document["nodes"].map { |item| item["id"] })
          .to eq(["section-1-old-en"])
      end
    end

    it "reports invalid query documents as typed diagnostics" do
      Dir.mktmpdir("mxg-agent") do |dir|
        graph_path = write(dir, "graph.json", snapshot.to_json)

        document, error = run_json(
          "query", graph_path,
          '{"kind":"section","predicates":[{"field":"bogus","operator":"eq","value":"x"}]}'
        )
        expect(error).to be_a(NextGraph::AgentError)
        expect(error.code).to eq("mxg:projection/unknown-field")
        expect(document["status"]).to eq("error")

        invalid_document, invalid_error = run_json("query", graph_path, "[1, 2]")
        expect(invalid_error).to be_a(NextGraph::AgentError)
        expect(invalid_error.code).to eq("mxg:agent/invalid-query")
        expect(invalid_document["diagnostics"].first["code"])
          .to eq("mxg:agent/invalid-query")
      end
    end
  end

  describe "mxg diff" do
    it "diffs two graph snapshots by stable address and variant" do
      Dir.mktmpdir("mxg-agent") do |dir|
        before_path = write(dir, "before.json", snapshot.to_json)
        changed_node = node(
          id: "section-1-en", kind: "section", title: "Section 1 (revised)",
          canonical: "urn:collection:demo#section:1", edition: "4.10.0",
          metadata: { "anchor" => "section-1-en" },
          content_hash: "hash-revised",
        )
        after_graph = collection::Graph.new(
          nodes: nodes.map do |raw|
            raw.id == "section-1-en" ? changed_node : raw
          end,
          relations: relations, metadata: { "collection" => "demo" },
        )
        after_path = write(
          dir, "after.json",
          NextGraph::Agent::GraphSnapshot.from_graph(after_graph).to_json
        )

        document, error = run_json("diff", before_path, after_path)

        expect(error).to be_nil
        expect(document["operation"]).to eq("diff")
        expect(document["status"]).to eq("ok")
        expect(document["changes"].size).to eq(1)
        change = document["changes"].first
        expect(change["type"]).to eq("changed")
        expect(change["address"]).to eq("urn:collection:demo#section:1")
        expect(change["variant"]["edition"]).to eq("4.10.0")
        expect(change["fields"].map { |item| item["field"] })
          .to include("title", "content_hash")
      end
    end
  end

  describe "mxg evaluate" do
    let(:definition_content) do
      <<~YAML
        schema_version: "1"
        name: demo-sections
        parameters:
          - {name: edition, type: string, default: "4.10.0"}
        select:
          kind: section
          ancestor_kinds: [publication]
        emit:
          - kind: site-static
            destination: _site
      YAML
    end

    it "evaluates a projection definition and returns the OutputModel summary" do
      Dir.mktmpdir("mxg-agent") do |dir|
        graph_path = write(dir, "graph.json", snapshot.to_json)
        definition_path = write(dir, "definition.yml", definition_content)

        document, error = run_json("evaluate", graph_path, definition_path)

        expect(error).to be_nil
        expect(document["operation"]).to eq("evaluate")
        expect(document["status"]).to eq("ok")
        summary = document["output_model"]
        expect(summary["name"]).to eq("demo-sections")
        expect(summary["checksum"]).to match(/\A[0-9a-f]{64}\z/)
        expect(summary["entries"].map { |entry| entry["id"] })
          .to eq(["section-1-en"])
        expect(summary["emissions"].first["kind"]).to eq("site-static")
        expect(summary["parameters"]).to eq("edition" => "4.10.0")

        pinned_document, pinned_error = run_json(
          "evaluate", graph_path, definition_path, "--param", "edition=4.9.0"
        )
        expect(pinned_error).to be_nil
        expect(pinned_document["output_model"]["entries"].map { |entry| entry["id"] })
          .to eq(["section-1-old-en"])
        expect(pinned_document["output_model"]["parameters"])
          .to eq("edition" => "4.9.0")
      end
    end

    it "fails deterministically when the evaluation has error diagnostics" do
      Dir.mktmpdir("mxg-agent") do |dir|
        graph_path = write(dir, "graph.json", snapshot.to_json)
        definition_path = write(dir, "definition.yml", <<~YAML)
          schema_version: "1"
          name: unknown-param
          select:
            kind: section
        YAML

        document, error = run_json(
          "evaluate", graph_path, definition_path, "--param", "bogus=1"
        )

        expect(error).to be_a(NextGraph::AgentError)
        expect(error.code).to eq("mxg:projection/unknown-parameter")
        expect(document["status"]).to eq("error")
        expect(document["diagnostics"].map { |item| item["code"] })
          .to include("mxg:projection/unknown-parameter")
      end
    end

    it "rejects malformed parameter bindings with a JSON error response" do
      Dir.mktmpdir("mxg-agent") do |dir|
        graph_path = write(dir, "graph.json", snapshot.to_json)
        definition_path = write(dir, "definition.yml", definition_content)

        document, error = run_json(
          "evaluate", graph_path, definition_path, "--param", "broken"
        )
        expect(error).to be_a(NextGraph::AgentError)
        expect(error.code).to eq("mxg:agent/invalid-request")
        expect(document["status"]).to eq("error")
      end
    end
  end

  describe "mxg agent" do
    it "runs a structured request with a graph path and prints the response JSON" do
      Dir.mktmpdir("mxg-agent") do |dir|
        write(dir, "graph.json", snapshot.to_json)
        request_path = write(dir, "request.json", JSON.generate(
          "schema_version" => "1",
          "operation" => "query",
          "query" => { "kind" => "section", "edition" => "4.10.0" },
          "graph" => "graph.json"
        ))

        document, error = run_json("agent", request_path)

        expect(error).to be_nil
        expect(document["operation"]).to eq("query")
        expect(document["status"]).to eq("ok")
        expect(document["nodes"].map { |item| item["id"] })
          .to eq(["section-1-en"])
      end
    end

    it "runs a structured request with an embedded graph snapshot" do
      Dir.mktmpdir("mxg-agent") do |dir|
        request = NextGraph::Agent::Request.new(
          schema_version: "1", operation: "resolve", target: "demo",
          graph: snapshot,
        )
        request_path = write(dir, "request.json", request.to_json)

        document, error = run_json("agent", request_path)

        expect(error).to be_nil
        expect(document["status"]).to eq("resolved")
        expect(document["nodes"].first["id"]).to eq("demo-en")
      end
    end

    it "reads a request from stdin when REQUEST is -" do
      Dir.mktmpdir("mxg-agent") do |dir|
        graph_path = write(dir, "graph.json", snapshot.to_json)
        request = JSON.generate(
          "operation" => "resolve", "target" => "demo", "graph" => graph_path
        )
        original = $stdin
        $stdin = StringIO.new(request)
        begin
          document, error = run_json("agent", "-")
          expect(error).to be_nil
          expect(document["status"]).to eq("resolved")
        ensure
          $stdin = original
        end
      end
    end

    it "runs validate and formula evaluate structured requests" do
      Dir.mktmpdir("mxg-agent") do |dir|
        validate_path = write(dir, "validate.json", JSON.generate(
          "schema_version" => "1",
          "operation" => "validate",
          "graph" => snapshot.to_hash,
        ))
        validated, validate_error = run_json("agent", validate_path)
        expect(validate_error).to be_nil
        expect(validated["operation"]).to eq("validate")
        expect(validated["status"]).to eq("ok")

        formula_path = write(dir, "formula.json", JSON.generate(
          "schema_version" => "1",
          "operation" => "evaluate",
          "formula" => {
            "id" => "sum",
            "target" => "s",
            "type" => "number",
            "semantic" => {
              "kind" => "binary", "operator" => "+",
              "left" => { "kind" => "variable", "name" => "a" },
              "right" => { "kind" => "variable", "name" => "b" },
            },
          },
          "environment" => { "a" => "1", "b" => "2" },
        ))
        evaluated, formula_error = run_json("agent", formula_path)
        expect(formula_error).to be_nil
        expect(evaluated["status"]).to eq("ok")
        expect(evaluated["formula"]["status"]).to eq("evaluated")
        expect(evaluated["formula"]["value"]["value"]).to eq("3")
        expect(evaluated["formula"]["value"]["exact"]).to eq(true)
      end
    end

    it "reports an unknown operation and an invalid request as JSON errors" do
      Dir.mktmpdir("mxg-agent") do |dir|
        graph_path = write(dir, "graph.json", snapshot.to_json)
        request_path = write(dir, "request.json", JSON.generate(
          "operation" => "frobnicate", "graph" => graph_path
        ))

        document, error = run_json("agent", request_path)

        expect(error).to be_a(NextGraph::AgentError)
        expect(error.code).to eq("mxg:agent/unknown-operation")
        expect(document["status"]).to eq("error")
        expect(document["diagnostics"].first["code"])
          .to eq("mxg:agent/unknown-operation")

        invalid_path = write(dir, "invalid.json", "{not json")
        invalid_document, invalid_error = run_json("agent", invalid_path)
        expect(invalid_error).to be_a(NextGraph::AgentError)
        expect(invalid_error.code).to eq("mxg:agent/invalid-request")
        expect(invalid_document["diagnostics"].first["code"])
          .to eq("mxg:agent/invalid-request")
      end
    end
  end

  describe "graph document shapes" do
    it "loads a normalized graph.json (Graph object interface + edges)" do
      Dir.mktmpdir("mxg-agent") do |dir|
        graph_path = write(dir, "graph.json", JSON.generate(
          "schema_version" => "1",
          "collection" => "demo",
          "nodes" => [
            {
              "id" => "pub", "kind" => "publication",
              "attributes" => {
                "title" => "Demo", "canonical" => "urn:graph:demo",
                "anchor" => "demo",
              },
              "attach_to" => nil, "children" => [], "content" => nil,
            },
            {
              "id" => "sec", "kind" => "section",
              "attributes" => {
                "title" => "Section 1", "canonical" => "urn:graph:demo#s1",
              },
              "attach_to" => nil, "children" => [], "content" => nil,
            },
          ],
          "edges" => [
            { "type" => "contains", "from" => "pub", "to" => "sec", "order" => 1 },
          ]
        ))

        document, error = run_json("resolve", graph_path, "urn:graph:demo#s1")

        expect(error).to be_nil
        expect(document["status"]).to eq("resolved")
        view = document["nodes"].first
        expect(view["title"]).to eq("Section 1")
        expect(view["family"]).to eq("document")
        expect(view["ancestors"].map { |item| item["id"] }).to eq(["pub"])
      end
    end

    it "loads a native Collection graph JSON document" do
      Dir.mktmpdir("mxg-agent") do |dir|
        graph_path = write(dir, "collection-graph.json", graph.to_json)

        document, error = run_json("resolve", graph_path, "demo")

        expect(error).to be_nil
        expect(document["status"]).to eq("resolved")
        expect(document["nodes"].first["id"]).to eq("demo-en")
      end
    end
  end
end
