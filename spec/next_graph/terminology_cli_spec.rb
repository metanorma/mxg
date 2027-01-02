# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "json"
require "open3"
require "stringio"
require "tmpdir"
require "yaml"

RSpec.describe "mxg terminology CLI" do
  let(:fixtures) { File.expand_path("fixtures/terminology", __dir__) }

  around do |example|
    Dir.mktmpdir("mxg-terminology-cli") do |dir|
      @dir = dir
      FileUtils.cp_r(File.join(fixtures, "ap_publication"),
                     File.join(dir, "ap"))
      FileUtils.cp_r(File.join(fixtures, "owl"),
                     File.join(dir, "owl"))
      example.run
    end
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

  def ap_manifest
    File.join(@dir, "ap/schemas.yaml")
  end

  def extract_ap
    output, error = run_cli(
      "extract-terms", "-u", "urn:iso:std:iso:10303:-2:ed-2:en",
      ap_manifest, File.join(@dir, "concepts"),
    )
    expect(error).to be_nil
    output
  end

  def register_ap
    _output, error = run_cli(
      "generate-register", ap_manifest, File.join(@dir, "register"),
      "-u", "urn:iso:std:iso:10303:-2:ed-2:en:tech:*",
      "--id", "iso10303-2-express",
      "--ref", "ISO 10303-2 EXPRESS Concepts",
    )
    expect(error).to be_nil
  end

  describe "generate-schemas" do
    it "generates a schema manifest with path exclusions" do
      output = File.join(@dir, "schemas-smrl-part-2.yml")
      stdout, error = run_cli(
        "generate-schemas", "--exclude-paths", "*_lf.exp",
        File.join(fixtures, "site/site.yml"), output,
      )

      expect(error).to be_nil
      expect(stdout).to include("generate-schemas: #{File.expand_path(output)}")
      data = YAML.safe_load_file(output)
      expect(data["schemas"].keys.sort).to eq(%w[legacy_schema widget_schema])
    end
  end

  describe "extract-terms" do
    it "extracts concepts with the urn option" do
      stdout = extract_ap

      expect(stdout).to include("Extracted 7 concepts")
      expect(File).to exist(File.join(@dir, "concepts",
                                     "gizmo_arm.gizmo.yaml"))
    end

    it "supports edition and linked language codes" do
      output = File.join(@dir, "multilingual")
      _stdout, error = run_cli(
        "extract-terms", "-u", "urn:iso:std:iso:10303:-2:ed-2:en",
        "--edition", "3", ap_manifest, output,
        "--language-codes", "fra", "deu",
      )

      expect(error).to be_nil
      document = Glossarist::V3::ConceptDocument.from_yamls(
        File.read(File.join(output, "gizmo_arm.gizmo.yaml")),
      )
      expect(document.concept.data.localized_concepts.keys)
        .to contain_exactly("eng", "fra", "deu")
      source = document.localizations.first.data.sources.first
      expect(source.origin.ref.version).to eq("3")
    end
  end

  describe "generate-register" do
    it "writes register.yaml with dataset metadata" do
      stdout, error = run_cli(
        "generate-register", ap_manifest, File.join(@dir, "register"),
        "-u", "urn:iso:std:iso:10303:-2:ed-2:en:tech:*",
        "--id", "iso10303-2-express", "--ref", "ISO 10303-2 EXPRESS Concepts",
        "--edition", "2", "--year", "2025",
      )

      expect(error).to be_nil
      expect(stdout).to include("register.yaml")
      register = Glossarist::DatasetRegister.from_file(
        File.join(@dir, "register/register.yaml"),
      )
      expect(register.id).to eq("iso10303-2-express")
      expect(register.sections.map(&:id))
        .to eq(%w[resources application_protocols modules])
      expect(register.tags).to include("edition:2")
    end
  end

  describe "ingest-translations" do
    it "overlays translations in place and to an output directory" do
      translations = File.join(fixtures, "golden/translation/translations.yaml")
      # The translations fixture targets the multilingual dataset; extract
      # the owl fixture with fra/deu for it.
      owl_base = File.join(@dir, "owl-translated")
      _o, error = run_cli(
        "extract-terms", "-u", "urn:example:t5",
        File.join(@dir, "owl/schemas.yaml"), owl_base,
        "--language-codes", "fra", "deu",
      )
      expect(error).to be_nil

      stdout, error = run_cli(
        "ingest-translations", owl_base, translations,
      )
      expect(error).to be_nil
      expect(stdout).to include("Applied 3 translation(s)")
      doc = Glossarist::V3::ConceptDocument.from_yamls(
        File.read(File.join(owl_base, "example_schema.part.yaml")),
      )
      fra = doc.localizations.find { |l10n| l10n.data.language_code == "fra" }
      expect(fra.data.terms.first.designation).to eq("pièce")

      output_dir = File.join(@dir, "translated-out")
      _stdout, error = run_cli(
        "ingest-translations", "-o", output_dir, owl_base, translations,
      )
      expect(error).to be_nil
      expect(Dir[File.join(output_dir, "*.yaml")].size).to eq(3)
    end
  end

  describe "resolve" do
    it "resolves --all URN artifacts and prints the count" do
      extract_ap
      register_ap
      out = File.join(@dir, "artifacts")
      stdout, error = run_cli(
        "resolve", "--all", "--manifest", ap_manifest,
        "--concepts", File.join(@dir, "concepts"),
        "--register", File.join(@dir, "register/register.yaml"),
        "-o", out,
      )

      expect(error).to be_nil
      expect(stdout).to include("Wrote 26 URN artifacts")
      expect(File).to exist(File.join(
        out, "urn/iso/std/iso/10303/-2/ed-2/en/term/gizmo_arm.gizmo.json",
      ))
    end

    it "resolves one URN and accepts an explicit urn base" do
      extract_ap
      register_ap
      out = File.join(@dir, "one")
      urn = "urn:iso:std:iso:10303:-2:ed-2:en:tech:gizmo_arm.gizmo"
      stdout, error = run_cli(
        "resolve", urn, "--manifest", ap_manifest,
        "--concepts", File.join(@dir, "concepts"),
        "--register", File.join(@dir, "register/register.yaml"),
        "-o", out,
      )

      expect(error).to be_nil
      expect(stdout).to include("Resolved #{urn}")
      expect(File).to exist(File.join(
        out, "urn/iso/std/iso/10303/-2/ed-2/en/tech/gizmo_arm.gizmo.json",
      ))
    end

    it "requires a URN or --all in terminology mode" do
      _stdout, error = run_cli(
        "resolve", "--manifest", ap_manifest, "-o", File.join(@dir, "out"),
      )
      expect(error).to be_a(ArgumentError)
      expect(error.message).to include("provide a URN or use --all")
    end

    it "requires --manifest in terminology mode" do
      _stdout, error = run_cli("resolve", "--all", "-o", File.join(@dir, "out"))
      expect(error).to be_a(ArgumentError)
      expect(error.message).to include("--manifest is required")
    end
  end

  describe "package-gcr" do
    it "writes both .gcr archives for a pinned timestamp" do
      out = File.join(@dir, "gcr")
      stdout, error = run_cli(
        "package-gcr", File.join(fixtures, "golden/owl/concepts"),
        "--register", File.join(fixtures, "golden/owl/register/register.yaml"),
        "--shortname", "example-express", "--version", "1.0.0",
        "--title", "Example EXPRESS Concepts",
        "--description", "Concepts extracted from the example corpus",
        "--created-at", "2026-01-01T00:00:00Z", "-o", out,
      )
      expect(error).to be_nil
      expect(stdout).to include("Wrote GCR package")
      expect(Dir[File.join(out, "*.gcr")].map { |p| File.basename(p) }.sort)
        .to eq(%w[example-express-1.0.0.gcr example-express.gcr])
      expect(File.binread(File.join(out, "example-express.gcr")))
        .to eq(File.binread(File.join(fixtures,
                                      "golden/owl/gcr/example-express-1.0.0.gcr")))
    end
  end

  describe "dataset-gate" do
    it "passes untracked dataset paths and fails tracked ones" do
      repo = File.join(@dir, "repo")
      FileUtils.mkdir_p(File.join(repo, "dataset/concepts"))
      File.write(File.join(repo, "dataset/concepts/a.yaml"), "x\n")
      Open3.capture3("git", "-C", repo, "init", "-q")
      stdout, error = run_cli(
        "dataset-gate", "dataset/concepts", "--repo-root", repo,
      )
      expect(error).to be_nil
      expect(stdout).to include("dataset-gate: ok")

      Open3.capture3("git", "-C", repo, "add", "dataset/concepts/a.yaml")
      _stdout, error = run_cli(
        "dataset-gate", "dataset/concepts", "--repo-root", repo,
      )
      expect(error).to be_a(NextGraph::Terminology::Error)
      expect(error.message).to include("derived dataset files are committed")
    end
  end

  describe "term-reference-gate" do
    it "reports the count and fails above the gate" do
      log = File.join(@dir, "compile.log")
      line = "Error: Term reference to `x` missing: \"x\" is not defined in document"
      File.write(log, "#{Array.new(3) { line }.join("\n")}\n")
      stdout, error = run_cli("term-reference-gate", log)
      expect(error).to be_nil
      expect(stdout).to include("term references: 3 unresolved")
      expect(stdout).to include("baseline 1, gate > 100")

      File.write(log, "#{Array.new(101) { line }.join("\n")}\n")
      _stdout, error = run_cli("term-reference-gate", log)
      expect(error).to be_a(NextGraph::Terminology::Error)
      expect(error.message).to include("term-reference flood: 101")
    end
  end
end
