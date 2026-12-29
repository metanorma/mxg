# frozen_string_literal: true

require "json"
require "liquid"
require "yaml"

module NextGraph
  # datastruct.data2text — render a data node (JSON / YAML) through a
  # Liquid template into text; without a template the data is rendered as a
  # source literal block.
  class DatastructData2text < GraphProcessAction
    method_name "data2text"

    def call
      data = inputs.fetch("data")
      path = data.path or raise GraphActionError, "datastruct.data2text: data model has no file"
      loaded = GraphRecord.from(YAML.safe_load(File.read(path),
                                               permitted_classes: [Date, Time], aliases: true))
      template = process.args["template"]
      format = process.args["format"]
      text = if template
               Liquid::Template.parse(File.read(template)).render(GraphDrop.wrap(loaded))
             else
               render_literal(loaded)
             end
      dir = step_dir
      out = File.join(dir, File.basename(path, File.extname(path)) + ".#{format}")
      File.write(out, text)
      kind = target_kind || (format == "md" ? "file:md" : "file:metanorma+adoc")

      GraphModel.new(id: result_id, kind: kind, content: text, path: out,
                     provenance: provenance)
    end

    private

    def render_literal(data)
      JSON.pretty_generate(data)
    end
  end
end
