# frozen_string_literal: true

require "spec_helper"
require "json"
require "tmpdir"

RSpec.describe "execution profiles, diagnostic policy and sinks" do
  def diag(rule_id, message: "problem", severity: nil, **options)
    NextGraph::Diagnostic.build(
      rule_id, message: message, severity: severity,
      source_span: NextGraph::Diagnostic::SourceSpan.new(
        file: "doc.adoc", line: options[:line] || 1, column: 1,
      ),
      node_anchor: options[:node_anchor],
      node_id: options[:node_id],
      params: options[:params],
      remediation: options[:remediation] || "fix it",
    )
  end

  describe NextGraph::Diagnostic do
    it "is a lutaml model whose to_json carries the full diagnostic fields" do
      cause = NextGraph::Diagnostic.build(
        "internal.exception", message: "underlying",
        severity: 0,
      )
      diagnostic = NextGraph::Diagnostic.build(
        "data.missing_asset",
        message: "missing image",
        source_span: NextGraph::Diagnostic::SourceSpan.new(
          file: "doc.adoc", line: 7, column: 3,
        ),
        node_anchor: "fig-1",
        node_id: "img-1",
        params: { "asset" => "fig.png" },
        remediation: "add the asset",
        causes: [cause],
      )
      json = JSON.parse(diagnostic.to_json)
      expect(json).to include(
        "rule_id" => "data.missing_asset",
        "category" => "data.missing_asset",
        "stage" => "lift",
        "severity" => 1,
        "policy" => "error",
        "node_anchor" => "fig-1",
        "node_id" => "img-1",
        "message" => "missing image",
        "remediation" => "add the asset",
        "params" => { "asset" => "fig.png" },
      )
      expect(json["source_span"]).to include(
        "file" => "doc.adoc", "line" => 7, "column" => 3
      )
      expect(json["causes"].first["rule_id"]).to eq("internal.exception")
      round_trip = NextGraph::Diagnostic.from_json(diagnostic.to_json)
      expect(round_trip.rule_id).to eq("data.missing_asset")
      expect(round_trip.source_span.line).to eq(7)
      expect(round_trip.causes.first.message).to eq("underlying")
    end

    it "maps the taxonomy categories and flavor codes" do
      expect(NextGraph::DiagnosticTaxonomy.category_for("data.missing_asset"))
        .to eq("data.missing_asset")
      expect(NextGraph::DiagnosticTaxonomy.category_for("parse.error"))
        .to eq("parse.error")
      expect(NextGraph::DiagnosticTaxonomy.category_for("presentation.unresolved_xref"))
        .to eq("presentation.unresolved_xref")
      expect(NextGraph::DiagnosticTaxonomy.category_for("STANDOC_44"))
        .to eq("validate.standoc_44")
      expect(NextGraph::DiagnosticTaxonomy.category_for("ISO_69"))
        .to eq("validate.iso_69")
      expect(NextGraph::DiagnosticTaxonomy.category_for("internal.exception"))
        .to eq("internal.exception")
      expect(NextGraph::DiagnosticTaxonomy.category_for("data.svg_repaired"))
        .to eq("data.invalid_svg_repaired")
      expect(NextGraph::DiagnosticTaxonomy.rule("STANDOC_44")[:stage])
        .to eq("validation")
      expect(NextGraph::DiagnosticTaxonomy.rule("data.invalid_yaml")[:stage])
        .to eq("parse")
      expect(NextGraph::DiagnosticTaxonomy.rule("data.svg_repaired")[:severity])
        .to eq(2)
    end

    it "builds internal diagnostics from exceptions with causes and severity 0" do
      begin
        begin
          raise ArgumentError, "bad argument"
        rescue StandardError => inner
          raise RuntimeError, "outer failure"
        end
      rescue StandardError => error
        diagnostic = NextGraph::Diagnostic.from_exception(error)
        expect(diagnostic.category).to eq("internal.exception")
        expect(diagnostic.severity).to eq(0)
        expect(diagnostic.level).to eq("fatal")
        expect(diagnostic.message).to eq("outer failure")
        expect(diagnostic.causes.map(&:message)).to include("bad argument")
      end
    end
  end

  describe NextGraph::ExecutionProfile do
    it "declares the built-in profiles as data" do
      release = NextGraph::ExecutionProfile.builtin("release")
      expect(release.on_level).to eq(
        "fatal" => "abort", "error" => "abort",
        "warning" => "warn", "info" => "report"
      )
      expect(release.console).to eq("summary")
      expect(release.warnings_as_errors).to be(false)

      strict = NextGraph::ExecutionProfile.builtin("strict")
      expect(strict.on_level["warning"]).to eq("abort")
      expect(strict.warnings_as_errors).to be(true)

      preview = NextGraph::ExecutionProfile.builtin("preview")
      expect(preview.on_level).to include("fatal" => "abort",
                                          "error" => "fallback")
      expect(NextGraph::ExecutionProfile.builtin("draft").on_level)
        .to eq(preview.on_level)

      editor = NextGraph::ExecutionProfile.builtin("editor")
      expect(editor.on_level).to eq(
        "fatal" => "abort", "error" => "report",
        "warning" => "report", "info" => "report"
      )
      expect(editor.console).to eq("quiet")
      expect(editor.structured).to eq("both")
      expect(NextGraph::ExecutionProfile.builtin("lsp").console).to eq("quiet")

      quiet = NextGraph::ExecutionProfile.builtin("quiet")
      expect(quiet.console).to eq("quiet")
      expect(quiet.on_level["error"]).to eq("abort")
    end

    it "resolves CLI overrides over project config over the built-in profile" do
      config = {
        "on_level" => { "warning" => "abort" },
        "on_category" => { "data.missing_asset" => "report" },
        "max_errors" => 5,
      }
      cli = {
        "on_level" => { "error" => "fallback" },
        "on_category" => { "data.missing_asset" => "warn" },
        "max_errors" => 2,
        "console" => "quiet",
      }
      profile = NextGraph::ExecutionProfile.resolve(
        name: "preview", config: config, cli: cli,
      )
      expect(profile.name).to eq("preview")
      expect(profile.on_level).to include(
        "fatal" => "abort", "error" => "fallback",
        "warning" => "abort", "info" => "report"
      )
      expect(profile.on_category["data.missing_asset"]).to eq("warn")
      expect(profile.max_errors).to eq(2)
      expect(profile.console).to eq("quiet")
    end

    it "matches rule_id, category and wildcard/family policies" do
      missing = diag("data.missing_asset")
      by_rule = NextGraph::ExecutionProfile.resolve(
        name: "preview",
        config: { on_category: { "data.missing_asset" => "report" } },
      )
      expect(by_rule.action_for(missing)).to eq("report")

      repaired = diag("data.svg_repaired")
      by_alias = NextGraph::ExecutionProfile.resolve(
        name: "release",
        config: { on_category: { "data.invalid_svg_repaired" => "info" } },
      )
      expect(by_alias.action_for(repaired)).to eq("info")

      by_wildcard = NextGraph::ExecutionProfile.resolve(
        name: "release",
        config: { on_category: { "data.*" => "ignore" } },
      )
      expect(by_wildcard.action_for(missing)).to eq("ignore")

      by_family = NextGraph::ExecutionProfile.resolve(
        name: "release",
        config: { on_category: { "data" => "report" } },
      )
      expect(by_family.action_for(missing)).to eq("report")
    end

    it "escalates warnings under warnings_as_errors and strict" do
      repaired = diag("data.svg_repaired")
      expect(repaired.level).to eq("warning")
      profile = NextGraph::ExecutionProfile.resolve(
        name: "release", cli: { "warnings_as_errors" => true },
      )
      expect(profile.action_for(repaired)).to eq("abort")

      strict = NextGraph::ExecutionProfile.resolve(name: "release", strict: true)
      expect(strict.name).to eq("strict")
      expect(strict.action_for(repaired)).to eq("abort")
    end

    it "always aborts fatal and internal diagnostics and never aborts editor errors" do
      internal = diag("internal.exception", severity: 0)
      editor = NextGraph::ExecutionProfile.builtin("editor")
      expect(editor.action_for(internal)).to eq("abort")
      expect(editor.action_for(diag("data.missing_asset"))).to eq("report")
    end

    it "rejects unknown actions, levels and sink modes" do
      expect do
        NextGraph::ExecutionProfile.resolve(
          name: "release", config: { on_level: { "error" => "explode" } },
        )
      end.to raise_error(NextGraph::GraphConfigError, /unknown action/)
      expect do
        NextGraph::ExecutionProfile.resolve(
          name: "release", config: { on_level: { "mystery" => "abort" } },
        )
      end.to raise_error(NextGraph::GraphConfigError, /unknown level/)
      expect do
        NextGraph::ExecutionProfile.resolve(
          name: "release", config: { console: "loud" },
        )
      end.to raise_error(NextGraph::GraphConfigError, /unknown mode/)
    end
  end

  describe NextGraph::DiagnosticPolicy do
    it "evaluates every level and category for each built-in profile" do
      diagnostics = [
        diag("data.missing_asset"),
        diag("data.svg_repaired"),
        diag("data.missing_bibliography", severity: 3),
      ]
      release = NextGraph::DiagnosticPolicy.evaluate("release", diagnostics)
      expect(release.aborted?).to be(true)
      expect(release.exit_code).to eq(1)
      expect(release.decisions.map(&:action)).to eq(%w[abort warn report])

      preview = NextGraph::DiagnosticPolicy.evaluate("preview", diagnostics)
      expect(preview.aborted?).to be(false)
      expect(preview.fallback?).to be(true)
      expect(preview.exit_code).to eq(1)
      expect(preview.decisions.map(&:action)).to eq(%w[fallback warn report])

      strict = NextGraph::DiagnosticPolicy.evaluate("strict", diagnostics)
      expect(strict.aborted?).to be(true)
      expect(strict.exit_code).to eq(1)

      editor = NextGraph::DiagnosticPolicy.evaluate("editor", diagnostics)
      expect(editor.aborted?).to be(false)
      expect(editor.fallback?).to be(false)
      expect(editor.exit_code).to eq(0)
      expect(editor.decisions.map(&:action)).to eq(%w[report report report])
    end

    it "returns exit code 0 for warnings/info under release and 3 for internal errors" do
      clean = NextGraph::DiagnosticPolicy.evaluate(
        "release", [diag("data.svg_repaired"), diag("data.missing_bibliography", severity: 3)]
      )
      expect(clean.exit_code).to eq(0)
      expect(clean.aborted?).to be(false)

      internal = NextGraph::DiagnosticPolicy.evaluate(
        "release", [diag("internal.exception", severity: 0)]
      )
      expect(internal.exit_code).to eq(3)
      expect(internal.aborted?).to be(true)
    end

    it "applies suppression before the profile and audits suppressed diagnostics" do
      Dir.mktmpdir("mxg-suppression") do |dir|
        path = File.join(dir, "suppression.yml")
        File.write(path, <<~YAML)
          schema: metanorma-validation-suppression/1
          rules:
            data.missing_asset:
              severity: off
            STANDOC_44:
              severity: warning
          category_rules:
            category:
              data.missing_anchor:
                severity: off
        YAML
        suppression = NextGraph::DiagnosticSuppression.from_file(path)
        diagnostics = [
          diag("data.missing_asset", message: "missing image fig.png"),
          diag("data.missing_anchor", message: "missing anchor"),
          diag("STANDOC_44", message: "style warning"),
        ]
        evaluation = NextGraph::DiagnosticPolicy.evaluate(
          "release", diagnostics, suppression: suppression,
        )
        expect(evaluation.aborted?).to be(false)
        expect(evaluation.exit_code).to eq(0)
        expect(evaluation.diagnostics.map(&:policy))
          .to eq(%w[suppressed suppressed warning])
        expect(evaluation.decisions.map(&:action))
          .to eq(%w[ignore ignore warn])
        expect(evaluation.audit.map { |entry| entry["action"] })
          .to eq(%w[suppressed suppressed reclassified])
        expect(evaluation.audit.first["reason"]).to include("data.missing_asset")
        expect(evaluation.audit.first["original_policy"]).to eq("error")
        expect(evaluation.suppressed.size).to eq(2)
        # suppressed diagnostics stay in the evaluation and structured payload
        json = NextGraph::DiagnosticSink.json_hash(evaluation)
        expect(json["diagnostics"].map { |item| item["policy"] })
          .to eq(%w[suppressed suppressed warning])
        expect(json["summary"]["audit"].size).to eq(3)
        expect(json["exit_code"]).to eq(0)
      end
    end

    it "supports allow/exclude content patterns and escalation/reclassification" do
      suppression = NextGraph::DiagnosticSuppression.from_config_value(
        "schema" => "metanorma-validation-suppression/1",
        "rules" => {
          "data.missing_asset" => { "severity" => "error",
                                    "allow" => ['optional\\.png'] },
          "data.svg_repaired" => { "severity" => "escalate" },
          "STANDOC_44" => { "severity" => "info" },
        },
      )
      diagnostics = [
        diag("data.missing_asset", message: "optional.png missing"),
        diag("data.svg_repaired", message: "repaired svg"),
        diag("STANDOC_44", message: "style warning"),
      ]
      evaluation = NextGraph::DiagnosticPolicy.evaluate(
        "release", diagnostics, suppression: suppression,
      )
      expect(evaluation.diagnostics.first.policy).to eq("suppressed")
      expect(evaluation.diagnostics[1].level).to eq("warning")
      expect(evaluation.diagnostics[1].severity).to eq(2)
      expect(evaluation.diagnostics[1].policy).to eq("error")
      expect(evaluation.diagnostics[2].policy).to eq("info")
      expect(evaluation.audit.map { |entry| entry["action"] })
        .to eq(%w[suppressed escalated reclassified])
      expect(evaluation.exit_code).to eq(1)
    end

    it "enforces max_errors as an abort threshold" do
      profile = NextGraph::ExecutionProfile.resolve(
        name: "preview", config: { max_errors: 2 },
      )
      two = [diag("data.missing_asset"), diag("data.missing_anchor")]
      under = NextGraph::DiagnosticPolicy.evaluate(profile, two)
      expect(under.max_errors_exceeded?).to be(false)
      expect(under.aborted?).to be(false)
      expect(under.exit_code).to eq(1)

      three = two + [diag("data.missing_include")]
      over = NextGraph::DiagnosticPolicy.evaluate(profile, three)
      expect(over.max_errors_exceeded?).to be(true)
      expect(over.aborted?).to be(true)
      expect(over.exit_code).to eq(1)
      # every diagnostic is still evaluated and audited
      expect(over.diagnostics.size).to eq(3)
    end

    it "maps config usage errors to exit code 2" do
      error = NextGraph::GraphConfigError.new("bad config")
      expect(error.exit_code).to eq(2)
      expect(NextGraph::DiagnosticPolicy::EXIT_USAGE).to eq(2)
    end
  end

  describe NextGraph::DiagnosticSink do
    it "renders console summary by level/code, full detail and quiet" do
      diagnostics = [
        diag("data.missing_asset", message: "missing image"),
        diag("data.missing_asset", message: "another missing image", line: 2),
        diag("data.svg_repaired", message: "repaired svg"),
        diag("data.missing_bibliography", message: "hint", severity: 3),
      ]
      profile = NextGraph::ExecutionProfile.builtin("release")
      evaluation = NextGraph::DiagnosticPolicy.evaluate(profile, diagnostics)
      summary = NextGraph::DiagnosticSink.console(evaluation)
      expect(summary).to include("error: missing image [data.missing_asset] (x2)")
      expect(summary).to include("warning: repaired svg [data.svg_repaired]")
      expect(summary).to include("info: hint [data.missing_bibliography]")
      expect(summary).to include("diagnostics: 2 error(s), 1 warning(s), 1 info")
      expect(summary.lines.count).to be <= 5

      full_profile = profile.with(console: "full")
      full = NextGraph::DiagnosticSink.console(
        NextGraph::DiagnosticPolicy.evaluate(full_profile, diagnostics)
      )
      expect(full).to include("doc.adoc:1:1: missing image")
      expect(full).to include("doc.adoc:2:1: another missing image")

      quiet = NextGraph::DiagnosticSink.console(
        NextGraph::DiagnosticPolicy.evaluate(profile.with(console: "quiet"), diagnostics)
      )
      expect(quiet).to eq("")
    end

    it "emits Precono events carrying all Diagnostic fields" do
      diagnostic = diag(
        "data.missing_asset", message: "missing image",
        node_anchor: "fig-1", node_id: "img-1",
        params: { "asset" => "fig.png" },
      )
      evaluation = NextGraph::DiagnosticPolicy.evaluate("release", [diagnostic])
      event = JSON.parse(NextGraph::DiagnosticSink.precono_jsonl(evaluation))
      expect(event).to include(
        "code" => "MXG_DATA_MISSING_ASSET",
        "severity" => "error",
        "message" => "missing image",
        "source" => "mxg",
        "rule_id" => "data.missing_asset",
        "category" => "data.missing_asset",
        "policy" => "error",
        "stage" => "lift",
        "node_anchor" => "fig-1",
        "node_id" => "img-1",
        "remediation" => "fix it",
      )
      expect(event["location"]).to include(
        "artifact" => "doc.adoc",
        "pointer" => "fig-1",
        "pointer_scheme" => "element-id",
      )
      expect(event["source_span"]).to include("file" => "doc.adoc", "line" => 1)
      expect(event["metadata"]).to include("mxg.rule_id" => "data.missing_asset")
      expect(event["causes"]).to eq([])
    end

    it "emits the JSON report through the lutaml DiagnosticReport" do
      evaluation = NextGraph::DiagnosticPolicy.evaluate(
        "preview", [diag("data.missing_asset")]
      )
      json = NextGraph::DiagnosticSink.json_hash(evaluation)
      expect(json).to include(
        "schema_version" => NextGraph::SCHEMA_VERSION,
        "profile" => "preview",
        "exit_code" => 1,
      )
      expect(json["summary"]).to include(
        "profile" => "preview", "aborted" => false, "fallback" => true
      )
      expect(json["diagnostics"].first).to include(
        "rule_id" => "data.missing_asset",
        "category" => "data.missing_asset",
        "severity" => 1,
        "policy" => "error",
      )
    end
  end
end
