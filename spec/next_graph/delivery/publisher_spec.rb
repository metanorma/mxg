# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "open3"
require "tmpdir"

RSpec.describe NextGraph::Delivery::Publisher do
  def git(dir, *args)
    out, err, status = Open3.capture3("git", "-C", dir, *args)
    raise "git #{args.join(' ')} failed: #{err}" unless status.success?

    out
  end

  def write(dir, relative, content)
    path = File.join(dir, relative)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, content)
    path
  end

  around do |example|
    Dir.mktmpdir("mxg-delivery-publish") do |dir|
      @dir = dir
      @site = File.join(dir, "site")
      write(@site, "index.html", "<html><body>site</body></html>")
      write(@site, "build-info.json", "{\"build_result\":\"SUCCESSFUL\"}\n")
      write(@site, "ISO_10303-41_2025/ISO_10303-41_2025_index.html", "<html></html>")

      @origin = File.join(dir, "origin.git")
      git(dir, "init", "--bare", "--quiet", @origin)
      @ci = File.join(dir, "ci")
      git(dir, "clone", "--quiet", @origin, @ci)
      example.run
    end
  end

  def configure_identity(repo)
    git(repo, "config", "user.email", "publisher@example.test")
    git(repo, "config", "user.name", "Publisher Test")
  end

  it "publishes to a new orphan branch and records the site contents" do
    configure_identity(@ci)

    result = described_class.new(
      site_dir: @site, ci_repo: @ci, branch: "site-branch",
      source_repo: "wg12-step", source_commit: "abc123"
    ).publish

    expect(result.changed).to be(true)
    expect(result.pushed).to be(true)
    expect(result.branch).to eq("site-branch")
    expect(git(@ci, "rev-parse", "--abbrev-ref", "HEAD").strip).to eq("site-branch")
    expect(git(@ci, "ls-remote", "--heads", "origin", "site-branch")).to include("site-branch")
    expect(File.file?(File.join(@ci, "index.html"))).to be(true)
    expect(File.file?(File.join(@ci, "build-info.json"))).to be(true)
    expect(File.file?(File.join(@ci, "ISO_10303-41_2025/ISO_10303-41_2025_index.html")))
      .to be(true)
    log = git(@ci, "log", "-1", "--format=%B")
    expect(log).to include("Publish SRL site from site-branch")
    expect(log).not_to include("Co-Authored-By")

    second = described_class.new(
      site_dir: @site, ci_repo: @ci, branch: "site-branch"
    ).publish
    expect(second.changed).to be(false)
    expect(second.pushed).to be(false)
  end

  it "updates an existing branch and replaces stale contents" do
    configure_identity(@ci)
    described_class.new(site_dir: @site, ci_repo: @ci, branch: "site-branch").publish
    File.write(File.join(@ci, "stale.html"), "stale")

    write(@site, "index.html", "<html><body>updated</body></html>")
    result = described_class.new(
      site_dir: @site, ci_repo: @ci, branch: "site-branch"
    ).publish

    expect(result.changed).to be(true)
    expect(File.read(File.join(@ci, "index.html"))).to include("updated")
    expect(File.exist?(File.join(@ci, "stale.html"))).to be(false)
  end

  it "refuses to publish to a protected branch" do
    expect do
      described_class.new(
        site_dir: @site, ci_repo: @ci, branch: "main"
      ).publish
    end.to raise_error(NextGraph::Delivery::Error, /protected branch "main"/)
  end

  it "raises when the ci checkout or site is missing" do
    expect do
      described_class.new(
        site_dir: File.join(@dir, "missing"), ci_repo: @ci, branch: "b"
      ).publish
    end.to raise_error(NextGraph::Delivery::Error, /merged site dir not found/)

    expect do
      described_class.new(
        site_dir: @site, ci_repo: File.join(@dir, "missing"), branch: "b"
      ).publish
    end.to raise_error(NextGraph::Delivery::Error, /wg12-ci checkout not found/)
  end
end
