# frozen_string_literal: true

require "json"
require "open3"
require "rbconfig"
require "time"
require "fileutils"
require "psych"
require "lutaml/model"

module NextGraph
  # The verification wave (#63): the 2026-12-30 gate's per-repository
  # verification across the mxg stack. The wave is data
  # (`verification-wave.yml`): every repository, its expected branch, its
  # local worktree path candidates and the targeted spec globs. Nothing is
  # checked out, pushed or committed: for each repository the Runner records
  # the local path, branch and commit, checks the bundle (`bundle check`;
  # `bundle install` only when explicitly asked), runs each targeted spec
  # file in its own process with the rspec JSON formatter and aggregates the
  # pass/fail counts into a `Report` (JSON and Markdown).
  class VerificationWave
    SCHEMA_VERSION = "1"
    WAVE_FILE = "verification-wave.yml"

    class << self
      # load the wave definition file (verification-wave.yml)
      def load(path = File.join(NextGraph::ROOT, WAVE_FILE))
        Wave.load(path)
      end
    end

    # One repository of the wave: the GitHub slug, the expected branch, the
    # pull request carrying the stack branch, the kind of repository and the
    # local path candidates with the targeted spec globs (relative to the
    # repository root).
    class Repository < Lutaml::Model::Serializable
      KINDS = %w[core flavor taste runner].freeze

      attribute :repository, :string
      attribute :branch, :string
      attribute :pull_request, :string
      attribute :kind, :string, default: "flavor"
      attribute :paths, :string, collection: true, default: -> { [] }
      attribute :specs, :string, collection: true, default: -> { [] }

      key_value do
        map "repository", to: :repository
        map "branch", to: :branch
        map "pull_request", to: :pull_request
        map "kind", to: :kind
        map "paths", to: :paths
        map "specs", to: :specs
      end

      def name
        repository.to_s.split("/").last.to_s
      end

      def rejection_diagnostic
        return "repository is missing" if repository.to_s.strip.empty?
        return "repository #{repository.inspect} has no branch" if branch.to_s.strip.empty?
        unless KINDS.include?(kind.to_s)
          return "repository #{repository.inspect} has unknown kind #{kind.inspect} " \
                 "(expected #{KINDS.join(', ')})"
        end
        if Array(paths).empty?
          return "repository #{repository.inspect} declares no local path candidate"
        end
        if Array(specs).empty?
          return "repository #{repository.inspect} declares no targeted spec glob"
        end

        nil
      end
    end

    # The wave definition file (verification-wave.yml): the schema version,
    # the update date, the repositories in wave order and the known
    # post-migration flags the gate closes.
    class Wave < Lutaml::Model::Serializable
      attribute :schema_version, :string, default: SCHEMA_VERSION
      attribute :updated, :string
      attribute :repositories, Repository, collection: true, default: -> { [] }
      attribute :flags, :string, collection: true, default: -> { [] }

      key_value do
        map "schema_version", to: :schema_version
        map "updated", to: :updated
        map "repositories", to: :repositories
        map "flags", to: :flags
      end

      attr_accessor :source_path

      def self.load(path = File.join(NextGraph::ROOT, WAVE_FILE))
        expanded = File.expand_path(path.to_s)
        wave = from_yaml(File.read(expanded))
        wave.source_path = expanded
        wave
      rescue SystemCallError => e
        raise GraphConfigError.new(
          "verification wave cannot be read: #{path}: #{e.message}",
          origin: GraphOrigin.new(path: File.expand_path(path.to_s))
        )
      rescue Psych::SyntaxError => e
        raise GraphConfigError.new(
          "invalid verification wave YAML: #{e.problem} (line #{e.line})",
          origin: GraphOrigin.new(path: File.expand_path(path.to_s), line: e.line)
        )
      rescue Lutaml::Model::Error => e
        raise GraphConfigError.new(
          "invalid verification wave: #{e.message}",
          origin: GraphOrigin.new(path: File.expand_path(path.to_s))
        )
      end

      def repository(slug)
        Array(repositories).find do |item|
          item.repository.to_s == slug.to_s || item.name == slug.to_s
        end
      end

      def diagnostics
        diagnostics = []
        origin = GraphOrigin.new(path: source_path || WAVE_FILE)
        unless schema_version.is_a?(String) && schema_version == SCHEMA_VERSION
          diagnostics << GraphDiagnostic.error(
            "unsupported schema_version #{schema_version.inspect} " \
            "(this runner supports #{SCHEMA_VERSION.inspect})",
            code: "mxg:verification/unsupported-schema-version", origin: origin
          )
        end
        if Array(repositories).empty?
          diagnostics << GraphDiagnostic.error(
            "verification wave declares no repositories",
            code: "mxg:verification/invalid-wave", origin: origin
          )
        end
        seen = []
        Array(repositories).each do |repository|
          message = repository.rejection_diagnostic
          if message
            diagnostics << GraphDiagnostic.error(
              message, code: "mxg:verification/invalid-wave", origin: origin
            )
          end
          next if repository.repository.to_s.strip.empty?

          if seen.include?(repository.repository)
            diagnostics << GraphDiagnostic.error(
              "repository #{repository.repository.inspect} is declared twice",
              code: "mxg:verification/duplicate-repository", origin: origin
            )
          end
          seen << repository.repository
        end
        diagnostics
      end

      def valid?
        diagnostics.none?(&:error?)
      end
    end

    # The result of one spec file run: the rspec JSON summary and whether
    # the file passed (no failures, no errors outside examples, exit 0),
    # failed (spec failures) or errored (the process could not run or its
    # output was not an rspec JSON report).
    class SpecResult
      STATUSES = %w[pass fail error].freeze

      attr_reader :path, :examples, :failures, :pending, :errors_outside,
                  :duration, :status, :message

      def initialize(path:, status:, examples: 0, failures: 0, pending: 0,
                     errors_outside: 0, duration: 0.0, message: nil)
        @path = path.to_s
        @status = status.to_s
        @examples = examples.to_i
        @failures = failures.to_i
        @pending = pending.to_i
        @errors_outside = errors_outside.to_i
        @duration = duration.to_f
        @message = message
      end

      def passed?
        status == "pass"
      end

      def to_report
        {
          "path" => path,
          "status" => status,
          "examples" => examples,
          "failures" => failures,
          "pending" => pending,
          "errors_outside" => errors_outside,
          "duration" => duration,
          "message" => message,
        }.compact
      end
    end

    # The result of one repository's verification: the local worktree, the
    # expected and actual branch/commit, the bundle state and every spec
    # file's result.
    class RepositoryResult
      BUNDLE_STATES = %w[ok installed missing failed none].freeze

      attr_reader :repository, :path, :expected_branch, :branch, :commit,
                  :bundle, :bundle_message, :specs, :status, :message

      def initialize(repository:, path: nil, expected_branch: nil,
                     branch: nil, commit: nil, bundle: "none",
                     bundle_message: nil, specs: [], status: "pass",
                     message: nil)
        @repository = repository.to_s
        @path = path
        @expected_branch = expected_branch
        @branch = branch
        @commit = commit
        @bundle = bundle.to_s
        @bundle_message = bundle_message
        @specs = Array(specs)
        @status = status.to_s
        @message = message
      end

      def passed?
        status == "pass" && specs.all?(&:passed?) &&
          bundle != "failed" && bundle != "missing" &&
          branch_matches?
      end

      def branch_matches?
        expected_branch.to_s.empty? || branch.to_s == expected_branch.to_s
      end

      def counts
        specs.each_with_object(
          { "spec_files" => specs.size, "passed_files" => specs.count(&:passed?),
            "examples" => 0, "failures" => 0, "pending" => 0, "errors" => 0,
            "duration" => 0.0 }
        ) do |spec, total|
          total["examples"] += spec.examples
          total["failures"] += spec.failures
          total["pending"] += spec.pending
          total["errors"] += 1 if spec.status == "error"
          total["duration"] += spec.duration
        end
      end

      def to_report
        {
          "repository" => repository,
          "status" => passed? ? "pass" : "fail",
          "path" => path,
          "expected_branch" => expected_branch,
          "branch" => branch,
          "branch_matches" => branch_matches?,
          "commit" => commit,
          "bundle" => bundle,
          "bundle_message" => bundle_message,
          "message" => message,
          "counts" => counts,
          "specs" => specs.map(&:to_report),
        }.compact
      end

      def failures
        specs.reject(&:passed?)
      end
    end

    # The aggregated wave report: every repository result, the known
    # post-migration flags and the overall status (pass only when every
    # repository passed).
    class Report
      attr_reader :schema_version, :generated_at, :results, :flags

      def initialize(results:, generated_at:, schema_version: SCHEMA_VERSION,
                     flags: [])
        @schema_version = schema_version
        @generated_at = generated_at
        @results = Array(results)
        @flags = Array(flags)
      end

      def passed?
        results.all?(&:passed?)
      end

      def counts
        results.each_with_object(
          { "repositories" => results.size,
            "passed_repositories" => results.count(&:passed?),
            "failed_repositories" => results.count { |result| !result.passed? },
            "spec_files" => 0, "passed_spec_files" => 0, "examples" => 0,
            "failures" => 0, "pending" => 0, "errors" => 0 }
        ) do |result, total|
          counts = result.counts
          total["spec_files"] += counts["spec_files"]
          total["passed_spec_files"] += counts["passed_files"]
          total["examples"] += counts["examples"]
          total["failures"] += counts["failures"]
          total["pending"] += counts["pending"]
          total["errors"] += counts["errors"]
        end
      end

      def to_report
        {
          "schema_version" => schema_version,
          "generated_at" => generated_at,
          "status" => passed? ? "pass" : "fail",
          "counts" => counts,
          "flags" => flags,
          "repositories" => results.map(&:to_report),
        }.compact
      end

      def render_markdown
        lines = ["# Verification wave report - #{generated_at}", ""]
        summary = counts
        lines << "Overall: #{passed? ? 'PASS' : 'FAIL'} " \
                 "(#{summary['passed_repositories']}/#{summary['repositories']} repositories, " \
                 "#{summary['passed_spec_files']}/#{summary['spec_files']} spec files, " \
                 "#{summary['examples']} examples, #{summary['failures']} failures, " \
                 "#{summary['errors']} errors)"
        lines << ""
        lines << "| Repository | Branch | Commit | Bundle | Spec files | Examples | Failures | Status |"
        lines << "|---|---|---|---|---|---|---|---|"
        results.each do |result|
          counts = result.counts
          lines << [
            result.repository,
            result.branch_matches? ? result.branch.to_s : "#{result.branch} (expected #{result.expected_branch})",
            result.commit.to_s,
            result.bundle,
            "#{counts['passed_files']}/#{counts['spec_files']}",
            counts["examples"],
            counts["failures"],
            result.passed? ? "pass" : "fail",
          ].join(" | ").then { |row| "| #{row} |" }
        end
        failures = results.reject(&:passed?)
        unless failures.empty?
          lines << ""
          lines << "## Failures"
          failures.each do |result|
            lines << ""
            lines << "### #{result.repository} (#{result.commit})"
            lines << ""
            lines << "- branch: #{result.branch.inspect} (expected #{result.expected_branch.inspect})" unless result.branch_matches?
            lines << "- bundle: #{result.bundle}#{result.bundle_message ? " (#{result.bundle_message})" : ''}" if %w[missing failed].include?(result.bundle)
            lines << "- #{result.message}" if result.message
            result.failures.each do |spec|
              detail = spec.message ? " — #{spec.message}" : ""
              lines << "- `#{spec.path}`: #{spec.status} " \
                       "(#{spec.examples} examples, #{spec.failures} failures)#{detail}"
            end
          end
        end
        unless flags.empty?
          lines << ""
          lines << "## Known flags"
          lines << ""
          flags.each { |flag| lines << "- #{flag}" }
        end
        "#{lines.join("\n")}\n"
      end

      def write(dir)
        FileUtils.mkdir_p(dir)
        json_path = File.join(dir, "report.json")
        markdown_path = File.join(dir, "report.md")
        File.write(json_path, "#{JSON.pretty_generate(to_report)}\n")
        File.write(markdown_path, render_markdown)
        [json_path, markdown_path]
      end
    end

    # Runs the wave over the repositories whose local worktree exists.
    # Nothing is fetched, checked out, committed or pushed; the only write is
    # the report directory. `bundle install` runs only with install: true.
    class Runner
      DEFAULT_TIMEOUT = 3600

      attr_reader :wave, :root, :install, :only, :limit, :timeout,
                  :rspec_command

      # root: the directory relative path candidates resolve against (the
      # home directory by default); only: substring filters on spec paths;
      # limit: maximum spec files per repository (nil = all)
      def initialize(wave:, root: Dir.home, install: false, only: [],
                     limit: nil, timeout: DEFAULT_TIMEOUT, rspec_command: nil)
        @wave = wave
        @root = File.expand_path(root.to_s)
        @install = install == true
        @only = Array(only).map(&:to_s).reject(&:empty?)
        @limit = limit
        @timeout = timeout
        @rspec_command = rspec_command
      end

      def run(now: Time.now.utc, repositories: nil)
        selected = Array(repositories).empty? ? Array(wave.repositories) : repositories
        results = selected.map { |repository| run_repository(repository) }
        Report.new(results: results, generated_at: now.utc.iso8601,
                   flags: wave.flags)
      end

      def run_repository(repository)
        path = resolve_path(repository)
        return missing_result(repository) if path.nil?

        branch, commit = git_state(path)
        bundle, bundle_message = check_bundle(path)
        files = resolve_specs(path, repository)
        if files.empty?
          return RepositoryResult.new(
            repository: repository.repository,
            path: path,
            expected_branch: repository.branch,
            branch: branch,
            commit: commit,
            bundle: bundle,
            bundle_message: bundle_message,
            status: "fail",
            message: "no targeted spec file matched #{Array(repository.specs).join(', ')}",
          )
        end
        specs = files.map { |relative| run_spec(path, relative) }
        RepositoryResult.new(
          repository: repository.repository,
          path: path,
          expected_branch: repository.branch,
          branch: branch,
          commit: commit,
          bundle: bundle,
          bundle_message: bundle_message,
          specs: specs,
          status: specs.all?(&:passed?) ? "pass" : "fail",
        )
      end

      private

      def resolve_path(repository)
        Array(repository.paths).each do |candidate|
          expanded = candidate.to_s.start_with?("~") ?
            File.expand_path(candidate.to_s) :
            File.expand_path(candidate.to_s, root)
          return expanded if File.directory?(expanded)
        end
        nil
      end

      def missing_result(repository)
        RepositoryResult.new(
          repository: repository.repository,
          expected_branch: repository.branch,
          bundle: "none",
          status: "fail",
          message: "no local worktree at #{Array(repository.paths).join(', ')}",
        )
      end

      def git_state(path)
        branch = capture_ok("git", "-C", path, "branch", "--show-current")
        commit = capture_ok("git", "-C", path, "rev-parse", "--short", "HEAD")
        [branch.nil? ? "" : branch.strip,
         commit.nil? || commit.strip.empty? ? nil : commit.strip]
      end

      def check_bundle(path)
        gemfile = File.join(path, "Gemfile")
        return ["none", nil] unless File.file?(gemfile)

        return ["ok", nil] if system_exit?(path, "bundle", "check")
        unless install
          return ["missing", "bundle check failed (run with --install to resolve)"]
        end

        _out, err, status = capture(path, "bundle", "install")
        status.success? ? ["installed", nil] :
          ["failed", truncate(err.to_s.strip)]
      rescue SystemCallError => e
        ["failed", truncate(e.message)]
      end

      def system_exit?(path, *command)
        _out, _err, status = capture(path, *command)
        status.success?
      rescue SystemCallError
        false
      end

      def resolve_specs(path, repository)
        files = Array(repository.specs).flat_map do |glob|
          Dir.glob(File.join(path, glob.to_s))
        end.select { |file| File.file?(file) }
        files = files.select do |file|
          relative = file.delete_prefix("#{path}/")
          only.empty? || only.any? { |pattern| relative.include?(pattern) }
        end
        files = files.sort.uniq
        files = files.first(limit.to_i) if limit
        files.map { |file| file.delete_prefix("#{path}/") }
      end

      def run_spec(path, relative)
        command = rspec_command || default_rspec_command(path)
        out, err, status = capture(path, *command, relative, "--format", "json",
                                   timeout: timeout)
        data = parse_report(out)
        return error_result(relative, status, out, err) if data.nil?

        summary = data["summary"] || {}
        failures = summary["failure_count"].to_i
        errors = summary["errors_outside_of_examples_count"].to_i
        outcome = if failures.positive? then "fail"
                  elsif errors.positive? || !status.success? then "error"
                  else "pass"
                  end
        SpecResult.new(
          path: relative,
          status: outcome,
          examples: summary["example_count"],
          failures: failures,
          pending: summary["pending_count"],
          errors_outside: errors,
          duration: summary["duration"],
          message: failure_messages(data, err),
        )
      rescue SystemCallError => e
        SpecResult.new(path: relative, status: "error",
                       message: truncate(e.message))
      end

      def default_rspec_command(path)
        if File.file?(File.join(path, "Gemfile"))
          ["bundle", "exec", "rspec"]
        else
          [RbConfig.ruby, "-S", "rspec"]
        end
      end

      def parse_report(stdout)
        text = stdout.to_s.strip
        return nil if text.empty?

        # rspec --format json prints the report object as the last JSON line
        candidate = text.lines.reverse.find { |line| line.strip.start_with?("{") }
        return nil unless candidate

        JSON.parse(candidate)
      rescue JSON::ParserError
        nil
      end

      def failure_messages(data, stderr)
        examples = Array(data["examples"]).reject do |example|
          example["status"].to_s == "passed"
        end
        details = examples.map do |example|
          exception = example["exception"] || {}
          message = exception["message"].to_s.lines.first.to_s.strip
          "#{example['full_description']}: #{exception['class']}: #{message}"
        end
        details = details.first(5)
        stderr_text = stderr.to_s.strip
        if details.empty? && !stderr_text.empty?
          return truncate(stderr_text)
        end
        details.empty? ? nil : truncate(details.join("; "))
      end

      def error_result(relative, _status, out, err)
        message = if err.to_s.strip.empty?
                    out.to_s.strip.empty? ? "rspec produced no JSON report" : truncate(out.to_s)
                  else
                    truncate(err.to_s)
                  end
        SpecResult.new(
          path: relative,
          status: "error",
          message: message,
        )
      end

      def capture_ok(*command)
        out, _err, status = capture(Dir.pwd, *command)
        status.success? ? out : nil
      rescue SystemCallError
        nil
      end

      def capture(path, *command, timeout: nil)
        if timeout
          deadline = Time.now + timeout
          result = Open3.popen3(*command, chdir: path) do |stdin, stdout, stderr, thread|
            stdin.close
            out_reader = Thread.new { stdout.read }
            err_reader = Thread.new { stderr.read }
            remaining = [deadline - Time.now, 0.1].max
            unless thread.join(remaining)
              kill_process(thread.pid)
              thread.join
              out = out_reader.value.to_s
              err = err_reader.value.to_s
              err = "#{err}\ntimed out after #{timeout}s".strip
              return [out, err, TimeoutStatus.new(false)]
            end
            [out_reader.value.to_s, err_reader.value.to_s, thread.value]
          end
          result
        else
          Open3.capture3(*command, chdir: path)
        end
      end

      def kill_process(pid)
        Process.kill("TERM", pid)
        sleep 0.2
        Process.kill("KILL", pid)
      rescue Errno::ESRCH, Errno::EPERM
        nil
      end

      # a Process::Status stand-in for a killed spec process
      class TimeoutStatus
        def initialize(success)
          @success = success
        end

        def success?
          @success
        end
      end

      def truncate(text, limit = 500)
        value = text.to_s.strip
        value.length > limit ? "#{value[0, limit]}…" : value
      end
    end
  end
end
