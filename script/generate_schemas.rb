#!/usr/bin/env ruby
# frozen_string_literal: true

# Generates the configuration JSON Schemas from the model definition
# (NextGraph::GraphSchemaGenerator). Run without arguments to rewrite
# schemas/*.schema.json; run with --check in CI to fail on drift.
#
#   bundle exec ruby script/generate_schemas.rb [--check]

$LOAD_PATH.unshift(File.expand_path("../lib", __dir__))
require "next_graph"

dir = File.expand_path("../schemas", __dir__)
check = ARGV.include?("--check")
changed = NextGraph::GraphSchemaGenerator.write(dir, check: check)

if check
  if changed.empty?
    puts "schemas: up to date (#{NextGraph::GraphSchemaGenerator::NAMES.size} generated)"
  else
    warn "schemas out of date: #{changed.join(', ')} (run ruby script/generate_schemas.rb)"
    exit 1
  end
else
  changed.each { |name| puts "write schemas/#{name}" }
  puts "schemas: #{changed.empty? ? 'up to date' : 'generated'}"
end
