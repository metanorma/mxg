#!/usr/bin/env ruby
# frozen_string_literal: true

# Pilot parity leg (#19): build the checked-in pilot fixture site (SPA +
# static) through the real collection pipeline with the parity hook, then
# run `mxg parity` over the built outputs. Exits non-zero on any diagnostic
# or parity failure.
#
#   bundle exec ruby script/pilot_parity.rb [--fixture DIR] [--json]

$LOAD_PATH.unshift(File.expand_path("../lib", __dir__))
require "next_graph"
require "optparse"

options = { fixture: NextGraph::PilotParity::DEFAULT_FIXTURE, json: false }
OptionParser.new do |parser|
  parser.on("--fixture DIR", String,
            "pilot fixture directory (default spec/next_graph/fixtures/parity-pilot)") do |value|
    options[:fixture] = value
  end
  parser.on("--json", "print the JSON report") { options[:json] = true }
end.parse!

result = NextGraph::PilotParity.new(fixture: options[:fixture]).run
puts(options[:json] ? result.render_json : result.summary)
exit(result.passed? ? 0 : 1)
