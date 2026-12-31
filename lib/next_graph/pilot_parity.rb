# frozen_string_literal: true

require "fileutils"
require "json"
require "stringio"
require "tmpdir"

module NextGraph
  # The pilot parity leg (#19): copy the checked-in pilot fixture into a
  # temporary directory, build its site (SPA + static) through the real
  # collection pipeline with the parity hook, then run `mxg parity` over the
  # built outputs. The fixture is self-contained (one IHO document, the
  # collection graph, the site pipeline and the IHO flavor package data), so
  # the leg runs in CI without external pilot sources.
  class PilotParity
    SCHEMA_VERSION = "1"
    DEFAULT_FIXTURE = File.expand_path(
      "../../spec/next_graph/fixtures/parity-pilot", __dir__
    )

    attr_reader :fixture

    def initialize(fixture: DEFAULT_FIXTURE)
      @fixture = File.expand_path(fixture)
    end

    def run
      Dir.mktmpdir("mxg-pilot-parity") do |dir|
        copy_fixture(dir)
        config = File.join(dir, "build.yml")
        started = GraphMetrics.now
        build = Build.new([config], parity: true)
        quiet { build.run }
        duration_ms = GraphMetrics.ms_since(started)
        parity_output, parity_error = run_parity_cli(config)
        bundle = read_bundle(dir)
        GraphPilotParityResult.new(
          fixture: fixture,
          build: build,
          duration_ms: duration_ms,
          parity_output: parity_output,
          parity_error: parity_error,
          site_files: {
            "_site" => count_files(File.join(dir, "_site")),
            "_site-static" => count_files(File.join(dir, "_site-static")),
          },
          redirects: Array(bundle["redirects"]),
          route_aliases: route_aliases(bundle),
        )
      end
    end

    private

    def copy_fixture(dir)
      files = Dir.glob(File.join(fixture, "*"))
      raise GraphConfigError, "pilot fixture not found: #{fixture}" if files.empty?

      FileUtils.cp_r(files, dir)
    end

    def quiet
      original = $stdout
      $stdout = StringIO.new
      yield
    ensure
      $stdout = original
    end

    def run_parity_cli(config)
      original = $stdout
      $stdout = StringIO.new
      begin
        CLI.start(["parity", config])
        [$stdout.string, nil]
      rescue GraphError => e
        [$stdout.string, e]
      ensure
        $stdout = original
      end
    end

    def count_files(root)
      return 0 unless File.directory?(root)

      Dir.glob(File.join(root, "**", "*")).count { |path| File.file?(path) }
    end

    # the built SPA bundle (site-bundle.json), nil when absent
    def read_bundle(dir)
      path = File.join(dir, "_site", "site-bundle.json")
      return {} unless File.file?(path)

      JSON.parse(File.read(path))
    rescue JSON::ParserError
      {}
    end

    # the routes that carry alias paths derived from node aliases (#23)
    def route_aliases(bundle)
      Array(bundle["routes"]).filter_map do |route|
        aliases = Array(route["aliases"]).map(&:to_s).reject(&:empty?)
        next if aliases.empty?

        { "path" => route["path"].to_s, "aliases" => aliases }
      end
    end
  end

  # The outcome of the pilot parity leg: the build status/diagnostics, the
  # built site outputs, the `mxg parity` run and its duration.
  class GraphPilotParityResult
    attr_reader :fixture, :build, :duration_ms, :parity_output, :parity_error,
                :site_files, :redirects, :route_aliases

    def initialize(fixture:, build:, duration_ms:, parity_output:,
                   parity_error:, site_files:, redirects: [],
                   route_aliases: [])
      @fixture = fixture
      @build = build
      @duration_ms = duration_ms
      @parity_output = parity_output
      @parity_error = parity_error
      @site_files = site_files
      @redirects = Array(redirects)
      @route_aliases = Array(route_aliases)
    end

    def parity_passed?
      parity_error.nil?
    end

    def passed?
      build.build_report&.status == "ok" && parity_passed? &&
        build.all_diagnostics.none?(&:error?)
    end

    def report
      {
        "schema_version" => PilotParity::SCHEMA_VERSION,
        "fixture" => fixture,
        "passed" => passed?,
        "duration_ms" => duration_ms,
        "status" => build.build_report&.status,
        "artifacts" => build.artifacts.map do |artifact|
          {
            "id" => artifact.id, "kind" => artifact.kind,
            "destination" => artifact.destination,
            "files" => artifact.files.size,
          }
        end,
        "site_files" => site_files,
        "redirects" => redirects,
        "route_aliases" => route_aliases,
        "parity" => {
          "passed" => parity_passed?,
          "output" => parity_output.to_s.strip,
          "error" => parity_error&.message,
        }.compact,
        "diagnostics" => GraphDiagnosticReport.diagnostic_reports(
          build.all_diagnostics
        ),
      }
    end

    def render_json
      JSON.pretty_generate(report)
    end

    def summary
      artifacts = build.artifacts.map(&:id).join(", ")
      "pilot parity: #{passed? ? 'ok' : 'failed'} (#{artifacts}; " \
        "#{parity_output.to_s.strip}; #{duration_ms.round(0)} ms)"
    end
  end
end
