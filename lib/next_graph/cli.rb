# frozen_string_literal: true

require "thor"
require "json"

module NextGraph
  # The command-line interface (Thor): validate, plan, build, show the
  # resolved configuration, and scaffold a new config.
  #
  #   bundle exec mxg CONFIG... [--out-root DIR] [--target NAME...] [--check]
  #   bundle exec mxg validate CONFIG...
  #   bundle exec mxg plan CONFIG... [--json] [--target NAME...]
  #   bundle exec mxg build CONFIG... [--target NAME...] [--out-root DIR]
  #   bundle exec mxg config show --resolved CONFIG... [--json]
  #   bundle exec mxg init [DIR] [--id ID] [--force]
  #
  # The default invocation (a config path is the first argument) is routed to
  # the hidden `execute` task (run is a Thor reserved word), so the original
  # `mxg CONFIG...` interface keeps working. A CONFIG is a deliverable/output
  # file (e.g. output1.yml) or an input.yml; its `include:` list composes
  # other config files relative to it.
  class CLI < Thor
    COMMANDS = %w[validate plan build config init help execute].freeze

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
    option :target, type: :array,
                    desc: "targets to build: artifact id or target name (default: all artifacts)"
    option :check, type: :boolean,
                   desc: "validate and print the plan, then stop"
    def execute(*configs)
      Build.new(expand_paths(configs),
                out_root: options[:out_root],
                targets: options[:target]).run(check_only: options[:check])
    end

    desc "validate CONFIG...", "Type-check the composed configuration and report diagnostics"
    def validate(*configs)
      resolver = GraphResolver.new(expand_paths(configs))
      validator = GraphValidator.new(resolver)
      validator.diagnostics.each { |diagnostic| puts diagnostic.to_s }
      if validator.valid?
        puts "validate: ok (#{resolver.processes.size} steps, #{resolver.targets.size} targets)"
      else
        raise GraphValidationError.new(
          "validation failed: #{validator.errors.size} error(s)"
        )
      end
    end

    desc "plan CONFIG...", "Resolve the plan without executing it"
    option :json, type: :boolean,
                  desc: "output the plan as a machine-readable JSON document"
    option :target, type: :array,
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
        dag = resolver.dag(options[:target])
      rescue GraphError => e
        report_failure(config_paths, [GraphDiagnostic.from_error(e)],
                       json: options[:json], error: e)
      end

      plan = GraphPlan.new(resolver: resolver, dag: dag,
                           config_paths: config_paths, targets: options[:target])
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
    option :target, type: :array,
                    desc: "targets to build: artifact id or target name (default: all artifacts)"
    option :check, type: :boolean,
                   desc: "validate and print the plan, then stop"
    def build(*configs)
      Build.new(expand_paths(configs),
                out_root: options[:out_root],
                targets: options[:target]).run(check_only: options[:check])
    end

    desc "init [DIR]", "Scaffold a minimal valid configuration"
    option :force, type: :boolean, desc: "overwrite existing files"
    option :id, type: :string, desc: "config id (default: the directory name)"
    def init(dir = ".")
      scaffold = ConfigScaffold.new(dir: dir, id: options[:id])
      scaffold.write(force: options[:force]).each { |path| puts "create #{path}" }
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

    no_commands do
      def expand_paths(configs)
        Array(configs).map { |path| File.expand_path(path) }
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
    end
  end
end
