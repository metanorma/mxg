#!/usr/bin/env ruby
# frozen_string_literal: true

# Clean-pin audit (#92): verify that gate builds use only the committed
# Gemfile/Gemfile.lock pins, with no local BUNDLE_LOCAL__* overrides,
# active .bundle/config overrides or uncommitted lock bumps.
#
#   bundle exec ruby script/check_clean_pins.rb [--root DIR]

$LOAD_PATH.unshift(File.expand_path("../lib", __dir__))
require "next_graph"
require "json"
require "optparse"

root = Dir.pwd
OptionParser.new do |parser|
  parser.on("--root DIR", String, "repository root (default: cwd)") do |value|
    root = value
  end
end.parse!

result = NextGraph::CleanPinAudit.new(root: root).run
puts JSON.pretty_generate(result.report)
exit(result.ok? ? 0 : 1)
