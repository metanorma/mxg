# frozen_string_literal: true

require "json"

module NextGraph
  # The resolved configuration report — the composed config (includes
  # loaded, components expanded) with every declaration's origin
  # (file:line). Renders as text or as a machine-readable JSON document.
  class GraphConfigReport
    def initialize(loader)
      @loader = loader
    end

    def render_text
      lines = []
      lines << "config: #{@loader.roots.join(', ')}"
      lines << "documents:"
      @loader.documents.each { |document| lines << "  #{document.path}" }
      lines << "source_root: #{@loader.source_root}#{origin_suffix(@loader.source_root_origin)}"
      render_section(lines, "data_sources", data_source_lines)
      render_section(lines, "models", model_lines)
      render_section(lines, "processes", process_lines)
      render_section(lines, "outputs", output_lines)
      render_section(lines, "components", component_lines)
      render_section(lines, "expansions", expansion_lines)
      lines.join("\n")
    end

    def render_json
      JSON.pretty_generate(
        "schema_version" => "1",
        "config" => @loader.roots,
        "documents" => @loader.documents.map(&:path),
        "source_root" => {
          "path" => @loader.source_root,
          "origin" => origin_position(@loader.source_root_origin),
        },
        "data_sources" => @loader.inputs.map { |input| data_source_report(input) },
        "models" => @loader.model_targets.map { |target| model_report(target) },
        "processes" => @loader.processes.map { |process| process_report(process) },
        "outputs" => @loader.outputs.map { |output| output_report(output) },
        "components" => @loader.components.map { |component| component_report(component) },
        "expansions" => @loader.expansions.map { |expansion| expansion_report(expansion) },
      )
    end

    private

    def render_section(lines, title, entries)
      lines << "#{title} (#{entries.size}):"
      entries.each { |entry| lines << entry }
    end

    def data_source_lines
      @loader.inputs.map do |input|
        location = input.file ? "file=#{input.file}" : "root=#{input.root}"
        "  #{input.id} (#{input.kind}) #{location}#{origin_suffix(input.origin)}"
      end
    end

    def model_lines
      @loader.model_targets.map do |target|
        "  #{target.id} (#{target.kind})#{origin_suffix(target.origin)}"
      end
    end

    def process_lines
      @loader.processes.map do |process|
        "  #{process.id} (#{process.processor.name}.#{process.method.name}) " \
          "-> #{process.output}#{origin_suffix(process.origin)}"
      end
    end

    def output_lines
      @loader.outputs.map do |output|
        "  #{output.id} (#{output.processor.name}.#{output.method.name}) " \
          "<- #{output.required_targets.join(', ')}#{origin_suffix(output.origin)}"
      end
    end

    def component_lines
      @loader.components.map do |component|
        "  #{component.id}#{origin_suffix(component.origin)}"
      end
    end

    def expansion_lines
      @loader.expansions.map do |expansion|
        "  #{expansion.id} component=#{expansion.component} " \
          "members=#{Array(expansion.members).join(', ')}#{origin_suffix(expansion.origin)}"
      end
    end

    def origin_suffix(origin)
      origin ? " @ #{origin.position}" : ""
    end

    def origin_position(origin)
      origin&.position
    end

    def data_source_report(input)
      {
        "id" => input.id,
        "kind" => input.kind,
        "file" => input.file,
        "root" => input.root,
        "origin" => origin_position(input.origin),
      }
    end

    def model_report(target)
      {
        "id" => target.id,
        "kind" => target.kind,
        "children" => target.children.map(&:id),
        "origin" => origin_position(target.origin),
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

    def output_report(output)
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

    def component_report(component)
      {
        "id" => component.id,
        "origin" => origin_position(component.origin),
      }
    end

    def expansion_report(expansion)
      {
        "id" => expansion.id,
        "component" => expansion.component,
        "members" => Array(expansion.members),
        "bind" => expansion.bind,
        "origin" => origin_position(expansion.origin),
      }
    end
  end
end
