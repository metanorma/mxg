# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "open3"
require "tmpdir"

RSpec.describe NextGraph::Terminology::DatasetGate do
  around do |example|
    Dir.mktmpdir("mxg-dataset-gate") do |dir|
      @repo = File.join(dir, "repo")
      FileUtils.mkdir_p(@repo)
      git("init", "-q")
      example.run
    end
  end

  def git(*args)
    stdout, stderr, status = Open3.capture3("git", "-C", @repo, *args)
    raise "git #{args.join(' ')} failed: #{stderr}" unless status.success?

    stdout
  end

  def write(relative, content = "x\n")
    path = File.join(@repo, relative)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, content)
    path
  end

  it "passes when the dataset files are untracked" do
    write("dataset/concepts/widget.yaml")
    write("dataset/register.yaml")
    report = described_class.new(
      paths: %w[dataset/concepts dataset/register.yaml], repo_root: @repo,
    ).check

    expect(report.passed?).to be(true)
    expect(report.tracked).to eq([])
    expect(report.violations).to eq([])
  end

  it "passes when tracked files lie outside the dataset paths" do
    file = write("schema/widget.exp")
    git("add", "schema/widget.exp")
    write("dataset/concepts/widget.yaml")
    report = described_class.new(
      paths: ["dataset"], repo_root: @repo,
    ).check

    expect(report.passed?).to be(true)
    expect(file).to be_a(String)
  end

  it "fails listing every tracked file under a dataset directory" do
    write("dataset/concepts/a.yaml")
    write("dataset/concepts/b.yaml")
    git("add", "dataset/concepts/a.yaml", "dataset/concepts/b.yaml")
    report = described_class.new(
      paths: ["dataset/concepts"], repo_root: @repo,
    ).check

    expect(report.passed?).to be(false)
    expect(report.tracked)
      .to eq(["dataset/concepts/a.yaml", "dataset/concepts/b.yaml"])
    expect(report.violations.join)
      .to include("derived dataset files are committed")
  end

  it "checks file paths as well as directories" do
    write("dataset/register.yaml")
    git("add", "dataset/register.yaml")
    write("dataset/concepts/a.yaml")
    report = described_class.new(
      paths: %w[dataset/concepts dataset/register.yaml], repo_root: @repo,
    ).check

    expect(report.passed?).to be(false)
    expect(report.tracked).to eq(["dataset/register.yaml"])
  end

  it "fails when a path lies outside the repository" do
    report = described_class.new(
      paths: [File.join(File.dirname(@repo), "outside")], repo_root: @repo,
    ).check

    expect(report.passed?).to be(false)
    expect(report.violations.join).to include("outside the repository")
  end

  it "raises when no path is given" do
    expect do
      described_class.new(paths: [], repo_root: @repo).check
    end.to raise_error(NextGraph::Terminology::Error, /no dataset path/)
  end

  it "raises outside a git repository" do
    Dir.mktmpdir("mxg-not-git") do |dir|
      File.write(File.join(dir, "dataset.yaml"), "x")
      expect do
        described_class.new(paths: ["dataset.yaml"], repo_root: dir).check
      end.to raise_error(NextGraph::Terminology::Error, /git ls-files failed/)
    end
  end
end
