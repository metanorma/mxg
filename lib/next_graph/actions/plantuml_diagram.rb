# frozen_string_literal: true

module NextGraph
  # plantuml.diagram — render a PlantUML diagram source.
  #
  # The PlantUML wrapper renders through the bundled plantuml.jar when a
  # Java runtime is available; without Java (and for SVG output) the pure
  # Ruby Etassia renderer is the deterministic fallback.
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
      render_diagram(source, format, out)
      figure = figure_model(out, MIME_TYPES.fetch(format, "application/octet-stream"))
      GraphModel.new(id: result_id, kind: result_kind, content: figure,
                     path: out, provenance: provenance)
    end

    private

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

    def render_diagram(source, format, out)
      begin
        require "metanorma-plugin-plantuml"
      rescue LoadError
        return render_etassia_fallback(source, format, out)
      end

      wrapper = Metanorma::Plugin::Plantuml::Wrapper
      if wrapper.available?
        result = wrapper.generate(source, format: format, output_file: out)
        return if result[:success]

        error = result[:error]
        raise GraphActionError,
              "plantuml.diagram: #{error&.message || 'rendering failed'}"
      end

      render_etassia_fallback(source, format, out)
    end

    def render_etassia_fallback(source, format, out)
      unless format == "svg"
        raise GraphActionError,
              "plantuml.diagram: PlantUML (Java) is unavailable and " \
              "etassia renders SVG only"
      end

      begin
        require "etassia"
        require "etassia/notation/plantuml"
      rescue LoadError => e
        raise GraphActionError,
              "plantuml.diagram: no PlantUML renderer available (#{e.message})"
      end
      svg = ::Etassia.render(source, format: "svg")
      File.write(out, svg)
    rescue StandardError => e
      raise if e.is_a?(GraphActionError)

      raise GraphActionError, "plantuml.diagram: #{e.message}"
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
