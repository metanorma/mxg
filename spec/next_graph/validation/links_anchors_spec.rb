# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "json"
require "stringio"
require "tmpdir"
require "yaml"

RSpec.describe "EXPRESS documentation links and rendered anchors (#94)" do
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
    Dir.mktmpdir("mxg-links") do |dir|
      @dir = dir
      example.run
    end
  end

  def write_corpus
    write(@dir, "schemas/base.exp", <<~EXP)
      SCHEMA base_schema;
        ENTITY Base_entity;
          name : STRING;
        END_ENTITY;
      END_SCHEMA;
    EXP
    write(@dir, "schemas/helper.exp", <<~EXP)
      SCHEMA helper_schema;
        USE FROM base_schema;
        ENTITY Helper_entity;
          h : Base_entity;
        END_ENTITY;
      END_SCHEMA;
    EXP
    write(@dir, "schemas/sibling.exp", <<~EXP)
      SCHEMA sibling_schema;
        ENTITY Sibling_entity;
          s : INTEGER;
        END_ENTITY;
      END_SCHEMA;
    EXP
    write(@dir, "schemas.yml", <<~YAML)
      schemas:
        base_schema:
          path: schemas/base.exp
        helper_schema:
          path: schemas/helper.exp
        sibling_schema:
          path: schemas/sibling.exp
    YAML
  end

  describe NextGraph::Validation::LinkValidation do
    it "resolves links declared locally or through the citing schema's interfaces" do
      write_corpus
      write(@dir, "documents/part.adoc", <<~ADOC)
        <<express:base_schema.Base_entity>>
        <<express:base_schema>>
        <<express:helper_schema.Helper_entity>>
        <<express:helper_schema.Base_entity>>
        <<express:helper_schema.Base_entity.name>>
        <<express:sibling_schema.Sibling_entity>>
      ADOC

      outcome = described_class.new(
        manifest: File.join(@dir, "schemas.yml"),
        documents: File.join(@dir, "documents"),
      ).call

      expect(outcome.passed?).to be(true)
      expect(outcome.report.issues).to eq([])
      expect(outcome.report.adoc_count).to eq(1)
      expect(outcome.report.exp_count).to eq(3)
      expect(outcome.report.total_links).to eq(6)
      expect(outcome.summary).to include("Checked 6 links.")
      expect(outcome.summary).to include("All links resolved successfully!")
    end

    it "does not resolve citations through a manifest-wide sibling scan" do
      write_corpus
      doc = write(@dir, "documents/part.adoc", <<~ADOC)
        ok <<express:sibling_schema.Sibling_entity>>
        sibling scan <<express:sibling_schema.Base_entity>>
        missing schema <<express:missing_schema.Anything>>
        missing element <<express:base_schema.missing_thing>>
      ADOC

      outcome = described_class.new(
        manifest: File.join(@dir, "schemas.yml"),
        documents: File.join(@dir, "documents"),
      ).call

      expect(outcome.passed?).to be(false)
      issues = outcome.report.issues
      expect(issues.map(&:link)).to match_array(
        %w[sibling_schema.Base_entity missing_schema.Anything base_schema.missing_thing],
      )
      sibling = issues.find { |i| i.link == "sibling_schema.Base_entity" }
      expect(sibling.reason).to eq("Element 'Base_entity' not found in schema 'sibling_schema'")
      expect(sibling.file).to eq(doc)
      expect(sibling.line).to eq(2)
      missing_schema = issues.find { |i| i.link == "missing_schema.Anything" }
      expect(missing_schema.reason).to eq("Schema 'missing_schema' not found")
      missing_element = issues.find { |i| i.link == "base_schema.missing_thing" }
      expect(missing_element.reason)
        .to eq("Element 'missing_thing' not found in schema 'base_schema'")

      expect(outcome.diagnostics.map(&:code).uniq).to eq(["mxg:links/unresolved-link"])
      expect(outcome.diagnostics.first.origin.path).to eq(doc)
      expect(outcome.diagnostics.first.origin.line).to eq(2)
      expect(outcome.failure_message).to eq("3 unresolved EXPRESS link(s)")
    end

    it "reports a dangling deep-path attribute" do
      write_corpus
      write(@dir, "documents/part.adoc",
            "bad path <<express:base_schema.Base_entity.nope>>\n")

      outcome = described_class.new(
        manifest: File.join(@dir, "schemas.yml"),
        documents: File.join(@dir, "documents"),
      ).call

      issue = outcome.report.issues.first
      expect(issue.link).to eq("base_schema.Base_entity.nope")
      expect(issue.reason).to eq("Attribute 'nope' not found in entity 'base_schema.Base_entity'")
    end

    it "scans <<express:...>> links in schema EXPRESS remarks" do
      write_corpus
      remark_schema = write(@dir, "schemas/remark.exp", <<~EXP)
        SCHEMA remark_schema;
          (*"remark_schema" see <<express:remark_schema.Missing_entity>> *)
          ENTITY Existing_entity;
            e : INTEGER;
          END_ENTITY;
        END_SCHEMA;
      EXP
      write(@dir, "remark.yml", <<~YAML)
        schemas:
          remark_schema:
            path: schemas/remark.exp
      YAML
      write(@dir, "documents/empty.adoc", "no links here\n")

      outcome = described_class.new(
        manifest: File.join(@dir, "remark.yml"),
        documents: File.join(@dir, "documents"),
      ).call

      expect(outcome.passed?).to be(false)
      expect(outcome.report.exp_count).to eq(1)
      issue = outcome.report.issues.first
      expect(issue.file).to eq(remark_schema)
      expect(issue.link).to eq("remark_schema.Missing_entity")
      expect(issue.reason)
        .to eq("Element 'Missing_entity' not found in schema 'remark_schema'")
    end

    it "renders the report model as JSON and YAML" do
      write_corpus
      write(@dir, "documents/part.adoc", "<<express:base_schema.missing_thing>>\n")
      outcome = described_class.new(
        manifest: File.join(@dir, "schemas.yml"),
        documents: File.join(@dir, "documents"),
      ).call

      report = JSON.parse(outcome.report.render_json)
      expect(report.keys).to match_array(
        %w[adoc_count exp_count total_links issues],
      )
      expect(report["issues"].first.keys)
        .to match_array(%w[file line link reason])
      yaml = YAML.safe_load(outcome.report.to_yaml)
      expect(yaml["issues"].first["link"]).to eq("base_schema.missing_thing")
    end
  end

  describe "mxg validate links" do
    it "passes a clean documents tree and emits SARIF on failures" do
      write_corpus
      write(@dir, "documents/part.adoc", "<<express:base_schema.Base_entity>>\n")

      output, error = run_cli("validate", "links",
                              File.join(@dir, "schemas.yml"),
                              File.join(@dir, "documents"))
      expect(error).to be_nil
      expect(output).to include("All links resolved successfully!")

      write(@dir, "documents/part.adoc", "<<express:base_schema.missing_thing>>\n")
      output, error = run_cli("validate", "links",
                              File.join(@dir, "schemas.yml"),
                              File.join(@dir, "documents"),
                              "--format", "sarif")
      expect(error).to be_a(NextGraph::Validation::Error)
      expect(error.code).to eq("mxg:links/failed")
      sarif = JSON.parse(output)
      expect(sarif["runs"].first["results"].first["ruleId"])
        .to eq("mxg:links/unresolved-link")
      expect(sarif["runs"].first["results"].first["locations"].first["physicalLocation"]["region"]["startLine"])
        .to eq(1)
    end

    it "prints the link report JSON on --format json" do
      write_corpus
      write(@dir, "documents/part.adoc", "<<express:base_schema.missing_thing>>\n")
      output, error = run_cli("validate", "links",
                              File.join(@dir, "schemas.yml"),
                              File.join(@dir, "documents"),
                              "--format", "json")

      expect(error).to be_a(NextGraph::Validation::Error)
      report = JSON.parse(output)
      expect(report["total_links"]).to eq(1)
      expect(report["issues"].first["link"]).to eq("base_schema.missing_thing")
    end
  end

  describe NextGraph::Validation::AnchorValidation do
    it "flags dead xrefs, dead in-page fragments and missing HTML" do
      adoc = write(@dir, "schema_docs/alpha/doc_alpha.adoc", <<~ADOC)
        <<alpha.Doc,Doc>>
        <<alpha.missing,Missing>>
        <<other/doc_other.html#anchor,Cross>>
      ADOC
      html = write(@dir, "schema_docs/alpha/doc_alpha.html", <<~HTML)
        <html><body>
          <span id="alpha.Doc">Doc</span>
          <a href="#alpha.Doc">ok</a>
          <a href="#nowhere">dead</a>
        </body></html>
      HTML
      missing = write(@dir, "schema_docs/beta/doc_beta.adoc",
                      "<<beta.Doc,Doc>>\n")

      outcome = described_class.new(
        schema_docs: File.join(@dir, "schema_docs"),
      ).call

      expect(outcome.passed?).to be(false)
      expect(outcome.report.documents).to eq(2)
      issues = outcome.report.issues
      expect(issues.size).to eq(3)

      xref = issues.find { |i| i.link == "alpha.missing" }
      expect(xref.file).to eq(adoc)
      expect(xref.reason).to eq("cross-reference has no anchor in the rendered document")

      fragment = issues.find { |i| i.link == "#nowhere" }
      expect(fragment.file).to eq(html)
      expect(fragment.reason).to eq("in-page link points at no anchor in the document")

      absent = issues.find { |i| i.file == missing }
      expect(absent.link).to eq(missing.sub(/\.adoc\z/, ".html"))
      expect(absent.reason).to eq("no rendered HTML next to the adoc source")

      expect(outcome.diagnostics.map(&:code).uniq).to eq(["mxg:anchors/dead-link"])
      expect(outcome.failure_message).to eq("Anchor validation failed: 3 dead link(s)")
    end

    it "passes when every xref and in-page href resolves" do
      write(@dir, "schema_docs/alpha/doc_alpha.adoc", "<<alpha.Doc,Doc>>\n")
      write(@dir, "schema_docs/alpha/doc_alpha.html", <<~HTML)
        <html><body><span id="alpha.Doc">Doc</span>
        <a href="#alpha.Doc">ok</a></body></html>
      HTML

      outcome = described_class.new(
        schema_docs: File.join(@dir, "schema_docs"),
      ).call

      expect(outcome.passed?).to be(true)
      expect(outcome.report.issues).to eq([])
      expect(outcome.summary).to eq("All anchors resolve: no dead links.")
    end
  end

  describe "mxg validate anchors" do
    it "passes a clean tree and exits 1 on dead links" do
      write(@dir, "schema_docs/alpha/doc_alpha.adoc", "<<alpha.Doc,Doc>>\n")
      write(@dir, "schema_docs/alpha/doc_alpha.html", <<~HTML)
        <html><body><span id="alpha.Doc">Doc</span>
        <a href="#gone">dead</a></body></html>
      HTML

      output, error = run_cli("validate", "anchors",
                              File.join(@dir, "schema_docs"))
      expect(error).to be_a(NextGraph::Validation::Error)
      expect(error.code).to eq("mxg:anchors/failed")
      expect(output).to include("#gone")
      expect(output).to include("in-page link points at no anchor")

      output, error = run_cli("validate", "anchors",
                              File.join(@dir, "schema_docs"),
                              "--format", "json")
      expect(error).to be_a(NextGraph::Validation::Error)
      report = JSON.parse(output)
      expect(report["issues"].first["link"]).to eq("#gone")
    end
  end
end
