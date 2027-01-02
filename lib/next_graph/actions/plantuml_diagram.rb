# frozen_string_literal: true

module NextGraph
  # plantuml.diagram — render a PlantUML diagram source through the
  # plantuml plugin family.
  class PlantumlDiagram < GraphProcessAction
    method_name "diagram"

    MIME_TYPES = {
      "svg" => "image/svg+xml",
      "png" => "image/png",
      "pdf" => "application/pdf",
      "eps" => "application/postscript",
      "txt" => "text/plain"
    }.freeze

    def call
      diagram = inputs.fetch("diagram")
      source = source_text(diagram)
      format = (process.args["format"] || "svg").to_s
      out = File.join(step_dir, "#{stem(diagram)}.#{format}")
      plugin.diagram(source, format: format, output_file: out)
      figure = figure_model(out, MIME_TYPES.fetch(format, "application/octet-stream"))
      GraphModel.new(id: result_id, kind: result_kind, content: figure,
                     path: out, provenance: provenance)
    rescue NextGraph::Plugins::Plantuml::RenderError => e
      raise GraphActionError, "plantuml.diagram: #{e.message}"
    end

    private

    def plugin
      NextGraph::Plugins.plugin("plantuml")
    end

    def source_text(model)
      if model.path
        File.read(model.path, encoding: "UTF-8")
      elsif model.content
        model.content.to_s
      else
        raise GraphActionError,
              "plantuml.diagram: diagram model has no file or content"
      end
    end

    def stem(model)
      path = model.path
      name = path ? File.basename(path, File.extname(path)) : "diagram"
      cleaned = name.gsub(/[^\w\-.]/, "_")
      cleaned.empty? ? "diagram" : cleaned
    end

    def figure_model(path, mime_type)
      require "metanorma/document"

      basename = File.basename(path)
      image = Metanorma::Document::Components::IdElements::Image.new(
        id: result_id, source: basename, type: mime_type, filename: basename,
        width: "auto", height: "auto",
      )
      Metanorma::Document::Components::AncillaryBlocks::FigureBlock.new(
        id: result_id, image: image,
      )
    end
  end
end
