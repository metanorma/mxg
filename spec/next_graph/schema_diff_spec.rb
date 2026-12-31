# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "lutaml/model"
require "tmpdir"
require "expressir/changes"

RSpec.describe NextGraph::SchemaDiff do
  around do |example|
    Dir.mktmpdir("mxg-schema-diff") do |dir|
      @dir = dir
      @trial = File.join(dir, "schema_v2.exp")
      @reference = File.join(dir, "schema_v1.exp")
      FileUtils.cp(fixture("schema_v2.exp"), @trial)
      FileUtils.cp(fixture("schema_v1.exp"), @reference)
      example.run
    end
  end

  def fixture(name)
    File.expand_path("fixtures/compare/#{name}", __dir__)
  end

  def with_env(key, value)
    original = ENV[key]
    ENV[key] = value
    yield
  ensure
    if original.nil?
      ENV.delete(key)
    else
      ENV[key] = original
    end
  end

  def diff(**overrides)
    described_class.new(
      trial_schema: @trial, reference_schema: @reference, version: 2,
      engine: "native", **overrides,
    )
  end

  describe "#run with the native engine" do
    it "writes <schema>.changes.yaml beside the trial schema" do
      path = diff.run

      expect(path).to eq(File.join(@dir, "schema_v2.changes.yaml"))
      expect(File.file?(path)).to be(true)
      change = Expressir::Changes::SchemaChange.from_file(path)
      expect(change.schema).to eq("schema_v2")
      expect(change.versions.map(&:version)).to eq([2])
      version = change.versions.first
      expect(version.additions.map(&:name)).to eq(["status"])
      expect(version.modifications.map(&:name))
        .to contain_exactly("text", "document")
    end

    it "writes to an explicit output path" do
      output = File.join(@dir, "out", "custom.changes.yaml")
      path = diff(output: output).run

      expect(path).to eq(output)
      expect(File.file?(output)).to be(true)
    end

    it "appends a new version to an existing changes file" do
      diff(version: 1).run
      path = diff(version: 2).run

      change = Expressir::Changes::SchemaChange.from_file(path)
      expect(change.versions.map(&:version)).to eq([1, 2])
    end

    it "accepts the module comparison mode" do
      path = diff(mode: "module").run
      expect(File.file?(path)).to be(true)
    end

    it "returns nil and writes nothing when the schemas are identical" do
      same = File.join(@dir, "schema_same.exp")
      FileUtils.cp(@reference, same)
      path = described_class.new(
        trial_schema: same, reference_schema: @reference, version: 2,
        engine: "native",
      ).run

      expect(path).to be_nil
      expect(File.exist?(File.join(@dir, "schema_same.changes.yaml"))).to be(false)
    end
  end

  describe "#engine_used" do
    it "auto falls back to native when eengine is unavailable" do
      with_env("EENGINE_DISABLED", "true") do
        expect(diff(engine: "auto").engine_used).to eq("native")
      end
    end

    it "native is always native" do
      expect(diff.engine_used).to eq("native")
    end

    it "eengine selects eengine" do
      expect(diff(engine: "eengine").engine_used).to eq("eengine")
    end

    it "auto writes the change file through the native fallback" do
      with_env("EENGINE_DISABLED", "true") do
        path = diff(engine: "auto").run
        expect(File.file?(path)).to be(true)
      end
    end
  end

  describe "errors" do
    it "raises when the eengine engine is requested but unavailable" do
      with_env("EENGINE_DISABLED", "true") do
        expect { diff(engine: "eengine").run }
          .to raise_error(NextGraph::GraphExecutionError,
                          /eengine not found in PATH/)
      end
    end

    it "raises on an unknown engine" do
      expect { diff(engine: "magic").run }
        .to raise_error(NextGraph::GraphConfigError,
                        /unknown diff engine "magic"/)
    end

    it "raises on an unknown mode" do
      expect { diff(mode: "corpus").run }
        .to raise_error(NextGraph::GraphConfigError,
                        /unknown comparison mode "corpus"/)
    end

    it "raises when the trial schema is missing" do
      expect do
        described_class.new(
          trial_schema: File.join(@dir, "missing.exp"),
          reference_schema: @reference, version: 2, engine: "native",
        ).run
      end.to raise_error(NextGraph::GraphExecutionError,
                         /trial schema not found/)
    end

    it "raises when the reference schema is missing" do
      expect do
        described_class.new(
          trial_schema: @trial,
          reference_schema: File.join(@dir, "missing.exp"),
          version: 2, engine: "native",
        ).run
      end.to raise_error(NextGraph::GraphExecutionError,
                         /reference schema not found/)
    end
  end
end
