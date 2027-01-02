# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "json"
require "tmpdir"

RSpec.describe NextGraph::AgentInterface do
  let(:collection) { Metanorma::Document::Collection }

  INTERFACE_DEFINITION_YAML = <<~YAML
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

  INTERFACE_KIT_YAML = <<~YAML
    schema_version: "1"
    id: kit-published
    title: Published graph conformance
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
        kit: kit-published
        evaluator: status
  YAML

  INTERFACE_TRUST_YAML = <<~YAML
    schema_version: "1"
    require_signature: true
    allowed_algorithms: [hmac-sha256]
    keys:
      - key_id: k1
        algorithm: hmac-sha256
        key: secret-1
        owner: interface-test
  YAML

  def collection_node(id:, kind:, title:, canonical:, edition: "1.0",
                      locale: "en", metadata: {}, aliases: [], content_hash: nil)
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

  def collection_relation(type, from, to, order: 1, role: nil)
    collection::Relation.new(type: type, from: from, to: to, order: order,
                             role: role)
  end

  let(:nodes) do
    [
      collection_node(id: "pub-en", kind: "publication", title: "Demo",
                      canonical: "urn:collection:demo", aliases: ["demo"]),
      collection_node(id: "edition-1-en", kind: "edition",
                      title: "Edition 1.0",
                      canonical: "urn:collection:demo#edition:1.0"),
      collection_node(id: "sec-1-en", kind: "section", title: "Section 1",
                      canonical: "urn:collection:demo#section:1",
                      metadata: { "anchor" => "sec-1-en" }),
      collection_node(id: "clause-1-en", kind: "clause", title: "Clause 1",
                      canonical: "urn:collection:demo#clause:1",
                      metadata: { "anchor" => "clause-1-en" }),
    ]
  end

  let(:relations) do
    [
      collection_relation("contains", "pub-en", "edition-1-en",
                          role: "edition"),
      collection_relation("contains", "edition-1-en", "sec-1-en",
                          role: "section"),
      collection_relation("contains", "sec-1-en", "clause-1-en",
                          role: "clause"),
    ]
  end

  let(:graph) do
    collection::Graph.new(
      nodes: nodes, relations: relations,
      metadata: { "collection" => "demo" },
    )
  end

  let(:snapshot) { NextGraph::Agent::GraphSnapshot.from_graph(graph) }
  let(:query) { NextGraph::Projection::Query.from_hash("kind" => "section") }
  let(:definition) { NextGraph::Projection::Definition.from_yaml(INTERFACE_DEFINITION_YAML) }
  let(:kit) { NextGraph::ConformanceRunner::Kit.from_yaml(INTERFACE_KIT_YAML) }
  let(:trust_policy) { NextGraph::SignedPackage::TrustPolicy.from_yaml(INTERFACE_TRUST_YAML) }

  def signer
    NextGraph::SignedPackage::HmacSigner.new(key_id: "k1", secret: "secret-1")
  end

  def evidence(status: "pass", id: "ev-graph", test: "test-graph")
    NextGraph::ConformanceRunner::Evidence.new(
      id: id, test_id: test, requirement_id: "req-graph",
      status: status, produced_at: "2026-12-30T00:00:00Z",
    )
  end

  def principal(id:, token:, scopes:, limits: nil)
    NextGraph::AgentInterface::Principal.new(
      id: id, name: id,
      token_sha256: NextGraph::AgentInterface::AuthPolicy.hash_token(token),
      scopes: scopes, limits: limits,
    )
  end

  def limits(**attributes)
    NextGraph::AgentInterface::Limits.new(**attributes)
  end

  def auth_policy(principals, require_authentication: true)
    NextGraph::AgentInterface::AuthPolicy.new(
      schema_version: "1",
      require_authentication: require_authentication,
      principals: principals,
    )
  end

  def request(operation, **attributes)
    described_class::Request.new(operation: operation, **attributes)
  end

  def service(**options)
    described_class::Service.new(**options)
  end

  def write(path, content)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, content)
    path
  end

  def query_request(credential: nil, request_id: "req-query", graph_snapshot: snapshot)
    request(
      "query", request_id: request_id, credential: credential,
      graph: graph_snapshot, query: query,
    )
  end

  describe "capabilities and the request/response envelope" do
    it "advertises the operations as a deterministic capabilities document" do
      response = service.handle(
        request("capabilities", request_id: "req-capabilities"),
      )
      expect(response.status).to eq("ok")
      expect(response).to be_ok
      expect(response).to be_valid
      capabilities = response.result.capabilities
      expect(capabilities.protocol_version).to eq("1")
      expect(capabilities.service).to eq("mxg")
      expect(capabilities.names).to eq(%w[
        archive.re_render archive.verify capabilities diff evaluate
        federation.resolve package.sign package.verify query resolve validate
      ])

      query_capability = capabilities.operation("query")
      expect(query_capability.scope).to eq("graph:read")
      expect(query_capability.mutating).to eq(false)
      expect(query_capability.deterministic).to eq(true)
      expect(query_capability.public?).to eq(false)

      sign_capability = capabilities.operation("package.sign")
      expect(sign_capability.scope).to eq("package:write")
      expect(sign_capability.mutating).to eq(true)
      expect(sign_capability.deterministic).to eq(false)

      validate_capability = capabilities.operation("validate")
      expect(validate_capability.scope).to eq("conformance:run")
      expect(capabilities.operation("capabilities").public?).to eq(true)

      rendered = described_class.render(response)
      expect(rendered).to end_with("\n")
      expect(JSON.parse(rendered)["result"]["capabilities"]["operations"].size)
        .to eq(11)
      expect(described_class.render(response)).to eq(rendered)
      expect(described_class.digest(response))
        .to eq(Digest::SHA256.hexdigest(rendered))
      expect(rendered).not_to include("\"credential\"")
      restored = described_class::Response.from_hash(JSON.parse(rendered))
      expect(restored.status).to eq("ok")
      expect(restored.result.capabilities.names).to eq(capabilities.names)
      expect(described_class.execute(
        request("capabilities", request_id: "req-exec"),
      ).status).to eq("ok")
    end

    it "records a reproducibility receipt and excludes the credential from digests" do
      first_request = query_request(credential: "token-a")
      second_request = query_request(credential: "token-b")
      expect(described_class.request_payload(first_request))
        .not_to have_key("credential")
      expect(described_class.request_sha256(first_request))
        .to eq(described_class.request_sha256(second_request))

      response = service.handle(first_request)
      expect(response.status).to eq("ok")
      expect(response.receipt.operation).to eq("query")
      expect(response.receipt.operation_version).to eq("1")
      expect(response.receipt.principal).to eq("anonymous")
      expect(response.receipt.scope).to eq("graph:read")
      expect(response.receipt.reproducible?).to eq(true)
      expect(response.receipt.request_sha256)
        .to eq(described_class.request_sha256(first_request))
      expect(response.receipt.output_sha256).to match(/\A[0-9a-f]{64}\z/)
      expect(response.receipt.artifacts).to eq([])

      repeated = service.handle(first_request)
      expect(described_class.render(repeated))
        .to eq(described_class.render(response))
      expect(repeated.receipt.output_sha256)
        .to eq(response.receipt.output_sha256)

      rendered = described_class.render(response)
      expect(rendered).not_to include("token-a")
      expect(JSON.parse(rendered)["request_id"]).to eq("req-query")
      expect(JSON.parse(rendered)["receipt"]["output_sha256"])
        .to eq(response.receipt.output_sha256)
    end

    it "returns typed error envelopes for malformed, unknown and incomplete requests" do
      malformed = service.handle("not a request")
      expect(malformed.status).to eq("error")
      expect(malformed).not_to be_valid
      expect(malformed.diagnostics.map(&:code))
        .to include("mxg:interface/invalid-request")
      expect(malformed.receipt.request_sha256).to be_nil

      no_operation = service.handle(request("", request_id: "r-empty"))
      expect(no_operation.status).to eq("error")
      expect(no_operation.diagnostics.map(&:code))
        .to include("mxg:interface/invalid-request")

      unknown = service.handle(request("nope", request_id: "r-unknown"))
      expect(unknown.status).to eq("error")
      diagnostic = unknown.diagnostics.first
      expect(diagnostic.code).to eq("mxg:interface/unknown-operation")
      expect(diagnostic.params["supported"]).to include("query", "validate")
      expect(unknown.receipt.operation).to eq("nope")

      missing_graph = service.handle(request("query", request_id: "r-q"))
      expect(missing_graph.diagnostics.map(&:code))
        .to include("mxg:interface/invalid-request")
      expect(missing_graph.diagnostics.first.message).to include("graph snapshot")

      no_target = service.handle(
        request("resolve", graph: snapshot),
      )
      expect(no_target.diagnostics.map(&:code))
        .to include("mxg:interface/invalid-request")

      missing_kit = service.handle(
        request("validate", graph: snapshot, evidence: [evidence]),
      )
      expect(missing_kit.diagnostics.map(&:code))
        .to include("mxg:interface/invalid-request")

      missing_config = service.handle(
        request("package.verify", root: "/tmp/does-not-matter"),
      )
      expect(missing_config.diagnostics.first.code)
        .to eq("mxg:interface/configuration-missing")
      expect(missing_config.diagnostics.first.params["configuration"])
        .to eq("trust_policy")

      expect { described_class.render("not a response") }
        .to raise_error(ArgumentError, /Response/)
      expect { described_class.request_payload("not a request") }
        .to raise_error(ArgumentError, /Request/)
    end
  end

  describe "authentication and authorization" do
    around do |example|
      Dir.mktmpdir("mxg-interface-policy") do |dir|
        @policy_dir = dir
        example.run
      end
    end

    it "authenticates principals against a data-declared policy and enforces scopes" do
      reader = principal(id: "reader", token: "reader-token",
                         scopes: ["graph:read"])
      evaluator = principal(id: "evaluator", token: "eval-token",
                            scopes: ["graph:evaluate"])
      package_reader = principal(id: "package-reader",
                                 token: "pkg-token",
                                 scopes: ["package:read"])
      wildcard = principal(id: "graph-wildcard", token: "wild-token",
                           scopes: ["graph:*"])
      policy = auth_policy([reader, evaluator, package_reader, wildcard])
      authenticated = service(auth_policy: policy)

      unauthenticated = authenticated.handle(query_request(request_id: "r-no-auth"))
      expect(unauthenticated.status).to eq("unauthorized")
      expect(unauthenticated).to be_unauthorized
      expect(unauthenticated.diagnostics.map(&:code))
        .to include("mxg:interface/unauthenticated")
      expect(unauthenticated.receipt.principal).to be_nil
      expect(unauthenticated.result.nodes).to eq([])

      invalid = authenticated.handle(
        query_request(credential: "wrong-token", request_id: "r-bad-auth"),
      )
      expect(invalid.status).to eq("unauthorized")
      expect(invalid.diagnostics.map(&:code))
        .to include("mxg:interface/invalid-credential")

      allowed = authenticated.handle(
        query_request(credential: "reader-token", request_id: "r-reader"),
      )
      expect(allowed.status).to eq("ok")
      expect(allowed.result.nodes.map(&:id)).to eq(["sec-1-en"])
      expect(allowed.receipt.principal).to eq("reader")

      forbidden = authenticated.handle(
        query_request(credential: "pkg-token", request_id: "r-forbidden"),
      )
      expect(forbidden.status).to eq("forbidden")
      expect(forbidden).to be_forbidden
      expect(forbidden.diagnostics.map(&:code))
        .to include("mxg:interface/scope-denied")
      expect(forbidden.diagnostics.first.params["scope"]).to eq("graph:read")

      wildcard_response = authenticated.handle(
        query_request(credential: "wild-token", request_id: "r-wild"),
      )
      expect(wildcard_response.status).to eq("ok")
      expect(wildcard_response.receipt.principal).to eq("graph-wildcard")

      # capabilities is public: no credential is needed even with auth
      # required, and a credential is attributed when supplied
      public_response = authenticated.handle(
        request("capabilities", request_id: "r-public"),
      )
      expect(public_response.status).to eq("ok")
      expect(public_response.receipt.principal).to eq("anonymous")
      attributed = authenticated.handle(
        request("capabilities", request_id: "r-public", credential: "reader-token"),
      )
      expect(attributed.receipt.principal).to eq("reader")
      bad_public = authenticated.handle(
        request("capabilities", request_id: "r-public-bad",
                credential: "wrong-token"),
      )
      expect(bad_public.status).to eq("unauthorized")

      expect(reader.allows?("graph:read")).to eq(true)
      expect(reader.allows?("graph:evaluate")).to eq(false)
      expect(wildcard.allows?("graph:evaluate")).to eq(true)
      expect(wildcard.allows?("package:read")).to eq(false)
      expect(reader.allows?("")).to eq(true)
      expect(NextGraph::AgentInterface::AuthPolicy.open.require_authentication?)
        .to eq(false)
      expect(NextGraph::AgentInterface::AuthPolicy.open.authenticate(nil).id)
        .to eq("anonymous")
    end

    it "loads the auth policy from YAML with hashed tokens only" do
      yaml = <<~YAML
        schema_version: "1"
        require_authentication: true
        principals:
          - id: reader
            name: Reader Agent
            token_sha256: #{NextGraph::AgentInterface::AuthPolicy.hash_token("reader-token")}
            scopes: [graph:read]
            limits:
              max_request_bytes: 4096
              max_nodes: 10
              max_calls_per_window: 5
              window_seconds: 30
      YAML
      path = write(File.join(@policy_dir, "auth.yaml"), yaml)
      policy = NextGraph::AgentInterface::AuthPolicy.load_file(path)
      expect(policy.require_authentication?).to eq(true)
      expect(policy.authenticate("reader-token").id).to eq("reader")
      expect(policy.authenticate("other-token")).to be_nil
      expect(policy.principals.first.limits.max_nodes).to eq(10)
      expect(policy.principals.first.limits.window).to eq(30)
      expect(policy.principals.first.token_sha256).not_to include("reader-token")
    end
  end

  describe "limits" do
    it "enforces request size, graph node and rate limits with typed diagnostics" do
      sample_request = query_request(credential: "req-limit-token")
      request_bytes = NextGraph::GraphCanonical
                      .json(described_class.request_payload(sample_request)).bytesize

      request_limited = principal(
        id: "request-limited", token: "req-limit-token", scopes: ["graph:read"],
        limits: limits(max_request_bytes: request_bytes - 1),
      )
      nodes_limited = principal(
        id: "nodes-limited", token: "nodes-limit-token", scopes: ["graph:read"],
        limits: limits(max_nodes: 2),
      )
      rate_limited = principal(
        id: "rate-limited", token: "rate-limit-token", scopes: ["graph:read"],
        limits: limits(max_calls_per_window: 2, window_seconds: 60),
      )
      current_time = Time.utc(2026, 12, 30, 12, 0, 0)
      limited_service = service(
        auth_policy: auth_policy([request_limited, nodes_limited, rate_limited]),
        now: -> { current_time },
      )

      too_large = limited_service.handle(sample_request)
      expect(too_large.status).to eq("limited")
      expect(too_large).to be_limited
      expect(too_large.diagnostics.map(&:code))
        .to include("mxg:interface/request-too-large")
      expect(too_large.usage.request_bytes).to eq(request_bytes)
      expect(too_large.usage.max_request_bytes).to eq(request_bytes - 1)

      too_many_nodes = limited_service.handle(
        query_request(credential: "nodes-limit-token", request_id: "r-nodes"),
      )
      expect(too_many_nodes.status).to eq("limited")
      expect(too_many_nodes.diagnostics.map(&:code))
        .to include("mxg:interface/graph-too-large")
      expect(too_many_nodes.usage.graph_nodes).to eq(4)
      expect(too_many_nodes.usage.max_nodes).to eq(2)

      first = limited_service.handle(
        query_request(credential: "rate-limit-token", request_id: "r-1"),
      )
      expect(first.status).to eq("ok")
      expect(first.usage.calls_in_window).to eq(1)
      expect(first.usage.calls_limit).to eq(2)
      expect(first.usage.window_seconds).to eq(60)
      expect(first.usage.remaining_calls).to eq(1)

      second = limited_service.handle(
        query_request(credential: "rate-limit-token", request_id: "r-2"),
      )
      expect(second.status).to eq("ok")
      expect(second.usage.calls_in_window).to eq(2)
      expect(second.usage.remaining_calls).to eq(0)

      third = limited_service.handle(
        query_request(credential: "rate-limit-token", request_id: "r-3"),
      )
      expect(third.status).to eq("limited")
      expect(third.diagnostics.map(&:code))
        .to include("mxg:interface/rate-limited")
      expect(third.usage.calls_in_window).to eq(2)
      expect(third.usage.remaining_calls).to eq(0)

      current_time += 61
      fourth = limited_service.handle(
        query_request(credential: "rate-limit-token", request_id: "r-4"),
      )
      expect(fourth.status).to eq("ok")
      expect(fourth.usage.calls_in_window).to eq(1)

      # failed authentication does not consume the rate limit
      current_time += 61
      expect(limited_service.handle(
        query_request(credential: "wrong-token", request_id: "r-bad"),
      ).status).to eq("unauthorized")
      expect(limited_service.handle(
        query_request(credential: "rate-limit-token", request_id: "r-5"),
      ).usage.calls_in_window).to eq(1)
    end
  end

  describe "operation registry" do
    def custom_operation_class
      klass = Class.new(NextGraph::AgentInterface::Operation) do
        def call(request, _context)
          NextGraph::AgentInterface::OperationResult.new(
            result: NextGraph::AgentInterface::Result.new(pin: request.pin),
            diagnostics: [
              NextGraph::GraphDiagnostic.info(
                "custom pin echo", code: "mxg:interface/custom-pin",
                channel: "interface",
              ),
            ],
          )
        end
      end
      klass.const_set(:OPERATION_NAME, "custom.pin")
      klass.const_set(:VERSION, "2.0")
      klass.const_set(:DESCRIPTION, "Echo a revision pin.")
      klass.const_set(:SCOPE, "graph:read")
      klass
    end

    it "registers custom operations and dispatches them with capabilities and receipts" do
      registry = NextGraph::AgentInterface::Registry.default(service_name: "mxg-custom")
      registry.register(custom_operation_class)
      expect(registry.names).to include("custom.pin", "query")
      expect(registry.names).to eq(registry.names.sort)

      custom_service = service(registry: registry)
      pin = NextGraph::Projection::RevisionPin.from_hash(
        "address" => "anchor:sec-1-en", "edition" => "1.0",
      )
      response = custom_service.handle(
        request("custom.pin", request_id: "r-custom", pin: pin),
      )
      expect(response.status).to eq("ok")
      expect(response.result.pin.address).to eq("anchor:sec-1-en")
      expect(response.diagnostics.map(&:code)).to include("mxg:interface/custom-pin")
      expect(response.diagnostics.first.severity).to eq("info")
      expect(response.receipt.operation).to eq("custom.pin")
      expect(response.receipt.operation_version).to eq("2.0")

      capabilities = custom_service.capabilities
      expect(capabilities.service).to eq("mxg-custom")
      expect(capabilities.operation("custom.pin").version).to eq("2.0")
      expect(capabilities.operation("custom.pin").deterministic).to eq(true)

      isolated = service(registry: NextGraph::AgentInterface::Registry.new(
        operations: [custom_operation_class], service_name: "isolated",
      ))
      expect(isolated.capabilities.names).to eq(["custom.pin"])
      unknown = isolated.handle(query_request(request_id: "r-query"))
      expect(unknown.diagnostics.map(&:code))
        .to include("mxg:interface/unknown-operation")

      expect { NextGraph::AgentInterface::Registry.new(operations: [Object.new]) }
        .to raise_error(ArgumentError, /Operation/)
      nameless = Class.new(NextGraph::AgentInterface::Operation)
      expect { NextGraph::AgentInterface::Registry.new(operations: [nameless]) }
        .to raise_error(NextGraph::AgentInterface::Error) do |error|
          expect(error.code).to eq("mxg:interface/invalid-operation")
        end
    end

    it "validates missing service dependencies and executes built-in bridge operations" do
      poll = service
      expect(poll.handle(request("package.sign", root: "/tmp/x")).diagnostics.first.code)
        .to eq("mxg:interface/configuration-missing")
      expect(poll.handle(request("package.sign", root: "/tmp/x")).diagnostics.first.params["configuration"])
        .to eq("signer")
      expect(poll.handle(request("archive.verify", root: "/tmp/x")).diagnostics.first.params["configuration"])
        .to eq("trust_policy")
      expect(poll.handle(request("federation.resolve", identifier: "qudt:unit:M")).diagnostics.first.params["configuration"])
        .to eq("federation")
      expect(poll.handle(request("archive.re_render", root: "/tmp/x")).diagnostics.first.code)
        .to eq("mxg:interface/invalid-request")
      expect(poll.handle(request("package.verify", root: "")).diagnostics.first.code)
        .to eq("mxg:interface/invalid-request")
    end
  end

  describe "published graph workflow (query → evaluate → validate)" do
    around do |example|
      Dir.mktmpdir("mxg-interface") do |dir|
        @dir = dir
        example.run
      end
    end

    it "publishes a signed graph package and completes the query, evaluate and validate workflow" do
      published_dir = File.join(@dir, "published-graph")
      FileUtils.mkdir_p(published_dir)
      write(File.join(published_dir, "graph.json"), snapshot.to_json)
      write(File.join(published_dir, "definition.yaml"), INTERFACE_DEFINITION_YAML)

      analyst = principal(
        id: "analyst", token: "analyst-token",
        scopes: %w[graph:read graph:evaluate conformance:run package:read],
        limits: limits(max_request_bytes: 2_000_000, max_nodes: 100),
      )
      publisher = principal(
        id: "publisher", token: "publisher-token",
        scopes: ["package:write"],
      )
      gateway = service(
        auth_policy: auth_policy([analyst, publisher]),
        trust_policy: trust_policy,
        signer: signer,
      )

      # publish: sign the graph package
      sign_response = gateway.handle(
        request(
          "package.sign", request_id: "req-sign",
          credential: "publisher-token", root: published_dir,
          package_id: "demo-graph@1", signed_at: "2026-12-30T12:00:00Z",
          lineage_records: [
            { "artifact" => { "id" => "graph.json" },
              "inputs" => [{ "target" => "graph" }] },
          ],
        ),
      )
      expect(sign_response.status).to eq("ok")
      expect(sign_response.result.package.package_id).to eq("demo-graph@1")
      expect(sign_response.result.package.manifest_digest).to match(/\A[0-9a-f]{64}\z/)
      expect(sign_response.result.package.signed_at).to eq("2026-12-30T12:00:00Z")
      expect(sign_response.result.package.lineage_sha256)
        .to be_a(String)
      expect(sign_response.receipt.artifacts.size).to eq(1)
      receipt = sign_response.receipt.artifacts.first
      expect(receipt.kind).to eq("signed-package")
      expect(receipt.checksum).to eq(sign_response.result.package.manifest_digest)
      expect(receipt.models).to include("graph.json", "mxg-lineage.json")
      expect(receipt.lineage_sha256)
        .to eq(sign_response.result.package.lineage_sha256)
      expect(File.file?(File.join(published_dir, "mxg-package.json"))).to eq(true)

      # verify the published package
      verify_response = gateway.handle(
        request(
          "package.verify", request_id: "req-verify-package",
          credential: "analyst-token", root: published_dir,
        ),
      )
      expect(verify_response.status).to eq("ok")
      expect(verify_response.result.package.valid).to eq(true)
      expect(verify_response.result.package.manifest_digest)
        .to eq(sign_response.result.package.manifest_digest)
      expect(verify_response.result.package.entry_count).to be >= 3

      # load the published graph snapshot from the verified package
      published = described_class::PublishedGraph.load(
        published_dir, trust_policy: trust_policy,
      )
      expect(published.package_id).to eq("demo-graph@1")
      expect(published.manifest_digest)
        .to eq(sign_response.result.package.manifest_digest)
      expect(published.snapshot.nodes.map(&:id)).to eq(snapshot.nodes.map(&:id))
      expect(published.graph_sha256)
        .to eq(Digest::SHA256.hexdigest(File.read(File.join(published_dir, "graph.json"))))
      expect(published.to_report["nodes"]).to eq(4)
      expect(published.lineage_records.size).to eq(1)

      # query
      query_response = gateway.handle(
        request(
          "query", request_id: "req-q", credential: "analyst-token",
          graph: published.snapshot, query: query,
        ),
      )
      expect(query_response.status).to eq("ok")
      expect(query_response.result.nodes.map(&:id)).to eq(["sec-1-en"])
      expect(query_response.result.nodes.first.address)
        .to eq("urn:collection:demo#section:1")
      expect(query_response.receipt.scope).to eq("graph:read")
      parsed_query = described_class::Response.from_hash(
        JSON.parse(described_class.render(query_response)),
      )
      expect(parsed_query.result.nodes.first.id).to eq("sec-1-en")

      # evaluate
      evaluate_request = request(
        "evaluate", request_id: "req-e", credential: "analyst-token",
        graph: published.snapshot, definition: definition,
        parameters: { "edition" => "1.0" },
      )
      evaluate_response = gateway.handle(evaluate_request)
      expect(evaluate_response.status).to eq("ok")
      expect(evaluate_response.result.output_model.name).to eq("demo-sections")
      expect(evaluate_response.result.output_model.checksum)
        .to match(/\A[0-9a-f]{64}\z/)
      expect(evaluate_response.result.output_model.entries.map(&:id))
        .to eq(["sec-1-en"])
      expect(evaluate_response.receipt.scope).to eq("graph:evaluate")
      parsed_evaluate = described_class::Response.from_hash(
        JSON.parse(described_class.render(evaluate_response)),
      )
      expect(parsed_evaluate.result.output_model.checksum)
        .to eq(evaluate_response.result.output_model.checksum)

      # deterministic JSON: the same evaluate request produces the same bytes
      repeated_evaluate = gateway.handle(evaluate_request)
      expect(described_class.render(repeated_evaluate))
        .to eq(described_class.render(evaluate_response))
      expect(described_class.render(evaluate_response)).not_to include("analyst-token")

      # validate against the published graph and conformance evidence
      validate_request = request(
        "validate", request_id: "req-v", credential: "analyst-token",
        graph: published.snapshot, kit: kit,
        evidence: [evidence(status: "pass")],
      )
      validate_response = gateway.handle(validate_request)
      expect(validate_response.status).to eq("ok")
      expect(validate_response).to be_valid
      conformance = validate_response.result.conformance
      expect(conformance.status).to eq("conformant")
      expect(conformance.kit_id).to eq("kit-published")
      outcome = conformance.requirement_status("req-graph")
      expect(outcome.status).to eq("pass")
      expect(outcome.tests.first.test).to eq("test-graph")
      expect(outcome.tests.first.outcome).to eq("pass")
      expect(outcome.tests.first.evidence).to eq("ev-graph")
      expect(validate_response.receipt.scope).to eq("conformance:run")
      expect(validate_response.receipt.reproducible?).to eq(true)
      parsed_validate = described_class::Response.from_hash(
        JSON.parse(described_class.render(validate_response)),
      )
      expect(parsed_validate.result.conformance.status).to eq("conformant")
      expect(parsed_validate.result.conformance.requirement_status("req-graph").status)
        .to eq("pass")

      repeated_validate = gateway.handle(validate_request)
      expect(described_class.render(repeated_validate))
        .to eq(described_class.render(validate_response))

      # validate with failing evidence reports a nonconformant result
      failing = gateway.handle(
        request(
          "validate", request_id: "req-v-fail", credential: "analyst-token",
          graph: published.snapshot, kit: kit,
          evidence: [evidence(status: "fail")],
        ),
      )
      expect(failing.status).to eq("error")
      expect(failing.result.conformance.status).to eq("nonconformant")
      expect(failing.result.conformance.requirement_status("req-graph").status)
        .to eq("fail")
      expect(failing.diagnostics.map(&:code))
        .to include("mxg:conformance/test-failed")

      # diff against a modified snapshot through the same gateway
      modified_nodes = nodes.map do |raw|
        next raw unless raw.id == "sec-1-en"

        collection_node(
          id: "sec-1-en", kind: "section", title: "Section 1 (revised)",
          canonical: "urn:collection:demo#section:1",
          metadata: { "anchor" => "sec-1-en" }, content_hash: "hash-revised",
        )
      end
      modified_snapshot = NextGraph::Agent::GraphSnapshot.from_graph(
        collection::Graph.new(nodes: modified_nodes, relations: relations,
                              metadata: { "collection" => "demo" }),
      )
      diff_response = gateway.handle(
        request(
          "diff", request_id: "req-diff", credential: "analyst-token",
          before_graph: published.snapshot, after_graph: modified_snapshot,
        ),
      )
      expect(diff_response.status).to eq("ok")
      expect(diff_response.result.changes.size).to eq(1)
      expect(diff_response.result.changes.first.fields.map(&:field))
        .to include("title", "content_hash")

      # resolve a node through the same gateway
      resolve_response = gateway.handle(
        request(
          "resolve", request_id: "req-r", credential: "analyst-token",
          graph: published.snapshot, target: "sec-1-en",
        ),
      )
      expect(resolve_response.status).to eq("ok")
      expect(resolve_response.result.nodes.first.id).to eq("sec-1-en")
    end

    it "refuses a tampered or malformed published graph" do
      tampered_dir = File.join(@dir, "tampered")
      write(File.join(tampered_dir, "graph.json"), snapshot.to_json)
      NextGraph::SignedPackage.sign_directory(
        tampered_dir, signer: signer, package_id: "tampered@1",
        signed_at: Time.utc(2026, 12, 30, 12, 0, 0),
      )
      original = File.read(File.join(tampered_dir, "graph.json"))
      File.write(File.join(tampered_dir, "graph.json"), original.sub("Section 1", "Section X"))
      expect { described_class::PublishedGraph.load(tampered_dir, trust_policy: trust_policy) }
        .to raise_error(NextGraph::SignedPackage::Error) do |error|
          expect(error.diagnostics.map(&:code))
            .to include("mxg:package/entry-digest-mismatch")
        end

      missing_dir = File.join(@dir, "missing-graph")
      write(File.join(missing_dir, "other.txt"), "not a graph")
      NextGraph::SignedPackage.sign_directory(missing_dir, signer: signer)
      expect { described_class::PublishedGraph.load(missing_dir, trust_policy: trust_policy) }
        .to raise_error(NextGraph::SignedPackage::Error) do |error|
          expect(error.code).to eq("mxg:package/graph-missing")
        end

      malformed_dir = File.join(@dir, "malformed-graph")
      write(File.join(malformed_dir, "graph.json"), "{not json")
      NextGraph::SignedPackage.sign_directory(malformed_dir, signer: signer)
      expect { described_class::PublishedGraph.load(malformed_dir, trust_policy: trust_policy) }
        .to raise_error(NextGraph::SignedPackage::Error) do |error|
          expect(error.code).to eq("mxg:package/graph-malformed")
        end

      # package.verify through the service reports the tamper with typed diagnostics
      gateway = service(trust_policy: trust_policy)
      response = gateway.handle(
        request("package.verify", request_id: "req-tampered", root: tampered_dir),
      )
      expect(response.status).to eq("error")
      expect(response.result.package.valid).to eq(false)
      expect(response.diagnostics.map(&:code))
        .to include("mxg:package/entry-digest-mismatch")
    end
  end

  describe "federation and archive bridges" do
    around do |example|
      Dir.mktmpdir("mxg-interface-bridge") do |dir|
        @dir = dir
        example.run
      end
    end

    it "resolves federated identifiers through the service federation" do
      qudt_source = NextGraph::Federation::LiveSource.new(
        id: "qudt-repo", kind: "qudt", protocol: "stub",
        uri: "https://qudt.org/vocab/unit/", vocabulary: "qudt",
        prefix: "qudt:", edition: "2.1",
      )
      record = NextGraph::Federation::Record.new(
        id: "qudt:unit:M", source_id: "qudt-repo", vocabulary: "qudt",
        kind: "unit", label: "metre", notation: "m", edition: "2.1",
      )
      federation = NextGraph::Federation::VocabularyFederation.new(
        sources: [qudt_source],
        adapters: {
          "stub" => NextGraph::Federation::StubAdapter.new(
            records: [record], fetched_at: "2026-12-30T00:00:00Z",
          ),
        },
      )
      gateway = service(federation: federation)
      response = gateway.handle(
        request("federation.resolve", request_id: "req-fed",
                identifier: "qudt:unit:M"),
      )
      expect(response.status).to eq("ok")
      summary = response.result.federation
      expect(summary).to be_resolved
      expect(summary.identifier).to eq("qudt:unit:M")
      expect(summary.vocabulary).to eq("qudt")
      expect(summary.source).to eq("qudt-repo")
      expect(summary.record.label).to eq("metre")
      expect(summary.record.notation).to eq("m")
      expect(response.receipt.scope).to eq("federation:read")

      missing = gateway.handle(
        request("federation.resolve", request_id: "req-fed-missing",
                identifier: "qudt:unit:NOPE"),
      )
      expect(missing.status).to eq("error")
      expect(missing.result.federation.status).to eq("unresolved")
      expect(missing.diagnostics.map(&:code))
        .to include("mxg:federation/identifier-not-found")
    end

    it "verifies and re-renders archive snapshots through the service" do
      payload = "archive-model-content"
      source_dir = File.join(@dir, "source")
      write(File.join(source_dir, "report.txt"), payload)
      model = NextGraph::GraphModel.new(
        id: "doc-1", kind: "file:adoc", content: payload,
      )
      artifact = NextGraph::Archive::ArtifactSource.new(
        id: "report", kind: "file:text", destination: "out",
        root: source_dir, files: ["report.txt"], model_ids: ["doc-1"],
      )
      snapshot_root = File.join(@dir, "snapshot")
      NextGraph::Archive.create(
        root: snapshot_root,
        signer: signer,
        models: [model],
        artifacts: [artifact],
        lineage: [{ "artifact" => { "id" => "report" }, "inputs" => [] }],
        now: Time.utc(2026, 12, 30, 10, 0, 0),
      )

      gateway = service(trust_policy: trust_policy)
      verify_response = gateway.handle(
        request("archive.verify", request_id: "req-archive", root: snapshot_root),
      )
      expect(verify_response.status).to eq("ok")
      summary = verify_response.result.archive
      expect(summary.valid).to eq(true)
      expect(summary.snapshot_id).to start_with("snapshot-")
      expect(summary.digest).to match(/\A[0-9a-f]{64}\z/)
      expect(summary.lineage_sha256).to match(/\A[0-9a-f]{64}\z/)
      expect(summary.models.map(&:id)).to eq(["doc-1"])
      expect(summary.artifacts.map(&:id)).to eq(["report"])
      expect(summary.artifacts.first.files).to eq(["report.txt"])

      output_dir = File.join(@dir, "rendered")
      render_response = gateway.handle(
        request("archive.re_render", request_id: "req-render",
                root: snapshot_root, output_dir: output_dir),
      )
      expect(render_response.status).to eq("ok")
      rerender = render_response.result.rerender
      expect(rerender.matches).to eq(true)
      expect(rerender.lineage_intact).to eq(true)
      rendered_artifact = rerender.artifacts.first
      expect(rendered_artifact.artifact_id).to eq("report")
      expect(rendered_artifact.matches).to eq(true)
      expect(rendered_artifact.models).to eq(["doc-1"])
      expect(File.read(File.join(output_dir, "report", "report.txt"))).to eq(payload)
      expect(render_response.receipt.artifacts.size).to eq(1)
      expect(render_response.receipt.artifacts.first.matches).to eq(true)
      expect(render_response.receipt.artifacts.first.output)
        .to eq(File.join(output_dir, "report"))

      # tampering the archived model fails verification and re-render
      model_path = File.join(
        snapshot_root,
        NextGraph::Archive.load(snapshot_root, trust_policy: trust_policy)
                          .manifest.models.first.path,
      )
      File.write(model_path, payload.upcase)
      tampered = gateway.handle(
        request("archive.verify", request_id: "req-archive-tampered",
                root: snapshot_root),
      )
      expect(tampered.status).to eq("error")
      expect(tampered.result.archive.valid).to eq(false)
      expect(tampered.diagnostics.map(&:code)).to include("mxg:archive/model-tampered")

      rerender_tampered = gateway.handle(
        request("archive.re_render", request_id: "req-render-tampered",
                root: snapshot_root, output_dir: File.join(@dir, "rendered-2")),
      )
      expect(rerender_tampered.status).to eq("error")
      expect(rerender_tampered.diagnostics.map(&:code))
        .to include("mxg:archive/model-tampered")
    end
  end

  describe "typed protocol value objects" do
    it "round-trips receipts, usages and capabilities through lutaml-model" do
      receipt = described_class::Receipt.new(
        operation: "query", operation_version: "1", principal: "reader",
        scope: "graph:read", deterministic: true,
        request_sha256: "a" * 64, output_sha256: "b" * 64,
        artifacts: [
          described_class::ArtifactReceipt.new(
            artifact_id: "report", kind: "file:text", checksum: "c" * 64,
            output: "/tmp/report", models: ["doc-1"],
          ),
        ],
      )
      restored = described_class::Receipt.from_hash(receipt.to_hash)
      expect(restored).to eq(receipt)
      expect(restored.reproducible?).to eq(true)
      expect(restored.artifacts.first.artifact_id).to eq("report")

      usage = described_class::Usage.new(
        request_bytes: 100, graph_nodes: 4, calls_in_window: 1,
        calls_limit: 2, window_seconds: 60,
      )
      expect(usage.remaining_calls).to eq(1)
      expect(described_class::Usage.from_hash(usage.to_hash).calls_limit).to eq(2)
      expect(described_class::Usage.new.remaining_calls).to be_nil

      capability = described_class::Capability.new(
        name: "query", version: "1", scope: "graph:read",
        mutating: false, deterministic: true,
      )
      expect(described_class::Capability.from_hash(capability.to_hash)).to eq(capability)
      expect(capability.public?).to eq(false)

      request = sample_request = described_class::Request.new(
        protocol_version: "1", request_id: "r-1", operation: "query",
        target: "demo", parameters: { "edition" => "1.0" },
      )
      restored_request = described_class::Request.from_hash(request.to_hash)
      expect(restored_request.operation).to eq("query")
      expect(restored_request.parameters).to eq("edition" => "1.0")
      expect(sample_request.graph_nodes).to eq(0)
    end
  end
end
