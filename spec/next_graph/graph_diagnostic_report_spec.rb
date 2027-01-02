# frozen_string_literal: true

require "spec_helper"
require "json"

RSpec.describe NextGraph::GraphDiagnosticReport do
  let(:origin) do
    NextGraph::GraphOrigin.new(path: "/x/processes.yml", line: 12,
                               section: "processes", id: "parse")
  end
  let(:error) do
    NextGraph::GraphDiagnostic.error(
      "port source refs unknown target \"missing\"",
      origin: origin, code: "mxg:validation/unknown-target",
      message_ref: "mxg.validation.unknown-target",
      params: { "target" => "missing" },
      remediation: "declare the target in input.yml or models:",
    )
  end
  let(:warning) do
    NextGraph::GraphDiagnostic.warning(
      "unresolved need \"a-1\" (metanorma:anchor@1) in node doc",
      code: "mxg:link/unresolved-need",
      params: { "need" => "a-1", "node" => "doc" },
    )
  end

  def report(diagnostics, strict: false)
    described_class.new(diagnostics: diagnostics, config_paths: ["/x/input.yml"],
                        strict: strict)
  end

  it "carries the typed diagnostic fields and a namespaced default code" do
    expect(error.code).to eq("mxg:validation/unknown-target")
    expect(error.channel).to eq("mxg")
    expect(error.severity).to eq("error")
    expect(error.message_ref).to eq("mxg.validation.unknown-target")
    expect(error.params["target"]).to eq("missing")
    expect(error.remediation).to include("declare the target")
    expect(error.to_s).to eq(
      "error: /x/processes.yml:12: port source refs unknown target \"missing\""
    )
    plain = NextGraph::GraphDiagnostic.error("plain")
    expect(plain.code).to eq(NextGraph::GraphDiagnostic::ERROR_CODE)
  end

  it "serializes the JSON channel with the stable diagnostic model" do
    document = JSON.parse(report([error, warning]).render_json)
    expect(document["schema_version"]).to eq("1")
    expect(document["tool"]).to eq(
      "name" => "mxg", "version" => NextGraph::VERSION,
      "information_uri" => "https://github.com/metanorma/mxg"
    )
    expect(document["valid"]).to be(false)
    expect(document["summary"]).to eq(
      "error" => 1, "warning" => 1, "info" => 0, "total" => 2
    )
    item = document["diagnostics"].first
    expect(item).to include(
      "code" => "mxg:validation/unknown-target",
      "severity" => "error",
      "message_ref" => "mxg.validation.unknown-target",
      "params" => { "target" => "missing" },
      "position" => "/x/processes.yml:12",
      "path" => "/x/processes.yml",
      "line" => 12,
      "section" => "processes",
      "id" => "parse",
      "channel" => "mxg",
      "remediation" => "declare the target in input.yml or models:",
    )
  end

  it "renders SARIF 2.1.0 with rules, levels and located results" do
    sarif = JSON.parse(report([error, warning]).render_sarif)
    expect(sarif["$schema"]).to eq("https://json.schemastore.org/sarif-2.1.0.json")
    expect(sarif["version"]).to eq("2.1.0")
    run = sarif["runs"].first
    expect(run["tool"]["driver"]["name"]).to eq("mxg")
    expect(run["tool"]["driver"]["rules"].map { |rule| rule["id"] })
      .to eq(["mxg:link/unresolved-need", "mxg:validation/unknown-target"])
    error_result = run["results"].find { |item| item["ruleId"] == "mxg:validation/unknown-target" }
    expect(error_result["level"]).to eq("error")
    expect(error_result["message"]["text"]).to include("unknown target")
    location = error_result["locations"].first["physicalLocation"]
    expect(location["artifactLocation"]["uri"]).to eq("/x/processes.yml")
    expect(location["region"]["startLine"]).to eq(12)
    warning_result = run["results"].find { |item| item["ruleId"] == "mxg:link/unresolved-need" }
    expect(warning_result["level"]).to eq("warning")
    expect(warning_result.key?("locations")).to be(false)
  end

  it "renders a navigable HTML report with escaped content" do
    html = report([error]).render_html
    expect(html).to include("<!DOCTYPE html>")
    expect(html).to include("mxg diagnostics report")
    expect(html).to include("id=\"code-mxg-validation-unknown-target\"")
    expect(html).to include("unknown target &quot;missing&quot;")
    expect(html).to include("Errors: 1")
  end

  it "gates on the strict policy: errors fail, warnings report unless strict" do
    standard = report([warning], strict: false)
    expect(standard.valid?).to be(true)
    expect(standard.passed?).to be(true)

    strict = report([warning], strict: true)
    expect(strict.valid?).to be(true)
    expect(strict.passed?).to be(false)

    expect(report([error], strict: false).passed?).to be(false)
  end

  it "emits the Diagnostic model for an unresolved need" do
    need = NextGraph::InformationNodeNeed.new(
      reference: NextGraph::MetanormaProcessor::Anchor.new(id: "a-1")
    )
    unresolved = NextGraph::GraphUnresolvedNeed.new(need: need, node_id: "doc")
    diagnostic = unresolved.diagnostic
    expect(diagnostic.code).to eq("mxg:link/unresolved-need")
    expect(diagnostic.severity).to eq("warning")
    expect(diagnostic.params["need"]).to eq("a-1")
    expect(diagnostic.params["node"]).to eq("doc")
    expect(diagnostic.message).to include("unresolved need")

    resolution = NextGraph::GraphResolution.new(unresolved: [unresolved])
    expect(resolution.diagnostics.map(&:code)).to eq(["mxg:link/unresolved-need"])
  end
end
