# frozen_string_literal: true

require "thor"
require "json"
require "fileutils"
require "stringio"

module NextGraph
  # The command-line interface (Thor): validate, plan, build, preview,
  # parity, show the resolved configuration, and scaffold a new config.
  #
  #   bundle exec mxg CONFIG... [--out-root DIR] [--target NAME...] [--check]
  #   bundle exec mxg validate CONFIG... [--format text|json|sarif|html] [--report FILE]
  #   bundle exec mxg plan CONFIG... [--json] [--target NAME...]
  #   bundle exec mxg build CONFIG... [--target NAME...] [--out-root DIR] [--parity]
  #   bundle exec mxg preview CONFIG... [--watch] [--budget FILE] [--json]
  #   bundle exec mxg parity CONFIG... [--json] [--report FILE]
  #   bundle exec mxg resolve GRAPH TARGET [--pin FILE]
  #   bundle exec mxg query GRAPH QUERY
  #   bundle exec mxg diff BEFORE AFTER
  #   bundle exec mxg compare TRIAL_SCHEMA REFERENCE_SCHEMA --version N [--engine auto|eengine|native] [--typed-output FILE] [--changelog] [--impact --manifest SCHEMAS_YAML]
  #   bundle exec mxg evaluate GRAPH DEFINITION [--param NAME=VALUE]... [--profile NAME]... [--profiles FILE]
  #   bundle exec mxg agent REQUEST
  #   bundle exec mxg config show --resolved CONFIG... [--json]
  #   bundle exec mxg export MANIFEST --format owl|jsonschema -o OUT [--urn BASE] [--corpus] [--profile PROFILE]
  #   bundle exec mxg corpus entity|usages|schema|path|search ... --manifest SCHEMAS_YAML
  #   bundle exec mxg mcp --manifest SCHEMAS_YAML [--urn BASE]
  #   bundle exec mxg conformance tick|daemon|status --kit KIT.yml --schedule SCHEDULES.yml
  #   bundle exec mxg init [DIR] [--id ID] [--force]
  #
  # The default invocation (a config path is the first argument) is routed to
  # the hidden `execute` task (run is a Thor reserved word), so the original
  # `mxg CONFIG...` interface keeps working. A CONFIG is a deliverable/output
  # file (e.g. output1.yml) or an input.yml; its `include:` list composes
  # other config files relative to it.
  class CLI < Thor
    COMMANDS = %w[validate plan build preview parity config registry delivery
                  conformance init help execute resolve query diff evaluate agent
                  export corpus mcp compare].freeze
    REPORT_FORMATS = %w[text json sarif html].freeze

    def self.exit_on_failure?
      true
    end

    # Route a non-command first argument to the hidden `execute` task so the
    # default `mxg CONFIG... [--out-root DIR] [--target NAME...] [--check]`
    # invocation stays working.
    def self.start(given_args = ARGV, config = {})
      args = given_args.dup
      first = args.first
      if !first.nil? && !COMMANDS.include?(first) && !%w[--help -h].include?(first)
        args.unshift("execute")
      end
      super(args, config)
    end

    desc "execute CONFIG...", "Validate, resolve and build the config(s)", hide: true
    option :out_root, type: :string,
                      desc: "output root directory (default: the config directory)"
    option :target, type: :array, repeatable: true,
                    desc: "targets to build: artifact id or target name (default: all artifacts)"
    option :check, type: :boolean,
                   desc: "validate and print the plan, then stop"
    def execute(*configs)
      Build.new(expand_paths(configs),
                out_root: options[:out_root],
                targets: target_list).run(check_only: options[:check])
    end

    desc "validate CONFIG...", "Type-check the composed configuration and report diagnostics"
    option :format, type: :string, default: "text",
                    desc: "diagnostics format: text | json | sarif | html"
    option :report, type: :string,
                    desc: "write the aggregated diagnostics report to FILE (format from extension unless --format is explicit)"
    option :strict, type: :boolean, default: false,
                    desc: "treat warnings as errors"
    def validate(*configs)
      paths = expand_paths(configs)
      format = report_format(options[:format])
      resolver = nil
      begin
        resolver = GraphResolver.new(paths)
      rescue GraphError => e
        diagnostics = [GraphDiagnostic.from_error(e)]
        report = GraphDiagnosticReport.new(
          diagnostics: diagnostics, config_paths: paths,
          strict: options[:strict] == true,
        )
        emit_report(report, format: format, report_path: options[:report])
        raise e
      end

      validator = GraphValidator.new(resolver)
      diagnostics = validator.diagnostics
      strict = resolver.strict? || options[:strict] == true
      report = GraphDiagnosticReport.new(
        diagnostics: diagnostics, config_paths: paths, strict: strict
      )
      emit_report(report, format: format, report_path: options[:report])
      unless machine_format?(format)
        diagnostics.each { |diagnostic| puts diagnostic.to_s }
        if report.passed?
          puts "validate: ok (#{resolver.processes.size} steps, #{resolver.targets.size} targets)"
        end
      end
      return if report.passed?

      message = if valid_diagnostics?(diagnostics)
                  "validation failed: #{report.warnings.size} warning(s) under strict policy"
                else
                  "validation failed: #{diagnostics.count(&:error?)} error(s)"
                end
      error = GraphValidationError.new(message)
      error.diagnostics = diagnostics
      raise error
    end

    desc "plan CONFIG...", "Resolve the plan without executing it"
    option :json, type: :boolean,
                  desc: "output the plan as a machine-readable JSON document"
    option :target, type: :array, repeatable: true,
                    desc: "targets to plan: artifact id or target name (default: all artifacts)"
    def plan(*configs)
      config_paths = expand_paths(configs)
      resolver = resolve_config(config_paths, json: options[:json])
      validator = GraphValidator.new(resolver)
      diagnostics = validator.diagnostics
      unless validator.valid?
        report_failure(config_paths, diagnostics, json: options[:json])
      end

      begin
        dag = resolver.dag(target_list)
      rescue GraphError => e
        report_failure(config_paths, [GraphDiagnostic.from_error(e)],
                       json: options[:json], error: e)
      end

      plan = GraphPlan.new(resolver: resolver, dag: dag,
                           config_paths: config_paths, targets: target_list)
      if options[:json]
        puts plan.render_json(diagnostics: diagnostics)
      else
        diagnostics.each { |diagnostic| puts diagnostic.to_s }
        puts plan.render_text
      end
    end

    desc "build CONFIG...", "Build the requested targets and write the artifacts"
    option :out_root, type: :string,
                      desc: "output root directory (default: the config directory)"
    option :target, type: :array, repeatable: true,
                    desc: "targets to build: artifact id or target name (default: all artifacts)"
    option :check, type: :boolean,
                   desc: "validate and print the plan, then stop"
    option :format, type: :string, default: "text",
                    desc: "diagnostics format: text | json | sarif | html"
    option :report, type: :string,
                    desc: "write the aggregated diagnostics report to FILE"
    option :strict, type: :boolean, default: false,
                    desc: "treat warnings as errors"
    option :cache, type: :boolean, default: true,
                   desc: "use the content-addressed target cache (--no-cache runs clean)"
    option :lock, type: :string,
                  desc: "verify the build against a lock file (write it when absent)"
    option :parity, type: :boolean, default: false,
                    desc: "run the cross-artifact parity harness after building"
    option :staged, type: :boolean, default: false,
                    desc: "memory-bounded staged build: render each collection member in its own process and reinflate from the content-addressed cache"
    option :staged_workers, type: :numeric, default: 1,
                            desc: "concurrent staged render processes (requires --staged)"
    option :staged_batch_size, type: :numeric,
                               desc: "members per staged render process (default: 25)"
    option :staged_shard, type: :string,
                          desc: "render only this shard of the collection as INDEX/TOTAL (e.g. 2/8): stages a balanced bin of the members and skips reinflate (requires --staged)"
    option :staged_shard_isolate, type: :string,
                                  desc: "stage only the single member whose id or target contains this slug (e.g. iso-10303-104) and skip reinflate (requires --staged)"
    option :staged_shard_exclude, type: :string,
                                  desc: "comma-separated member slugs dropped from this shard's selection (requires --staged-shard)"
    option :staged_reinflate_shard, type: :string,
                                    desc: "reinflate only this slice of the collection as INDEX/TOTAL (e.g. 2/4): stages everything (warm store = skips) and writes this shard's slice of the site so parallel reinflate jobs assemble one site (requires --staged)"
    def build(*configs)
      paths = expand_paths(configs)
      format = report_format(options[:format])
      build = Build.new(
        paths, out_root: options[:out_root], targets: target_list,
        cache: options[:cache], strict: options[:strict] ? true : nil,
        lock: options[:lock], parity: options[:parity],
        staged: staged_build,
      )
      error = nil
      begin
        build.run(check_only: options[:check])
      rescue GraphError => e
        error = e
      end

      diagnostics = error ? (error.diagnostics || build.all_diagnostics) : build.all_diagnostics
      diagnostics = [GraphDiagnostic.from_error(error)] if error && diagnostics.empty?
      report = GraphDiagnosticReport.new(
        diagnostics: diagnostics, config_paths: paths, strict: build.strict?
      )
      emit_report(report, format: format, report_path: options[:report])
      if error
        unless machine_format?(format) || options[:check]
          diagnostics.each { |diagnostic| puts diagnostic.to_s }
        end
        raise error
      end
      return if options[:check] || machine_format?(format)

      diagnostics.each { |diagnostic| puts diagnostic.to_s }
    end

    desc "preview CONFIG...",
         "Incrementally rebuild changed inputs and write the diagnostic overlay (--watch polls and reloads)"
    option :out_root, type: :string,
                      desc: "output root directory (default: the config directory)"
    option :target, type: :array, repeatable: true,
                    desc: "targets to build: artifact id or target name (default: all artifacts)"
    option :cache, type: :boolean, default: true,
                   desc: "use the content-addressed target cache (--no-cache runs clean)"
    option :watch, type: :boolean, default: false,
                   desc: "poll the watched inputs and rebuild when they settle after a change"
    option :interval, type: :numeric,
                      desc: "watch poll interval in seconds (default: 1.0)"
    option :settle_polls, type: :numeric,
                          desc: "consecutive identical polls required before a rebuild (default: 1)"
    option :max_builds, type: :numeric,
                        desc: "stop watching after this many builds"
    option :budget, type: :string,
                    desc: "performance budget policy file (YAML)"
    option :json, type: :boolean,
                  desc: "output the preview result as a machine-readable JSON document"
    def preview(*configs)
      paths = expand_paths(configs)
      preview = GraphPreview.new(
        paths, out_root: options[:out_root], targets: target_list,
        cache: options[:cache], budget: options[:budget],
        options: preview_options,
      )
      io = $stdout
      if options[:json]
        $stdout = StringIO.new
        begin
          result = run_preview(preview, io)
        ensure
          $stdout = io
        end
      else
        result = run_preview(preview, io)
      end
      fail_preview(result) if result&.failed?
    end

    desc "parity CONFIG...", "Run the cross-artifact parity harness over built outputs"
    option :json, type: :boolean,
                  desc: "output the parity diagnostics as a JSON document"
    option :report, type: :string,
                    desc: "write the aggregated diagnostics report to FILE"
    def parity(*configs)
      paths = expand_paths(configs)
      format = options[:json] ? "json" : "text"
      begin
        resolver = GraphResolver.new(paths)
      rescue GraphError => e
        diagnostics = [GraphDiagnostic.from_error(e)]
        report = GraphDiagnosticReport.new(diagnostics: diagnostics, config_paths: paths)
        emit_report(report, format: format, report_path: options[:report])
        raise e
      end
      sample = File.dirname(paths.first)
      source_root = File.expand_path(resolver.source_root || sample, sample)
      workspace = GraphWorkspace.new(sample: sample, source_root: source_root,
                                     out_root: sample)
      diagnostics = GraphParity.new(resolver: resolver, workspace: workspace).diagnostics
      report = GraphDiagnosticReport.new(
        diagnostics: diagnostics, config_paths: paths, strict: resolver.strict?
      )
      emit_report(report, format: format, report_path: options[:report])
      unless options[:json]
        diagnostics.each { |diagnostic| puts diagnostic.to_s }
        puts "parity: ok (#{resolver.outputs.size} outputs)" if report.passed?
      end
      return if report.passed?

      error = GraphValidationError.new(
        "parity failed: #{report.errors.size} error(s), #{report.warnings.size} warning(s)"
      )
      error.diagnostics = diagnostics
      raise error
    end

    desc "export MANIFEST",
         "Export an EXPRESS schema manifest to OWL/Turtle or JSON Schema 2020-12"
    option :format, type: :string, banner: "FORMAT",
                    desc: "output format: owl | jsonschema"
    option :output, type: :string, aliases: "-o",
                    desc: "output directory path"
    option :urn, type: :string, banner: "URN",
                 desc: "corpus URN base before the :tech component (required " \
                       "for owl; defaults to urn:suma for jsonschema)"
    option :corpus, type: :boolean, default: false,
                    desc: "emit the combined corpus document instead of one " \
                          "per schema (OWL also emits the schema ontologies " \
                          "it imports)"
    option :profile, type: :string, default: "iso10303",
                     desc: "schema profile (iso10303, generic, or ifc)"
    def export(manifest)
      format = options[:format].to_s.downcase
      unless %w[owl jsonschema].include?(format)
        raise GraphConfigError,
              "export: unsupported format #{options[:format].inspect} " \
              "(use owl or jsonschema)"
      end
      path = export_manifest!(manifest, format)
      output = options[:output].to_s
      raise GraphConfigError, "export: -o OUT is required" if output.empty?

      urn = options[:urn].to_s
      if format == "owl" && urn.empty?
        raise GraphConfigError, "export: --format owl requires --urn BASE_URN"
      end

      exporter = ExpressCorpus::Export.new(
        corpus: ExpressCorpus::Corpus.from_manifest(path),
        output_dir: File.expand_path(output),
        profile: options[:profile],
      )
      files = if format == "owl"
                exporter.write_owl(urn: urn,
                                   corpus: options[:corpus] == true)
              else
                exporter.write_jsonschema(
                  urn: urn.empty? ? nil : urn,
                  corpus: options[:corpus] == true
                )
              end
      puts "export: wrote #{files.length} file(s) to #{File.expand_path(output)}"
    end

    desc "mcp",
         "Serve the EXPRESS corpus over MCP (stdio JSON-RPC)"
    option :manifest, type: :string, banner: "SCHEMAS_YAML",
                      desc: "schema manifest YAML (required)"
    option :concepts, type: :string,
                      desc: "Glossarist concepts directory (resolve_urn)"
    option :register, type: :string,
                      desc: "Glossarist register.yaml (dataset URN)"
    option :urn, type: :string, banner: "URN",
                 desc: "corpus URN base for tech URNs"
    def mcp
      manifest = options[:manifest].to_s
      raise GraphConfigError, "mcp: --manifest SCHEMAS_YAML is required" if
        manifest.empty?
      path = File.expand_path(manifest)
      raise GraphConfigError, "mcp: manifest not found: #{manifest}" unless
        File.file?(path)

      server = ExpressCorpus::McpServer.new(
        manifest_file: path, urn: options[:urn],
        concepts_dir: options[:concepts],
        register_file: options[:register],
      )
      server.run($stdin, $stdout)
    end

    desc "corpus SUBCOMMAND",
         "Query the EXPRESS corpus (corpus entity/usages/schema/path/search)"
    subcommand "corpus", CorpusCommand

    desc "init [DIR]", "Scaffold a minimal valid configuration"
    option :force, type: :boolean, desc: "overwrite existing files"
    option :id, type: :string, desc: "config id (default: the directory name)"
    def init(dir = ".")
      scaffold = ConfigScaffold.new(dir: dir, id: options[:id])
      scaffold.write(force: options[:force]).each { |path| puts "create #{path}" }
    end

    desc "resolve GRAPH TARGET",
         "Resolve a node by address, id or alias (or a revision pin) in a graph snapshot"
    option :pin, type: :string,
                 desc: "revision pin file (YAML/JSON) to resolve and check for drift"
    def resolve(graph, target)
      run_agent("resolve") do
        snapshot = Agent::Loader.load_graph(File.expand_path(graph))
        pin = options[:pin] ? Agent::Loader.load_pin(File.expand_path(options[:pin])) : nil
        Agent.execute(Agent::Request.new(
          schema_version: Agent::Request::SCHEMA_VERSION,
          operation: "resolve", target: target, graph: snapshot, pin: pin,
        ))
      end
    end

    desc "query GRAPH QUERY",
         "Select nodes from a graph snapshot with a typed projection query (file or inline YAML/JSON)"
    def query(graph, query)
      run_agent("query") do
        snapshot = Agent::Loader.load_graph(File.expand_path(graph))
        Agent.execute(Agent::Request.new(
          schema_version: Agent::Request::SCHEMA_VERSION,
          operation: "query",
          query: Agent::Loader.load_query(query),
          graph: snapshot,
        ))
      end
    end

    desc "diff BEFORE AFTER",
         "Diff two graph snapshots by stable node address and variant"
    def diff(before_graph, after_graph)
      run_agent("diff") do
        Agent.execute(Agent::Request.new(
          schema_version: Agent::Request::SCHEMA_VERSION,
          operation: "diff",
          before_graph: Agent::Loader.load_graph(File.expand_path(before_graph)),
          after_graph: Agent::Loader.load_graph(File.expand_path(after_graph)),
        ))
      end
    end

    desc "compare TRIAL_SCHEMA REFERENCE_SCHEMA",
         "Compare two EXPRESS schema versions: write .changes.yaml, the typed " \
         "change manifest, a markdown changelog and corpus impact"
    option :output, type: :string, aliases: "-o",
                    desc: "output changes YAML path (default: <schema>.changes.yaml beside the trial schema)"
    option :version, type: :string, aliases: "-v", required: true,
                     desc: "version number for this change version"
    option :engine, type: :string, default: "auto",
                    enum: %w[auto eengine native],
                    desc: "diff engine: auto (eengine when available, else native) | eengine | native"
    option :mode, type: :string, default: "resource",
                  enum: %w[resource module],
                  desc: "schema comparison mode"
    option :trial_stepmod, type: :string,
                           desc: "override the auto-detected trial stepmod root"
    option :reference_stepmod, type: :string,
                               desc: "override the auto-detected reference stepmod root"
    option :typed_output, type: :string, banner: "FILE",
                          desc: "write the typed change manifest (classification + descriptions) as YAML"
    option :changelog, type: :boolean, default: false,
                       desc: "print a markdown changelog for the changes"
    option :impact, type: :boolean, default: false,
                    desc: "print affected schemas and AP publications (requires --manifest)"
    option :manifest, type: :string, banner: "SCHEMAS_YAML",
                      desc: "corpus schema manifest, for --impact"
    option :profile, type: :string, default: "iso10303",
                     desc: "schema profile used to identify application protocol publications"
    def compare(trial_schema, reference_schema)
      path = compare_diff(trial_schema, reference_schema).run
      if path.nil?
        puts "No changes detected between schemas"
        return
      end

      puts "Change YAML file: #{path}"
      manifest = SchemaChangeManifest.from_file(path, version: options[:version])
      write_compare_typed_output(manifest)
      puts manifest.to_changelog if options[:changelog]
      print_compare_impact(manifest, trial_schema) if options[:impact]
    end

    desc "evaluate GRAPH DEFINITION",
         "Evaluate a projection definition over a graph snapshot and return the OutputModel summary"
    option :param, type: :array,
                   desc: "projection parameter binding NAME=VALUE (repeatable)"
    option :profile, type: :array,
                     desc: "profile name available to label/present bindings (repeatable)"
    option :profiles, type: :string,
                      desc: "profiles mapping file (YAML/JSON)"
    def evaluate(graph, definition)
      run_agent("evaluate") do
        snapshot = Agent::Loader.load_graph(File.expand_path(graph))
        profiles = Agent::Loader.load_profiles(
          names: options[:profile],
          path: options[:profiles] ? File.expand_path(options[:profiles]) : nil,
        )
        Agent.execute(Agent::Request.new(
          schema_version: Agent::Request::SCHEMA_VERSION,
          operation: "evaluate",
          graph: snapshot,
          definition: Agent::Loader.load_definition(File.expand_path(definition)),
          parameters: parse_agent_params(options[:param]),
          profiles: profiles,
        ))
      end
    end

    desc "agent REQUEST",
         "Run a structured JSON request (file, or - for stdin) and print the JSON response"
    def agent(request)
      run_agent(nil) do
        Agent.execute(Agent::Loader.load_request(request))
      end
    end

    # `mxg config show --resolved CONFIG...`
    class ConfigCommand < Thor
      namespace "config"

      desc "show CONFIG...",
           "Show the configuration (--resolved: includes and expansions resolved, with origins)"
      option :resolved, type: :boolean,
                        desc: "resolve includes and expansions; show declaration origins"
      option :json, type: :boolean,
                    desc: "output as a machine-readable JSON document"
      def show(*configs)
        paths = expand_paths(configs)
        raise GraphConfigError, "config show: no config file given" if paths.empty?

        if options[:resolved]
          report = GraphConfigReport.new(GraphConfigLoader.new(paths))
          puts(options[:json] ? report.render_json : report.render_text)
        elsif options[:json]
          puts JSON.pretty_generate(
            "config" => paths,
            "files" => paths.map do |path|
              { "path" => path, "content" => File.read(path) }
            end
          )
        else
          paths.each do |path|
            puts "config: #{path}" if paths.size > 1
            print File.read(path)
          end
        end
      end

      no_commands do
        def expand_paths(configs)
          Array(configs).map { |path| File.expand_path(path) }
        end
      end
    end

    desc "config SUBCOMMAND", "Show configuration details (config show CONFIG...)"
    subcommand "config", ConfigCommand

    desc "registry SUBCOMMAND",
         "Manage local packages (registry publish/resolve/verify/lock/audit)"
    subcommand "registry", RegistryCommand

    desc "delivery SUBCOMMAND",
         "Verify delivery sites (delivery verify / delivery verify-published)"
    subcommand "delivery", DeliveryCommand

    desc "conformance SUBCOMMAND",
         "Run the standing conformance service (conformance run/daemon/status)"
    subcommand "conformance", ConformanceCommand

    no_commands do
      def expand_paths(configs)
        Array(configs).map { |path| File.expand_path(path) }
      end

      def export_manifest!(manifest, format)
        path = File.expand_path(manifest.to_s)
        unless File.file?(path) &&
               %w[.yml .yaml].include?(File.extname(path).downcase)
          raise GraphConfigError,
                "export: --format #{format} requires one schema manifest " \
                "file (.yml/.yaml) as input"
        end
        path
      end

      # The schema diff for `mxg compare`: engine, mode, stepmod roots and
      # the change file output path.
      def compare_diff(trial_schema, reference_schema)
        SchemaDiff.new(
          trial_schema: File.expand_path(trial_schema),
          reference_schema: File.expand_path(reference_schema),
          version: options[:version],
          output: options[:output] ? File.expand_path(options[:output]) : nil,
          engine: options[:engine],
          mode: options[:mode],
          trial_stepmod: options[:trial_stepmod],
          reference_stepmod: options[:reference_stepmod],
        )
      end

      def write_compare_typed_output(manifest)
        path = options[:typed_output]
        return unless path

        File.write(path, manifest.to_yaml)
        puts "Typed change manifest: #{path}"
      end

      def print_compare_impact(manifest, trial_schema)
        unless options[:manifest]
          raise Thor::Error, "--impact requires --manifest SCHEMAS_YAML"
        end

        graph = CorpusGraph.from_manifest(options[:manifest])
        impact = SchemaChangeImpact.new(graph, options[:manifest],
                                        profile: options[:profile])
        changed = manifest.schema || File.basename(trial_schema, ".exp")
        puts impact.report(changed).to_yaml
      end

      # Run one agent operation: print the JSON response on stdout and fail
      # with a deterministic error (exit code 1 through the mxg executable)
      # when the response carries error diagnostics.
      def run_agent(fallback_operation)
        response = begin
          yield
        rescue AgentError => e
          Agent.error_response(fallback_operation, e.message, e.code)
        end
        puts JSON.pretty_generate(response.to_hash)
        return if response.valid?

        errors = response.diagnostics.select(&:error?)
        operation = response.operation || fallback_operation || "agent"
        raise AgentError.new(
          "#{operation} failed: #{errors.map(&:message).join('; ')}",
          code: errors.first&.code || "mxg:agent/error",
        )
      end

      def parse_agent_params(values)
        Array(values).each_with_object({}) do |pair, params|
          name, value = pair.to_s.split("=", 2)
          if name.to_s.empty? || value.nil?
            raise AgentError.new(
              "projection parameter must be NAME=VALUE, got #{pair.inspect}",
              code: "mxg:agent/invalid-request",
            )
          end
          params[name] = value
        end
      end

      def preview_options
        GraphPreviewOptions.new(
          watch: options[:watch] == true,
          interval: options[:interval].nil? ? 1.0 : options[:interval].to_f,
          settle_polls: options[:settle_polls].nil? ? 1 : options[:settle_polls].to_i,
          max_builds: options[:max_builds]&.to_i,
        )
      end

      def run_preview(preview, io)
        if options[:watch]
          preview.watch(
            after_build: lambda do |item|
              report_preview(item, preview, io: io, compact: true)
            end
          )
        else
          result = preview.build
          report_preview(result, preview, io: io)
          result
        end
      end

      def report_preview(result, preview, io: $stdout, compact: false)
        if options[:json]
          io.puts(compact ? JSON.generate(result.report) : JSON.pretty_generate(result.report))
          return
        end
        state = result.rebuilt? ? "rebuilt" : "unchanged"
        io.puts "preview: revision #{result.revision}: #{state}, status #{result.status}"
        result.changed.each do |change|
          io.puts "preview: #{change.change} #{change.path}"
        end
        io.puts "preview: overlay #{preview.overlay_path}"
        result.artifacts.each do |artifact|
          io.puts "preview: artifact #{artifact.id} (#{artifact.kind}) -> #{artifact.destination}"
        end
        result.diagnostics.each { |diagnostic| io.puts diagnostic.to_s }
      end

      def fail_preview(result)
        error = result.error
        unless error.is_a?(GraphError)
          error = GraphExecutionError.new(
            "preview failed: #{result.diagnostics.count(&:error?)} error(s)"
          )
        end
        if error.diagnostics.nil? || error.diagnostics.empty?
          error.diagnostics = result.diagnostics
        end
        raise error
      end

      def resolve_config(config_paths, json: false)
        GraphResolver.new(config_paths)
      rescue GraphError => e
        if json
          puts GraphPlan.failure_json(config_paths: config_paths,
                                      diagnostics: [GraphDiagnostic.from_error(e)])
        end
        raise
      end

      def report_failure(config_paths, diagnostics, json: false, error: nil)
        if json
          puts GraphPlan.failure_json(config_paths: config_paths,
                                      diagnostics: diagnostics)
        else
          diagnostics.each { |diagnostic| puts diagnostic.to_s }
        end
        raise error if error

        raise GraphValidationError.new(
          "validation failed: #{diagnostics.count(&:error?)} error(s)"
        )
      end

      def valid_diagnostics?(diagnostics)
        diagnostics.none?(&:error?)
      end

      def report_format(value)
        format = value.to_s.strip.downcase
        format = "text" if format.empty?
        return format if REPORT_FORMATS.include?(format)

        raise GraphConfigError,
              "unknown diagnostics format #{value.inspect} (choose from #{REPORT_FORMATS.join(', ')})"
      end

      # the requested target names: repeated --target flags accumulate and
      # a comma-separated value splits (--target a,b is --target a --target b)
      def target_list
        Array(options[:target]).flatten.flat_map { |value| value.to_s.split(",") }
                               .map(&:strip).reject(&:empty?)
      end

      # the staged build selection (metanorma/mxg#70): nil unless --staged
      def staged_build
        return nil unless options[:staged]

        StagedBuild.new(
          workers: options[:staged_workers],
          batch_size: options[:staged_batch_size],
          shard: options[:staged_shard],
          isolate: options[:staged_shard_isolate],
          exclude: options[:staged_shard_exclude],
          reinflate_shard: options[:staged_reinflate_shard],
        )
      end

      def machine_format?(format)
        %w[json sarif html].include?(format.to_s)
      end

      def render_report(report, format)
        case format.to_s
        when "json" then report.render_json
        when "sarif" then report.render_sarif
        when "html" then report.render_html
        else report.render_text
        end
      end

      # print the report on stdout for machine formats and/or write the
      # report file (format by extension unless an explicit machine format
      # was requested)
      def emit_report(report, format:, report_path: nil)
        if report_path
          target_format = machine_format?(format) ? format : format_from_path(report_path)
          content = render_report(report, target_format)
          path = File.expand_path(report_path)
          FileUtils.mkdir_p(File.dirname(path))
          File.write(path, content)
        end
        puts render_report(report, format) if machine_format?(format)
      end

      def format_from_path(path)
        name = path.to_s.downcase
        return "sarif" if name.end_with?(".sarif", ".sarif.json")
        return "json" if name.end_with?(".json")
        return "html" if name.end_with?(".html", ".htm")
        return "sarif" if name.end_with?(".sarif")

        "text"
      end
    end
  end
end
