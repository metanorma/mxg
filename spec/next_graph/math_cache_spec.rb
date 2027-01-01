# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "tmpdir"

RSpec.describe NextGraph::MathCache do
  let(:dir) { Dir.mktmpdir("mxg-math-cache") }
  after { FileUtils.remove_entry(dir) }

  let(:workspace) do
    NextGraph::GraphWorkspace.new(sample: dir, source_root: dir, out_root: dir)
  end

  it "defaults to the workspace cache root without creating it" do
    expected = File.join(workspace.cache_dir, "math")
    expect(described_class.dir_for(workspace, env: {})).to eq(expected)
    expect(File.exist?(expected)).to be(false)
  end

  it "respects an explicit cache directory from the environment" do
    env = { described_class::ENV_KEY => "/shared/math" }
    expect(described_class.dir_for(workspace, env: env)).to eq("/shared/math")
  end

  it "exposes the directory for the block and restores the environment" do
    env = {}
    expected = File.join(workspace.cache_dir, "math")
    yielded = []
    described_class.with_dir(workspace, env: env) do |cache|
      yielded << cache
      yielded << env[described_class::ENV_KEY]
    end
    expect(yielded).to eq([expected, expected])
    expect(env.key?(described_class::ENV_KEY)).to be(false)

    env[described_class::ENV_KEY] = "/shared/math"
    described_class.with_dir(workspace, env: env) do |cache|
      expect(cache).to eq("/shared/math")
    end
    expect(env[described_class::ENV_KEY]).to eq("/shared/math")
  end

  it "restores the environment when the compile raises" do
    env = {}
    expect do
      described_class.with_dir(workspace, env: env) { raise "compile failed" }
    end.to raise_error("compile failed")
    expect(env.key?(described_class::ENV_KEY)).to be(false)
  end

  it "is visible to worker Ractors during the block" do
    skip "Ractor::Port unavailable" unless NextGraph::RactorPool.available?

    previous = ENV[described_class::ENV_KEY]
    port = Ractor::Port.new
    described_class.with_dir(workspace) do |cache|
      worker = Ractor.new(port) do |out|
        out << ENV["METANORMA_MATH_CACHE_DIR"]
      end
      expect(port.receive).to eq(cache)
      worker.join
    end
  ensure
    if previous.nil?
      ENV.delete(described_class::ENV_KEY)
    else
      ENV[described_class::ENV_KEY] = previous
    end
  end
end
