# frozen_string_literal: true

require "fileutils"
require "json"
require "stringio"

module NextGraph
  # The synthetic corpus benchmark (#36): generate a composed configuration
  # with `pages` documents across `versions` editions, build it cold, edit
  # one page, rebuild incrementally (cache hits on every untouched target),
  # rebuild clean and compare the artifacts byte-for-byte, then evaluate
  # both builds against a GraphBudget policy (cold-build and
  # incremental-edit limits).
  #
  # Every page runs the same datastruct → files pipeline, so the benchmark
  # measures the runner's graph, cache and write overhead rather than the
  # document compilers. `script/bench_corpus.rb` runs it from the command
  # line; the default policy matches the #36 targets (cold build ≤ 2.0 s,
  # one-page edit ≤ 200 ms).
  class GraphCorpusBenchmark
    SCHEMA_VERSION = "1"
    DEFAULT_PAGES = 1000
    DEFAULT_VERSIONS = 2
    DEFAULT_COLD_BUILD_MS = 2000
    DEFAULT_INCREMENTAL_MS = 200

    attr_reader :dir, :pages, :versions, :budget, :cache

    def self.default_budget
      GraphBudget.new(
        schema_version: GraphBudget::SCHEMA_VERSION,
        cold_build_ms: DEFAULT_COLD_BUILD_MS,
        incremental_ms: DEFAULT_INCREMENTAL_MS,
      )
    end

    def initialize(dir:, pages: DEFAULT_PAGES, versions: DEFAULT_VERSIONS,
                   budget: nil, cache: true)
      @dir = File.expand_path(dir)
      @pages = Integer(pages)
      @versions = Integer(versions)
      raise ArgumentError, "pages must be positive" unless @pages.positive?
      raise ArgumentError, "versions must be positive" unless @versions.positive?

      @budget = budget || self.class.default_budget
      @cache = cache != false
    end

    def input_path
      File.join(@dir, "input.yml")
    end

    def out_root
      File.join(@dir, "out")
    end

    def clean_out_root
      File.join(@dir, "clean-out")
    end

    # write the synthetic pages and the composed configuration
    def generate
      FileUtils.mkdir_p(File.join(@dir, "pages"))
      write_pages
      write_config
      input_path
    end

    # generate, prime the engine (gem/processor loading, reported as
    # startup_ms and excluded from the build budgets), build cold, edit one
    # page, build incrementally, build clean and evaluate both builds
    # against the budget policy
    def run
      generate
      startup_ms = prime_engine
      reset_outputs
      cold = run_build(out_root: out_root)
      edit_page(first_page)
      incremental = run_build(out_root: out_root)
      incremental_checksums = artifact_checksums(incremental)
      clean = run_build(out_root: clean_out_root, cache: false)
      identical = incremental_checksums == artifact_checksums(clean)
      harness = GraphBudgetHarness.new(budget: @budget)
      GraphCorpusBenchmarkResult.new(
        pages: @pages,
        versions: @versions,
        edited: first_page[:file],
        startup_ms: startup_ms,
        cold_build: cold,
        cold_evaluation: harness.evaluate_build(cold.build_report),
        incremental_build: incremental,
        incremental_evaluation: harness.evaluate_build(incremental.build_report),
        identical: identical,
      )
    end

    # the generated pages: index, edition version, id and relative file
    def page_entries
      @page_entries ||= (0...@pages).map do |index|
        number = index + 1
        id = "page-#{format('%04d', number)}"
        version = (index % @versions) + 1
        {
          index: index, version: version, id: id,
          file: "pages/v#{version}/#{id}.yaml"
        }
      end
    end

    private

    # load the gem/processor/action code once before the cold build so the
    # build budgets measure the build, not interpreter startup
    def prime_engine
      started = GraphMetrics.now
      NextGraph::Processor.implementations
      GraphResolver.new([input_path])
      GraphMetrics.ms_since(started)
    end

    def first_page
      page_entries.first
    end

    def write_pages
      page_entries.each do |entry|
        path = File.join(@dir, entry[:file])
        FileUtils.mkdir_p(File.dirname(path))
        File.write(path, page_content(entry))
      end
    end

    def edit_page(entry)
      File.write(File.join(@dir, entry[:file]), page_content(entry, " edited"))
    end

    def page_content(entry, suffix = "")
      <<~YAML
        title: #{entry[:id]}
        version: #{entry[:version]}
        value: #{entry[:index] + 1}
        body: synthetic page #{entry[:index] + 1}#{suffix}
      YAML
    end

    def write_config
      File.write(File.join(@dir, "input.yml"), input_yaml)
      File.write(File.join(@dir, "processes.yml"), processes_yaml)
      File.write(File.join(@dir, "output.yml"), output_yaml)
    end

    def input_yaml
      lines = page_entries.map do |entry|
        "  - {id: source-#{entry[:id]}, file: #{entry[:file]}, kind: file:yaml}"
      end
      "schema_version: \"1\"\nid: corpus-benchmark\n" \
        "data_sources:\n#{lines.join("\n")}\n"
    end

    def processes_yaml
      models = page_entries.map do |entry|
        "  - {id: model-#{entry[:id]}, kind: file:metanorma+adoc}"
      end
      processes = page_entries.map do |entry|
        "  - id: render-#{entry[:id]}\n" \
          "    processor: datastruct\n" \
          "    method: data2text\n" \
          "    input: {data: source-#{entry[:id]}}\n" \
          "    output: model-#{entry[:id]}"
      end
      "schema_version: \"1\"\nid: corpus-benchmark-processes\n" \
        "models:\n#{models.join("\n")}\n" \
        "processes:\n#{processes.join("\n")}\n"
    end

    def output_yaml
      outputs = page_entries.map do |entry|
        "  - id: #{entry[:id]}\n" \
          "    processor: files\n" \
          "    method: write\n" \
          "    input: {model: model-#{entry[:id]}}\n" \
          "    args:\n" \
          "      destination: pages/#{entry[:id]}"
      end
      "schema_version: \"1\"\nid: corpus-benchmark-outputs\n" \
        "outputs:\n#{outputs.join("\n")}\n"
    end

    def reset_outputs
      FileUtils.rm_rf(File.join(@dir, "build"))
      FileUtils.rm_rf(out_root)
      FileUtils.rm_rf(clean_out_root)
    end

    def run_build(out_root:, cache: true)
      build = Build.new([input_path], out_root: out_root, cache: cache)
      quiet { build.run }
      build
    end

    def quiet
      original = $stdout
      $stdout = StringIO.new
      yield
    ensure
      $stdout = original
    end

    def artifact_checksums(build)
      build.artifacts.map { |artifact| [artifact.id.to_s, artifact.checksum] }.sort
    end
  end

  # The outcome of a corpus benchmark run: the cold build, the incremental
  # build after a one-page edit, the clean reference build (byte-identical
  # check) and both budget evaluations.
  class GraphCorpusBenchmarkResult
    attr_reader :pages, :versions, :edited, :startup_ms, :cold_build,
                :cold_evaluation, :incremental_build, :incremental_evaluation,
                :identical

    def initialize(pages:, versions:, edited:, startup_ms:, cold_build:,
                   cold_evaluation:, incremental_build:,
                   incremental_evaluation:, identical:)
      @pages = pages
      @versions = versions
      @edited = edited
      @startup_ms = startup_ms
      @cold_build = cold_build
      @cold_evaluation = cold_evaluation
      @incremental_build = incremental_build
      @incremental_evaluation = incremental_evaluation
      @identical = identical == true
    end

    def identical?
      @identical == true
    end

    def cold_ms
      cold_build.build_report&.duration_ms
    end

    def incremental_ms
      incremental_build.build_report&.duration_ms
    end

    # the targets the one-page edit rebuilt (the page's process plus its
    # output; every other target served a cache hit)
    def built_on_edit
      incremental_build.executor.steps.select { |step| step.status == "built" }
                        .map { |step| step.target.to_s }.sort
    end

    def cached_on_edit
      incremental_build.executor.steps.count { |step| step.status == "cached" }
    end

    def passed?
      identical? && cold_evaluation.passed? && incremental_evaluation.passed?
    end

    def report
      {
        "schema_version" => GraphCorpusBenchmark::SCHEMA_VERSION,
        "pages" => pages,
        "versions" => versions,
        "edited" => edited,
        "startup_ms" => startup_ms,
        "identical" => identical?,
        "passed" => passed?,
        "cold" => run_report(cold_build, cold_evaluation),
        "incremental" => run_report(incremental_build, incremental_evaluation).merge(
          "edited" => edited,
          "built_on_edit" => built_on_edit,
        ),
      }
    end

    def render_json
      JSON.pretty_generate(report)
    end

    private

    def run_report(build, evaluation)
      report = build.build_report
      steps = report ? report.steps : []
      {
        "duration_ms" => report&.duration_ms,
        "status" => evaluation.result.status,
        "steps" => steps.size,
        "built" => steps.count { |step| step.status == "built" },
        "cached" => steps.count { |step| step.status == "cached" },
        "sources" => steps.count { |step| step.status == "source" },
        "violations" => evaluation.result.violations.map(&:code),
        "budget" => evaluation.report,
      }
    end
  end
end
