# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "open3"
require "tmpdir"

RSpec.describe NextGraph::CleanPinAudit do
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

  def lockfile
    <<~LOCK
      GIT
        remote: https://github.com/metanorma/metanorma.git
        revision: 88cf83c0c83bc414987b50ccae7f93af9e2d019a
        branch: feat/mxg-stack
        specs:
          metanorma (3.6.17)

      GIT
        remote: https://github.com/metanorma/metanorma-iso.git
        revision: b23733f8848c3dfc63316066cd410cc13b8a6e3f
        branch: feat/mxg-stack
        specs:
          metanorma-iso (3.5.76)

      PLATFORMS
        ruby

      DEPENDENCIES
        metanorma!
        metanorma-iso!
    LOCK
  end

  def clean_repo(dir)
    write(dir, "Gemfile.lock", lockfile)
    write(dir, "Gemfile", "source \"https://rubygems.org\"\n")
    git(dir, "init", "-q")
    git(dir, "config", "user.name", "Spec")
    git(dir, "config", "user.email", "spec@example.test")
    git(dir, "add", "Gemfile", "Gemfile.lock")
    git(dir, "commit", "-q", "-m", "pins")
  end

  it "accepts a committed lockfile with no local overrides" do
    Dir.mktmpdir("mxg-pins") do |dir|
      clean_repo(dir)
      result = described_class.new(root: dir, env: {}).run

      expect(result).to be_ok
      expect(result.pins.map { |pin| pin["repository"] })
        .to eq(["metanorma/metanorma", "metanorma/metanorma-iso"])
      expect(result.pins.map { |pin| pin["revision"] })
        .to eq(["88cf83c0c83bc414987b50ccae7f93af9e2d019a",
                "b23733f8848c3dfc63316066cd410cc13b8a6e3f"])
      expect(result.pins.map { |pin| pin["branch"] })
        .to eq(["feat/mxg-stack", "feat/mxg-stack"])
    end
  end

  it "flags active BUNDLE_LOCAL environment and .bundle/config overrides" do
    Dir.mktmpdir("mxg-pins") do |dir|
      clean_repo(dir)
      write(dir, ".bundle/config", <<~YAML)
        ---
        BUNDLE_LOCAL__METANORMA: /tmp/local-metanorma
        BUNDLE_PATH: /tmp/vendor
      YAML
      result = described_class.new(
        root: dir,
        env: { "BUNDLE_LOCAL__METANORMA___ISO" => "/tmp/local-iso" },
      ).run

      expect(result).not_to be_ok
      codes = result.violations.map { |item| item["code"] }
      expect(codes).to include(
        "local_bundle_env", "local_bundle_override",
      )
      keys = result.violations.filter_map { |item| item["key"] }
      expect(keys).to include(
        "BUNDLE_LOCAL__METANORMA___ISO", "BUNDLE_LOCAL__METANORMA",
        "BUNDLE_PATH",
      )
    end
  end

  it "flags an uncommitted Gemfile.lock bump" do
    Dir.mktmpdir("mxg-pins") do |dir|
      clean_repo(dir)
      write(dir, "Gemfile.lock", lockfile.sub("88cf83c0", "deadbeef"))
      result = described_class.new(root: dir, env: {}).run

      expect(result).not_to be_ok
      expect(result.violations.map { |item| item["code"] })
        .to include("uncommitted_lock")
    end
  end
end
