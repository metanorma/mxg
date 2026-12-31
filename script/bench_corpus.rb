#!/usr/bin/env ruby
# frozen_string_literal: true

# Synthetic corpus benchmark (#36): generate `pages` small documents across
# `versions` editions, build cold, edit one page, rebuild incrementally and
# clean, then evaluate both builds against the performance budget policy
# (defaults: cold build ≤ 2000 ms, one-page incremental edit ≤ 200 ms).
#
#   bundle exec ruby script/bench_corpus.rb [--pages N] [--versions N]
#       [--cold-ms N] [--incremental-ms N] [--dir DIR]
#
# Prints the JSON report; exits non-zero when the budget is exceeded or the
# incremental artifacts differ from the clean build.

$LOAD_PATH.unshift(File.expand_path("../lib", __dir__))
require "next_graph"
require "optparse"
require "tmpdir"

options = {
  pages: NextGraph::GraphCorpusBenchmark::DEFAULT_PAGES,
  versions: NextGraph::GraphCorpusBenchmark::DEFAULT_VERSIONS,
  cold_ms: NextGraph::GraphCorpusBenchmark::DEFAULT_COLD_BUILD_MS,
  incremental_ms: NextGraph::GraphCorpusBenchmark::DEFAULT_INCREMENTAL_MS,
  dir: nil,
}

OptionParser.new do |parser|
  parser.on("--pages N", Integer, "documents in the corpus (default 1000)") do |value|
    options[:pages] = value
  end
  parser.on("--versions N", Integer, "editions the pages span (default 2)") do |value|
    options[:versions] = value
  end
  parser.on("--cold-ms N", Integer, "cold-build budget in ms (default 2000)") do |value|
    options[:cold_ms] = value
  end
  parser.on("--incremental-ms N", Integer, "one-page edit budget in ms (default 200)") do |value|
    options[:incremental_ms] = value
  end
  parser.on("--dir DIR", String, "corpus directory (default a temp dir)") do |value|
    options[:dir] = value
  end
end.parse!

budget = NextGraph::GraphBudget.new(
  schema_version: NextGraph::GraphBudget::SCHEMA_VERSION,
  cold_build_ms: options[:cold_ms],
  incremental_ms: options[:incremental_ms],
)
dir = options[:dir] || Dir.mktmpdir("mxg-corpus-benchmark")
result = NextGraph::GraphCorpusBenchmark.new(
  dir: dir, pages: options[:pages], versions: options[:versions],
  budget: budget,
).run

puts result.render_json
exit(result.passed? ? 0 : 1)
