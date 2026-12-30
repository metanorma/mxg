#!/usr/bin/env ruby
# frozen_string_literal: true

# The verification wave (#63): run the targeted spec suites across the mxg
# stack repositories (verification-wave.yml), one spec file per process.
# Each repository's branch, commit, bundle state and rspec summary are
# recorded; the report is written as JSON + Markdown. Nothing is fetched,
# checked out, committed or pushed.
#
#   bundle exec ruby script/verification_wave.rb [--repo SLUG]... [--only PATTERN]...
#       [--limit N] [--install] [--root DIR] [--wave FILE]
#       [--report-dir DIR] [--json]
#
# --repo selects a repository by GitHub slug (metanorma/metanorma-iho) or
# name (metanorma-iho); --only keeps spec files whose relative path contains
# the pattern; --install runs `bundle install` where `bundle check` fails
# (otherwise a missing bundle is reported, never installed).

$LOAD_PATH.unshift(File.expand_path("../lib", __dir__))
require "next_graph"

def option_values(argv, flag)
  values = []
  argv.each_with_index do |arg, index|
    values << argv[index + 1] if arg == flag && argv[index + 1]
  end
  values
end

def option_value(argv, flag)
  index = argv.index(flag)
  index ? argv[index + 1] : nil
end

wave_path = option_value(ARGV, "--wave") ||
            File.join(NextGraph::ROOT, NextGraph::VerificationWave::WAVE_FILE)
root = option_value(ARGV, "--root") || Dir.home
report_dir = option_value(ARGV, "--report-dir") ||
             File.join(NextGraph::ROOT, "verification-report",
                       Time.now.utc.strftime("%Y%m%dT%H%M%SZ"))
limit = option_value(ARGV, "--limit")
limit = limit ? limit.to_i : nil
install = ARGV.include?("--install")
json_output = ARGV.include?("--json")

wave = NextGraph::VerificationWave.load(wave_path)
unless wave.valid?
  wave.diagnostics.each { |diagnostic| puts diagnostic.to_s }
  exit 1
end

repositories = wave.repositories
requested = option_values(ARGV, "--repo")
unless requested.empty?
  selected = requested.filter_map do |slug|
    repo = wave.repository(slug)
    unless repo
      warn "verification_wave: unknown repository #{slug.inspect}"
      exit 1
    end
    repo
  end
  repositories = selected
end

runner = NextGraph::VerificationWave::Runner.new(
  wave: wave, root: root, install: install,
  only: option_values(ARGV, "--only"), limit: limit,
)
report = runner.run(repositories: repositories)
paths = report.write(report_dir)

if json_output
  puts JSON.pretty_generate(report.to_report)
else
  puts report.render_markdown
  puts "report: #{paths.join(', ')}"
end

exit(report.passed? ? 0 : 1)
