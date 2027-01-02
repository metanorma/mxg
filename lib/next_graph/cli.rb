# frozen_string_literal: true

require "thor"
require "json"
require "fileutils"
require "stringio"
require "time"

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
  #   bundle exec mxg generate-schemas [--exclude-paths PATTERN] SITE_MANIFEST SCHEMA_MANIFEST
  #   bundle exec mxg extract-terms [-u URN] [--language-code LANG] [--profile PROFILE] [--edition N] [--language-codes ...] SCHEMA_MANIFEST OUTPUT_DIR
  #   bundle exec mxg generate-register [-u URN] --id ID --ref REF [--profile PROFILE] SCHEMA_MANIFEST OUTPUT_PATH
  #   bundle exec mxg ingest-translations [-o OUT] CONCEPTS_DIR TRANSLATIONS_FILE
  #   bundle exec mxg resolve URN|--all --manifest FILE [--concepts DIR] [--register FILE] -o OUT
  #   bundle exec mxg serve DIRECTORY [--port N]
  #   bundle exec mxg package-gcr CONCEPTS_DIR --register FILE --shortname NAME --version V --title T --description D -o OUT
  #   bundle exec mxg dataset-gate PATH... [--repo-root DIR]
  #   bundle exec mxg term-reference-gate LOG [--baseline N] [--max N]
  #
  # The default invocation (a config path is the first argument) is routed to
  # the hidden `execute` task (run is a Thor reserved word), so the original
  # `mxg CONFIG...` interface keeps working. A CONFIG is a deliverable/output
  # file (e.g. output1.yml) or an input.yml; its `include:` list composes
  # other config files relative to it.
  class CLI < Thor
    COMMANDS = %w[validate plan build preview parity config registry delivery
                  conformance fleet standard init help execute resolve query diff evaluate agent
                  export corpus mcp compare generate-schemas generate_schemas
                  reformat convert-jsdai convert_jsdai check_svg_quality
                  check-svg-quality expressir provenance
                  extract-terms generate-register ingest-translations serve
                  package-gcr dataset-gate term-reference-gate].freeze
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
    option :profile, type: :string,
                     desc: "execution profile: release (default), strict, preview, draft, editor, quiet"
    option :strict, type: :boolean, default: false,
                    desc: "treat warnings as errors (strict profile)"
    option :warnings_as_errors, type: :boolean, default: false,
                               desc: "escalate warning diagnostics to aborts"
    option :max_errors, type: :numeric,
                        desc: "maximum error diagnostics before forcing an abort"
    option :console, type: :string,
                     desc: "console sink: full | summary | quiet"
    option :structured, type: :string,
                        desc: "structured sink: precono | json | both | none"
    option :abort_on_error, type: :boolean, default: false,
                            desc: "force error diagnostics to abort"
    option :keep_going, type: :boolean, default: false,
                        desc: "continue with fallback rendering on document errors"
    def execute(*configs)
      Build.new(expand_paths(configs),
                out_root: options[:out_root],
                targets: target_list, strict: options[:strict] ? true : nil,
                execution_profile: options[:profile],
                diagnostic_overrides: diagnostic_cli_overrides).run(check_only: options[:check])
    end

    # `mxg validate ...` is the ValidateCommand subcommand group: the
    # default task `mxg validate CONFIG...` type-checks the composed
    # configuration; `mxg validate closure|links|anchors|svgmap|mappings|
    # load|coverage` run the EXPRESS corpus validation gates (#93–#96).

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
                    desc: "treat warnings as errors (strict profile)"
    option :profile, type: :string,
                     desc: "execution profile: release (default), strict, preview, draft, editor, quiet"
    option :warnings_as_errors, type: :boolean, default: false,
                               desc: "escalate warning diagnostics to aborts"
    option :max_errors, type: :numeric,
                        desc: "maximum error diagnostics before forcing an abort"
    option :console, type: :string,
                     desc: "console sink: full | summary | quiet"
    option :structured, type: :string,
                        desc: "structured sink: precono | json | both | none"
    option :abort_on_error, type: :boolean, default: false,
                            desc: "force error diagnostics to abort"
    option :keep_going, type: :boolean, default: false,
                        desc: "continue with fallback rendering on document errors"
    option :diagnostics_json, type: :string,
                              desc: "write the Diagnostic#to_json diagnostics file to FILE"
    option :diagnostics_precono, type: :string,
                                 desc: "write the Precono diagnostic events (JSONL) to FILE"
    option :cache, type: :boolean, default: true,
                   desc: "use the content-addressed target cache (--no-cache runs clean)"
    option :lock, type: :string,
                  desc: "verify the build against a lock file (write it when absent)"
    option :parity, type: :boolean, default: false,
                    desc: "run the cross-artifact parity harness after building"
    option :budget, type: :string,
                    desc: "performance budget policy file (YAML); the evaluation is recorded in build/report.json and its diagnostics gate a strict budget"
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
    option :compile, type: :boolean, default: true,
                     desc: "compile or skip compile of the collection documents (--no-compile reuses existing outputs)"
    option :ext, type: :string, aliases: "-x",
                 desc: "comma-separated schema-doc output formats (e.g. html) — overrides the template defaults"
    option :schemas_all_path, type: :string, aliases: "-s",
                              desc: "generate a file that contains all schemas in the collection"
    option :no_valid, type: :boolean, default: false,
                      desc: "skip Metanorma document validation (metanorma --no-valid)"
    option :unresolved_eref_markers, type: :boolean, default: false,
                                     desc: "emit unresolved-eref span markers for cross-document erefs"
    option :jobs, type: :numeric,
                  desc: "concurrent per-schema export workers"
    option :incremental, type: :boolean, default: false,
                         desc: "re-render only changed schemas and their transitive dependents (state file defaults to plain_schemas/.suma-build-state.json)"
    option :state_file, type: :string,
                        desc: "path to the incremental build state file"
    option :provenance, type: :string,
                        desc: "write a provenance manifest (sha256 of inputs and outputs + toolchain versions) to this path"
    option :sign, type: :string, banner: "METHOD",
                  desc: "sign the provenance manifest: minisign or sigstore"
    option :sign_key, type: :string,
                      desc: "signing key (minisign requires it; sigstore signs keylessly when omitted)"
    def build(*configs)
      paths = expand_paths(configs)
      format = report_format(options[:format])
      build = Build.new(
        paths, out_root: options[:out_root], targets: target_list,
        cache: options[:cache], strict: options[:strict] ? true : nil,
        execution_profile: options[:profile],
        diagnostic_overrides: diagnostic_cli_overrides,
        lock: options[:lock], parity: options[:parity],
        budget: options[:budget],
        staged: staged_build,
        compile: options[:compile], ext: options[:ext],
        schemas_all_path: options[:schemas_all_path],
        no_valid: options[:no_valid],
        unresolved_eref_markers: options[:unresolved_eref_markers],
        jobs: options[:jobs], incremental: options[:incremental],
        state_file: options[:state_file], provenance: options[:provenance],
        sign: options[:sign], sign_key: options[:sign_key],
      )
      error = nil
      quiet_console = build.profile&.console.to_s == "quiet" &&
                      !machine_format?(format)
      original_stdout = $stdout
      $stdout = StringIO.new if quiet_console
      begin
        build.run(check_only: options[:check])
      rescue GraphError => e
        error = e
      ensure
        $stdout = original_stdout if quiet_console
      end

      diagnostics = error ? (error.diagnostics || build.all_diagnostics) : build.all_diagnostics
      diagnostics = [GraphDiagnostic.from_error(error)] if error && diagnostics.empty?
      report = GraphDiagnosticReport.new(
        diagnostics: diagnostics, config_paths: paths, strict: build.strict?
      )
      emit_report(report, format: format, report_path: options[:report])
      evaluation = evaluation_for_cli(diagnostics, build)
      write_cli_structured_sinks(evaluation)
      if error
        console = DiagnosticSink.console(evaluation)
        unless machine_format?(format) || options[:check] || console.empty?
          puts console
        end
        raise error
      end
      if options[:check] || machine_format?(format)
        return
      end
      puts DiagnosticSink.console(evaluation) unless build.profile&.console.to_s == "quiet"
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
    option :profile, type: :string,
                     desc: "execution profile: release (default), strict, preview, draft, editor, quiet"
    option :strict, type: :boolean, default: false,
                    desc: "treat warnings as errors (strict profile)"
    option :warnings_as_errors, type: :boolean, default: false,
                               desc: "escalate warning diagnostics to aborts"
    option :max_errors, type: :numeric,
                        desc: "maximum error diagnostics before forcing an abort"
    option :console, type: :string,
                     desc: "console sink: full | summary | quiet"
    option :structured, type: :string,
                        desc: "structured sink: precono | json | both | none"
    option :abort_on_error, type: :boolean, default: false,
                            desc: "force error diagnostics to abort"
    option :keep_going, type: :boolean, default: false,
                        desc: "continue with fallback rendering on document errors"
    option :diagnostics_json, type: :string,
                              desc: "write the Diagnostic#to_json diagnostics file to FILE"
    option :diagnostics_precono, type: :string,
                                 desc: "write the Precono diagnostic events (JSONL) to FILE"
    def preview(*configs)
      paths = expand_paths(configs)
      preview = GraphPreview.new(
        paths, out_root: options[:out_root], targets: target_list,
        cache: options[:cache], budget: options[:budget],
        execution_profile: options[:profile],
        diagnostic_overrides: diagnostic_cli_overrides,
        strict: options[:strict] ? true : nil,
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
      if result && !options[:json]
        diagnostics = result.diagnostics
        build = result.build
        evaluation = DiagnosticPolicy.evaluate(
          build&.profile || ExecutionProfile.builtin("release"),
          diagnostics, suppression: build&.suppression,
        )
        write_cli_structured_sinks(evaluation)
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

    desc "export FILES...",
         "Export EXPRESS schemas: manifests (.yml/.yaml) or standalone .exp " \
         "files as plain/annotated EXPRESS (default --format express, " \
         "optional ZIP, profile, AP publication bundle), or an EXPRESS " \
         "schema manifest to OWL/Turtle or JSON Schema 2020-12 " \
         "(--format owl|jsonschema)"
    option :format, type: :string, default: "express", banner: "FORMAT",
                    desc: "output format: express (default: plain/annotated " \
                          "EXPRESS) | owl | jsonschema"
    option :output, type: :string, aliases: "-o",
                    desc: "output directory path"
    option :annotations, type: :boolean, default: false,
                         desc: "express format: include annotations (remarks/comments)"
    option :zip, type: :boolean, default: false,
                 desc: "express format: create a ZIP archive of the exported schemas"
    option :publication, type: :string, banner: "SCHEMA_ID",
                         desc: "express format: export an AP publication bundle: the lead schema plus its transitive USE-FROM/REFERENCE closure under <output>/<lead_id>/"
    option :profile, type: :string, default: "iso10303",
                     desc: "schema profile (iso10303, generic, or ifc)"
    option :jobs, type: :numeric,
                  desc: "express format: concurrent schema export workers"
    option :cache_dir, type: :string,
                       desc: "express format: content-addressed schema cache directory (default: $SUMA_SCHEMA_CACHE_DIR)"
    option :urn, type: :string, banner: "URN",
                 desc: "corpus URN base before the :tech component (required " \
                       "for owl; defaults to urn:suma for jsonschema)"
    option :corpus, type: :boolean, default: false,
                    desc: "owl/jsonschema: emit the combined corpus document " \
                          "instead of one per schema (OWL also emits the " \
                          "schema ontologies it imports)"
    def export(*files)
      format = options[:format].to_s.downcase
      case format
      when "owl", "jsonschema"
        export_format_projection(files, format)
      when "express"
        export_express(files)
      else
        raise GraphConfigError,
              "export: unsupported format #{options[:format].inspect} " \
              "(use express, owl or jsonschema)"
      end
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

    desc "generate-schemas METANORMA_MANIFEST_FILE SCHEMA_MANIFEST_FILE",
         "Generate an EXPRESS schema manifest from a Metanorma site manifest"
    option :exclude_paths, type: :string, aliases: "-e",
                           desc: "exclude schema paths matching this pattern (e.g. `*_lf.exp`)"
    def generate_schemas(metanorma_manifest_file, schema_manifest_file)
      path = SchemaManifestGenerator.new(
        metanorma_manifest_file, schema_manifest_file,
        exclude_paths: options[:exclude_paths],
      ).generate
      puts "generate-schemas: #{path}"
    end

    desc "reformat EXPRESS_FILE_PATH", "Reformat EXPRESS files"
    option :recursive, type: :boolean, default: false, aliases: "-r",
                       desc: "reformat EXPRESS files under the specified path recursively"
    def reformat(express_file_path)
      path = File.expand_path(express_file_path)
      files = reformat_files(path)
      if files.empty? && !File.file?(path) && !File.exist?(path)
        raise Errno::ENOENT, "Specified EXPRESS file `#{express_file_path}` not found."
      end
      if File.file?(path) && File.extname(path).downcase != ".exp"
        raise ArgumentError, "Specified file `#{express_file_path}` is not an EXPRESS file."
      end
      raise Errno::ENOENT, "No EXPRESS files found in `#{express_file_path}`." if files.empty?

      files.each { |file| reformat_one(file) }
    end

    desc "convert-jsdai XML_FILE IMAGE_FILE OUTPUT_DIR",
         "Convert a JSDAI XML figure and its image to SVG and EXP files"
    def convert_jsdai(xml_file, image_file, output_dir)
      xml = File.expand_path(xml_file)
      image = File.expand_path(image_file)
      out = File.expand_path(output_dir)
      raise Errno::ENOENT, "XML file not found: #{xml_file}" unless File.exist?(xml)
      raise Errno::ENOENT, "Image file not found: #{image_file}" unless File.exist?(image)
      raise ArgumentError, "Specified path is not a file: #{xml_file}" unless File.file?(xml)
      raise ArgumentError, "Specified path is not a file: #{image_file}" unless File.file?(image)

      FileUtils.mkdir_p(out)
      figure = Jsdai::Figure.new(xml, image)
      basename = File.basename(xml, ".xml")
      svg_output = File.join(out, "#{basename}.svg")
      exp_output = File.join(out, "#{basename}.exp")
      File.write(svg_output, figure.to_svg)
      File.write(exp_output, figure.to_exp)
      puts "convert-jsdai: #{svg_output}"
      puts "convert-jsdai: #{exp_output}"
    end

    desc "check_svg_quality [PATH]",
         "Scan SVG files against an eikogram-svg profile and report by error count/format"
    option :pattern, type: :string, default: "**/*.svg",
                     desc: "glob pattern for finding SVG files under a directory"
    option :profile, type: :string,
                     desc: "eikogram-svg profile name or profile file path"
    option :format, type: :string, default: "terminal",
                    desc: "output format: terminal, json, or yaml"
    option :output, type: :string, aliases: "-o",
                    desc: "write the report to this file"
    option :min_errors, type: :numeric,
                        desc: "only report files with at least this many errors"
    option :limit, type: :numeric,
                   desc: "maximum number of files to report"
    option :sort, type: :string, default: "errors",
                  desc: "sort by: errors (most errors first) or quality (lowest scores first)"
    def check_svg_quality(path = "schemas")
      files = svg_quality_files(File.expand_path(path))
      if files.empty?
        puts "check_svg_quality: no SVG files found under #{path}"
        return
      end
      scanner = SvgQuality::Scanner.new(profile: options[:profile])
      batch = if files.size == 1
                SvgQuality::BatchReport.new([scanner.scan_file(files.first)])
              else
                scanner.scan(files)
              end
      batch = options[:sort].to_s == "quality" ? batch.sort_by_quality : batch.sort_by_errors
      batch = batch.filter_by_min_errors(options[:min_errors])
      batch = batch.limit(options[:limit])
      puts svg_quality_formatter(batch).format
    end

    desc "expressir SUBCOMMAND ...ARGS",
         "Expressir CLI passthrough for operations not wrapped elsewhere"
    def expressir(*args)
      require "expressir/cli"

      Expressir::Cli.start(args)
    end

    desc "init [DIR]", "Scaffold a minimal valid configuration"
    option :force, type: :boolean, desc: "overwrite existing files"
    option :id, type: :string, desc: "config id (default: the directory name)"
    def init(dir = ".")
      scaffold = ConfigScaffold.new(dir: dir, id: options[:id])
      scaffold.write(force: options[:force]).each { |path| puts "create #{path}" }
    end

    desc "resolve GRAPH TARGET | URN",
         "Resolve a node by address, id or alias in a graph snapshot, or a terminology URN to canonical JSON + HTML artifacts"
    option :pin, type: :string,
                 desc: "revision pin file (YAML/JSON) to resolve and check for drift"
    option :manifest, type: :string,
                      desc: "schema manifest used for schema/entity URNs (terminology mode)"
    option :urn, type: :string,
                 desc: "corpus URN base (defaults to the register URN)"
    option :concepts, type: :string,
                      desc: "directory of Glossarist concept YAML files"
    option :register, type: :string,
                      desc: "Glossarist register.yaml (dataset URN)"
    option :output, type: :string, aliases: "-o",
                    desc: "artifact output directory (terminology mode)"
    option :all, type: :boolean, default: false,
                 desc: "emit artifacts for every known URN"
    def resolve(*args)
      return resolve_urn_artifacts(args) if urn_resolution?

      graph, target = args
      if graph.nil? || target.nil?
        raise ArgumentError, "resolve: GRAPH and TARGET are required"
      end

      run_agent("resolve") do
        snapshot = Agent::Loader.load_graph(File.expand_path(graph))
        pin = options[:pin] ? Agent::Loader.load_pin(File.expand_path(options[:pin])) : nil
        Agent.execute(Agent::Request.new(
          schema_version: Agent::Request::SCHEMA_VERSION,
          operation: "resolve", target: target, graph: snapshot, pin: pin,
        ))
      end
    end

    desc "extract-terms SCHEMA_MANIFEST OUTPUT_PATH",
         "Extract terms from SCHEMA_MANIFEST into Glossarist v3 format"
    option :language_code, type: :string, default: "eng", aliases: "-l",
                           desc: "language code for the Glossarist"
    option :urn, type: :string, required: true, aliases: "-u",
                 desc: "URN for the dataset source (used for section references)"
    option :profile, type: :string, default: "iso10303",
                     desc: "corpus profile (iso10303, generic, or ifc)"
    option :edition, type: :numeric,
                     desc: "owning edition recorded on each concept"
    option :language_codes, type: :array,
                            desc: "additional linked localization languages (the primary language is always included)"
    def extract_terms(schema_manifest, output_path)
      collections = Terminology::TermExtractor.new(
        schema_manifest, output_path,
        language_code: options[:language_code],
        urn: options[:urn],
        profile: options[:profile],
        edition: options[:edition],
        language_codes: options[:language_codes],
      ).call
      puts "Extracted #{collections.sum(&:size)} concepts from " \
           "#{collections.size} schemas to #{File.expand_path(output_path)}"
    end

    desc "generate-register SCHEMA_MANIFEST OUTPUT_PATH",
         "Generate a Glossarist register.yaml with hierarchical sections"
    option :language_code, type: :string, default: "eng", aliases: "-l",
                           desc: "language code for section names"
    option :urn, type: :string, required: true, aliases: "-u",
                 desc: "URN prefix for the dataset"
    option :id, type: :string, required: true,
                desc: "dataset identifier (e.g. iso10303-2-express)"
    option :ref, type: :string, required: true,
                 desc: "human-readable reference label"
    option :owner, type: :string,
                   desc: "owner of the dataset (default ISO/TC 184/SC 4)"
    option :profile, type: :string, default: "iso10303",
                     desc: "corpus profile (iso10303, generic, or ifc)"
    option :year, type: :numeric,
                  desc: "edition year for the register"
    option :supersedes, type: :string,
                        desc: "URN/ref of the superseded edition"
    option :edition, type: :numeric,
                     desc: "edition number (tagged as edition:N)"
    def generate_register(schema_manifest, output_path)
      register = Terminology::RegisterManifestGenerator.new(
        schema_manifest, output_path,
        urn: options[:urn],
        id: options[:id],
        ref: options[:ref],
        language_code: options[:language_code],
        owner: options[:owner] || Terminology::RegisterManifestGenerator::DEFAULT_OWNER,
        profile: options[:profile],
        year: options[:year],
        supersedes: options[:supersedes],
        edition: options[:edition],
      ).generate
      puts "Wrote #{File.join(File.expand_path(output_path), 'register.yaml')} " \
           "(#{register.sections.size} categories)"
    end

    desc "ingest-translations CONCEPTS_DIR TRANSLATIONS_FILE",
         "Overlay translated localized-concept content onto Glossarist concepts"
    option :output, type: :string, aliases: "-o",
                    desc: "write updated concepts here (default: update CONCEPTS_DIR in place)"
    def ingest_translations(concepts_dir, translations_file)
      raise Errno::ENOENT, translations_file unless File.file?(translations_file)

      applied = Terminology::TranslationIngester.new(
        concepts_dir: concepts_dir,
        translations: translations_file,
        output_dir: options[:output],
      ).ingest
      puts "Applied #{applied.values.sum(&:size)} translation(s) " \
           "to #{applied.size} concept(s)."
    end

    desc "serve DIRECTORY",
         "Serve resolved URN artifacts locally with Accept negotiation"
    option :port, type: :numeric, default: Terminology::ArtifactServer::DEFAULT_PORT,
                  desc: "TCP port to listen on"
    def serve(directory)
      server = Terminology::ArtifactServer.new(directory, port: options[:port])
      puts "Serving #{File.expand_path(directory)} on port #{options[:port]} (Ctrl-C stops the server)."
      server.start
    end

    desc "package-gcr CONCEPTS_DIR",
         "Package extracted Glossarist concepts into a .gcr archive"
    option :register, type: :string, required: true,
                      desc: "register.yaml (dataset identity)"
    option :shortname, type: :string, required: true,
                       desc: "dataset id"
    option :version, type: :string, required: true,
                     desc: "semver of this dataset release"
    option :title, type: :string, required: true,
                   desc: "human-readable dataset title"
    option :description, type: :string, required: true,
                         desc: "dataset description"
    option :created_at, type: :string,
                        desc: "package timestamp (ISO 8601); pin for reproducible archives"
    option :output, type: :string, aliases: "-o", required: true,
                    desc: "output directory for the .gcr archives"
    def package_gcr(concepts_dir)
      paths = Terminology::GcrPackage.new(
        concepts_dir: concepts_dir,
        register_file: options[:register],
        shortname: options[:shortname],
        version: options[:version],
        title: options[:title],
        description: options[:description],
        created_at: pinned_time,
      ).write(options[:output])
      paths.each { |path| puts "Wrote GCR package: #{path}" }
    end

    desc "dataset-gate PATH...",
         "Fail when any derived dataset path is tracked by git (dataset never committed)"
    option :repo_root, type: :string, default: ".",
                       desc: "repository root"
    option :json, type: :boolean, desc: "print the gate report JSON"
    def dataset_gate(*paths)
      report = Terminology::DatasetGate.new(
        paths: paths, repo_root: options[:repo_root],
      ).check
      emit_gate(report)
    end

    desc "term-reference-gate LOG",
         "STANDOC_27 term-reference integrity gate over a compile log (baseline 1, fail > 100)"
    option :baseline, type: :numeric,
                      desc: "baseline unresolved term references (default 1)"
    option :max, type: :numeric,
                 desc: "fail when unresolved references exceed this gate (default 100)"
    option :json, type: :boolean, desc: "print the gate report JSON"
    def term_reference_gate(log)
      report = Terminology::TermReferenceGate.new(
        log,
        baseline: options[:baseline] || Terminology::TermReferenceGate::DEFAULT_BASELINE,
        max: options[:max] || Terminology::TermReferenceGate::DEFAULT_MAX,
      ).check
      emit_gate(report)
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

    desc "validate SUBCOMMAND",
         "Validate the composed configuration or run an EXPRESS corpus gate " \
         "(validate closure/links/anchors/svgmap/mappings/load/coverage)"
    subcommand "validate", ValidateCommand

    desc "registry SUBCOMMAND",
         "Manage local packages (registry publish/resolve/verify/lock/audit)"
    subcommand "registry", RegistryCommand

    desc "delivery SUBCOMMAND",
         "Verify delivery sites (delivery verify / delivery verify-published)"
    subcommand "delivery", DeliveryCommand

    desc "conformance SUBCOMMAND",
         "Run the standing conformance service (conformance run/daemon/status)"
    subcommand "conformance", ConformanceCommand

    desc "fleet SUBCOMMAND",
         "Convert the flavor/taste fleet to data packages (fleet plan/run/status/verify/roster)"
    subcommand "fleet", FleetCommand

    desc "standard SUBCOMMAND",
         "Publish, version, query and validate living-standard graph editions (standard publish/update/resolve/...)"
    subcommand "standard", StandardCommand

    desc "provenance SUBCOMMAND",
         "Verify or sign build provenance manifests (provenance verify/sign)"
    subcommand "provenance", ProvenanceCommand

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

      # The ExpressSchema instances an `export` invocation writes: the
      # manifest's entries laid out under the profile's category
      # directories, standalone .exp files at the output root, or a
      # publication bundle's transitive closure under <output>/<lead_id>/.
      def export_schemas(paths, output_root, profile, cache)
        if options[:publication]
          lead = options[:publication]
          return publication_schemas(paths, output_root, lead, profile, cache)
        end

        paths.flat_map do |file|
          export_schemas_for_file(file, output_root, profile, cache)
        end
      end

      def publication_schemas(paths, output_root, lead, profile, cache)
        unless paths.size == 1 &&
               %w[.yml .yaml].include?(File.extname(paths.first).downcase)
          raise ArgumentError,
                "--publication requires exactly one schema manifest file " \
                "(.yml/.yaml) as input"
        end
        Publication.new(
          lead_id: lead, schema_manifest_file: paths.first,
          profile: profile, cache: cache,
        ).schemas(output_path: File.join(output_root, lead))
      end

      def export_schemas_for_file(file, output_root, profile, cache)
        case File.extname(file).downcase
        when ".yml", ".yaml"
          manifest = Expressir::SchemaManifest.from_file(file)
          manifest.schemas.map do |entry|
            directory = SchemaCategory.for_schema(
              id: entry.id, path: entry.path, profile: profile,
            ).directory
            ExpressSchema.new(
              id: entry.id, path: entry.path.to_s,
              output_path: File.join(output_root, directory),
              is_standalone_file: false, profile: profile, cache: cache,
            )
          end
        when ".exp"
          [ExpressSchema.new(
            id: nil, path: file, output_path: output_root,
            is_standalone_file: true, profile: profile, cache: cache,
          )]
        else
          raise ArgumentError,
                "Unsupported file type: #{file}. Only .yml, .yaml, and .exp " \
                "files are supported."
        end
      end

      def export_express(files)
        require "expressir"

        raise GraphConfigError, "export: at least one file must be specified" if files.empty?

        output = options[:output].to_s
        raise GraphConfigError, "export: -o OUT is required" if output.empty?

        paths = files.map { |file| File.expand_path(file) }
        paths.each do |path|
          raise Errno::ENOENT, "Specified file `#{path}` not found." unless File.exist?(path)
        end
        profile = SchemaProfile.fetch(options[:profile])
        output_root = File.expand_path(output)
        cache = SchemaCache.build(options[:cache_dir] ? { cache_dir: options[:cache_dir] } : {})
        schemas = export_schemas(paths, output_root, profile, cache)
        exporter_options = { annotations: options[:annotations], create_zip: options[:zip] }
        exporter_options[:jobs] = options[:jobs] unless options[:jobs].nil?
        exporter_options[:cache_dir] = options[:cache_dir] unless options[:cache_dir].nil?
        SchemaExporter.new(
          schemas: schemas, output_path: output_root, options: exporter_options,
        ).export
        puts "export: #{schemas.size} schema(s) -> #{output_root}"
      end

      # `mxg export --format owl|jsonschema`: the EXPRESS corpus projection
      # export over one schema manifest.
      def export_format_projection(files, format)
        if files.empty?
          raise GraphConfigError, "export: at least one file must be specified"
        end
        path = export_manifest!(files.first, format)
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
        written = if format == "owl"
                    exporter.write_owl(urn: urn,
                                       corpus: options[:corpus] == true)
                  else
                    exporter.write_jsonschema(
                      urn: urn.empty? ? nil : urn,
                      corpus: options[:corpus] == true,
                    )
                  end
        puts "export: wrote #{written.length} file(s) to #{File.expand_path(output)}"
      end

      def reformat_files(path)
        return [path] if File.file?(path)

        if File.directory?(path)
          pattern = options[:recursive] ? "**/*.exp" : "*.exp"
          Dir.glob(File.join(path, pattern))
             .select { |file| File.file?(file) }.sort
        else
          []
        end
      end

      def reformat_one(file)
        result = ExpressReformatter.call(File.read(file))
        if result.changed?
          File.write(file, result.content)
          puts "Reformatted EXPRESS file and saved to #{file}"
        else
          puts "No changes made to #{file}"
        end
      end

      def svg_quality_files(path)
        if File.directory?(path)
          Dir.glob(File.join(path, options[:pattern]))
             .select { |file| File.file?(file) }.sort
        elsif File.file?(path) && File.extname(path).downcase == ".svg"
          [path]
        else
          []
        end
      end

      def svg_quality_formatter(batch)
        output = options[:output]
        case options[:format].to_s.downcase
        when "json"
          SvgQuality::Formatters::JsonFormatter.new(batch, output: output)
        when "yaml", "yml"
          SvgQuality::Formatters::YamlFormatter.new(batch, output: output)
        else
          SvgQuality::Formatters::TerminalFormatter.new(
            batch, output: output, sort: options[:sort].to_sym,
          )
        end
      end

      # terminology resolve mode: selected by its own options, keeping the
      # graph-agent `resolve GRAPH TARGET` interface intact.
      def urn_resolution?
        options[:manifest] || options[:all] || options[:concepts] ||
          options[:register] || options[:output]
      end

      def resolve_urn_artifacts(args)
        manifest = options[:manifest]
        output = options[:output]
        if manifest.to_s.empty?
          raise ArgumentError, "resolve: --manifest is required for URN resolution"
        end
        if output.to_s.empty?
          raise ArgumentError, "resolve: -o/--output is required for URN resolution"
        end

        resolver = Terminology::UrnResolver.new(
          manifest_file: manifest,
          urn: options[:urn],
          concepts_dir: options[:concepts],
          register_file: options[:register],
        )
        if options[:all]
          count = resolver.write(output)
          puts "Wrote #{count} URN artifacts to #{File.expand_path(output)}"
        elsif args.first
          resolver.write_urn(args.first, output)
          puts "Resolved #{args.first}"
        else
          raise ArgumentError, "provide a URN or use --all"
        end
      end

      def pinned_time
        return nil if options[:created_at].nil?

        require "time"
        Time.iso8601(options[:created_at])
      end

      def emit_gate(report)
        if options[:json]
          puts report.render_json
        elsif report.passed?
          puts gate_summary(report)
        end
        return if report.passed?

        raise Terminology::Error.new(
          report.violations.join("; "),
          code: "mxg:terminology/#{report.gate}-gate",
        )
      end

      def gate_summary(report)
        if report.gate == Terminology::TermReferenceGate::GATE_NAME
          "term references: #{report.count} unresolved " \
            "(baseline #{report.baseline}, gate > #{report.max})"
        else
          "dataset-gate: ok (#{Array(report.tracked).size} tracked files)"
        end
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
        if result.build&.profile
          evaluation = DiagnosticPolicy.evaluate(
            result.build.profile, result.diagnostics,
            suppression: result.build.suppression,
          )
          text = DiagnosticSink.console(evaluation)
          io.puts(text) unless text.empty?
        else
          result.diagnostics.each { |diagnostic| io.puts diagnostic.to_s }
        end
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

      # The CLI diagnostic overrides passed to ExecutionProfile resolution
      # (precedence CLI > project config > built-in).
      def diagnostic_cli_overrides
        overrides = {}
        overrides["name"] = options[:profile] if options[:profile] && !options[:profile].to_s.empty?
        overrides["warnings_as_errors"] = true if options[:warnings_as_errors]
        overrides["max_errors"] = options[:max_errors].to_i if options[:max_errors]
        overrides["console"] = options[:console].to_s if options[:console] && !options[:console].to_s.empty?
        overrides["structured"] = options[:structured].to_s if options[:structured] && !options[:structured].to_s.empty?
        level = {}
        if options[:abort_on_error]
          level["error"] = "abort"
          level["fatal"] = "abort"
        end
        if options[:keep_going]
          level["error"] = "fallback"
          level["fatal"] = "abort"
        end
        overrides["on_level"] = level unless level.empty?
        overrides["name"] = "strict" if options[:strict] && !overrides.key?("name")
        overrides
      end

      def evaluation_for_cli(diagnostics, build)
        build&.diagnostic_evaluation ||
          DiagnosticPolicy.evaluate(
            build&.profile || ExecutionProfile.builtin("release"),
            diagnostics, suppression: build&.suppression,
          )
      end

      def write_cli_structured_sinks(evaluation)
        if options[:diagnostics_json] && !options[:diagnostics_json].to_s.empty?
          path = File.expand_path(options[:diagnostics_json].to_s)
          FileUtils.mkdir_p(File.dirname(path))
          File.write(path, DiagnosticSink.json_report(evaluation))
        end
        return unless options[:diagnostics_precono] && !options[:diagnostics_precono].to_s.empty?

        path = File.expand_path(options[:diagnostics_precono].to_s)
        FileUtils.mkdir_p(File.dirname(path))
        File.write(path, DiagnosticSink.precono_jsonl(evaluation))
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
