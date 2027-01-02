# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "json"
require "stringio"
require "tmpdir"

# Fixture-based acceptance for the projection language (#13/#15): a composed
# fixture build declares a projection definition that selects the collection
# graph entries and emits the site (SPA + static) and PDF artifact kinds from
# the same entries. The build validates and evaluates it, records the
# OutputModel/lineage/cache key in the report, and the OutputModel serializes
# to bytes for every emitted artifact kind.
RSpec.describe "projection pilot acceptance (#13/#15)" do
  fixture_dir = File.expand_path("fixtures/projection-pilot", __dir__)

  def copy_fixture(source, dir)
    FileUtils.cp_r(Dir.glob(File.join(source, "*")), dir)
    File.join(dir, "build.yml")
  end

  def quiet
    original = $stdout
    $stdout = StringIO.new
    yield
  ensure
    $stdout = original
  end

  it "evaluates the composed fixture projection into one OutputModel with site and PDF emissions" do
    Dir.mktmpdir("mxg-projection-pilot") do |dir|
      input = copy_fixture(fixture_dir, dir)
      build = NextGraph::Build.new([input], targets: ["collection-graph"])
      quiet { build.run }

      expect(build.all_diagnostics).to eq([])
      expect(build.projection_results.size).to eq(1)
      evaluation = build.projection_results.first
      expect(evaluation.name).to eq("pilot-pages")
      expect(evaluation.declaration.source).to eq("config")
      expect(evaluation).to be_valid
      expect(evaluation.output_model.parameters).to eq("edition" => "1")
      expect(evaluation.output_model.stages).to eq(%w[select compose present emit])

      entries = evaluation.output_model.entries
      expect(entries.map(&:kind)).to eq(%w[document clause])
      expect(entries.map(&:title)).to eq(["IHO S-4 Demo", "Section 100"])
      expect(entries.map(&:address).uniq.size).to eq(2)

      emissions = evaluation.output_model.emissions
      expect(emissions.map(&:kind)).to eq(%w[site-spa site-static pdf])
      entry_ids = entries.map(&:id)
      emissions.each { |emission| expect(emission.entry_ids).to eq(entry_ids) }
      expect(emissions.first.routes.map(&:path))
        .to eq(["document-demo-doc-en.html",
                "document-demo-doc-en/document-demo-doc-en-clause-0d629ef8cd84.html"])
      expect(emissions.last.routes.map(&:path))
        .to eq(["editions/document-demo-doc-en/document-demo-doc-en.pdf"] * 2)

      report = JSON.parse(File.read(File.join(dir, "build", "report.json")))
      summary = report["projections"].first
      expect(summary).to include(
        "name" => "pilot-pages", "source" => "config",
        "graph" => "collection-graph", "entries" => 2,
      )
      expect(summary["emissions"].map { |item| item["kind"] })
        .to eq(%w[site-spa site-static pdf])
      expect(summary["cache_key"]).to eq(evaluation.cache_key)

      sidecar = JSON.parse(
        File.read(File.join(dir, "build", "collection", "projections",
                            "pilot-pages.json"))
      )
      expect(sidecar["output_model"]["emissions"].map { |item| item["kind"] })
        .to eq(%w[site-spa site-static pdf])
      expect(sidecar["lineage"]["cache_key"]).to eq(evaluation.cache_key)
    end
  end

  it "serializes the projection OutputModel to bytes for every emitted artifact kind" do
    Dir.mktmpdir("mxg-projection-pilot-outputs") do |dir|
      input = copy_fixture(fixture_dir, dir)
      build = NextGraph::Build.new([input], targets: ["collection-graph"])
      quiet { build.run }
      model = build.projection_results.first.output_model

      result = NextGraph::OutputModels.emit(
        "ProjectionOutputModel", "projection", model: model
      )
      expect(result).to be_a(NextGraph::OutputModels::EmitResult)
      expect(result).to be_valid
      out = File.join(dir, "projection-outputs")
      result.files.each do |file|
        path = File.join(out, file.path)
        FileUtils.mkdir_p(File.dirname(path))
        File.binwrite(path, file.content)
      end
      expect(File.file?(File.join(out, "output-model.json"))).to be(true)
      expect(File.file?(File.join(out, "routes.jsonl"))).to be(true)
      expect(File.file?(File.join(out, "site-pages", "document-demo-doc-en.html")))
        .to be(true)
      expect(File.file?(File.join(out, "site-pages", "document-demo-doc-en",
                                  "document-demo-doc-en-clause-0d629ef8cd84.html")))
        .to be(true)
      expect(File.read(File.join(out, "site-pages", "document-demo-doc-en.html")))
        .to include("IHO S-4 Demo")

      routes = File.readlines(File.join(out, "routes.jsonl"))
                   .map { |line| JSON.parse(line) }
      expect(routes.map { |route| route["emission"] }.tally)
        .to eq("site-spa" => 2, "site-static" => 2, "pdf" => 2)
      expect(routes.map { |route| route["entry_id"] }.uniq.size).to eq(2)
      expect(routes.find do |route|
        route["emission"] == "pdf" && route["title"] == "Section 100"
      end).to include(
        "destination" => "editions",
        "path" => "editions/document-demo-doc-en/document-demo-doc-en.pdf",
      )
    end
  end

  it "reports an unresolved query field with its position before the build" do
    Dir.mktmpdir("mxg-projection-pilot-invalid") do |dir|
      input = copy_fixture(fixture_dir, dir)
      text = File.read(input).sub("field: kind, operator: in",
                                  "field: bogus, operator: in")
      File.write(input, text)

      diagnostics = NextGraph::GraphValidator.new(
        NextGraph::GraphResolver.new([input])
      ).diagnostics
      error = diagnostics.find { |item| item.code == "mxg:projection/unknown-field" }
      expect(error).not_to be_nil
      expect(error.position).to include("#{input}:")
    end
  end

  it "fails the build when the projection selection matches no nodes" do
    Dir.mktmpdir("mxg-projection-pilot-empty") do |dir|
      input = copy_fixture(fixture_dir, dir)
      text = File.read(input).sub("values: [document, clause]", "values: [annex]")
      File.write(input, text)

      build = NextGraph::Build.new([input], targets: ["collection-graph"])
      error = nil
      begin
        quiet { build.run }
      rescue NextGraph::GraphError => e
        error = e
      end

      expect(error).to be_a(NextGraph::GraphValidationError)
      expect(error.message).to include("projection evaluation reported 1 error(s)")
      expect(build.all_diagnostics.map(&:code))
        .to include("mxg:projection/empty-selection")
    end
  end
end
