# frozen_string_literal: true

require "date"
require "json"
require "yaml"

module NextGraph
  # datastruct.data2text — render a data node (JSON / YAML) through the
  # datastruct plugin's Liquid data renderer into text; without a template
  # the data is rendered as a source literal block.
  class DatastructData2text < GraphProcessAction
    method_name "data2text"

    def call
      data = inputs.fetch("data")
      path = data.path or
        raise GraphActionError, "datastruct.data2text: data model has no file"
      format = (process.args["format"] || "adoc").to_s
      text = plugin.render_data(
        data: load_data(path),
        template: template_source,
        format: format,
        base_dir: workspace&.sample || ".",
      )
      out = File.join(
        step_dir,
        File.basename(path, File.extname(path)) + ".#{format}",
      )
      File.write(out, text)
      kind = target_kind || (format == "md" ? "file:md" : "file:metanorma+adoc")

      GraphModel.new(id: result_id, kind: kind, content: text, path: out,
                     provenance: provenance)
    end

    private

    def plugin
      NextGraph::Plugins.plugin("datastruct")
    end

    def template_source
      raw = process.args["template"]
      return nil if raw.nil? || raw.to_s.empty?

      path = File.expand_path(raw.to_s, workspace&.sample || ".")
      unless File.file?(path)
        raise GraphActionError,
              "datastruct.data2text: template not found: #{raw}"
      end

      File.read(path, encoding: "UTF-8")
    end

    def load_data(path)
      text = File.read(path, encoding: "UTF-8")
      value = if File.extname(path).downcase == ".json"
                JSON.parse(text)
              else
                YAML.safe_load(
                  text, permitted_classes: [Date, Time, Symbol],
                        permitted_symbols: [], aliases: true,
                )
              end
      GraphRecord.from(value)
    end
  end
end
