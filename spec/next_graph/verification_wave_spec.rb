# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "json"
require "open3"
require "rbconfig"
require "tmpdir"

RSpec.describe NextGraph::VerificationWave do
  def write(dir, relative, content)
    path = File.join(dir, relative)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, content)
    path
  end

  def repository(slug: "metanorma/metanorma-taste", name: "metanorma-taste",
                 branch: "feat/mxg-stack", paths: [], specs: ["spec/**/*_spec.rb"])
    described_class::Repository.new(
      repository: slug, branch: branch, kind: "taste", paths: paths, specs: specs
    )
  end

  def spec_result(path:, status:, examples: 0, failures: 0, message: nil)
    described_class::SpecResult.new(
      path: path, status: status, examples: examples, failures: failures,
      message: message
    )
  end

  describe "the wave data file" do
    it "lists the stack repositories from MXG-STACK.md plus the runner" do
      wave = described_class::Wave.load
      expect(wave.schema_version).to eq("1")
      expect(wave.updated).to eq("2026-12-30")
      expect(wave.diagnostics).to eq([])
      expect(wave).to be_valid

      stack = File.read(File.join(NextGraph::ROOT, "MXG-STACK.md"))
      slugs = stack.scan(/^\|\s+(metanorma\/[a-z0-9-]+)\s+\|/).flatten.uniq
      expect(slugs).not_to be_empty
      expect(wave.repositories.map(&:repository)).to include(*slugs)
      expect(wave.repository("metanorma/mxg")).not_to be_nil
      expect(wave.repository("metanorma/mxg").kind).to eq("runner")

      wave.repositories.each do |entry|
        expect(entry.branch).to eq("feat/mxg-stack")
        expect(entry.paths).not_to be_empty
        expect(entry.specs).not_to be_empty
        expect(NextGraph::VerificationWave::Repository::KINDS)
          .to include(entry.kind)
      end
      expect(wave.flags).not_to be_empty
    end

    it "reports invalid wave definitions" do
      bad = described_class::Wave.from_yaml(<<~YAML)
        schema_version: "2"
        updated: "2026-12-30"
        repositories:
          - {repository: metanorma/demo, branch: feat/mxg-stack, kind: bogus,
             paths: ["~/demo"], specs: ["spec/**/*_spec.rb"]}
          - {repository: metanorma/demo, branch: feat/mxg-stack, kind: flavor,
             paths: [], specs: ["spec/**/*_spec.rb"]}
      YAML
      codes = bad.diagnostics.map(&:code)
      expect(codes).to include(
        "mxg:verification/unsupported-schema-version",
        "mxg:verification/invalid-wave",
        "mxg:verification/duplicate-repository",
      )
    end

    it "reports a missing or malformed wave file" do
      Dir.mktmpdir("mxg-wave") do |dir|
        expect { described_class::Wave.load(File.join(dir, "missing.yml")) }
          .to raise_error(NextGraph::GraphConfigError, /cannot be read/)
        bad = write(dir, "bad.yml", "repositories: [\n")
        expect { described_class::Wave.load(bad) }
          .to raise_error(NextGraph::GraphConfigError, /invalid verification wave/)
      end
    end
  end

  describe "report aggregation" do
    let(:passing) do
      described_class::RepositoryResult.new(
        repository: "metanorma/metanorma-taste",
        path: "/tmp/metanorma-taste",
        expected_branch: "feat/mxg-stack",
        branch: "feat/mxg-stack",
        commit: "70e9fa6",
        bundle: "ok",
        specs: [spec_result(path: "spec/a_spec.rb", status: "pass",
                            examples: 4)],
        status: "pass",
      )
    end

    let(:failing) do
      described_class::RepositoryResult.new(
        repository: "metanorma/metanorma-iho",
        path: "/tmp/metanorma-iho",
        expected_branch: "feat/mxg-stack",
        branch: "feat/other",
        commit: "37c834c",
        bundle: "ok",
        specs: [
          spec_result(path: "spec/iho_roundtrip_spec.rb", status: "fail",
                      examples: 3, failures: 1,
                      message: "IHO roundtrip fails"),
          spec_result(path: "spec/isodoc/ref_spec.rb", status: "error",
                      examples: 0, failures: 0,
                      message: "LoadError: missing gem"),
        ],
        status: "fail",
      )
    end

    it "aggregates counts and renders JSON and Markdown reports" do
      report = described_class::Report.new(
        results: [passing, failing],
        generated_at: "2026-12-30T04:00:00Z",
        flags: ["IHO docx namespace"],
      )
      expect(report).not_to be_passed
      counts = report.counts
      expect(counts).to eq(
        "repositories" => 2, "passed_repositories" => 1,
        "failed_repositories" => 1, "spec_files" => 3,
        "passed_spec_files" => 1, "examples" => 7, "failures" => 1,
        "pending" => 0, "errors" => 1,
      )
      data = report.to_report
      expect(data["status"]).to eq("fail")
      expect(data["repositories"].map { |item| item["status"] })
        .to eq(%w[pass fail])
      iho = data["repositories"].last
      expect(iho["branch_matches"]).to be(false)
      expect(iho["counts"]["spec_files"]).to eq(2)

      markdown = report.render_markdown
      expect(markdown).to include("# Verification wave report - 2026-12-30T04:00:00Z")
      expect(markdown).to include("Overall: FAIL (1/2 repositories, 1/3 spec files, 7 examples, 1 failures, 1 errors)")
      expect(markdown).to include("feat/other (expected feat/mxg-stack)")
      expect(markdown).to include("`spec/iho_roundtrip_spec.rb`: fail")
      expect(markdown).to include("IHO docx namespace")

      Dir.mktmpdir("mxg-wave-report") do |dir|
        paths = report.write(dir)
        expect(paths.map { |path| File.basename(path) })
          .to eq(%w[report.json report.md])
        loaded = JSON.parse(File.read(File.join(dir, "report.json")))
        expect(loaded["counts"]["examples"]).to eq(7)
        expect(loaded["flags"]).to eq(["IHO docx namespace"])
      end
    end

    it "marks a wave as passed when every repository passed" do
      report = described_class::Report.new(
        results: [passing], generated_at: "2026-12-30T04:00:00Z",
      )
      expect(report).to be_passed
      expect(report.to_report["status"]).to eq("pass")
      expect(report.render_markdown).to include("Overall: PASS (1/1 repositories")
    end

    it "fails a repository whose bundle is missing or whose branch differs" do
      missing_bundle = described_class::RepositoryResult.new(
        repository: "metanorma/metanorma-iso",
        expected_branch: "feat/mxg-stack", branch: "feat/mxg-stack",
        commit: "cb0e12d6", bundle: "missing",
        bundle_message: "bundle check failed",
        specs: [spec_result(path: "spec/sts/sts_spec.rb", status: "pass",
                            examples: 2)],
        status: "pass",
      )
      expect(missing_bundle).not_to be_passed
      expect(missing_bundle.to_report["status"]).to eq("fail")
      expect(failing).not_to be_passed
    end
  end

  describe "runner" do
    it "runs each targeted spec file in its own process and records branch and commit" do
      Dir.mktmpdir("mxg-wave-repo") do |dir|
        Open3.capture3("git", "init", "-q", chdir: dir)
        Open3.capture3("git", "checkout", "-q", "-b", "feat/mxg-stack",
                       chdir: dir)
        write(dir, "spec/unit/sample_spec.rb", <<~RUBY)
          RSpec.describe "wave sample" do
            it "passes" do
              expect(1 + 1).to eq(2)
            end
          end
        RUBY
        write(dir, "spec/unit/other_spec.rb", <<~RUBY)
          RSpec.describe "wave other" do
            it "also passes" do
              expect(true).to be(true)
            end
          end
        RUBY
        # a spec outside the targeted glob is not run
        write(dir, "spec/ignored/no_spec.rb", "raise 'not a spec'\n")
        repo = repository(
          slug: "metanorma/demo", paths: [dir],
          specs: ["spec/unit/**/*_spec.rb"],
        )
        wave = described_class::Wave.new(
          schema_version: "1", updated: "2026-12-30", repositories: [repo]
        )
        runner = described_class::Runner.new(
          wave: wave, root: dir,
          rspec_command: [RbConfig.ruby, "-S", "rspec"],
        )
        report = runner.run(now: Time.utc(2026, 12, 30, 4, 0, 0))
        expect(report).to be_passed
        result = report.results.first
        expect(result.repository).to eq("metanorma/demo")
        expect(result.branch).to eq("feat/mxg-stack")
        expect(result.branch_matches?).to be(true)
        expect(result.commit).to be_nil
        expect(result.bundle).to eq("none")
        expect(result.specs.map(&:path))
          .to eq(%w[spec/unit/other_spec.rb spec/unit/sample_spec.rb])
        expect(result.specs).to all(be_passed)
        expect(result.specs.map(&:examples)).to eq([1, 1])
        expect(report.counts["examples"]).to eq(2)
      end
    end

    it "records a failing spec file and filters spec paths with only:" do
      Dir.mktmpdir("mxg-wave-repo") do |dir|
        Open3.capture3("git", "init", "-q", chdir: dir)
        Open3.capture3("git", "checkout", "-q", "-b", "feat/mxg-stack",
                       chdir: dir)
        write(dir, "spec/unit/failing_spec.rb", <<~RUBY)
          RSpec.describe "wave failing" do
            it "fails" do
              expect(1).to eq(2)
            end
          end
        RUBY
        write(dir, "spec/unit/passing_spec.rb", <<~RUBY)
          RSpec.describe "wave passing" do
            it "passes" do
              expect(1).to eq(1)
            end
          end
        RUBY
        repo = repository(
          slug: "metanorma/demo", paths: [dir],
          specs: ["spec/unit/**/*_spec.rb"],
        )
        wave = described_class::Wave.new(
          schema_version: "1", updated: "2026-12-30", repositories: [repo]
        )
        report = described_class::Runner.new(
          wave: wave, root: dir, only: ["passing"],
          rspec_command: [RbConfig.ruby, "-S", "rspec"],
        ).run
        expect(report).to be_passed
        expect(report.results.first.specs.map(&:path))
          .to eq(["spec/unit/passing_spec.rb"])

        failing_report = described_class::Runner.new(
          wave: wave, root: dir, only: ["failing"],
          rspec_command: [RbConfig.ruby, "-S", "rspec"],
        ).run
        expect(failing_report).not_to be_passed
        spec = failing_report.results.first.specs.first
        expect(spec.status).to eq("fail")
        expect(spec.failures).to eq(1)
        expect(spec.message).to include("wave failing fails")
      end
    end

    it "fails a repository with no local worktree or no matched spec files" do
      Dir.mktmpdir("mxg-wave-root") do |dir|
        missing = repository(
          slug: "metanorma/missing", paths: [File.join(dir, "absent")]
        )
        wave = described_class::Wave.new(
          schema_version: "1", updated: "2026-12-30",
          repositories: [missing],
        )
        report = described_class::Runner.new(
          wave: wave, root: dir,
          rspec_command: [RbConfig.ruby, "-S", "rspec"],
        ).run
        expect(report).not_to be_passed
        expect(report.results.first.message).to include("no local worktree")

        empty = repository(
          slug: "metanorma/empty", paths: [dir],
          specs: ["spec/nothing/**/*_spec.rb"],
        )
        wave = described_class::Wave.new(
          schema_version: "1", updated: "2026-12-30", repositories: [empty],
        )
        empty_report = described_class::Runner.new(
          wave: wave, root: dir,
          rspec_command: [RbConfig.ruby, "-S", "rspec"],
        ).run
        expect(empty_report).not_to be_passed
        expect(empty_report.results.first.message)
          .to include("no targeted spec file matched")
      end
    end
  end
end
