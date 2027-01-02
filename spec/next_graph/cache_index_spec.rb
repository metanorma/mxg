# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "json"
require "stringio"
require "tmpdir"

# The compact GraphCache index and lazy cache reads (#36): one index file
# maps cache key -> {target, kind, file, digest}; read_meta/cached? answer
# hit lookups without decoding entry JSON; the executor skips decoding
# cache-hit nodes no output/leaf/consumer needs (retain: :live).
RSpec.describe "GraphCache index and lazy reads (#36)" do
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

  it "flushes a compact index and serves metadata without decoding entries" do
    Dir.mktmpdir("mxg-cache-index") do |dir|
      file = write(dir, "out/a.adoc", "content\n")
      model = NextGraph::GraphModel.new(
        id: "target-a", kind: "file:metanorma+adoc", path: file,
        content: "rendered text",
      )
      cache = NextGraph::GraphCache.new(File.join(dir, "cache"))
      expect(cache.write("key-1", model)).to be(true)
      # the index is written once on flush, not on every entry write
      expect(File.file?(cache.index_path)).to be(false)
      expect(cache.flush_index).to be(true)
      expect(File.file?(cache.index_path)).to be(true)

      meta = cache.index_entries["key-1"]
      expect(meta).to include(
        "target" => "target-a",
        "kind" => "file:metanorma+adoc",
        "file" => "key-1.json",
      )
      expect(meta["digest"]).to match(/\A[0-9a-f]{64}\z/)
      expect(meta["digest"])
        .to eq(Digest::SHA256.hexdigest(File.read(cache.entry_path("key-1"))))

      fresh = NextGraph::GraphCache.new(File.join(dir, "cache"))
      expect(fresh.read_meta("key-1")).to include(
        "target" => "target-a", "kind" => "file:metanorma+adoc",
      )
      expect(fresh.cached?("key-1", kind: "file:metanorma+adoc")).to be(true)
      expect(fresh.cached?("key-1", kind: "file:adoc")).to be(false)
      expect(fresh.read_meta("missing")).to be_nil
      expect(fresh.read("key-1").content).to eq("rendered text")

      # an entry modified after the index flush fails the digest check
      File.write(fresh.entry_path("key-1"), "{corrupt")
      expect(fresh.read("key-1")).to be_nil
      expect(fresh.invalid_reads).to eq(1)

      # a gone entry file is not reported as a cache hit
      File.delete(fresh.entry_path("key-1"))
      expect(fresh.read_meta("key-1")).to be_nil
      expect(fresh.cached?("key-1")).to be(false)

      # clear removes the entries and the index
      other = NextGraph::GraphCache.new(File.join(dir, "other"))
      other.write("key-2", model)
      other.flush_index
      other.clear
      expect(Dir.children(other.dir)).to eq([])
    end
  end

  it "merges concurrent index flushes without losing entries or reverting digests" do
    Dir.mktmpdir("mxg-cache-index-merge") do |dir|
      cache_dir = File.join(dir, "cache")
      shared_path = write(dir, "out/shared.adoc", "shared\n")
      a_path = write(dir, "out/a.adoc", "a\n")
      b_path = write(dir, "out/b.adoc", "b\n")
      seed_model = NextGraph::GraphModel.new(
        id: "seed", kind: "file:adoc", path: shared_path, content: "seed",
      )
      old_model = NextGraph::GraphModel.new(
        id: "shared", kind: "file:adoc", path: shared_path, content: "old",
      )
      new_model = NextGraph::GraphModel.new(
        id: "shared", kind: "file:adoc", path: shared_path, content: "new",
      )
      a_model = NextGraph::GraphModel.new(
        id: "a", kind: "file:adoc", path: a_path, content: "a",
      )
      b_model = NextGraph::GraphModel.new(
        id: "b", kind: "file:adoc", path: b_path, content: "b",
      )

      seed = NextGraph::GraphCache.new(cache_dir)
      seed.write("key-seed", seed_model)
      seed.write("key-shared", old_model)
      expect(seed.flush_index).to be(true)

      first = NextGraph::GraphCache.new(cache_dir)
      second = NextGraph::GraphCache.new(cache_dir)
      # both processes load the same snapshot before either flushes
      expect(first.index_entries.keys).to contain_exactly("key-seed", "key-shared")
      expect(second.index_entries.keys).to contain_exactly("key-seed", "key-shared")

      expect(first.write("key-a", a_model)).to be(true)
      expect(second.write("key-shared", new_model)).to be(true)
      expect(second.write("key-b", b_model)).to be(true)

      # the second process flushes its same-key rewrite and new key, then
      # the first flushes its older snapshot plus its own new key
      expect(second.flush_index).to be(true)
      expect(first.flush_index).to be(true)

      fresh = NextGraph::GraphCache.new(cache_dir)
      expect(fresh.index_entries.keys).to contain_exactly(
        "key-seed", "key-shared", "key-a", "key-b",
      )
      fresh.index_entries.each do |key, meta|
        expect(meta["digest"]).to eq(
          Digest::SHA256.hexdigest(File.read(fresh.entry_path(key)))
        )
      end
      expect(fresh.read("key-shared").content).to eq("new")
      expect(fresh.read("key-a").content).to eq("a")
      expect(fresh.read("key-b").content).to eq("b")
      expect(fresh.read("key-seed").content).to eq("seed")
      expect(fresh.invalid_reads).to eq(0)
    end
  end

  it "aligns a merged digest with a same-key entry file rewritten by another process" do
    Dir.mktmpdir("mxg-cache-index-same-key") do |dir|
      cache_dir = File.join(dir, "cache")
      path = write(dir, "out/shared.adoc", "shared\n")
      model_a = NextGraph::GraphModel.new(
        id: "shared", kind: "file:adoc", path: path, content: "from-a",
      )
      model_b = NextGraph::GraphModel.new(
        id: "shared", kind: "file:adoc", path: path, content: "from-b",
      )
      first = NextGraph::GraphCache.new(cache_dir)
      second = NextGraph::GraphCache.new(cache_dir)
      first.write("key-shared", model_a)
      second.write("key-shared", model_b)
      expect(second.flush_index).to be(true)
      # first still holds its own pending digest for the same key; the
      # entry file on disk is now second's rewrite
      expect(first.flush_index).to be(true)

      fresh = NextGraph::GraphCache.new(cache_dir)
      meta = fresh.index_entries["key-shared"]
      expect(meta["digest"]).to eq(
        Digest::SHA256.hexdigest(File.read(fresh.entry_path("key-shared")))
      )
      expect(fresh.read("key-shared").content).to eq("from-b")
      expect(fresh.invalid_reads).to eq(0)
    end
  end

  it "accepts a valid entry rewritten under the same key with a stale index digest" do
    Dir.mktmpdir("mxg-cache-index-stale-digest") do |dir|
      cache_dir = File.join(dir, "cache")
      path = write(dir, "out/shared.adoc", "shared\n")
      old_model = NextGraph::GraphModel.new(
        id: "shared", kind: "file:adoc", path: path, content: "old",
      )
      new_model = NextGraph::GraphModel.new(
        id: "shared", kind: "file:adoc", path: path, content: "new",
      )
      seed = NextGraph::GraphCache.new(cache_dir)
      seed.write("key-shared", old_model)
      seed.flush_index

      # rewrite the entry file without updating the index snapshot
      writer = NextGraph::GraphCache.new(cache_dir)
      writer.write("key-shared", new_model)

      fresh = NextGraph::GraphCache.new(cache_dir)
      stale_digest = fresh.index_entries["key-shared"]["digest"]
      expect(stale_digest).not_to eq(
        Digest::SHA256.hexdigest(File.read(fresh.entry_path("key-shared")))
      )
      expect(fresh.read("key-shared").content).to eq("new")
      expect(fresh.invalid_reads).to eq(0)
      expect(fresh.flush_index).to be(true)

      repaired = NextGraph::GraphCache.new(cache_dir)
      expect(repaired.index_entries["key-shared"]["digest"]).to eq(
        Digest::SHA256.hexdigest(File.read(repaired.entry_path("key-shared")))
      )
      expect(repaired.read("key-shared").content).to eq("new")
      expect(repaired.invalid_reads).to eq(0)
    end
  end

  it "skips decoding cache-hit nodes no output, leaf or consumer needs" do
    Dir.mktmpdir("mxg-lazy-cache") do |dir|
      input = write(dir, "input.yml", <<~YAML)
        schema_version: "1"
        id: lazy-cache
        data_sources:
          - {id: source-data, file: source.yaml, kind: file:yaml}
      YAML
      write(dir, "processes.yml", <<~YAML)
        schema_version: "1"
        id: lazy-cache-processes
        models:
          - {id: middle, kind: file:metanorma+adoc}
          - {id: leaf, kind: ceradoc:document@1}
        processes:
          - id: render-middle
            processor: datastruct
            method: data2text
            input:
              data: source-data
            output: middle
          - id: parse-leaf
            processor: ceradoc
            method: parse
            input:
              source: middle
            output: leaf
      YAML
      write(dir, "output.yml", <<~YAML)
        schema_version: "1"
        id: lazy-cache-output
        outputs: []
      YAML
      write(dir, "source.yaml", "title: Source\nvalue: 1\n")

      first = NextGraph::Build.new([input], targets: ["leaf"])
      quiet { first.run }
      expect(first.executor.skipped_targets).to eq([])
      expect(first.executor.cache_misses).to eq(2)
      index_path = first.executor.cache.index_path
      expect(File.file?(index_path)).to be(true)
      index = NextGraph::GraphCache.new(File.dirname(index_path)).index_entries
      expect(index.size).to eq(2)
      middle_key = first.executor.node_keys["middle"]
      leaf_key = first.executor.node_keys["leaf"]
      expect(index[middle_key]).to include(
        "target" => "middle", "kind" => "file:metanorma+adoc",
      )
      expect(index[leaf_key]).to include(
        "target" => "leaf", "kind" => "ceradoc:document@1",
      )

      # corrupt the ancestor's entry JSON; the lazy second build never
      # decodes it because the requested cached leaf does not need it
      File.write(first.executor.cache.entry_path(middle_key), "{corrupt")
      second = NextGraph::Build.new([input], targets: ["leaf"])
      quiet { second.run }
      expect(second.executor.skipped_targets).to eq(["middle"])
      expect(second.executor.cache_hits).to eq(2)
      expect(second.executor.cache_invalid).to eq(0)
      expect(second.executor.cache.invalid_reads).to eq(0)
      expect(second.executor.store.key?("leaf")).to be(true)
      expect(second.executor.store["leaf"].kind).to eq("ceradoc:document@1")

      # retain: :all keeps the eager read: the corrupt ancestor is detected
      # and rebuilt instead of skipped
      eager = NextGraph::Build.new([input], targets: ["leaf"], retain: :all)
      quiet { eager.run }
      expect(eager.executor.skipped_targets).to eq([])
      expect(eager.executor.cache_invalid + eager.executor.cache.invalid_reads)
        .to eq(1)
    end
  end
end
