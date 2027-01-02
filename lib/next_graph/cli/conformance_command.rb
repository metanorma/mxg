# frozen_string_literal: true

require "thor"
require "json"
require "fileutils"

module NextGraph
  # `mxg conformance ...` (#54): the CLI wrapper around the standing
  # conformance service (ConformanceRunner::Service). Loads conformance kits
  # and schedules from YAML, builds the evidence source (a static evidence
  # file or a verified package from the local registry via
  # RegistryEvidenceSource), traverses typed conformance nodes from a graph
  # snapshot (`--nodes`), runs due schedules on `run`, repeats the tick
  # loop on `daemon` and reports persisted state on `status`.
  #
  # State (the per-schedule RunState records) is persisted to `--state FILE`
  # and restored before the next tick so schedule cadence survives process
  # restarts.
  class ConformanceCommand < Thor
    namespace "conformance"

    def self.exit_on_failure?
      true
    end

    class_option :kit, type: :array,
                       desc: "conformance kit YAML file (repeatable)"
    class_option :schedule, type: :array,
                            desc: "conformance schedule YAML file (repeatable)"
    class_option :evidence, type: :string,
                            desc: "static evidence YAML/JSON file"
    class_option :nodes, type: :string,
                         desc: "graph snapshot file (JSON/YAML) whose typed conformance nodes (requirement/test/evidence/modality) join the run"
    class_option :registry_root, type: :string,
                                 desc: "local package registry root directory (default: ./mxg-registry or MXG_REGISTRY_ROOT)"
    class_option :package, type: :string,
                           desc: "registry package id (verify the release and emit its evidence)"
    class_option :version, type: :string,
                           desc: "registry package version or constraint"
    class_option :include_prerelease, type: :boolean,
                                      desc: "allow prerelease registry versions"
    class_option :allow_deprecated, type: :boolean,
                                    desc: "allow deprecated or archived registry versions"
    class_option :trust_policy, type: :string,
                                desc: "signed package trust policy file (YAML)"
    class_option :state, type: :string,
                         desc: "persisted conformance service state file"
    class_option :json, type: :boolean, desc: "output a JSON report"

    desc "tick",
         "Tick the conformance service once at --now (or now), persist state and report per-requirement status"
    option :now, type: :string,
                 desc: "tick time (ISO 8601; default: now)"
    option :schedule_id, type: :array,
                         desc: "only run schedules with this id (repeatable)"
    option :force, type: :boolean,
                   desc: "run the selected schedules regardless of cadence"
    def tick
      service = build_service
      time = tick_time
      runs = if options[:force]
               selected_schedules(service).map do |schedule|
                 service.run_schedule(schedule, now: time)
               end
             else
               service.tick(now: time)
             end
      persist_state(service)
      emit(report_for(service, runs, time)) do
        print_runs(service, runs)
      end
      failures = runs.reject(&:conformant?)
      return if failures.empty?

      raise GraphValidationError,
            "conformance: #{failures.size} run(s) nonconformant " \
            "(#{failures.map { |run| run.schedule.id }.join(', ')})"
    end

    desc "daemon",
         "Run the standing conformance service: tick due schedules every --poll-seconds, persist state, repeat until interrupted"
    option :poll_seconds, type: :numeric, default: 1.0,
                          desc: "seconds between ticks (default: 1.0)"
    option :max_ticks, type: :numeric, default: 0,
                       desc: "stop after this many ticks (0 = until interrupted)"
    option :fail_on_nonconformant, type: :boolean, default: false,
                                   desc: "exit non-zero after the loop when any run was nonconformant"
    def daemon
      service = build_service
      any_failures = false
      daemon = ConformanceDaemon.new(
        service: service, state_path: options[:state],
        poll_seconds: options[:poll_seconds],
        on_tick: lambda do |_daemon, runs, time|
          any_failures ||= runs.any? { |run| !run.conformant? }
          emit(report_for(service, runs, time)) do
            print_runs(service, runs)
          end
        end,
      )
      begin
        daemon.start(max_ticks: options[:max_ticks]).wait
      rescue Interrupt
        daemon.stop.wait
      end
      raise daemon.error if daemon.error
      return unless options[:fail_on_nonconformant] && any_failures

      raise GraphValidationError,
            "conformance daemon: nonconformant run(s) observed"
    end

    desc "status",
         "Show the persisted conformance service state (per-schedule last run and status)"
    def status
      path = options[:state].to_s.strip
      if path.empty?
        raise GraphConfigError, "conformance status: --state FILE is required"
      end

      full = File.expand_path(path)
      unless File.file?(full)
        raise GraphConfigError,
              "conformance status: state file #{full} does not exist"
      end

      state = ConformanceRunner::ServiceState.load_file(full)
      emit(state.to_report) do
        if state.states.empty?
          puts "conformance: no recorded schedule states"
        else
          state.states.each do |item|
            puts "#{item.schedule_id}: #{item.last_status} " \
                 "(last run #{item.last_run_at}, #{item.last_run_id})"
          end
        end
      end
    end

    no_commands do
      def build_service
        kits = Array(options[:kit]).map do |path|
          ConformanceRunner::Kit.load_file(File.expand_path(path))
        end
        if kits.empty?
          raise GraphConfigError, "conformance: at least one --kit FILE is required"
        end

        schedules = Array(options[:schedule]).flat_map do |path|
          ConformanceRunner::ScheduleFile.load_file(File.expand_path(path)).schedules
        end
        if schedules.empty?
          raise GraphConfigError,
                "conformance: at least one --schedule FILE is required"
        end

        wanted = Array(options[:schedule_id]).map(&:to_s).reject(&:empty?)
        unless wanted.empty?
          known = schedules.map { |schedule| schedule.id.to_s }
          missing = wanted - known
          unless missing.empty?
            raise GraphConfigError,
                  "conformance: unknown schedule id(s): #{missing.join(', ')}"
          end
          schedules = schedules.select do |schedule|
            wanted.include?(schedule.id.to_s)
          end
        end

        ConformanceRunner::Service.new(
          kits: kits,
          schedules: schedules,
          evidence_source: evidence_source,
          nodes: graph_nodes,
          states: load_states,
        )
      end

      # the typed conformance nodes (requirement / test / evidence / modality)
      # of the graph snapshot given by --nodes; the run traverses them
      # alongside the kit's declarations
      def graph_nodes
        path = options[:nodes].to_s.strip
        return [] if path.empty?

        Agent::Loader.load_graph(File.expand_path(path)).nodes
      end

      def selected_schedules(service)
        service.schedules
      end

      def evidence_source
        package = options[:package].to_s.strip
        evidence_path = options[:evidence].to_s.strip
        unless package.empty? || evidence_path.empty?
          raise GraphConfigError,
                "conformance: give either --package (registry evidence) or --evidence FILE, not both"
        end

        return static_evidence_source(evidence_path) if package.empty?

        ConformanceRunner::RegistryEvidenceSource.new(
          registry: PackageRegistry.new(registry_root),
          id: package,
          version: options[:version],
          include_prerelease: options[:include_prerelease] == true,
          allow_deprecated: options[:allow_deprecated] == true,
          trust_policy: trust_policy,
        )
      end

      def static_evidence_source(path)
        return ConformanceRunner::StaticEvidenceSource.new if path.empty?

        file = ConformanceRunner::EvidenceFile.load_file(File.expand_path(path))
        ConformanceRunner::StaticEvidenceSource.new(evidence: file.evidence)
      end

      def registry_root
        value = options[:registry_root].to_s.strip
        value = ENV["MXG_REGISTRY_ROOT"].to_s.strip if value.empty?
        value = "./mxg-registry" if value.empty?
        File.expand_path(value)
      end

      def trust_policy
        path = options[:trust_policy].to_s.strip
        return nil if path.empty?

        SignedPackage::TrustPolicy.load_file(File.expand_path(path))
      end

      def load_states
        path = options[:state].to_s.strip
        return [] if path.empty?

        full = File.expand_path(path)
        return [] unless File.file?(full)

        ConformanceRunner::ServiceState.load_file(full).states
      end

      def persist_state(service)
        path = options[:state].to_s.strip
        return if path.empty?

        full = File.expand_path(path)
        FileUtils.mkdir_p(File.dirname(full))
        state = ConformanceRunner::ServiceState.new(
          schema_version: ConformanceRunner::ServiceState::SCHEMA_VERSION,
          states: service.states,
        )
        File.write(full, state.to_yaml)
      end

      def tick_time
        value = options[:now]
        return Time.now.utc if value.to_s.strip.empty?

        ConformanceRunner::Schedule.coerce_time(value)
      end

      def report_for(service, runs, time)
        report = {
          "schema_version" => "1",
          "now" => time.iso8601,
          "runs" => runs.map(&:to_report),
          "states" => service.states.map do |state|
            GraphCanonical.value(state.to_hash)
          end,
        }
        evidence = evidence_report(service.evidence_source)
        report["evidence"] = evidence if evidence
        report
      end

      def evidence_report(source)
        return nil unless source.is_a?(ConformanceRunner::RegistryEvidenceSource)

        {
          "source" => "package-registry",
          "package" => source.id,
          "version" => source.version,
          "diagnostics" => source.diagnostics.map do |error|
            { "code" => error.code, "message" => error.message }
          end,
        }
      end

      def print_runs(_service, runs)
        if runs.empty?
          puts "conformance: no due schedules"
          return
        end

        runs.each do |scheduled|
          report = scheduled.to_report
          run = report["run"]
          puts "schedule #{report['schedule']}: #{run['status']} " \
               "(kit #{run['kit']})"
          Array(run["requirements"]).each do |requirement|
            puts "  #{requirement['id']}: #{requirement['status']}"
          end
        end
        conformant = runs.count(&:conformant?)
        puts "conformance: #{runs.size} run(s), #{conformant} conformant"
      end

      def emit(report)
        if options[:json]
          puts JSON.pretty_generate(report)
        else
          yield
        end
      end
    end
  end
end
