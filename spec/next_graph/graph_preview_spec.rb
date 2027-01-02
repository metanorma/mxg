# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "json"
require "stringio"
require "tmpdir"

RSpec.describe NextGraph::GraphPreview do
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
    YAML
    write(dir, "processes.yml", <<~YAML)
      schema_version: "1"
      id: demo-processes
      models:
        - {id: out-a, kind: file:metanorma+adoc}
      processes:
        - id: render-a
          processor: datastruct
          method: data2text
          input:
            data: data-a
          output: out-a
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
    YAML
    write(dir, "a.yaml", "title: A\nvalue: 1\n")
    input
  end

  it "builds once, skips unchanged inputs and rebuilds with the changed paths" do
    Dir.mktmpdir("mxg-preview") do |dir|
      input = write_config(dir)
      preview = described_class.new([input])

      first = quiet { preview.build }
      expect(first.rebuilt?).to be(true)
      expect(first.revision).to eq(1)
      expect(first.status).to eq("ok")
      expect(first.changed).to eq([])
      expect(first.artifacts.map(&:id)).to eq(["out-a"])
      expect(File.read(File.join(dir, "out-a", "a.adoc"))).to include("value")
      expect(File.read(preview.revision_path)).to eq("1\n")

      state = JSON.parse(File.read(preview.state_path))
      expect(state).to include(
        "revision" => 1, "status" => "ok", "changed" => [],
        "artifacts" => ["out-a"],
      )
      expect(state["fingerprint"]).to match(/\A[0-9a-f]{64}\z/)
      overlay = JSON.parse(File.read(preview.overlay_path))
      expect(overlay["state"]["revision"]).to eq(1)
      expect(overlay["summary"]).to eq("errors" => 0, "warnings" => 0)
      expect(overlay["diagnostics"]).to be_a(Hash)
      expect(overlay["artifacts"].first).to include(
        "id" => "out-a", "destination" => "out-a"
      )

      second = quiet { preview.build }
      expect(second.skipped?).to be(true)
      expect(second.revision).to eq(1)
      expect(preview.revision).to eq(1)

      File.write(File.join(dir, "a.yaml"), "title: A\nvalue: 2\n")
      third = quiet { preview.build }
      expect(third.rebuilt?).to be(true)
      expect(third.revision).to eq(2)
      expect(third.changed.map(&:to_hash)).to eq([
        { "path" => "a.yaml", "change" => "changed" },
      ])
      expect(third.status).to eq("ok")
      expect(File.read(File.join(dir, "out-a", "a.adoc"))).to include("2")
      expect(File.read(preview.revision_path)).to eq("2\n")

      fourth = quiet { preview.build }
      expect(fourth.skipped?).to be(true)
      expect(fourth.revision).to eq(2)
    end
  end

  it "notifies hot-reload listeners on rebuilds and not on skips" do
    Dir.mktmpdir("mxg-preview-listeners") do |dir|
      input = write_config(dir)
      preview = described_class.new([input])
      revisions = []
      preview.on_rebuild { |result| revisions << result.revision }

      quiet { preview.build }
      quiet { preview.build }
      File.write(File.join(dir, "a.yaml"), "title: A changed\nvalue: 3\n")
      quiet { preview.build }

      expect(revisions).to eq([1, 2])
    end
  end

  it "writes a diagnostic overlay when a build fails and recovers on the next edit" do
    Dir.mktmpdir("mxg-preview-error") do |dir|
      input = write_config(dir)
      preview = described_class.new([input])
      quiet { preview.build }

      File.write(input, File.read(input) + "\nbogus_key: 1\n")
      failed = quiet { preview.build }
      expect(failed.failed?).to be(true)
      expect(failed.status).to eq("failed")
      expect(failed.revision).to eq(2)
      expect(failed.changed.map(&:path)).to eq(["input.yml"])
      expect(failed.diagnostics.any?(&:error?)).to be(true)

      overlay = JSON.parse(File.read(preview.overlay_path))
      expect(overlay["state"]["status"]).to eq("failed")
      expect(overlay["summary"]["errors"]).to be > 0
      expect(overlay["error"]).not_to be_nil

      File.write(input, File.read(input).sub("\nbogus_key: 1\n", "\n"))
      recovered = quiet { preview.build }
      expect(recovered.status).to eq("ok")
      expect(recovered.revision).to eq(3)
      expect(JSON.parse(File.read(preview.overlay_path))["summary"]["errors"]).to eq(0)
    end
  end

  it "watches inputs, settles and rebuilds on change until the build bound" do
    Dir.mktmpdir("mxg-preview-watch") do |dir|
      input = write_config(dir)
      preview = described_class.new([input])
      edits = 0
      after_build = lambda do |_result|
        next unless edits.zero?

        edits += 1
        File.write(File.join(dir, "a.yaml"), "title: A changed\nvalue: 4\n")
      end

      last = quiet do
        preview.watch(interval: 0, settle_polls: 0, max_builds: 2,
                      after_build: after_build)
      end
      expect(preview.revision).to eq(2)
      expect(last.rebuilt?).to be(true)
      expect(last.changed.map(&:to_hash)).to eq([
        { "path" => "a.yaml", "change" => "changed" },
      ])
      expect(File.read(File.join(dir, "out-a", "a.adoc"))).to include("4")
    end
  end

  it "watches the stylesheet files the rendering configuration's profiles resolve" do
    Dir.mktmpdir("mxg-preview-profile") do |dir|
      input = write_config(dir)
      views = write(dir, "views.yaml", <<~YAML)
        schema_version: "1"
        collection: demo
        edition: current
        profiles:
          - name: pdf-profile
            kind: pdf
            source: local
            options:
              file: style.xsl
        outputs: []
      YAML
      stylesheet = write(dir, "style.xsl", "<xsl:stylesheet version=\"1.0\"/>\n")
      File.write(input, <<~YAML)
        schema_version: "1"
        id: demo
        data_sources:
          - {id: data-a, file: a.yaml, kind: file:yaml}
          - {id: views, file: views.yaml, kind: file:yaml}
      YAML
      pins = NextGraph::GraphLock.profile_pins(views)
      expect(pins.first["checksum"])
        .to eq(NextGraph::GraphCanonical.file_sha256(stylesheet))
      preview = described_class.new([input])
      quiet { preview.build }

      File.write(stylesheet, "<xsl:stylesheet version=\"1.1\"/>\n")
      result = quiet { preview.build }
      expect(result.rebuilt?).to be(true)
      expect(result.changed.map(&:path)).to include("style.xsl")
    end
  end

  it "ignores file timestamp-only touches and settles to a stable manifest" do
    Dir.mktmpdir("mxg-preview-settle") do |dir|
      input = write_config(dir)
      preview = described_class.new([input])
      manifest = preview.source_manifest
      FileUtils.touch(File.join(dir, "a.yaml"))
      expect(preview.source_manifest).to eq(manifest)
      expect(preview.settled_manifest(interval: 0, polls: 2)).to eq(manifest)
    end
  end
end
