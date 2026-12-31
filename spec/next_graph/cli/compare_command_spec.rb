# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "stringio"
require "tmpdir"
require "lutaml/model"
require "expressir/changes"

RSpec.describe "mxg compare" do
  around do |example|
    Dir.mktmpdir("mxg-compare-cli") do |dir|
      @dir = dir
      @trial = File.join(dir, "schema_v2.exp")
      @reference = File.join(dir, "schema_v1.exp")
      FileUtils.cp(fixture("schema_v2.exp"), @trial)
      FileUtils.cp(fixture("schema_v1.exp"), @reference)
      example.run
    end
  end

  def fixture(name)
    File.expand_path("../fixtures/compare/#{name}", __dir__)
  end

  def corpus_manifest
    File.expand_path("../fixtures/corpus/schemas.yaml", __dir__)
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

  it "compares two schema versions with the native engine and writes .changes.yaml" do
    output, error = run_cli("compare", @trial, @reference,
                            "--version", "2", "--engine", "native")

    expect(error).to be_nil
    path = File.join(@dir, "schema_v2.changes.yaml")
    expect(output).to include("Change YAML file: #{path}")
    expect(File.file?(path)).to be(true)
    change = Expressir::Changes::SchemaChange.from_file(path)
    expect(change.schema).to eq("schema_v2")
    expect(change.versions.first.version).to eq(2)
  end

  it "writes the typed change manifest and prints the markdown changelog" do
    typed = File.join(@dir, "typed.yaml")
    output, error = run_cli(
      "compare", @trial, @reference, "--version", "2", "--engine", "native",
      "--typed-output", typed, "--changelog",
    )

    expect(error).to be_nil
    expect(output).to include("Typed change manifest: #{typed}")
    expect(output).to include("## Schema `schema_v2` — version 2")
    expect(output).to include("**additive** — TYPE `status` added")
    expect(output).to include("**breaking** — TYPE `text` modified")

    manifest = NextGraph::SchemaChangeManifest.from_yaml(File.read(typed))
    expect(manifest.schema).to eq("schema_v2")
    expect(manifest.version).to eq(2)
    expect(manifest.entries.map(&:classification))
      .to contain_exactly("additive", "breaking", "breaking")
  end

  it "writes to the --output path" do
    output_path = File.join(@dir, "custom.changes.yaml")
    _output, error = run_cli("compare", @trial, @reference,
                             "--version", "2", "--engine", "native",
                             "--output", output_path)

    expect(error).to be_nil
    expect(File.file?(output_path)).to be(true)
  end

  it "prints the no-change message and writes no file for identical schemas" do
    same = File.join(@dir, "schema_same.exp")
    FileUtils.cp(@reference, same)
    output, error = run_cli("compare", same, @reference,
                            "--version", "2", "--engine", "native")

    expect(error).to be_nil
    expect(output).to include("No changes detected between schemas")
    expect(File.exist?(File.join(@dir, "schema_same.changes.yaml"))).to be(false)
  end

  it "reports affected schemas and AP publications for a resource schema change" do
    trial = File.join(@dir, "widget_schema.exp")
    reference = File.join(@dir, "widget_schema_old.exp")
    FileUtils.cp(fixture("schema_v2.exp"), trial)
    FileUtils.cp(fixture("schema_v1.exp"), reference)

    output, error = run_cli("compare", trial, reference,
                            "--version", "2", "--engine", "native",
                            "--impact", "--manifest", corpus_manifest)

    expect(error).to be_nil
    expect(output).to include("schema: widget_schema")
    expect(output).to include("- ap_gizmo_arm")
    expect(output).to include("- ap_gizmo_mim")
    report = NextGraph::SchemaChangeImpactReport.from_yaml(
      output[/schema: widget_schema.*\z/m],
    )
    expect(report.affected_schemas).to eq(%w[ap_gizmo_arm ap_gizmo_mim])
    expect(report.affected_publications).to eq(%w[ap_gizmo_arm ap_gizmo_mim])
  end
end
