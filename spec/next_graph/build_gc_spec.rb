# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "json"
require "stringio"
require "tmpdir"

RSpec.describe NextGraph::GraphRegistryGC do
  def write(dir, relative, content)
    path = File.join(dir, relative)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, content)
    path
  end

  def quiet
    original = $stdout
    $stdout = StringIO.new
    yield
  ensure
    $stdout = original
  end

  def workspace(dir)
    NextGraph::GraphWorkspace.new(sample: dir, source_root: dir, out_root: dir)
  end

  def artifact(workspace, id:, destination:, files:)
    root = workspace.destination(destination)
    NextGraph::GraphArtifact.new(
      id: id, kind: "file:adoc", destination: destination, root: root,
      files: files, model: NextGraph::GraphModel.new(id: id, kind: "file:adoc"),
      output: nil,
    )
  end

  def write_registry(workspace, entries)
    FileUtils.mkdir_p(File.dirname(workspace.registry_path))
    File.write(workspace.registry_path, JSON.pretty_generate(entries))
  end

  it "removes the registered files of an artifact that leaves the config or changed destination and keeps foreign files" do
    Dir.mktmpdir("mxg-gc-orphan") do |dir|
      space = workspace(dir)
      orphan = write(dir, "out-b/b.adoc", "old b\n")
      foreign = write(dir, "out-b/keep.txt", "keep\n")
      changed = write(dir, "old-dest/a.adoc", "old a\n")
      write(dir, "new-dest/a.adoc", "new a\n")
      write_registry(space, {
        "out-a" => { "destination" => "old-dest", "files" => ["a.adoc"] },
        "out-b" => { "destination" => "out-b", "files" => ["b.adoc"] },
      })

      artifacts = [artifact(space, id: "out-a", destination: "new-dest",
                                   files: ["a.adoc"])]
      removed = quiet do
        described_class.new(workspace: space, artifacts: artifacts).run
      end

      expect(removed).to eq(2)
      expect(File.exist?(orphan)).to be(false)
      expect(File.exist?(changed)).to be(false)
      expect(File.exist?(foreign)).to be(true)
      expect(File.file?(File.join(dir, "out-a", "a.adoc"))).to be(false)
      registry = JSON.parse(File.read(space.registry_path))
      expect(registry.keys).to eq(["out-a"])
      expect(registry["out-a"]).to eq(
        "destination" => "new-dest", "files" => ["a.adoc"]
      )
    end
  end

  it "removes stale files recorded for a still-present artifact and ignores foreign paths" do
    Dir.mktmpdir("mxg-gc-stale") do |dir|
      space = workspace(dir)
      stale = write(dir, "out-a/stale.txt", "stale\n")
      keep = write(dir, "out-a/keep.txt", "not ours\n")
      outside = write(dir, "outside.txt", "outside\n")
      write_registry(space, {
        "out-a" => {
          "destination" => "out-a",
          "files" => ["stale.txt", "../outside.txt", "missing.txt"],
        },
      })

      artifacts = [artifact(space, id: "out-a", destination: "out-a",
                                   files: ["a.adoc"])]
      removed = quiet do
        described_class.new(workspace: space, artifacts: artifacts).run
      end

      expect(removed).to eq(1)
      expect(File.exist?(stale)).to be(false)
      expect(File.exist?(keep)).to be(true)
      expect(File.exist?(outside)).to be(true)
      registry = JSON.parse(File.read(space.registry_path))
      expect(registry["out-a"]["files"]).to eq(["a.adoc"])
    end
  end
end
