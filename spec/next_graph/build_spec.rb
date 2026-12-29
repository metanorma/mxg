# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "json"
require "stringio"
require "tmpdir"

RSpec.describe NextGraph::Build do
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

  def write_config(dir)
    input = write(dir, "input.yml", <<~YAML)
      schema_version: "1"
      id: demo
      data_sources:
        - {id: data-a, file: a.yaml, kind: file:yaml}
        - {id: data-b, file: b.yaml, kind: file:yaml}
    YAML
    write(dir, "processes.yml", <<~YAML)
      schema_version: "1"
      id: demo-processes
      models:
        - {id: out-a, kind: file:metanorma+adoc}
        - {id: out-b, kind: file:metanorma+adoc}
      processes:
        - id: render-a
          processor: datastruct
          method: data2text
          input:
            data: data-a
          output: out-a
        - id: render-b
          processor: datastruct
          method: data2text
          input:
            data: data-b
          output: out-b
    YAML
    write(dir, "output.yml", <<~YAML)
      schema_version: "1"
      id: demo-output
      outputs:
        - id: out-a
          processor: files
          method: write
          input:
            model: out-a
          args:
            destination: out-a
        - id: out-b
          processor: files
          method: write
          input:
            model: out-b
          args:
            destination: out-b
    YAML
    write(dir, "a.yaml", "title: A\nvalue: 1\n")
    write(dir, "b.yaml", "title: B\nvalue: 2\n")
    input
  end

  def write_lockfile(dir)
    write(dir, "fixture.lock", <<~LOCK)
      GEM
        remote: https://rubygems.org/
        specs:
          demo (1.0.0)

      PLATFORMS
        ruby

      DEPENDENCIES
        demo

      BUNDLED WITH
         4.1.1
    LOCK
  end

  def report(dir)
    JSON.parse(File.read(File.join(dir, "build", "report.json")))
  end

  def steps_by_target(document)
    document["steps"].each_with_object({}) { |step, map| map[step["target"]] = step }
  end

  def build(input, lockfile:, **options)
    quiet { described_class.new([input], lockfile: lockfile, **options).run }
  end

  it "records the build report, cache, lineage and lock file" do
    Dir.mktmpdir("mxg-build") do |dir|
      input = write_config(dir)
      lockfile = write_lockfile(dir)

      build(input, lockfile: lockfile)
      first = report(dir)
      expect(first["status"]).to eq("ok")
      expect(first["summary"]).to include(
        "targets" => 4, "sources" => 2, "built" => 2, "cached" => 0,
        "artifacts" => 2
      )
      expect(first["cache"]).to include(
        "enabled" => true, "hits" => 0, "misses" => 2
      )
      steps = steps_by_target(first)
      expect(steps["out-a"]["status"]).to eq("built")
      expect(steps["out-a"]["cache_key"]).to match(/\A[0-9a-f]{64}\z/)
      expect(steps["out-a"]["duration_ms"]).to be_a(Numeric)
      expect(steps["data-a"]["status"]).to eq("source")

      artifact = first["artifacts"].find { |item| item["id"] == "out-a" }
      expect(artifact["files"].map { |file| file["path"] }).to eq(["a.adoc"])
      expect(artifact["checksum"]).to match(/\A[0-9a-f]{64}\z/)
      expect(File.file?(File.join(dir, "out-a", "a.adoc"))).to be(true)

      lineage = JSON.parse(File.read(File.join(dir, "build", "lineage", "out-a.json")))
      expect(lineage["schema_version"]).to eq("1")
      expect(lineage["artifact"]["checksum"]).to eq(artifact["checksum"])
      expect(lineage["engine"]).to include(
        "name" => "mxg", "version" => NextGraph::VERSION
      )
      expect(lineage["node_set"]["nodes"]).to include(
        "id" => "out-a", "kind" => "file:metanorma+adoc"
      )
      expect(lineage["projection"]["output"]["inputs"]).to eq("model" => "out-a")
      expect(lineage["diagnostics"]["summary"]["total"]).to eq(0)

      lock = JSON.parse(File.read(File.join(dir, "build", "lock.json")))
      expect(lock["schema_version"]).to eq("1")
      expect(lock["packages"]).to eq(
        [{ "name" => "demo", "version" => "1.0.0", "source" => "rubygems" }]
      )
      expect(lock["artifacts"].map { |item| [item["id"], item["checksum"]] })
        .to eq(first["artifacts"].map { |item| [item["id"], item["checksum"]] })

      diagnostics = JSON.parse(
        File.read(File.join(dir, "build", "collection", "diagnostics.json"))
      )
      expect(diagnostics).to eq(
        "schema_version" => "1", "errors" => [], "warnings" => [],
        "unresolved-needs" => []
      )
    end
  end

  it "hits the cache on a warm build and invalidates only dependent targets" do
    Dir.mktmpdir("mxg-build") do |dir|
      input = write_config(dir)
      lockfile = write_lockfile(dir)

      build(input, lockfile: lockfile)
      first_report = report(dir)
      first_artifact = first_report["artifacts"].find { |item| item["id"] == "out-a" }
      first_b = first_report["artifacts"].find { |item| item["id"] == "out-b" }

      build(input, lockfile: lockfile)
      warm = report(dir)
      expect(warm["cache"]).to include("hits" => 2, "misses" => 0)
      steps = steps_by_target(warm)
      expect(steps["out-a"]["status"]).to eq("cached")
      expect(steps["out-b"]["status"]).to eq("cached")
      warm_artifact = warm["artifacts"].find { |item| item["id"] == "out-a" }
      expect(warm_artifact["checksum"]).to eq(first_artifact["checksum"])

      File.write(File.join(dir, "a.yaml"), "title: A changed\nvalue: 3\n")
      build(input, lockfile: lockfile)
      changed = report(dir)
      expect(changed["cache"]).to include("hits" => 1, "misses" => 1)
      changed_steps = steps_by_target(changed)
      expect(changed_steps["out-a"]["status"]).to eq("built")
      expect(changed_steps["out-b"]["status"]).to eq("cached")
      changed_a = changed["artifacts"].find { |item| item["id"] == "out-a" }
      changed_b = changed["artifacts"].find { |item| item["id"] == "out-b" }
      expect(changed_a["checksum"]).not_to eq(first_artifact["checksum"])
      expect(changed_b["checksum"]).to eq(first_b["checksum"])
    end
  end

  it "verifies a build against a lock file and reports mismatches" do
    Dir.mktmpdir("mxg-build") do |dir|
      input = write_config(dir)
      lockfile = write_lockfile(dir)
      lock_path = File.join(dir, "build", "lock.json")

      build(input, lockfile: lockfile)
      build(input, lockfile: lockfile, lock: lock_path)
      expect(report(dir)["status"]).to eq("ok")
      expect(report(dir)["diagnostics"]["diagnostics"]).to eq([])

      File.write(File.join(dir, "a.yaml"), "title: A changed\nvalue: 3\n")
      error = nil
      begin
        build(input, lockfile: lockfile, lock: lock_path)
      rescue NextGraph::GraphValidationError => e
        error = e
      end
      expect(error).not_to be_nil
      codes = error.diagnostics.map(&:code)
      expect(codes).to include("mxg:lock/lock-mismatch", "mxg:lock/artifact-mismatch")
      artifact_error = error.diagnostics.find do |item|
        item.code == "mxg:lock/artifact-mismatch"
      end
      expect(artifact_error.params["artifact"]).to eq("out-a")
      expect(report(dir)["status"]).to eq("failed")
    end
  end

  it "builds a target with its declared model kind when the method allows several" do
    Dir.mktmpdir("mxg-build") do |dir|
      input = write_config(dir)
      processes = File.join(dir, "processes.yml")
      File.write(processes, File.read(processes).sub(
        "{id: out-b, kind: file:metanorma+adoc}",
        "{id: out-b, kind: file:md}",
      ))
      build(input, lockfile: write_lockfile(dir))

      step = steps_by_target(report(dir))["out-b"]
      expect(step["kind"]).to eq("file:md")
      artifact = report(dir)["artifacts"].find { |item| item["id"] == "out-b" }
      expect(artifact["kind"]).to eq("file:md")
    end
  end

  it "reproduces the locked artifacts from the lock file after a clean build" do
    Dir.mktmpdir("mxg-build") do |dir|
      input = write_config(dir)
      lockfile = write_lockfile(dir)
      lock_path = File.join(dir, "build", "lock.json")
      build(input, lockfile: lockfile)

      artifact = File.join(dir, "out-a", "a.adoc")
      original = File.binread(artifact)
      build(input, lockfile: lockfile)

      FileUtils.rm_rf(File.join(dir, "build", "cache"))
      FileUtils.rm_rf(File.join(dir, "out-a"))
      FileUtils.rm_rf(File.join(dir, "out-b"))
      build(input, lockfile: lockfile, lock: lock_path)

      expect(report(dir)["status"]).to eq("ok")
      expect(report(dir)["diagnostics"]["diagnostics"]).to eq([])
      expect(File.binread(artifact)).to eq(original)
    end
  end

  it "removes stale outputs recorded in the registry and keeps foreign files" do
    Dir.mktmpdir("mxg-build") do |dir|
      input = write_config(dir)
      lockfile = write_lockfile(dir)
      build(input, lockfile: lockfile)

      stale = write(dir, "out-a/stale.txt", "old output\n")
      keep = write(dir, "out-a/keep.txt", "not ours\n")
      registry_path = File.join(dir, "build", "registry.json")
      registry = JSON.parse(File.read(registry_path))
      registry["out-a"]["files"] += ["stale.txt"]
      File.write(registry_path, JSON.pretty_generate(registry))

      build(input, lockfile: lockfile)
      expect(File.exist?(stale)).to be(false)
      expect(File.exist?(keep)).to be(true)
      updated = JSON.parse(File.read(registry_path))
      expect(updated["out-a"]["files"]).to eq(["a.adoc"])
    end
  end

  it "fails a build on error diagnostics and writes the failed report" do
    Dir.mktmpdir("mxg-build") do |dir|
      input = write_config(dir)
      File.write(input, File.read(input) + "\nbogus_key: 1\n")
      lockfile = write_lockfile(dir)
      error = nil
      begin
        build(input, lockfile: lockfile)
      rescue NextGraph::GraphValidationError => e
        error = e
      end
      expect(error).not_to be_nil
      expect(error.diagnostics.map(&:code)).to include("mxg:config/unknown-key")
      failed = report(dir)
      expect(failed["status"]).to eq("failed")
      expect(failed["diagnostics"]["diagnostics"].map { |item| item["code"] })
        .to include("mxg:config/unknown-key")
    end
  end
end
