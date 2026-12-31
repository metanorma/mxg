# frozen_string_literal: true

require "spec_helper"
require "tmpdir"

RSpec.describe NextGraph::GraphCorpusBenchmark do
  def generous_budget
    NextGraph::GraphBudget.new(
      schema_version: "1", cold_build_ms: 60_000, incremental_ms: 60_000,
    )
  end

  it "generates a corpus of pages across versions and a valid composed config" do
    Dir.mktmpdir("mxg-corpus-gen") do |dir|
      benchmark = described_class.new(dir: dir, pages: 6, versions: 2)
      input = benchmark.generate

      expect(File.file?(input)).to be(true)
      expect(benchmark.page_entries.size).to eq(6)
      expect(benchmark.page_entries.map { |entry| entry[:version] })
        .to eq([1, 2, 1, 2, 1, 2])
      expect(benchmark.page_entries.first).to include(
        id: "page-0001", file: "pages/v1/page-0001.yaml"
      )
      expect(benchmark.page_entries.last[:file]).to eq("pages/v2/page-0006.yaml")
      expect(File.file?(File.join(dir, "pages", "v2", "page-0006.yaml")))
        .to be(true)

      validator = NextGraph::GraphValidator.new(
        NextGraph::GraphResolver.new([input])
      )
      expect(validator.valid?).to be(true)
      expect(validator.warnings).to eq([])
    end
  end

  it "rebuilds only the edited page incrementally and matches a clean build byte-for-byte" do
    Dir.mktmpdir("mxg-corpus-run") do |dir|
      result = described_class.new(
        dir: dir, pages: 8, versions: 2, budget: generous_budget
      ).run

      expect(result.passed?).to be(true)
      expect(result.identical?).to be(true)
      expect(result.report).to include(
        "pages" => 8, "versions" => 2,
        "edited" => "pages/v1/page-0001.yaml",
      )

      cold = result.report["cold"]
      expect(cold["status"]).to eq("ok")
      expect(cold["sources"]).to eq(8)
      expect(cold["built"]).to eq(8)
      expect(cold["cached"]).to eq(0)
      expect(cold["duration_ms"]).to be_a(Numeric)

      incremental = result.report["incremental"]
      expect(incremental["status"]).to eq("ok")
      expect(incremental["built_on_edit"]).to eq(["model-page-0001"])
      expect(incremental["built"]).to eq(1)
      expect(incremental["cached"]).to eq(7)
      expect(incremental["duration_ms"]).to be_a(Numeric)
      expect(result.built_on_edit).to eq(["model-page-0001"])
      expect(result.cached_on_edit).to eq(7)

      expect(result.cold_evaluation.result.violations).to eq([])
      expect(result.incremental_evaluation.result.violations).to eq([])
    end
  end

  it "uses the #36 default budget policy and reports exceeded limits" do
    budget = described_class.default_budget
    expect(budget.cold_build_ms).to eq(2000)
    expect(budget.incremental_ms).to eq(200)

    Dir.mktmpdir("mxg-corpus-budget") do |dir|
      tight = NextGraph::GraphBudget.new(
        schema_version: "1", cold_build_ms: 0, incremental_ms: 0,
      )
      result = described_class.new(
        dir: dir, pages: 4, versions: 1, budget: tight
      ).run

      expect(result.passed?).to be(false)
      expect(result.identical?).to be(true)
      expect(result.report["cold"]["violations"])
        .to include("mxg:budget/cold-build-exceeded")
      expect(result.report["incremental"]["violations"])
        .to include("mxg:budget/incremental-exceeded")
      expect(result.report["passed"]).to be(false)
    end
  end
end
