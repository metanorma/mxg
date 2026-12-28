# frozen_string_literal: true

require "liquid"

module NextGraph
  # liquid.render — render a model node through a Liquid adoc template to
  # AsciiDoc source text. The model is any LutaML model: an already loaded
  # content model, or a source model loaded through its ModelProvider.
  class LiquidRender < GraphProcessAction
    method_name "render"

    def call
      model = inputs.fetch("model")
      template = inputs.fetch("template")
      template_file = template.path or raise GraphActionError, "liquid.render: template node has no file"
      parsed = Liquid::Template.parse(File.read(template_file))
      content = model.content ||
                ModelProvider.load_model(model.kind, path: model.path, root: model.root)
      raise GraphActionError, "liquid.render: model node has no content" if content.nil?

      models = content.is_a?(Array) ? content : [content]
      text = models.map { |item| parsed.render(GraphDrop.wrap(item)) }.join("\n")

      out = File.join(step_dir, File.basename(template_file, ".liquid"))
      File.write(out, text)

      GraphModel.new(id: result_id, kind: process.method.output_kind, content: text,
                     path: out, provenance: provenance)
    end
  end
end
