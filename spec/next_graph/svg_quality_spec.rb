# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "json"
require "stringio"
require "tmpdir"
require "psych"

RSpec.describe NextGraph::SvgQuality::Scanner do
  let(:dir) { Dir.mktmpdir("mxg-svg-quality") }
  let(:valid_svg) { File.join(dir, "valid.svg") }

  before do
    File.write(valid_svg, <<~SVG)
      <svg xmlns="http://www.w3.org/2000/svg" version="1.1" width="10" height="10" viewBox="0 0 10 10">
        <rect x="0" y="0" width="10" height="10"/>
      </svg>
    SVG
  end

  after { FileUtils.remove_entry(dir) }

  it "returns a Report for a single file" do
    report = described_class.new.scan_file(valid_svg)

    expect(report).to be_a(NextGraph::SvgQuality::Report)
    expect(report.file_path).to eq(valid_svg)
    expect(report.error_count).to be_an(Integer)
    expect(report.errors_by_severity.keys)
      .to eq(%w[critical high medium low])
  end

  it "returns an empty BatchReport when no paths are given" do
    batch = described_class.new.scan([])
    expect(batch).to be_a(NextGraph::SvgQuality::BatchReport)
    expect(batch.total_files).to eq(0)
  end

  it "returns a BatchReport whose size matches the input" do
    batch = described_class.new.scan([valid_svg, valid_svg, valid_svg])
    expect(batch.total_files).to eq(3)
    expect(batch.reports.map(&:file_path)).to all(eq(valid_svg))
  end

  it "invokes the progress adapter once per file with index and total" do
    recorder = Class.new do
      attr_reader :calls

      def initialize
        @calls = []
      end

      def call(index, total, report)
        @calls << { index: index, total: total, report: report }
      end
    end.new

    described_class.new(progress: recorder).scan([valid_svg, valid_svg])

    expect(recorder.calls.length).to eq(2)
    expect(recorder.calls.first[:index]).to eq(0)
    expect(recorder.calls.first[:total]).to eq(2)
    expect(recorder.calls.last[:index]).to eq(1)
    expect(recorder.calls.first[:report]).to be_a(NextGraph::SvgQuality::Report)
  end

  it "uses NullProgress by default without error" do
    expect { described_class.new.scan([valid_svg]) }.not_to raise_error
    null = described_class::NullProgress.new
    expect { null.call(0, 1, nil) }.not_to raise_error
  end

  it "reports a broken SVG as an invalid report with errors" do
    broken = File.join(dir, "broken.svg")
    File.write(broken, "<svg xmlns=\"http://www.w3.org/2000/svg\"></svg>")
    report = described_class.new.scan_file(broken)

    expect(report.valid?).to be(false)
    expect(report.error_count).to be > 0
    expect(report.validation_errors).not_to be_empty
  end

  it "resolves a default profile file" do
    expect(File.file?(described_class.default_profile)).to be(true)
  end
end

RSpec.describe NextGraph::SvgQuality::BatchReport do
  let(:dir) { Dir.mktmpdir("mxg-svg-batch") }
  let(:valid_svg) { File.join(dir, "a.svg") }
  let(:broken_svg) { File.join(dir, "b.svg") }
  let(:scanner) { NextGraph::SvgQuality::Scanner.new }

  before do
    File.write(valid_svg, <<~SVG)
      <svg xmlns="http://www.w3.org/2000/svg" version="1.1" width="10" height="10" viewBox="0 0 10 10">
        <rect x="0" y="0" width="10" height="10"/>
      </svg>
    SVG
    File.write(broken_svg, "<svg xmlns=\"http://www.w3.org/2000/svg\"></svg>")
  end

  after { FileUtils.remove_entry(dir) }

  def batch
    described_class.new([scanner.scan_file(valid_svg),
                         scanner.scan_file(broken_svg)])
  end

  it "aggregates totals and ordering" do
    reports = batch

    expect(reports.total_files).to eq(2)
    expect(reports.successful).to eq(1)
    expect(reports.failed).to eq(1)
    expect(reports.total_errors).to eq(reports.reports.sum(&:error_count))
    expect(reports.sort_by_errors.reports.map(&:file_path).first)
      .to eq(broken_svg)
    expect(reports.sort_by_quality.reports.map(&:file_path).first)
      .to eq(valid_svg)
    expect(reports.filter_by_min_errors(1).total_files).to eq(1)
    expect(reports.limit(1).total_files).to eq(1)
    expect(reports.quality_distribution.values.sum).to eq(2)
  end

  it "serializes to JSON and YAML records" do
    reports = batch

    json = JSON.parse(
      NextGraph::SvgQuality::Formatters::JsonFormatter.new(reports).format,
    )
    expect(json.map { |record| record["file_path"] }).to eq([valid_svg, broken_svg])
    expect(json.first["valid"]).to be(true)
    yaml = Psych.safe_load(
      NextGraph::SvgQuality::Formatters::YamlFormatter.new(reports).format,
    )
    expect(yaml.first["error_count"]).to eq(0)
  end

  it "tracks the quality tiers by error count" do
    tiers = NextGraph::SvgQuality::QualityTiers
    expect(tiers.for_error_count(0)[:name]).to eq(:minor)
    expect(tiers.for_error_count(20)[:name]).to eq(:low)
    expect(tiers.for_error_count(50)[:name]).to eq(:medium)
    expect(tiers.for_error_count(100)[:name]).to eq(:high)
    expect(tiers.for_error_count(200)[:name]).to eq(:critical)
  end

  it "scores reports by error count" do
    expect(NextGraph::SvgQuality::Report.score_for(0)).to eq(100)
    expect(NextGraph::SvgQuality::Report.score_for(200)).to eq(0)
    expect(NextGraph::SvgQuality::Report.score_for(100)).to eq(50)
  end
end

RSpec.describe "check_svg_quality CLI" do
  let(:dir) { Dir.mktmpdir("mxg-svg-cli") }

  before do
    File.write(File.join(dir, "a.svg"), <<~SVG)
      <svg xmlns="http://www.w3.org/2000/svg" version="1.1" width="10" height="10" viewBox="0 0 10 10">
        <rect x="0" y="0" width="10" height="10"/>
      </svg>
    SVG
  end

  after { FileUtils.remove_entry(dir) }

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

  it "reports JSON by error count and format" do
    output, error = run_cli("check_svg_quality", dir, "--format", "json")
    expect(error).to be_nil
    records = JSON.parse(output)
    expect(records.size).to eq(1)
    expect(records.first["file_path"]).to end_with("a.svg")
    expect(records.first).to have_key("error_count")
  end

  it "reports a terminal summary" do
    output, error = run_cli("check_svg_quality", dir)
    expect(error).to be_nil
    expect(output).to include("SVG Quality Report")
    expect(output).to include("By format:")
    expect(output).to include("svg")
    expect(output).to include("a.svg")
  end

  it "reports nothing when no SVG files are present" do
    empty = File.join(dir, "empty")
    FileUtils.mkdir_p(empty)
    output, error = run_cli("check_svg_quality", empty)
    expect(error).to be_nil
    expect(output).to include("no SVG files found")
  end
end
