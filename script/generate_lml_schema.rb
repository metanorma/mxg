#!/usr/bin/env ruby
# frozen_string_literal: true

# Generates the LML model definitions, JSON Schemas, Ruby bindings and the
# version manifest from the lutaml-model declarations
# (NextGraph::LmlSchemaGenerator). Run without arguments to rewrite
# generated/; run with --check in CI to fail on drift; --compare prints the
# structural diff against the legacy hand-maintained schemas.
#
#   bundle exec ruby script/generate_lml_schema.rb [--check] [--compare]

$LOAD_PATH.unshift(File.expand_path("../lib", __dir__))
require "next_graph"

dir = File.expand_path("../generated", __dir__)
check = ARGV.include?("--check")
compare = ARGV.include?("--compare")

changed = NextGraph::LmlSchemaGenerator.write(dir, check: check)

if compare
  report = NextGraph::LmlSchemaGenerator.compare_with_legacy
  report.each do |document, differences|
    puts "#{document}: #{differences.size} structural difference(s)"
    differences.each do |entry|
      puts "  #{entry['path']}"
    end
  end
end

if check
  if changed.empty?
    puts "generated: up to date (#{NextGraph::LmlSchemaGenerator.files.size} files)"
  else
    warn "generated artifacts out of date: #{changed.join(', ')} " \
         "(run bundle exec ruby script/generate_lml_schema.rb)"
    exit 1
  end
else
  changed.each { |path| puts "write generated/#{path}" }
  puts "generated: #{changed.empty? ? 'up to date' : 'generated'}"
end
