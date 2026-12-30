# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "json"
require "stringio"
require "tmpdir"

# Repeat-build and cross-directory determinism (#35): the same inputs
# produce the same artifact bytes, target cache keys and artifact
# checksums — across repeated clean builds and across independent sample
# directories (no absolute path or timestamp leaks into the canonical
# digests or the lock file).
RSpec.describe "build determinism and repeat builds" do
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
    write(dir, "input.yml", <<~YAML)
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
    write_lockfile(dir)
    File.join(dir, "input.yml")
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

  def run_build(input, **options)
    lockfile = File.join(File.dirname(input), "fixture.lock")
    quiet do
      NextGraph::Build.new([input], lockfile: lockfile, **options).run
    end
  end

  def lock(dir)
    JSON.parse(File.read(File.join(dir, "build", "lock.json")))
  end

  def artifact_bytes(dir, relative)
    File.binread(File.join(dir, relative))
  end

  let(:artifact_files) { %w[out-a/a.adoc out-b/b.adoc] }

  it "produces identical artifacts, cache keys and checksums on repeated clean builds" do
    Dir.mktmpdir("mxg-determinism") do |dir|
      input = write_config(dir)
      run_build(input, cache: false)
      first_lock = lock(dir)
      first_bytes = artifact_files.to_h do |relative|
        [relative, artifact_bytes(dir, relative)]
      end

      run_build(input, cache: false)
      second_lock = lock(dir)
      second_bytes = artifact_files.to_h do |relative|
        [relative, artifact_bytes(dir, relative)]
      end

      expect(second_bytes).to eq(first_bytes)
      expect(first_bytes.values).to all(be_a(String).and(satisfy { |text| !text.empty? }))
      expect(second_lock["targets"]).to eq(first_lock["targets"])
      expect(second_lock["artifacts"]).to eq(first_lock["artifacts"])
      expect(second_lock["config"]).to eq(first_lock["config"])
      expect(second_lock["catalogue"]).to eq(first_lock["catalogue"])

      report = JSON.parse(File.read(File.join(dir, "build", "report.json")))
      expect(report["status"]).to eq("ok")
      expect(report["artifacts"].map { |item| item["checksum"] })
        .to eq(first_lock["artifacts"].map { |item| item["checksum"] })
    end
  end

  it "is deterministic across independent sample directories" do
    Dir.mktmpdir("mxg-determinism-a") do |first_dir|
      Dir.mktmpdir("mxg-determinism-b") do |second_dir|
        first_input = write_config(first_dir)
        second_input = write_config(second_dir)
        run_build(first_input, cache: false)
        run_build(second_input, cache: false)

        first_lock = lock(first_dir)
        second_lock = lock(second_dir)

        expect(second_lock["targets"]).to eq(first_lock["targets"])
        expect(second_lock["artifacts"]).to eq(first_lock["artifacts"])

        artifact_files.each do |relative|
          expect(artifact_bytes(second_dir, relative))
            .to eq(artifact_bytes(first_dir, relative)), relative
        end

        # no absolute sample path leaks into the target keys or artifact records
        serialized = JSON.generate(
          "targets" => second_lock["targets"],
          "artifacts" => second_lock["artifacts"],
        )
        expect(serialized).not_to include(second_dir)
        expect(serialized).not_to include(first_dir)
      end
    end
  end

  it "reproduces byte-identical artifacts from the lock file after a clean rebuild" do
    Dir.mktmpdir("mxg-determinism") do |dir|
      input = write_config(dir)
      run_build(input)
      lock_path = File.join(dir, "build", "lock.json")
      locked = lock(dir)
      original = artifact_files.to_h do |relative|
        [relative, artifact_bytes(dir, relative)]
      end

      # remove the build cache and the emitted artifacts, then verify against
      # the lock: the rebuild must reproduce every locked checksum
      FileUtils.rm_rf(File.join(dir, "build", "cache"))
      artifact_files.each do |relative|
        FileUtils.rm_f(File.join(dir, relative))
      end
      run_build(input, cache: false, lock: lock_path)

      report = JSON.parse(File.read(File.join(dir, "build", "report.json")))
      expect(report["status"]).to eq("ok")
      expect(report["diagnostics"]["diagnostics"]).to eq([])
      expect(lock(dir)["artifacts"]).to eq(locked["artifacts"])
      expect(lock(dir)["targets"]).to eq(locked["targets"])
      artifact_files.each do |relative|
        expect(artifact_bytes(dir, relative)).to eq(original.fetch(relative))
      end
    end
  end
end
