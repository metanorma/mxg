# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "json"
require "stringio"
require "tmpdir"

# The projection result cache consumer (#17): a second build with unchanged
# projection inputs hydrates the Evaluation from its cache_key (entry cache
# directory <build>/cache/projections) instead of re-evaluating; a definition
# change misses and writes a new entry; corrupt entries are ignored and
# rebuilt; cache: false reads and writes nothing.
RSpec.describe "projection result cache (#17)" do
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

  def build(input, **options)
    result = NextGraph::Build.new([input], targets: ["collection-graph"], **options)
    quiet { result.run }
    result
  end

  def report_cache(dir)
    report = JSON.parse(File.read(File.join(dir, "build", "report.json")))
    report["cache"]["projections"]
  end

  def projection_summaries(dir)
    report = JSON.parse(File.read(File.join(dir, "build", "report.json")))
    report["projections"]
  end

  def sidecar(dir)
    File.read(File.join(dir, "build", "collection", "projections",
                        "pilot-pages.json"))
  end

  def cache_files(dir)
    Dir.glob(File.join(dir, "build", "cache", "projections", "*.json")).sort
  end

  it "hydrates an unchanged projection evaluation from its cache_key" do
    Dir.mktmpdir("mxg-projection-cache") do |dir|
      input = copy_fixture(fixture_dir, dir)
      cold = build(input)
      expect(cold.all_diagnostics).to eq([])
      cold_evaluation = cold.projection_results.first
      first_summaries = projection_summaries(dir)
      first_sidecar = sidecar(dir)

      expect(report_cache(dir)).to eq(
        "enabled" => true, "hits" => 0, "misses" => 1, "invalid" => 0,
      )
      expect(cache_files(dir)).to eq(
        [File.join(dir, "build", "cache", "projections",
                   "#{cold_evaluation.cache_key}.json")],
      )

      warm = build(input)
      expect(warm.all_diagnostics).to eq([])
      warm_evaluation = warm.projection_results.first
      expect(report_cache(dir)).to eq(
        "enabled" => true, "hits" => 1, "misses" => 0, "invalid" => 0,
      )
      expect(warm.projection_cache.hits).to eq(1)

      expect(warm_evaluation.cache_key).to eq(cold_evaluation.cache_key)
      expect(warm_evaluation.report).to eq(cold_evaluation.report)
      expect(warm_evaluation.summary).to eq(cold_evaluation.summary)
      expect(warm_evaluation.diagnostics).to eq([])
      expect(warm_evaluation).to be_valid
      expect(warm_evaluation.output_model.checksum)
        .to eq(cold_evaluation.output_model.checksum)
      expect(warm_evaluation.output_model.entries.map(&:kind))
        .to eq(%w[document clause])
      expect(warm_evaluation.output_model.emissions.map(&:kind))
        .to eq(%w[site-spa site-static pdf])
      expect(warm_evaluation.output_model.emissions.last.routes.map(&:path))
        .to eq(["editions/document-demo-doc-en/document-demo-doc-en.pdf"] * 2)
      expect(warm_evaluation.output_model.stages)
        .to eq(%w[select compose present emit])
      expect(projection_summaries(dir)).to eq(first_summaries)
      expect(sidecar(dir)).to eq(first_sidecar)
    end
  end

  it "misses and re-evaluates when the definition changes, then caches the new key" do
    Dir.mktmpdir("mxg-projection-cache-change") do |dir|
      input = copy_fixture(fixture_dir, dir)
      cold = build(input)
      stale_key = cold.projection_results.first.cache_key
      stale_sidecar = sidecar(dir)

      content = File.read(input).sub(
        "destination: _site-static\n        profile: web\n        path_template: \"{ancestor_path}/{slug}.html\"",
        "destination: _site-static\n        profile: web\n        path_template: \"static/{slug}.html\"",
      )
      File.write(input, content)

      changed = build(input)
      expect(changed.all_diagnostics).to eq([])
      changed_evaluation = changed.projection_results.first
      expect(changed_evaluation.cache_key).not_to eq(stale_key)
      expect(report_cache(dir)).to eq(
        "enabled" => true, "hits" => 0, "misses" => 1, "invalid" => 0,
      )
      expect(changed_evaluation.output_model.emissions[1].routes.map(&:path))
        .to eq(["static/document-demo-doc-en.html",
                "static/document-demo-doc-en-clause-0d629ef8cd84.html"])
      expect(sidecar(dir)).not_to eq(stale_sidecar)
      expect(cache_files(dir).size).to eq(2)

      again = build(input)
      expect(again.projection_results.first.cache_key)
        .to eq(changed_evaluation.cache_key)
      expect(again.projection_results.first.report)
        .to eq(changed_evaluation.report)
      expect(report_cache(dir)).to eq(
        "enabled" => true, "hits" => 1, "misses" => 0, "invalid" => 0,
      )
    end
  end

  it "does not cache an evaluation that reports diagnostics" do
    Dir.mktmpdir("mxg-projection-cache-diagnostics") do |dir|
      input = copy_fixture(fixture_dir, dir)
      content = File.read(input).sub(
        "values: [document, clause]", "values: [no-such-kind]"
      )
      File.write(input, content)

      expect { build(input) }
        .to raise_error(NextGraph::GraphValidationError, /empty selection|projection/)
      expect(cache_files(dir)).to eq([])
      expect(report_cache(dir)).to eq(
        "enabled" => true, "hits" => 0, "misses" => 1, "invalid" => 0,
      )
    end
  end

  it "ignores and rewrites a corrupt cache entry and never uses the cache when disabled" do
    Dir.mktmpdir("mxg-projection-cache-corrupt") do |dir|
      input = copy_fixture(fixture_dir, dir)
      cold = build(input)
      evaluation = cold.projection_results.first
      path = cache_files(dir).first
      File.write(path, "{not json")

      healed = build(input)
      expect(healed.all_diagnostics).to eq([])
      expect(healed.projection_results.first.report).to eq(evaluation.report)
      expect(report_cache(dir)).to eq(
        "enabled" => true, "hits" => 0, "misses" => 1, "invalid" => 1,
      )
      expect(JSON.parse(File.read(path))["key"]).to eq(evaluation.cache_key)

      uncached = build(input, cache: false)
      expect(uncached.all_diagnostics).to eq([])
      expect(uncached.projection_results.first.cache_key)
        .to eq(evaluation.cache_key)
      expect(report_cache(dir)).to eq(
        "enabled" => false, "hits" => 0, "misses" => 0, "invalid" => 0,
      )
    end
  end
end
