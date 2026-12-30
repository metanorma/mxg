#!/usr/bin/env ruby
# frozen_string_literal: true

# Generates the TypeScript model bindings + validators and the shared runtime
# from the LML SSOT's JSON Schemas (generated/schema/json, falling back to
# schemas/) through NextGraph::TsBindings. Run without arguments to rewrite
# bindings/typescript/; run with --check in CI to fail on drift.
#
#   bundle exec ruby script/generate_ts_bindings.rb [--check] [--out DIR]

$LOAD_PATH.unshift(File.expand_path("../lib", __dir__))
require "next_graph"

out_index = ARGV.index("--out")
out_dir = out_index ? ARGV[out_index + 1] : NextGraph::TsBindings::DEFAULT_OUT_DIR
check = ARGV.include?("--check")
changed = NextGraph::TsBindings.write(out_dir, check: check)

if check
  if changed.empty?
    puts "typescript bindings: up to date (#{NextGraph::TsBindings.files.size} files)"
  else
    warn "typescript bindings out of date: #{changed.join(', ')} " \
         "(run ruby script/generate_ts_bindings.rb)"
    exit 1
  end
else
  changed.each { |name| puts "write #{name}" }
  puts "typescript bindings: #{changed.empty? ? 'up to date' : 'generated'}"
end
