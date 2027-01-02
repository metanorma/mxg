# frozen_string_literal: true

require "time"
require "lutaml/model"

module NextGraph
  # Continuous conformance (#54): conformance classes ship runnable test
  # kits — typed requirements, tests, evidence and modality nodes — and a
  # runner validates a corpus against them, reporting per-requirement
  # status.
  #
  # A `Kit` (loadable from YAML) declares `Modality` nodes, `Requirement`s
  # and runnable `Test`s (an evaluator id plus its input); `Evidence`
  # records the observed result of a test. `ConformanceRunner#run` also
  # traverses the node graph: NodeContract/GraphObject nodes of kinds
  # requirement / test / evidence / modality (and their conformance-*
  # variants) contribute typed records, and builder diagnostics (e.g. the
  # GraphParity checks) can be evaluated with the `diagnostics-clean`
  # evaluator.
  #
  # Each requirement gets a typed `RequirementStatus` (pass / fail /
  # incomplete) and typed GraphDiagnostic findings; the whole run is a
  # `Run` (conformant / nonconformant). `Schedule` (interval or 5-field
  # cron) and `Service` provide the standing validation loop: `Service#tick`
  # runs every due schedule and records its `RunState`.
  class ConformanceRunner
    SCHEMA_VERSION = "1"
    OUTCOMES = %w[pass fail error].freeze
    TEST_OUTCOMES = %w[pass fail error missing].freeze
    REQUIREMENT_STATUSES = %w[pass fail incomplete].freeze

    # A typed modality node: the evaluation modality a requirement is
    # tested under (declared as data alongside the kit).
    class Modality < Lutaml::Model::Serializable
      attribute :id, :string
      attribute :name, :string
      attribute :description, :string

      key_value do
        map "id", to: :id
        map "name", to: :name
        map "description", to: :description
      end

      def to_report
        { "id" => id, "name" => name, "description" => description }.compact
      end
    end

    # One conformance requirement of a conformance class.
    class Requirement < Lutaml::Model::Serializable
      attribute :id, :string
      attribute :title, :string
      attribute :conformance_class, :string
      attribute :statement, :string
      attribute :modality, :string
      attribute :tests, :string, collection: true

      key_value do
        map "id", to: :id
        map "title", to: :title
        map "class", to: :conformance_class
        map "statement", to: :statement
        map "modality", to: :modality
        map "tests", to: :tests
      end

      def to_report
        {
          "id" => id,
          "title" => title,
          "class" => conformance_class,
          "statement" => statement,
          "modality" => modality,
          "tests" => Array(tests),
        }.compact
      end
    end

    # One runnable test of a test kit: it verifies a requirement through an
    # evaluator (`evaluator` names a registered Evaluator; default
    # "status") with an evaluator-specific input.
    class Test < Lutaml::Model::Serializable
      attribute :id, :string
      attribute :requirement_id, :string
      attribute :kit, :string
      attribute :evaluator, :string
      attribute :input, :string

      key_value do
        map "id", to: :id
        map "requirement", to: :requirement_id
        map "kit", to: :kit
        map "evaluator", to: :evaluator
        map "input", to: :input
      end

      def evaluator_id
        value = evaluator.to_s
        value.empty? ? "status" : value
      end

      def to_report
        {
          "id" => id,
          "requirement" => requirement_id,
          "kit" => kit,
          "evaluator" => evaluator_id,
          "input" => input,
        }.compact
      end
    end

    # One piece of conformance evidence: the observed result of a test,
    # optionally bound to an artifact digest.
    class Evidence < Lutaml::Model::Serializable
      attribute :id, :string
      attribute :test_id, :string
      attribute :requirement_id, :string
      attribute :status, :string
      attribute :artifact_path, :string
      attribute :artifact_sha256, :string
      attribute :produced_at, :string
      attribute :produced_by, :string

      key_value do
        map "id", to: :id
        map "test", to: :test_id
        map "requirement", to: :requirement_id
        map "status", to: :status
        map "artifact", to: :artifact_path
        map "artifact_sha256", to: :artifact_sha256
        map "produced_at", to: :produced_at
        map "produced_by", to: :produced_by
      end

      def to_report
        {
          "id" => id,
          "test" => test_id,
          "requirement" => requirement_id,
          "status" => status,
          "artifact" => artifact_path,
          "artifact_sha256" => artifact_sha256,
          "produced_at" => produced_at,
          "produced_by" => produced_by,
        }.compact
      end
    end

    # A conformance evidence file: a list of Evidence records as YAML or
    # JSON (`schema_version` + `evidence`), loaded by the conformance CLI
    # wrapper into a StaticEvidenceSource.
    class EvidenceFile < Lutaml::Model::Serializable
      attribute :schema_version, :string
      attribute :evidence, Evidence, collection: true

      key_value do
        map "schema_version", to: :schema_version
        map "evidence", to: :evidence
      end

      def self.load_file(path)
        from_yaml(File.read(path))
      end
    end

    # A runnable conformance test kit: its modalities, requirements and
    # tests, loaded from YAML (or constructed directly).
    class Kit < Lutaml::Model::Serializable
      attribute :schema_version, :string
      attribute :id, :string
      attribute :title, :string
      attribute :modalities, Modality, collection: true
      attribute :requirements, Requirement, collection: true
      attribute :tests, Test, collection: true

      key_value do
        map "schema_version", to: :schema_version
        map "id", to: :id
        map "title", to: :title
        map "modalities", to: :modalities
        map "requirements", to: :requirements
        map "tests", to: :tests
      end

      def self.load_file(path)
        from_yaml(File.read(path))
      end

      def to_report
        {
          "id" => id,
          "title" => title,
          "modalities" => modalities.map(&:to_report),
          "requirements" => requirements.map(&:to_report),
          "tests" => tests.map(&:to_report),
        }.compact
      end
    end

    # A 5-field cron expression (minute hour day-of-month month
    # day-of-week), supporting lists, ranges and steps, evaluated in UTC.
    class Cron
      attr_reader :minutes, :hours, :days, :months, :weekdays

      def self.parse(expression)
        parts = expression.to_s.strip.split(/\s+/)
        unless parts.size == 5
          raise ArgumentError,
                "cron expression must have 5 fields (minute hour day month weekday): #{expression.inspect}"
        end

        new(
          minutes: parse_field(parts[0], 0, 59),
          hours: parse_field(parts[1], 0, 23),
          days: parse_field(parts[2], 1, 31),
          months: parse_field(parts[3], 1, 12),
          weekdays: parse_field(parts[4], 0, 7).map { |day| day == 7 ? 0 : day }.uniq.sort,
          days_any: parts[2].strip == "*",
          weekdays_any: parts[4].strip == "*",
        )
      end

      def self.parse_field(field, minimum, maximum)
        text = field.to_s.strip
        raise ArgumentError, "empty cron field" if text.empty?

        values = []
        text.split(",").each do |part|
          raise ArgumentError, "empty cron list item" if part.empty?

          base, step_text = part.split("/", 2)
          step = step_text.nil? ? 1 : Integer(step_text)
          raise ArgumentError, "cron step must be positive" unless step.positive?

          range = cron_range(base, step_text.nil?, minimum, maximum)
          range.step(step) { |value| values << value }
        end
        raise ArgumentError, "cron field #{field.inspect} has no values" if values.empty?

        values.uniq.sort
      rescue ArgumentError, TypeError => e
        raise ArgumentError, "invalid cron field #{field.inspect}: #{e.message}"
      end

      def self.cron_range(base, no_step, minimum, maximum)
        return (minimum..maximum) if base == "*"

        bounds = base.split("-", 2)
        if bounds.size == 2
          low = Integer(bounds[0])
          high = Integer(bounds[1])
        else
          low = Integer(bounds[0])
          high = no_step ? low : maximum
        end
        if low < minimum || high > maximum || low > high
          raise ArgumentError, "cron range #{base.inspect} is out of bounds"
        end

        (low..high)
      end

      def initialize(minutes:, hours:, days:, months:, weekdays:,
                     days_any: false, weekdays_any: false)
        @minutes = minutes
        @hours = hours
        @days = days
        @months = months
        @weekdays = weekdays
        @days_any = days_any
        @weekdays_any = weekdays_any
      end

      def matches?(time)
        current = time.getutc
        return false unless @minutes.include?(current.min) &&
                            @hours.include?(current.hour) &&
                            @months.include?(current.month)

        day_match = @days.include?(current.day)
        weekday_match = @weekdays.include?(current.wday)
        if @days_any && @weekdays_any
          true
        elsif @days_any
          weekday_match
        elsif @weekdays_any
          day_match
        else
          day_match || weekday_match
        end
      end

      # the first matching minute strictly after `time`, or nil when the
      # expression does not match within a year
      def next_after(time)
        current = time.getutc
        current = Time.utc(current.year, current.month, current.day,
                           current.hour, current.min) + 60
        limit = current + (366 * 24 * 60 * 60)
        while current <= limit
          return current if matches?(current)

          current += 60
        end
        nil
      end
    end

    # A conformance schedule: run a kit every `every_seconds` or on a
    # cron expression. A schedule with neither cadence is on-demand only.
    class Schedule < Lutaml::Model::Serializable
      attribute :id, :string
      attribute :kit_id, :string
      attribute :every_seconds, :integer
      attribute :cron, :string
      attribute :last_run_at, :string

      key_value do
        map "id", to: :id
        map "kit", to: :kit_id
        map "every_seconds", to: :every_seconds
        map "cron", to: :cron
        map "last_run_at", to: :last_run_at
      end

      def cadence?
        every_seconds.to_i.positive? || !cron.to_s.strip.empty?
      end

      def due?(now: Time.now.utc, last_run_at: nil)
        return false unless cadence?

        current = self.class.coerce_time(now)
        last = self.class.coerce_time(
          last_run_at.nil? ? self.last_run_at : last_run_at,
        )
        if every_seconds.to_i.positive?
          return true if last.nil?

          return current >= last + every_seconds.to_i
        end

        expression = Cron.parse(self.cron)
        return false unless expression.matches?(current)

        last.nil? ||
          last.getutc.strftime("%Y%m%d%H%M") != current.getutc.strftime("%Y%m%d%H%M")
      end

      def next_run_after(time = Time.now.utc)
        return nil unless cadence?

        current = self.class.coerce_time(time)
        return current + every_seconds.to_i if every_seconds.to_i.positive?

        Cron.parse(cron).next_after(current)
      end

      def self.coerce_time(value)
        case value
        when nil then nil
        when Time then value.getutc
        else
          begin
            Time.iso8601(value.to_s).getutc
          rescue ArgumentError
            raise ArgumentError, "invalid schedule time #{value.inspect}"
          end
        end
      end
    end

    # A conformance schedule file: a list of Schedule records as YAML or
    # JSON (`schema_version` + `schedules`), loaded by the conformance CLI
    # wrapper.
    class ScheduleFile < Lutaml::Model::Serializable
      attribute :schema_version, :string
      attribute :schedules, Schedule, collection: true

      key_value do
        map "schema_version", to: :schema_version
        map "schedules", to: :schedules
      end

      def self.load_file(path)
        from_yaml(File.read(path))
      end
    end

    # The typed outcome of one evaluator over one test.
    class Outcome
      attr_reader :outcome, :detail

      def initialize(outcome:, detail: nil)
        value = outcome.to_s
        unless OUTCOMES.include?(value)
          raise ArgumentError, "unknown test outcome #{outcome.inspect}"
        end

        @outcome = value
        @detail = detail
      end

      def pass?
        outcome == "pass"
      end

      def fail?
        outcome == "fail"
      end

      def error?
        outcome == "error"
      end
    end

    # The pluggable test evaluator interface: one class per evaluator id,
    # registered with `Evaluator.register`. Built-ins: "status" (evidence
    # status), "artifact-digest" (evidence artifact digest equals the test
    # input digest), "presence" (any evidence), "diagnostics-clean" (no
    # error diagnostic carries the test input code prefix — runs over the
    # builder/parity diagnostics supplied to the run, no evidence needed).
    class Evaluator
      class << self
        def registry
          @registry ||= {}
        end

        def register(id, evaluator_class)
          registry[id.to_s] = evaluator_class
        end

        def for(id)
          registry[id.to_s]
        end
      end

      def evaluate(test:, evidence:, diagnostics: [])
        raise NotImplementedError, "#{self.class}#evaluate is not implemented"
      end

      def requires_evidence?
        true
      end
    end

    class StatusEvaluator < Evaluator
      def evaluate(test:, evidence:, diagnostics: [])
        return Outcome.new(outcome: :error, detail: "no evidence for test #{test.id}") if evidence.nil?

        case evidence.status.to_s
        when "pass" then Outcome.new(outcome: :pass)
        when "fail" then Outcome.new(outcome: :fail,
                                       detail: "evidence #{evidence.id} reports fail")
        else
          Outcome.new(outcome: :error,
                      detail: "evidence #{evidence.id} has unknown status #{evidence.status.inspect}")
        end
      end
    end

    class ArtifactDigestEvaluator < Evaluator
      def evaluate(test:, evidence:, diagnostics: [])
        return Outcome.new(outcome: :error, detail: "no evidence for test #{test.id}") if evidence.nil?

        expected = test.input.to_s.sub(/\Asha256:/, "").downcase
        return Outcome.new(outcome: :error, detail: "test #{test.id} has no artifact digest") if expected.empty?
        return Outcome.new(outcome: :fail, detail: "evidence #{evidence.id} reports fail") if evidence.status.to_s == "fail"

        actual = evidence.artifact_sha256.to_s.downcase
        return Outcome.new(outcome: :fail, detail: "evidence #{evidence.id} has no artifact digest") if actual.empty?

        if expected == actual
          Outcome.new(outcome: :pass)
        else
          Outcome.new(outcome: :fail,
                      detail: "artifact digest mismatch: expected #{expected}, got #{actual}")
        end
      end
    end

    class PresenceEvaluator < Evaluator
      def evaluate(test:, evidence:, diagnostics: [])
        evidence.nil? ? Outcome.new(outcome: :error, detail: "no evidence for test #{test.id}") : Outcome.new(outcome: :pass)
      end
    end

    class DiagnosticsEvaluator < Evaluator
      def requires_evidence?
        false
      end

      def evaluate(test:, evidence:, diagnostics: [])
        prefix = test.input.to_s
        matched = Array(diagnostics).select do |diagnostic|
          diagnostic.is_a?(GraphDiagnostic) && diagnostic.error? &&
            (prefix.empty? || diagnostic.code.to_s.start_with?(prefix))
        end
        return Outcome.new(outcome: :pass) if matched.empty?

        codes = matched.map(&:code).uniq.sort
        Outcome.new(outcome: :fail,
                    detail: "error diagnostics: #{codes.join(', ')}")
      end
    end

    Evaluator.register("status", StatusEvaluator)
    Evaluator.register("artifact-digest", ArtifactDigestEvaluator)
    Evaluator.register("presence", PresenceEvaluator)
    Evaluator.register("diagnostics-clean", DiagnosticsEvaluator)

    # The outcome of one test within a requirement: the test, the evidence
    # it was evaluated against, the typed outcome (pass/fail/error/missing)
    # and a human-readable detail.
    class TestStatus
      attr_reader :test, :evidence, :outcome, :detail

      def initialize(test:, evidence:, outcome:, detail: nil)
        value = outcome.to_s
        unless TEST_OUTCOMES.include?(value)
          raise ArgumentError, "unknown test status #{outcome.inspect}"
        end

        @test = test
        @evidence = evidence
        @outcome = value
        @detail = detail
      end

      def pass?
        outcome == "pass"
      end

      def fail?
        outcome == "fail"
      end

      def error?
        outcome == "error"
      end

      def missing?
        outcome == "missing"
      end

      def to_report
        {
          "test" => test.id,
          "evaluator" => test.evaluator_id,
          "outcome" => outcome,
          "evidence" => evidence&.id,
          "detail" => detail,
        }.compact
      end
    end

    # The status of one requirement after a run: pass / fail / incomplete,
    # its test statuses and typed diagnostics.
    class RequirementStatus
      attr_reader :requirement, :status, :tests, :diagnostics

      def initialize(requirement:, status:, tests: [], diagnostics: [])
        value = status.to_s
        unless REQUIREMENT_STATUSES.include?(value)
          raise ArgumentError, "unknown requirement status #{status.inspect}"
        end

        @requirement = requirement
        @status = value
        @tests = Array(tests)
        @diagnostics = Array(diagnostics)
      end

      def pass?
        status == "pass"
      end

      def fail?
        status == "fail"
      end

      def incomplete?
        status == "incomplete"
      end

      def to_report
        {
          "id" => requirement.id,
          "title" => requirement.title,
          "class" => requirement.conformance_class,
          "modality" => requirement.modality,
          "status" => status,
          "tests" => tests.map(&:to_report),
          "diagnostics" => diagnostics.map do |diagnostic|
            {
              "severity" => diagnostic.severity,
              "code" => diagnostic.code,
              "message" => diagnostic.message,
            }
          end,
        }.compact
      end
    end

    # The typed result of a conformance run: the per-requirement statuses
    # and the typed diagnostics gathered while traversing tests and
    # evidence.
    class Run
      attr_reader :id, :kit_id, :schedule_id, :started_at, :finished_at,
                  :statuses, :diagnostics

      def initialize(id:, kit_id:, started_at:, finished_at:, statuses: [],
                     diagnostics: [], schedule_id: nil)
        @id = id.to_s
        @kit_id = kit_id.to_s
        @schedule_id = schedule_id
        @started_at = started_at
        @finished_at = finished_at
        @statuses = Array(statuses)
        @diagnostics = Array(diagnostics)
      end

      def status
        return "nonconformant" if statuses.any?(&:fail?) || diagnostics.any?(&:error?)
        return "incomplete" if statuses.any?(&:incomplete?)

        "conformant"
      end

      def conformant?
        status == "conformant"
      end

      def nonconformant?
        status == "nonconformant"
      end

      def requirement_status(id)
        statuses.find { |item| item.requirement.id.to_s == id.to_s }
      end

      def to_report
        {
          "id" => id,
          "kit" => kit_id,
          "schedule" => schedule_id,
          "status" => status,
          "started_at" => started_at,
          "finished_at" => finished_at,
          "requirements" => statuses.map(&:to_report),
          "diagnostics" => diagnostics.map do |diagnostic|
            {
              "severity" => diagnostic.severity,
              "code" => diagnostic.code,
              "message" => diagnostic.message,
            }
          end,
        }.compact
      end
    end

    # Collects typed conformance nodes out of the node graph:
    # requirement / test / evidence / modality nodes (bare kinds or
    # conformance-* kinds) whose attributes carry the typed record fields.
    class GraphCollector
      attr_reader :requirements, :tests, :evidence, :modalities

      def self.collect(nodes:)
        collector = new
        Array(nodes).each do |node|
          kind = node.kind.to_s
          attributes = attributes_of(node)
          attributes["id"] = node.id.to_s if attributes["id"].to_s.empty?
          case kind
          when "requirement", "conformance-requirement"
            collector.requirements << Requirement.from_hash(attributes)
          when "test", "conformance-test"
            collector.tests << Test.from_hash(attributes)
          when "evidence", "conformance-evidence"
            collector.evidence << Evidence.from_hash(attributes)
          when "modality", "conformance-modality"
            collector.modalities << Modality.from_hash(attributes)
          end
        end
        collector
      end

      def self.attributes_of(node)
        attributes = node.attributes
        value = attributes.nil? ? {} : GraphCanonical.value(attributes)
        value.is_a?(Hash) ? value : {}
      end

      def initialize
        @requirements = []
        @tests = []
        @evidence = []
        @modalities = []
      end
    end

    # The result of one scheduled run of a service: the schedule, the
    # recorded state and the typed run.
    class ScheduledRun
      attr_reader :schedule, :run, :state

      def initialize(schedule:, run:, state:)
        @schedule = schedule
        @run = run
        @state = state
      end

      def conformant?
        run.conformant?
      end

      def to_report
        {
          "schedule" => schedule.id,
          "state" => state.to_hash,
          "run" => run.to_report,
        }
      end
    end

    # The recorded state of one schedule in the conformance service.
    class RunState < Lutaml::Model::Serializable
      attribute :schedule_id, :string
      attribute :last_run_at, :string
      attribute :last_run_id, :string
      attribute :last_status, :string

      key_value do
        map "schedule", to: :schedule_id
        map "last_run_at", to: :last_run_at
        map "last_run_id", to: :last_run_id
        map "last_status", to: :last_status
      end
    end

    # The persisted state of the standing conformance service: the per
    # schedule RunState records written by the CLI wrapper (`mxg conformance`)
    # between ticks so a restarted daemon or a later `run` honours the
    # schedules' last_run_at.
    class ServiceState < Lutaml::Model::Serializable
      SCHEMA_VERSION = "1"

      attribute :schema_version, :string, default: SCHEMA_VERSION
      attribute :states, RunState, collection: true

      key_value do
        map "schema_version", to: :schema_version
        map "states", to: :states
      end

      def self.load_file(path)
        from_yaml(File.read(path))
      end

      def state_for(schedule_id)
        states.find { |state| state.schedule_id.to_s == schedule_id.to_s }
      end

      def to_report
        {
          "schema_version" => schema_version,
          "states" => states.map { |state| GraphCanonical.value(state.to_hash) },
        }
      end
    end

    # The evidence source interface of the conformance service.
    class EvidenceSource
      def evidence_for(kit: nil)
        raise NotImplementedError, "#{self.class}#evidence_for is not implemented"
      end
    end

    # A static evidence source: the evidence supplied up front, optionally
    # filtered to the kit's tests.
    class StaticEvidenceSource < EvidenceSource
      attr_reader :evidence

      def initialize(evidence: [])
        @evidence = Array(evidence)
      end

      def evidence_for(kit: nil)
        return @evidence if kit.nil?

        test_ids = Array(kit.tests).map { |test| test.id.to_s }
        @evidence.select do |item|
          !item.is_a?(Evidence) || test_ids.include?(item.test_id.to_s)
        end
      end
    end

    # An evidence source over the package registry release pipeline (#54):
    # resolves a published package (id and optional version/constraint) from
    # the local registry, verifies its stored payload (and signature when a
    # trust policy is supplied) and emits one Evidence per kit test with the
    # observed checksum and pass/fail status. A resolution failure yields no
    # evidence (the tests report no evidence) and is recorded in
    # `diagnostics`.
    class RegistryEvidenceSource < EvidenceSource
      attr_reader :registry, :id, :version, :include_prerelease,
                  :allow_deprecated, :trust_policy, :produced_at, :diagnostics

      def initialize(registry:, id:, version: nil, include_prerelease: false,
                     allow_deprecated: false, trust_policy: nil,
                     produced_at: nil)
        @registry = registry
        @id = id.to_s
        @version = version
        @include_prerelease = include_prerelease == true
        @allow_deprecated = allow_deprecated == true
        @trust_policy = trust_policy
        @produced_at = produced_at
        @diagnostics = []
      end

      def evidence_for(kit: nil)
        return [] if kit.nil?

        release = resolve_release
        return [] if release.nil?

        verification = registry.verify_release(
          release, trust_policy: trust_policy
        )
        status = verification.valid? ? "pass" : "fail"
        Array(kit.tests).map do |test|
          Evidence.new(
            id: "registry-#{release.id}@#{release.version}-#{test.id}",
            test_id: test.id,
            requirement_id: test.requirement_id,
            status: status,
            artifact_path: release.path,
            artifact_sha256: verification.actual_checksum,
            produced_at: produced_at || Time.now.utc.iso8601,
            produced_by: "package-registry",
          )
        end
      end

      private

      def resolve_release
        registry.resolve_release(
          id, version: version, include_prerelease: include_prerelease,
          allow_deprecated: allow_deprecated,
        )
      rescue PackageRegistry::Error => e
        @diagnostics << e
        nil
      end
    end

    # The standing conformance service: holds kits, schedules and an
    # evidence source, runs every schedule that is due on `tick(now)` and
    # records the per-schedule `RunState`.
    class Service
      attr_reader :kits, :schedules, :states, :evidence_source, :nodes

      def initialize(kits: [], schedules: [], evidence_source: nil,
                     nodes: [], diagnostics: [], states: [])
        @kits = Array(kits)
        @schedules = Array(schedules)
        @evidence_source = evidence_source || StaticEvidenceSource.new
        @nodes = Array(nodes)
        @diagnostics = Array(diagnostics)
        @states = Array(states).dup
      end

      def state_for(schedule_id)
        @states.find { |state| state.schedule_id.to_s == schedule_id.to_s }
      end

      def kit_for(kit_id)
        found = @kits.find { |kit| kit.id.to_s == kit_id.to_s }
        raise ArgumentError, "unknown conformance kit #{kit_id.inspect}" unless found

        found
      end

      def due_schedules(now: Time.now.utc)
        @schedules.select do |schedule|
          state = state_for(schedule.id)
          schedule.due?(now: now, last_run_at: state&.last_run_at)
        end
      end

      def tick(now: Time.now.utc)
        due_schedules(now: now).map do |schedule|
          run_schedule(schedule, now: now)
        end
      end

      def run_schedule(schedule, now: Time.now.utc)
        kit = kit_for(schedule.kit_id)
        time = Schedule.coerce_time(now)
        evidence = @evidence_source.evidence_for(kit: kit)
        run = ConformanceRunner.new(kit: kit).run(
          evidence: evidence,
          nodes: @nodes,
          diagnostics: @diagnostics,
          now: time,
          schedule: schedule,
        )
        state = RunState.new(
          schedule_id: schedule.id,
          last_run_at: time.iso8601,
          last_run_id: run.id,
          last_status: run.status,
        )
        index = @states.index { |item| item.schedule_id.to_s == schedule.id.to_s }
        if index
          @states[index] = state
        else
          @states << state
        end
        ScheduledRun.new(schedule: schedule, run: run, state: state)
      end
    end

    attr_reader :kit

    def initialize(kit: nil)
      @kit = kit
    end

    # Run the conformance checks: merge the kit with the typed conformance
    # nodes found in `nodes`, evaluate each test against the latest
    # evidence for it (ordered by produced_at then id), and report the
    # per-requirement status. `diagnostics` are builder/parity diagnostics
    # made available to evaluators such as "diagnostics-clean".
    def run(evidence: [], nodes: [], diagnostics: [], now: Time.now.utc,
            schedule: nil, run_id: nil)
      time = Schedule.coerce_time(now)
      base_kit = kit || Kit.new
      graph = GraphCollector.collect(nodes: nodes)
      requirements = merge_by_id(base_kit.requirements, graph.requirements)
      tests = merge_by_id(base_kit.tests, graph.tests)
      modalities = merge_by_id(base_kit.modalities, graph.modalities)
      evidences = Array(evidence) + graph.evidence
      run_diagnostics = Array(diagnostics).map do |diagnostic|
        unless diagnostic.is_a?(GraphDiagnostic)
          raise ArgumentError,
                "run diagnostics must be GraphDiagnostic, got #{diagnostic.class}"
        end

        diagnostic
      end

      statuses = requirements.map do |requirement|
        evaluate_requirement(requirement, tests, evidences, modalities, run_diagnostics)
      end
      findings = statuses.flat_map(&:diagnostics)

      id = run_id.to_s
      if id.empty?
        kit_name = base_kit.id.to_s
        kit_name = "conformance" if kit_name.empty?
        id = "#{kit_name}@#{time.iso8601}"
      end
      Run.new(
        id: id,
        kit_id: base_kit.id.to_s,
        schedule_id: schedule&.id&.to_s,
        started_at: time.iso8601,
        finished_at: time.iso8601,
        statuses: statuses,
        diagnostics: run_diagnostics + findings,
      )
    end

    private

    def merge_by_id(primary, secondary)
      result = []
      seen = {}
      (Array(primary) + Array(secondary)).each do |item|
        key = item.id.to_s
        next if seen[key]

        seen[key] = true
        result << item
      end
      result
    end

    def evaluate_requirement(requirement, tests, evidences, modalities, run_diagnostics)
      findings = []
      req_id = requirement.id.to_s
      modality_id = requirement.modality.to_s
      modality_missing = false
      if !modality_id.empty? && modalities.none? { |item| item.id.to_s == modality_id }
        modality_missing = true
        findings << GraphDiagnostic.error(
          "requirement #{req_id.inspect} names unknown modality #{modality_id.inspect}",
          code: "mxg:conformance/unknown-modality",
          channel: "conformance",
          params: { "requirement" => req_id, "modality" => modality_id },
          remediation: "declare the modality node in the kit or graph",
        )
      end

      declared_tests = Array(requirement.tests).map(&:to_s)
      req_tests = tests.select do |test|
        test.requirement_id.to_s == req_id ||
          declared_tests.include?(test.id.to_s)
      end.uniq(&:id)

      if req_tests.empty?
        findings << GraphDiagnostic.warning(
          "requirement #{req_id.inspect} has no runnable tests",
          code: "mxg:conformance/no-tests",
          channel: "conformance",
          params: { "requirement" => req_id },
          remediation: "add a test for the requirement to the conformance kit",
        )
        return RequirementStatus.new(requirement: requirement, status: "incomplete",
                                     tests: [], diagnostics: findings)
      end

      test_statuses = req_tests.map do |test|
        evaluate_test(test, req_id, evidences, run_diagnostics, findings)
      end

      status_value =
        if modality_missing || test_statuses.any? { |item| item.fail? || item.error? }
          "fail"
        elsif test_statuses.any?(&:missing?)
          "incomplete"
        else
          "pass"
        end
      if status_value == "fail"
        findings << GraphDiagnostic.error(
          "requirement #{req_id.inspect} is not conformant",
          code: "mxg:conformance/requirement-failed",
          channel: "conformance",
          params: { "requirement" => req_id },
        )
      end
      RequirementStatus.new(requirement: requirement, status: status_value,
                            tests: test_statuses, diagnostics: findings)
    end

    def evaluate_test(test, requirement_id, evidences, run_diagnostics, findings)
      evidence = latest_evidence(test, evidences)
      evaluator_class = Evaluator.for(test.evaluator_id)
      if evaluator_class.nil?
        findings << GraphDiagnostic.error(
          "test #{test.id.inspect} names unknown evaluator #{test.evaluator_id.inspect}",
          code: "mxg:conformance/unknown-evaluator",
          channel: "conformance",
          params: { "test" => test.id.to_s, "evaluator" => test.evaluator_id },
        )
        return TestStatus.new(test: test, evidence: evidence, outcome: "error",
                              detail: "unknown evaluator #{test.evaluator_id.inspect}")
      end

      evaluator = evaluator_class.new
      if evaluator.requires_evidence? && evidence.nil?
        findings << GraphDiagnostic.warning(
          "test #{test.id.inspect} has no evidence",
          code: "mxg:conformance/missing-evidence",
          channel: "conformance",
          params: { "test" => test.id.to_s, "requirement" => requirement_id },
          remediation: "produce evidence for the test or rerun the evaluation",
        )
        return TestStatus.new(test: test, evidence: nil, outcome: "missing",
                              detail: "no evidence")
      end

      outcome = evaluator.evaluate(test: test, evidence: evidence,
                                   diagnostics: run_diagnostics)
      case outcome.outcome
      when "fail"
        findings << GraphDiagnostic.error(
          "test #{test.id.inspect} failed#{outcome.detail ? ": #{outcome.detail}" : ''}",
          code: "mxg:conformance/test-failed",
          channel: "conformance",
          params: { "test" => test.id.to_s, "requirement" => requirement_id },
        )
      when "error"
        findings << GraphDiagnostic.error(
          "test #{test.id.inspect} could not be evaluated#{outcome.detail ? ": #{outcome.detail}" : ''}",
          code: "mxg:conformance/test-error",
          channel: "conformance",
          params: { "test" => test.id.to_s, "requirement" => requirement_id },
        )
      end
      TestStatus.new(test: test, evidence: evidence, outcome: outcome.outcome,
                     detail: outcome.detail)
    end

    def latest_evidence(test, evidences)
      candidates = Array(evidences).select do |item|
        item.is_a?(Evidence) && item.test_id.to_s == test.id.to_s
      end
      candidates.max_by { |item| [item.produced_at.to_s, item.id.to_s] }
    end
  end
end
