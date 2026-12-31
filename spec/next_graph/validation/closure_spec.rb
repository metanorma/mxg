# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "json"
require "stringio"
require "tmpdir"
require "yaml"

RSpec.describe "EXPRESS referential closure gate (#93)" do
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

  around do |example|
    Dir.mktmpdir("mxg-closure") do |dir|
      @dir = dir
      example.run
    end
  end

  def write_valid_corpus
    write(@dir, "schemas/base.exp", <<~EXP)
      SCHEMA base_schema;
        TYPE base_select = SELECT (base_entity);
          END_TYPE;
        ENTITY base_entity;
          b : INTEGER;
        END_ENTITY;
      END_SCHEMA;
    EXP
    write(@dir, "schemas/use.exp", <<~EXP)
      SCHEMA use_schema;
        USE FROM base_schema;
        ENTITY child_entity
          SUBTYPE OF (base_entity);
          c : base_select;
        END_ENTITY;
        RULE rule_one FOR (child_entity);
          WHERE wr1 : SIZEOF(QUERY(q <* child_entity | q.b > 0)) > 0;
        END_RULE;
      END_SCHEMA;
    EXP
    write(@dir, "schemas.yml", <<~YAML)
      schemas:
        base_schema:
          path: schemas/base.exp
        use_schema:
          path: schemas/use.exp
    YAML
  end

  def write_invalid_corpus
    source = <<~EXP
      SCHEMA bad_schema;
        USE FROM missing_schema;
        TYPE sel_t = SELECT (missing_branch);
          END_TYPE;
        ENTITY e;
          x : INTEGER;
          y : missing_type;
        END_ENTITY;
        ENTITY child
          SUBTYPE OF (missing_parent);
          z : INTEGER;
        END_ENTITY;
        RULE r FOR (e);
          WHERE wr : (x > 0) AND (unknown_var > 0);
        END_RULE;
        RULE r2 FOR (missing_rule_ent);
          WHERE wr2 : (1 = 1);
        END_RULE;
        FUNCTION f(p : missing_param_type) : LOGICAL;
          RETURN (TRUE);
        END_FUNCTION;
        SUBTYPE_CONSTRAINT sc FOR missing_sc_ent;
          TOTAL_OVER (missing_total_ent);
        END_SUBTYPE_CONSTRAINT;
      END_SCHEMA;
    EXP
    bad = write(@dir, "schemas/bad.exp", source)
    manifest = write(@dir, "bad.yml", <<~YAML)
      schemas:
        bad_schema:
          path: schemas/bad.exp
    YAML
    [bad, manifest]
  end

  describe NextGraph::Validation::CorpusGraph do
    it "indexes schemas, declarations and interface visibility" do
      write_valid_corpus
      graph = described_class.from_manifest(File.join(@dir, "schemas.yml"))

      expect(graph.schema_exists?("base_schema")).to be(true)
      expect(graph.schema_exists?("use_schema")).to be(true)
      expect(graph.schema_exists?("missing_schema")).to be(false)

      expect(graph.element_visible?("base_schema", "base_entity")).to be(true)
      expect(graph.element_visible?("use_schema", "base_entity")).to be(true)
      expect(graph.element_visible?("use_schema", "base_select")).to be(true)
      expect(graph.element_visible?("base_schema", "child_entity")).to be(false)

      expect(graph.dependency_closure("use_schema")).to eq(["base_schema"])
      expect(graph.dependents_of("base_schema")).to eq(["use_schema"])
      expect(graph.schema_elements("base_schema").map(&:id))
        .to include("base_select", "base_entity")
      expect(graph.schema_source_path("base_schema")).to end_with("schemas/base.exp")
    end

    it "scopes named imports and REFERENCE interfaces" do
      write(@dir, "schemas/base.exp", <<~EXP)
        SCHEMA base_schema;
          TYPE base_type = INTEGER;
            END_TYPE;
          ENTITY base_entity;
            b : INTEGER;
          END_ENTITY;
        END_SCHEMA;
      EXP
      write(@dir, "schemas/named.exp", <<~EXP)
        SCHEMA named_schema;
          USE FROM base_schema (base_entity AS renamed_entity);
          ENTITY local_entity;
            r : renamed_entity;
          END_ENTITY;
        END_SCHEMA;
      EXP
      write(@dir, "schemas/ref.exp", <<~EXP)
        SCHEMA ref_schema;
          REFERENCE FROM base_schema;
          ENTITY other;
            t : base_type;
          END_ENTITY;
        END_SCHEMA;
      EXP
      manifest = write(@dir, "vis.yml", <<~YAML)
        schemas:
          base_schema:
            path: schemas/base.exp
          named_schema:
            path: schemas/named.exp
          ref_schema:
            path: schemas/ref.exp
      YAML
      graph = described_class.from_manifest(manifest)

      expect(graph.element_visible?("named_schema", "renamed_entity")).to be(true)
      expect(graph.element_visible?("named_schema", "base_entity")).to be(false)
      expect(graph.element_visible?("ref_schema", "base_type")).to be(true)
      expect(graph.element_visible?("ref_schema", "base_entity")).to be(true)

      outcome = NextGraph::Validation::ClosureValidation.new(manifest: manifest).call
      expect(outcome.passed?).to be(true)
      expect(outcome.report.violations).to eq([])
    end
  end

  describe NextGraph::Validation::ClosureValidation do
    it "passes a well-formed corpus with zero violations" do
      write_valid_corpus
      manifest = File.join(@dir, "schemas.yml")
      outcome = described_class.new(manifest: manifest).call

      expect(outcome.passed?).to be(true)
      expect(outcome.report.violations).to eq([])
      expect(outcome.report.to_json).to eq('{"violations":[]}')
      expect(outcome.summary).to eq("Referential closure OK: all references resolve.")
      expect(JSON.parse(outcome.report.render_json)).to eq("violations" => [])
      expect(YAML.safe_load(outcome.report.to_yaml)).to eq("violations" => [])
    end

    it "reports every unresolved EXPRESS-internal reference class" do
      bad, manifest = write_invalid_corpus
      outcome = described_class.new(manifest: manifest).call
      violations = outcome.report.violations

      expect(outcome.passed?).to be(false)
      expect(violations.map { |v| [v.kind, v.owner_id, v.reference] }).to include(
        ["interface", "bad_schema", "missing_schema"],
        ["underlying", "sel_t", "missing_branch"],
        ["attribute", "e", "missing_type"],
        ["subtype_of", "child", "missing_parent"],
        ["where", "r", "unknown_var"],
        ["rule_applies_to", "r2", "missing_rule_ent"],
        ["parameter", "f", "missing_param_type"],
        ["subtype_constraint", "sc", "missing_sc_ent"],
        ["total_over", "sc", "missing_total_ent"],
      )

      attribute = violations.find { |v| v.kind == "attribute" }
      expect(attribute.file).to eq(bad)
      expect(attribute.schema_id).to eq("bad_schema")
      expect(attribute.owner_id).to eq("e")
      expect(attribute.reference).to eq("missing_type")
      expect(attribute.reason).to include("is not declared in this schema")
      expect(attribute.line).to eq(
        File.readlines(bad).index { |line| line.include?("y : missing_type") } + 1,
      )

      expect(outcome.diagnostics.size).to eq(violations.size)
      expect(outcome.diagnostics.map(&:code).uniq).to eq(["mxg:closure/unresolved-reference"])
      diagnostic = outcome.diagnostics.find do |d|
        d.params["kind"] == "attribute"
      end
      expect(diagnostic.severity).to eq("error")
      expect(diagnostic.path).to eq(bad)
      expect(diagnostic.params["schema_id"]).to eq("bad_schema")
      expect(diagnostic.params["owner_id"]).to eq("e")
      expect(diagnostic.params["kind"]).to eq("attribute")
      expect(diagnostic.params["reference"]).to eq("missing_type")
      expect(diagnostic.params["reason"]).to include("is not declared")
      expect(outcome.failure_message).to include("unresolved reference")

      report = JSON.parse(outcome.report.render_json)
      record = report["violations"].first
      expect(record.keys).to match_array(
        %w[file line schema_id owner_id kind reference reason],
      )
    end

    it "merges documentation-layer link failures when documents are given" do
      write_valid_corpus
      manifest = File.join(@dir, "schemas.yml")
      write(@dir, "documents/part.adoc", <<~ADOC)
        Valid link <<express:base_schema.base_entity>>.
        Dangling link <<express:use_schema.missing_thing>>.
      ADOC

      outcome = described_class.new(
        manifest: manifest, documents: File.join(@dir, "documents"),
      ).call

      expect(outcome.passed?).to be(false)
      documentation = outcome.report.violations
                                 .select { |v| v.kind == "documentation" }
      expect(documentation.size).to eq(1)
      expect(documentation.first.owner_id).to eq("(documentation)")
      expect(documentation.first.schema_id).to eq("use_schema")
      expect(documentation.first.reference).to eq("use_schema.missing_thing")
      expect(documentation.first.line).to eq(2)
      expect(outcome.diagnostics.map(&:code))
        .to include("mxg:closure/unresolved-reference")
    end

    it "emits a SARIF report through the typed diagnostic model" do
      _bad, manifest = write_invalid_corpus
      outcome = described_class.new(manifest: manifest).call
      sarif = JSON.parse(
        NextGraph::GraphDiagnosticReport.new(
          diagnostics: outcome.diagnostics,
        ).render_sarif,
      )

      expect(sarif["version"]).to eq("2.1.0")
      results = sarif["runs"].first["results"]
      expect(results.map { |r| r["ruleId"] }.uniq)
        .to eq(["mxg:closure/unresolved-reference"])
      expect(results.first["level"]).to eq("error")
      expect(results.first["properties"]["params"]["kind"]).to eq("interface")
      expect(results.first["locations"].first["physicalLocation"]["artifactLocation"]["uri"])
        .to end_with("schemas/bad.exp")
    end
  end

  describe "mxg validate closure" do
    it "passes a clean corpus" do
      write_valid_corpus
      output, error = run_cli("validate", "closure", File.join(@dir, "schemas.yml"))

      expect(error).to be_nil
      expect(output).to include("Referential closure OK: all references resolve.")
    end

    it "exits 1 on violations with the report line and typed diagnostics" do
      _bad, manifest = write_invalid_corpus
      output, error = run_cli("validate", "closure", manifest)

      expect(error).to be_a(NextGraph::Validation::Error)
      expect(error.code).to eq("mxg:closure/failed")
      expect(error.diagnostics).not_to be_empty
      expect(output).to include("[attribute] bad_schema/e missing_type")
    end

    it "prints the closure report JSON and YAML and SARIF" do
      _bad, manifest = write_invalid_corpus

      output, error = run_cli("validate", "closure", manifest, "--format", "json")
      expect(error).to be_a(NextGraph::Validation::Error)
      report = JSON.parse(output)
      expect(report["violations"]).not_to be_empty
      expect(report["violations"].first["kind"]).to be_a(String)

      output, _error = run_cli("validate", "closure", manifest, "--format", "yaml")
      expect(YAML.safe_load(output)["violations"]).not_to be_empty

      output, _error = run_cli("validate", "closure", manifest, "--format", "sarif")
      sarif = JSON.parse(output)
      expect(sarif["runs"].first["results"].first["ruleId"])
        .to eq("mxg:closure/unresolved-reference")
    end

    it "writes the typed diagnostics report to --report" do
      _bad, manifest = write_invalid_corpus
      report_path = File.join(@dir, "closure-diagnostics.json")
      _output, error = run_cli("validate", "closure", manifest,
                               "--report", report_path)

      expect(error).to be_a(NextGraph::Validation::Error)
      document = JSON.parse(File.read(report_path))
      expect(document["valid"]).to be(false)
      diagnostic = document["diagnostics"].first
      expect(diagnostic["code"]).to eq("mxg:closure/unresolved-reference")
      expect(diagnostic["params"]["schema_id"]).to eq("bad_schema")
    end
  end
end
