# frozen_string_literal: true

module NextGraph
  # lutaml.data — LutaML data (definitions + instances) rendered through a
  # Liquid template by the lutaml plugin family.
  class LutamlData < GraphProcessAction
    method_name "data"

    DEFAULT_CONTEXT = "lutaml_data"

    def call
      definitions = inputs.fetch("definitions")
      instances = inputs.fetch("instances")
      definitions_path = definitions.path or
        raise GraphActionError, "lutaml.data: definitions model has no file"
      instances_path = instances.path or
        raise GraphActionError, "lutaml.data: instances model has no file"
      format = (process.args["format"] || "adoc").to_s
      context_name = (process.args["context"] || DEFAULT_CONTEXT).to_s

      text = render_data(definitions_path, instances_path, format, context_name)
      out = File.join(
        step_dir,
        File.basename(instances_path, File.extname(instances_path)) +
          ".#{format}",
      )
      File.write(out, text)
      kind = target_kind || (format == "md" ? "file:md" : "file:metanorma+adoc")
      GraphModel.new(id: result_id, kind: kind, content: text, path: out,
                     provenance: provenance)
    end

    private

    def plugin
      NextGraph::Plugins.plugin("lutaml")
    end

    def render_data(definitions_path, instances_path, format, context_name)
      plugin.render_data(
        definitions_path: definitions_path,
        instances_path: instances_path,
        template: template_source,
        format: format,
        context: context_name,
        location: location_path(definitions_path),
        base_dir: workspace&.sample || ".",
      )
    rescue GraphActionError
      raise
    rescue StandardError => e
      raise GraphActionError, "lutaml.data: #{e.message}"
    end

    def template_source
      raw = process.args["template"]
      if raw.nil? || raw.to_s.empty?
        raise GraphActionError, "lutaml.data: no template arg"
      end

      base = workspace&.sample || "."
      path = File.expand_path(raw.to_s, base)
      return File.read(path, encoding: "UTF-8") if File.file?(path)

      raise GraphActionError, "lutaml.data: template not found: #{raw}"
    end

    def location_path(definitions_path)
      raw = process.args["location"]
      if raw
        File.expand_path(raw.to_s, workspace&.sample || ".")
      else
        File.dirname(definitions_path)
      end
    end
  end
end
