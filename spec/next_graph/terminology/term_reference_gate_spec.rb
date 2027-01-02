# frozen_string_literal: true

require "spec_helper"
require "tmpdir"

RSpec.describe NextGraph::Terminology::TermReferenceGate do
  around do |example|
    Dir.mktmpdir("mxg-term-gate") do |dir|
      @dir = dir
      example.run
    end
  end

  def log_file(lines)
    path = File.join(@dir, "compile.log")
    File.write(path, "#{Array(lines).join("\n")}\n")
    path
  end

  def unresolved_line(name = "widget")
    "Error: Term reference to `#{name}` missing: " \
      "\"#{name}\" is not defined in document"
  end

  it "passes at zero and at the baseline" do
    expect(described_class.new(log_file([])).check.passed?).to be(true)

    report = described_class.new(log_file([unresolved_line])).check
    expect(report.passed?).to be(true)
    expect(report.count).to eq(1)
    expect(report.baseline).to eq(1)
    expect(report.max).to eq(100)
  end

  it "passes at the gate boundary and fails above it" do
    at_gate = described_class.new(
      log_file(Array.new(100) { unresolved_line }),
    ).check
    expect(at_gate.passed?).to be(true)
    expect(at_gate.count).to eq(100)

    flood = described_class.new(
      log_file(Array.new(101) { unresolved_line }),
    ).check
    expect(flood.passed?).to be(false)
    expect(flood.violations.first)
      .to include("term-reference flood: 101 unresolved references")
    expect(flood.violations.first).to include("STANDOC_27")
  end

  it "counts only lines matching the STANDOC_27 unresolved message" do
    lines = [
      unresolved_line("a"),
      "Error: some other validation error",
      "Term reference to `b` missing: \"b\" is not defined in document",
      "warning: ordinary text",
    ]
    report = described_class.new(log_file(lines)).check
    expect(report.count).to eq(2)
  end

  it "accepts a custom baseline and max" do
    report = described_class.new(
      log_file(Array.new(3) { unresolved_line }),
      baseline: 2, max: 2,
    ).check
    expect(report.passed?).to be(false)
    expect(report.baseline).to eq(2)
    expect(report.max).to eq(2)
  end

  it "raises when the log does not exist" do
    expect { described_class.new(File.join(@dir, "missing.log")).check }
      .to raise_error(NextGraph::Terminology::Error, /compile log not found/)
  end
end
