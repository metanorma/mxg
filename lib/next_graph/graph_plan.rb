# frozen_string_literal: true

require "json"

module NextGraph
  # The resolved plan — the GraphDag for the requested targets (or all
  # artifacts), the artifacts to write, and the config/source/out roots.
  # Renders as text (the human plan) or as a machine-readable JSON document
  # (nodes, processes, artifacts, diagnostics); nothing is executed.
  class GraphPlan
    attr_reader :resolver, :dag, :config_paths, :targets, :out_root, :source_root, :artifacts

    def initialize(resolver:, dag:, config_paths:, targets: nil, out_root: nil)
      @resolver = resolver
      @dag = dag
      @config_paths = Array(config_paths).map { |path| File.expand_path(path) }
      @targets = Array(targets)
      @sample = File.dirname(@config_paths.first)
      @source_root = File.expand_path(resolver.source_root || @sample, @sample)
      @out_root = out_root ? File.expand_path(out_root) : @sample
      @artifacts = selected_artifacts
    end

    def render_text
      lines = []
      lines << "plan: #{@dag.processes.map(&:output).join(' -> ')}"
      lines << "targets:"
      @dag.each { |node| lines << node_line(node) }
      lines << "artifacts:"
      @artifacts.each { |output| lines << artifact_line(output) }
      unless projections.empty?
        lines << "projections:"
        projections.each do |projection|
          lines << "  #{projection['name']} (#{projection['source']}): " \
                   "emits #{Array(projection.dig('definition', 'emit'))
                                 .map { |emit| emit['kind'] }.join(', ')}"
        end
      end
      lines.join("\n")
    end

    def render_json(diagnostics: [])
      document = report
      document["valid"] = diagnostics.none?(&:error?)
      document["diagnostics"] = self.class.diagnostic_reports(diagnostics)
      JSON.pretty_generate(document)
    end

    def self.failure_json(config_paths: [], diagnostics: [])
      JSON.pretty_generate(
        "schema_version" => "1",
        "valid" => false,
        "config" => Array(config_paths).map { |path| File.expand_path(path) },
        "diagnostics" => diagnostic_reports(diagnostics)
      )
    end

    def self.diagnostic_reports(diagnostics)
      GraphDiagnosticReport.diagnostic_reports(diagnostics)
    end

    private

    def selected_artifacts
      filter = @targets.empty? ? nil : @targets
      @resolver.outputs.select do |output|
        filter.nil? || filter.include?(output.id) ||
          !(output.required_targets & filter).empty?
      end
    end

    def node_line(node)
      origin = node.target.origin ? " @ #{node.target.origin.position}" : ""
      if node.source?
        "  #{node.id} (#{node.kind}) source#{origin}"
      else
        process = node.process
        "  #{node.id} (#{node.kind}) <- #{process.id} " \
          "(#{process.processor.name}.#{process.method.name})#{origin}"
      end
    end

    def artifact_line(output)
      destination = output.args["destination"]
      origin = output.origin ? " @ #{output.origin.position}" : ""
      "  #{output.id} (#{output.processor.name}.#{output.method.name}): " \
        "#{output.required_targets.join(', ')} -> #{destination}#{origin}"
    end

    def report
      {
        "schema_version" => "1",
        "config" => @config_paths,
        "source_root" => @source_root,
        "out_root" => @out_root,
        "requested_targets" => @targets,
        "plan" => @dag.order,
        "nodes" => @dag.map { |node| node_report(node) },
        "processes" => @dag.processes.map { |process| process_report(process) },
        "artifacts" => @artifacts.map { |output| artifact_report(output) },
        "projections" => projections,
      }
    end

    # the projection definitions the resolved configuration declares (the
    # composed config's own projections and those declared by rendering
    # configuration data sources), with their resolved parameter bindings:
    # printed by `mxg plan` without evaluating or executing them
    def projections
      @projections ||= Projection::Plan.new(resolver: @resolver).declarations.map do |declaration|
        declaration.report.merge("bindings" => declaration.bindings)
      end
    end

    def node_report(node)
      {
        "id" => node.id,
        "kind" => node.kind,
        "source" => node.source?,
        "requires" => node.requires,
        "process" => node.process&.id,
        "processor" => node.process&.processor&.name,
        "method" => node.process&.method&.name,
        "origin" => origin_position(node.target.origin),
      }
    end

    def process_report(process)
      {
        "id" => process.id,
        "processor" => process.processor.name,
        "method" => process.method.name,
        "output" => process.output,
        "inputs" => process.input,
        "args" => process.args,
        "origin" => origin_position(process.origin),
      }
    end

    def artifact_report(output)
      {
        "id" => output.id,
        "processor" => output.processor.name,
        "method" => output.method.name,
        "inputs" => output.input,
        "args" => output.args,
        "targets" => output.required_targets,
        "origin" => origin_position(output.origin),
      }
    end

    def origin_position(origin)
      origin&.position
    end
  end
end
