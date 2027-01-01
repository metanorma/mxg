# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "tmpdir"

RSpec.describe "NextGraph::FilesWrite" do
  def action_for(dir, process)
    workspace = NextGraph::GraphWorkspace.new(
      sample: dir, source_root: dir, out_root: dir,
    )
    source = NextGraph::GraphModel.new(
      id: "source", kind: "file:yaml", path: File.join(dir, "page.yaml"),
    )
    inputs = NextGraph::GraphPortValues.new([["model", source]])
    result = NextGraph::FilesWrite.new(process, inputs, workspace).call
    [result, File.join(dir, "out", "page.yaml")]
  end

  def write_process
    processor = NextGraph::FilesProcessor.new(name: "files")
    method = NextGraph::ProcessorMethod.new(
      processor: processor, name: "write",
      output: NextGraph::ProcessorOutput.new(
        name: "out", kinds: ["file:yaml"],
      ),
    )
    NextGraph::GraphProcess.new(
      id: "write", processor: processor, method: method,
      input: NextGraph::GraphRecord.new,
      args: NextGraph::GraphRecord.new([["destination", "out"]]),
      output: "out",
    )
  end

  it "skips rewriting an identical destination file" do
    Dir.mktmpdir("mxg-files-write") do |dir|
      File.write(File.join(dir, "page.yaml"), "title: Demo\n")
      process = write_process
      action_for(dir, process)
      dest = File.join(dir, "out", "page.yaml")
      File.chmod(0o444, dest)

      result, = action_for(dir, process)
      expect(File.read(dest)).to eq("title: Demo\n")
      expect(result.attributes["written_paths"]).to eq(["page.yaml"])
    ensure
      File.chmod(0o644, dest) if dest && File.exist?(dest)
    end
  end

  it "rewrites a destination file when the source changed" do
    Dir.mktmpdir("mxg-files-write-changed") do |dir|
      File.write(File.join(dir, "page.yaml"), "title: Demo\n")
      process = write_process
      action_for(dir, process)
      File.write(File.join(dir, "page.yaml"), "title: Changed\n")

      action_for(dir, process)
      expect(File.read(File.join(dir, "out", "page.yaml")))
        .to eq("title: Changed\n")
    end
  end

  def write_at(dir, process, relative_path)
    workspace = NextGraph::GraphWorkspace.new(
      sample: dir, source_root: dir, out_root: dir,
    )
    source = NextGraph::GraphModel.new(
      id: "source", kind: "file:yaml", path: File.join(dir, "page.yaml"),
      attributes: NextGraph::GraphRecord.new([["relative_path", relative_path]]),
    )
    inputs = NextGraph::GraphPortValues.new([["model", source]])
    NextGraph::FilesWrite.new(process, inputs, workspace).call
  end

  it "writes a single model at its declared relative_path under the destination" do
    Dir.mktmpdir("mxg-files-write-relative") do |dir|
      File.write(File.join(dir, "page.yaml"), "title: Demo\n")
      process = write_process
      result = write_at(dir, process, "editions/demo-en/page.yaml")

      expect(File.read(File.join(dir, "out", "editions", "demo-en", "page.yaml")))
        .to eq("title: Demo\n")
      expect(File.exist?(File.join(dir, "out", "page.yaml"))).to be(false)
      expect(result.attributes["written_paths"])
        .to eq(["editions/demo-en/page.yaml"])
    end
  end

  it "falls back to the basename for a relative_path that escapes the destination" do
    Dir.mktmpdir("mxg-files-write-unsafe") do |dir|
      File.write(File.join(dir, "page.yaml"), "title: Demo\n")
      process = write_process
      result = write_at(dir, process, "../escape/page.yaml")

      expect(File.read(File.join(dir, "out", "page.yaml"))).to eq("title: Demo\n")
      expect(File.exist?(File.join(dir, "escape", "page.yaml"))).to be(false)
      expect(result.attributes["written_paths"]).to eq(["page.yaml"])
    end
  end
end
