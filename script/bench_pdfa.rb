#!/usr/bin/env ruby
# frozen_string_literal: true

# PDF Reference compile benchmark: compile the spec-pdf-core PDF Reference
# (or another document) through the Metanorma model front end and report the
# stage timings, wall/CPU seconds and peak RSS.
#
#   bundle exec ruby script/bench_pdfa.rb [--source PATH] [--out DIR]
#       [--extensions xml,presentation] [--json]
#
# The source defaults to PDFA_SOURCE, else the local spec-pdf-core checkout
# (~/src/pdf-association/spec-pdf-core/sources/pdf-reference/pdf-reference.adoc).
# Pass --extensions xml,presentation,pdf for the complete PDF path.

$LOAD_PATH.unshift(File.expand_path("../lib", __dir__))
require "next_graph"
require "optparse"
require "tmpdir"

default_source = ENV["PDFA_SOURCE"].to_s
default_source = File.expand_path(
  "~/src/pdf-association/spec-pdf-core/sources/pdf-reference/pdf-reference.adoc",
) if default_source.empty?

options = {
  source: default_source,
  out: nil,
  extensions: NextGraph::PdfaCompileBenchmark::DEFAULT_EXTENSIONS,
  json: false,
}

OptionParser.new do |parser|
  parser.on("--source PATH", String, "document to compile (default: PDF Reference)") do |value|
    options[:source] = File.expand_path(value)
  end
  parser.on("--out DIR", String, "output directory (default: a temp dir)") do |value|
    options[:out] = File.expand_path(value)
  end
  parser.on("--extensions LIST", String,
            "output extensions (default: xml,presentation)") do |value|
    options[:extensions] = value
  end
  parser.on("--json", "print the JSON report") { options[:json] = true }
end.parse!

abort "no such document: #{options[:source]}" unless
  File.file?(options[:source])

Dir.mktmpdir("mxg-pdfa-bench") do |temp|
  result = NextGraph::PdfaCompileBenchmark.new(
    source: options[:source],
    output_dir: options[:out] || temp,
    extensions: options[:extensions],
  ).run
  puts(options[:json] ? result.render_json : result.summary)
  exit(result.passed? ? 0 : 1)
end
