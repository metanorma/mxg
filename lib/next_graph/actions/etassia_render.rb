# frozen_string_literal: true

module NextGraph
  # etassia.render — render a diagram source to SVG through the etassia
  # plugin family.
  class EtassiaRender < GraphProcessAction
    method_name "render"

    MIME_TYPES = { "svg" => "image/svg+xml" }.freeze

    def call
      diagram = inputs.fetch("diagram")
      source = source_text(diagram)
      source = expand_includes(diagram, source)
      svg = render(source)
      out = File.join(step_dir, "#{stem(diagram)}.svg")
      File.write(out, svg)
      figure = figure_model(out, MIME_TYPES.fetch("svg"))
      GraphModel.new(id: result_id, kind: result_kind, content: figure,
                     path: out, provenance: provenance)
    end

    private

    def plugin
      NextGraph::Plugins.plugin("etassia")
    end

    def source_text(model)
      if model.path
        File.read(model.path, encoding: "UTF-8")
      elsif model.content
        model.content.to_s
      else
        raise GraphActionError,
              "etassia.render: diagram model has no file or content"
      end
    end

    def stem(model)
      path = model.path
      name = path ? File.basename(path, File.extname(path)) : "diagram"
      cleaned = name.gsub(/[^\w\-.]/, "_")
      cleaned.empty? ? "diagram" : cleaned
    end

    def plantuml?(diagram, source)
      diagram.kind.to_s == "plantuml:diagram@1" ||
        source.lstrip.start_with?("@start")
    end

    def expand_includes(diagram, source)
      return source unless plantuml?(diagram, source)

      dirs = diagram.path ? [File.dirname(diagram.path)] : []
      plugin.expand_includes(source, includedirs: dirs)
    rescue NextGraph::Plugins::Etassia::RenderError => e
      raise GraphActionError, "etassia.render: #{e.message}"
    rescue StandardError => e
      raise GraphActionError, "etassia.render: #{e.message}"
    end

    def render(source)
      plugin.render(source, format: "svg")
    rescue NextGraph::Plugins::Etassia::RenderError => e
      raise GraphActionError, "etassia.render: #{e.message}"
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
