# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "json"
require "stringio"
require "tmpdir"
require "yaml"

RSpec.describe "Expressir load validation and documentation coverage gates (#96)" do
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
    Dir.mktmpdir("mxg-load-coverage") do |dir|
      @dir = dir
      example.run
    end
  end

  def write_load_fixtures
    write(@dir, "load/good.exp", <<~EXP)
      SCHEMA good_schema '1.0';
        ENTITY good_entity;
          a : INTEGER;
        END_ENTITY;
      END_SCHEMA;
    EXP
    write(@dir, "load/noversion.exp", <<~EXP)
      SCHEMA noversion_schema;
        ENTITY noversion_entity;
          a : INTEGER;
        END_ENTITY;
      END_SCHEMA;
    EXP
    write(@dir, "load/broken.exp", "SCHEMA broken_schema;\n  ENTITY\n")
    write(@dir, "load/good.yml", <<~YAML)
      schemas:
        good_schema:
          path: good.exp
    YAML
    write(@dir, "load/bad.yml", <<~YAML)
      schemas:
        good_schema:
          path: good.exp
        noversion_schema:
          path: noversion.exp
        broken_schema:
          path: broken.exp
    YAML
  end

  describe NextGraph::Validation::LoadValidation do
    it "passes a manifest whose schemas parse and declare a version" do
      write_load_fixtures
      outcome = described_class.new(
        manifests: [File.join(@dir, "load/good.yml")],
      ).call

      expect(outcome.passed?).to be(true)
      expect(outcome.report.checked).to eq(1)
      expect(outcome.report.issues).to eq([])
      expect(outcome.summary).to eq("Validation passed for all EXPRESS schemas.")
      expect(JSON.parse(outcome.report.render_json)["issues"]).to eq([])
    end

    it "reports parse failures and missing version strings" do
      write_load_fixtures
      outcome = described_class.new(
        manifests: [File.join(@dir, "load/bad.yml")],
      ).call

      expect(outcome.passed?).to be(false)
      expect(outcome.report.checked).to eq(3)
      codes = outcome.report.issues.map(&:code).sort
      expect(codes).to eq(%w[failed_to_parse missing_version_string])

      missing = outcome.report.issues.find { |i| i.code == "missing_version_string" }
      expect(missing.file).to end_with("load/noversion.exp")
      expect(missing.message).to include("Missing version string: schema `noversion_schema`")

      failed = outcome.report.issues.find { |i| i.code == "failed_to_parse" }
      expect(failed.file).to end_with("load/broken.exp")
      expect(failed.message).to start_with("Failed to parse:")

      expect(outcome.diagnostics.map(&:code).sort)
        .to eq(%w[mxg:expressir/load-failed mxg:expressir/missing-version])
      expect(outcome.diagnostics.first.severity).to eq("error")
      expect(outcome.failure_message).to eq("Schema validation failed: 2 error(s)")
    end

    it "accepts several manifests and direct schema paths" do
      write_load_fixtures
      outcome = described_class.new(
        manifests: [
          File.join(@dir, "load/good.yml"),
          File.join(@dir, "load/good.exp"),
        ],
      ).call

      expect(outcome.passed?).to be(true)
      expect(outcome.report.checked).to eq(2)
      expect(outcome.report.manifests.size).to eq(2)
    end
  end

  describe "mxg validate load" do
    it "passes a valid manifest and fails on errors" do
      write_load_fixtures
      output, error = run_cli("validate", "load",
                              File.join(@dir, "load/good.yml"))
      expect(error).to be_nil
      expect(output).to include("Validation passed for all EXPRESS schemas.")

      output, error = run_cli("validate", "load",
                              File.join(@dir, "load/bad.yml"),
                              "--format", "json")
      expect(error).to be_a(NextGraph::Validation::Error)
      expect(error.code).to eq("mxg:expressir/load-failed")
      report = JSON.parse(output)
      expect(report["issues"].size).to eq(2)
      expect(report["checked"]).to eq(3)

      output, error = run_cli("validate", "load",
                              File.join(@dir, "load/bad.yml"),
                              "--format", "sarif")
      expect(error).to be_a(NextGraph::Validation::Error)
      sarif = JSON.parse(output)
      expect(sarif["runs"].first["results"].map { |r| r["ruleId"] }.sort)
        .to eq(%w[mxg:expressir/load-failed mxg:expressir/missing-version])
    end
  end

  def write_coverage_fixtures
    write(@dir, "schemas/doc.exp", <<~EXP)
      SCHEMA documented_schema '1.0';
        (*"documented_schema.doc_entity"
        A documented entity.
        *)
        ENTITY doc_entity;
          attr : INTEGER;
        END_ENTITY;
      END_SCHEMA;
    EXP
    write(@dir, "schemas/undoc.exp", <<~EXP)
      SCHEMA undoc_schema '1.0';
        ENTITY undoc_entity;
          b : INTEGER;
        END_ENTITY;
      END_SCHEMA;
    EXP
    write(@dir, "coverage.yml", <<~YAML)
      schemas:
        documented_schema:
          path: schemas/doc.exp
        undoc_schema:
          path: schemas/undoc.exp
    YAML
    File.join(@dir, "coverage.yml")
  end

  describe NextGraph::Validation::CoverageAnalysis do
    it "builds the typed expressir coverage report shape" do
      manifest = write_coverage_fixtures
      report = described_class.new(manifest: manifest, exclude: []).call

      expect(report.overall.total_entities).to eq(4)
      expect(report.overall.documented_entities).to eq(1)
      expect(report.overall.undocumented_entities).to eq(3)
      expect(report.overall.coverage_percentage).to eq(25.0)
      expect(report.files.size).to eq(2)
      expect(report.directories.size).to eq(1)
      expect(report.ignored_files).to be_nil

      json = JSON.parse(report.render_json)
      expect(json["overall"].keys).to match_array(
        %w[total_entities documented_entities undocumented_entities coverage_percentage],
      )
      expect(json["files"].first.keys).to include(
        "file", "file_basename", "directory", "total", "documented",
        "undocumented", "coverage", "ignored",
      )
      expect(json["files"].flat_map { |f| f["undocumented"].map { |u| u["type"] } })
        .to include("ENTITY", "ATTRIBUTE")
    end

    it "applies the workflow exclusion list and validates exclusion syntax" do
      write(@dir, "schemas/select.exp", <<~EXP)
        SCHEMA select_schema '1.0';
          TYPE sel_type = SELECT (sel_entity);
            END_TYPE;
          ENTITY sel_entity;
            s : INTEGER;
          END_ENTITY;
        END_SCHEMA;
      EXP
      manifest = write(@dir, "select.yml", <<~YAML)
        schemas:
          select_schema:
            path: schemas/select.exp
      YAML

      unfiltered = described_class.new(manifest: manifest, exclude: []).call
      filtered = described_class.new(
        manifest: manifest, exclude: NextGraph::Validation::COVERAGE_EXCLUDES,
      ).call

      expect(unfiltered.overall.total_entities).to eq(3)
      expect(filtered.overall.total_entities).to eq(2)

      expect { described_class.new(manifest: manifest, exclude: ["BOGUS"]).call }
        .to raise_error(NextGraph::Validation::Error, /Invalid entity type: BOGUS/)
      expect do
        described_class.new(manifest: manifest, exclude: ["TYPE:BOGUS"]).call
      end.to raise_error(NextGraph::Validation::Error, /Invalid TYPE subtype: BOGUS/)
    end

    it "consumes the ignore list unchanged and reports ignored files" do
      manifest = write_coverage_fixtures
      write(@dir, "schemas/ignored/ignored_schema.exp", <<~EXP)
        SCHEMA ignored_schema '1.0';
          ENTITY ignored_entity;
            c : INTEGER;
          END_ENTITY;
        END_SCHEMA;
      EXP
      write(@dir, "ignored.yml", <<~YAML)
        schemas:
          documented_schema:
            path: schemas/doc.exp
          undoc_schema:
            path: schemas/undoc.exp
          ignored_schema:
            path: schemas/ignored/ignored_schema.exp
      YAML
      ignore_list = write(@dir, "coverage-ignore-schemas.yml", <<~YAML)
        - schemas/ignored/*.exp # Excluded for the fixture
      YAML

      report = described_class.new(
        manifest: File.join(@dir, "ignored.yml"),
        exclude: [], ignore_files: ignore_list,
      ).call

      expect(report.overall.total_entities).to eq(4)
      expect(report.overall.ignored_files_count).to eq(1)
      expect(report.overall.ignored_entities_count).to eq(2)
      expect(report.ignored_files.size).to eq(1)
      ignored = report.ignored_files.first
      expect(ignored.matched_pattern).to eq("schemas/ignored/*.exp")
      expect(ignored.file_basename).to eq("ignored_schema.exp")

      json = JSON.parse(report.render_json)
      expect(json["overall"]["ignored_files_count"]).to eq(1)
      expect(json["ignored_files"].first["matched_pattern"]).to eq("schemas/ignored/*.exp")
      expect(json["files"].map { |f| f["ignored"] }).to eq([false, false, true])
    end
  end

  describe NextGraph::Validation::CoverageGate do
    it "passes when the coverage meets the threshold and emits no comment" do
      manifest = write_coverage_fixtures
      outcome = described_class.new(manifest: manifest, exclude: [],
                                    threshold: 25).call

      expect(outcome.passed?).to be(true)
      expect(outcome.meets_threshold?).to be(true)
      expect(outcome.comment.coverage_meets_threshold?).to be(true)
      expect(outcome.comment.generate_comment).to be_nil
      expect(outcome.diagnostics.none?(&:error?)).to be(true)
      expect(outcome.summary).to include("25.00%")
      expect(outcome.summary).to include("threshold 25% — met")
    end

    it "fails below the threshold and renders the PR comment" do
      manifest = write_coverage_fixtures
      outcome = described_class.new(manifest: manifest, exclude: []).call

      expect(outcome.passed?).to be(false)
      expect(outcome.meets_threshold?).to be(false)
      expect(outcome.diagnostics.map(&:code))
        .to include("mxg:coverage/below-threshold")
      error_diagnostic = outcome.diagnostics.find(&:error?)
      expect(error_diagnostic.code).to eq("mxg:coverage/below-threshold")
      expect(error_diagnostic.params["coverage_percentage"]).to eq(25.0)
      expect(error_diagnostic.params["threshold"]).to eq(100)
      expect(outcome.failure_message)
        .to eq("Documentation coverage 25.00% is below the required threshold 100%")

      comment = outcome.comment.generate_comment
      expect(comment).to include("## Express schema documentation coverage report")
      expect(comment).to include("### Overview")
      expect(comment).to include("**Overall coverage: 25.00%** (1 documented / 4 total EXPRESS elements)")
      expect(comment).to include("❌ **Coverage is not 100%** - 3 EXPRESS elements need documentation")
      expect(comment).to include("### Files with missing documentation")
      expect(comment).to include("#### ")
      expect(comment).to include("**1 undocumented EXPRESS elements:**")
      expect(comment).to include("- **ATTRIBUTE** `attr`")
      expect(comment).to include("**2 undocumented EXPRESS elements:**")
      expect(comment).to include("- **ENTITY** `undoc_entity`")
      expect(comment).to include("- **ATTRIBUTE** `b`")
      expect(comment).to include("*This report shows files with missing documentation.")
    end

    it "honours comment style, max files and ignored files sections" do
      manifest = write_coverage_fixtures
      write(@dir, "schemas/ignored/ignored_schema.exp", <<~EXP)
        SCHEMA ignored_schema '1.0';
          ENTITY ignored_entity;
            c : INTEGER;
          END_ENTITY;
        END_SCHEMA;
      EXP
      write(@dir, "ignored.yml", <<~YAML)
        schemas:
          documented_schema:
            path: schemas/doc.exp
          undoc_schema:
            path: schemas/undoc.exp
          ignored_schema:
            path: schemas/ignored/ignored_schema.exp
      YAML
      ignore_list = write(@dir, "ignore.yml", <<~YAML)
        - schemas/ignored/*.exp
      YAML
      ignored_manifest = File.join(@dir, "ignored.yml")

      minimal = described_class.new(
        manifest: ignored_manifest, exclude: [], ignore_files: ignore_list,
        comment_style: "minimal", max_files: 1,
      ).call
      minimal_comment = minimal.comment.generate_comment
      expect(minimal_comment).to include("### Overview")
      expect(minimal_comment).not_to include("### Files with missing documentation")

      detailed = described_class.new(
        manifest: ignored_manifest, exclude: [], ignore_files: ignore_list,
        comment_style: "detailed", max_files: 1,
      ).call
      detailed_comment = detailed.comment.generate_comment
      expect(detailed_comment)
        .to include("*... and 1 more files with undocumented EXPRESS elements.*")
      expect(detailed_comment).to include("### Ignored files coverage (informational only)")
      expect(detailed_comment).to include("- *ignored*")
      expect(detailed_comment).to include("- **ENTITY** `ignored_entity`")
    end

    it "reports low coverage without failing when fail_on_low_coverage is false" do
      manifest = write_coverage_fixtures
      outcome = described_class.new(
        manifest: manifest, exclude: [], fail_on_low_coverage: false,
      ).call

      expect(outcome.passed?).to be(true)
      expect(outcome.failure_message).to be_nil
      expect(outcome.diagnostics.map(&:code))
        .to include("mxg:coverage/below-threshold")
      threshold = outcome.diagnostics.find do |d|
        d.code == "mxg:coverage/below-threshold"
      end
      expect(threshold.severity).to eq("warning")
      expect(outcome.comment.generate_comment).to include("## Express schema documentation coverage report")
    end
  end

  describe "mxg validate coverage" do
    it "writes the coverage report and comment and exits 1 below the threshold" do
      manifest = write_coverage_fixtures
      report_path = File.join(@dir, "coverage_report.json")
      comment_path = File.join(@dir, "comment.md")

      output, error = run_cli(
        "validate", "coverage", manifest,
        "--exclude", "", "--out", report_path, "--comment", comment_path,
      )
      expect(error).to be_a(NextGraph::Validation::Error)
      expect(error.code).to eq("mxg:coverage/below-threshold")
      expect(output).to include("## Express schema documentation coverage report")
      expect(File.file?(report_path)).to be(true)
      expect(File.file?(comment_path)).to be(true)
      report = JSON.parse(File.read(report_path))
      expect(report["overall"]["coverage_percentage"]).to eq(25.0)
      expect(File.read(comment_path)).to include("### Files with missing documentation")

      output, error = run_cli(
        "validate", "coverage", manifest,
        "--exclude", "", "--threshold", "25", "--out", report_path,
      )
      expect(error).to be_nil
      expect(output).to include("threshold 25% — met")
    end

    it "excludes SELECT types by default and emits JSON and SARIF channels" do
      write(@dir, "schemas/select.exp", <<~EXP)
        SCHEMA select_schema '1.0';
          TYPE sel_type = SELECT (sel_entity);
            END_TYPE;
          ENTITY sel_entity;
            s : INTEGER;
          END_ENTITY;
        END_SCHEMA;
      EXP
      manifest = write(@dir, "select.yml", <<~YAML)
        schemas:
          select_schema:
            path: schemas/select.exp
      YAML
      report_path = File.join(@dir, "select_coverage.json")

      output, error = run_cli(
        "validate", "coverage", manifest,
        "--threshold", "0", "--out", report_path, "--format", "json",
      )
      expect(error).to be_nil
      report = JSON.parse(output)
      expect(report["overall"]["total_entities"]).to eq(2)
      expect(JSON.parse(File.read(report_path))["overall"]["total_entities"]).to eq(2)

      output, error = run_cli(
        "validate", "coverage", manifest, "--out", report_path,
        "--format", "sarif",
      )
      expect(error).to be_a(NextGraph::Validation::Error)
      sarif = JSON.parse(output)
      expect(sarif["runs"].first["results"].map { |r| r["ruleId"] })
        .to include("mxg:coverage/below-threshold")
    end
  end
end
