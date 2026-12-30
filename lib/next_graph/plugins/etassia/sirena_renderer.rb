# frozen_string_literal: true

require "digest"
require "fileutils"

module NextGraph
  module Plugins
    class Etassia < Plugin
      # The `sirena` block's rendering shared by the model front end and the
      # public plugin API: Etassia renders SVG and the file lands inside the
      # document's images directory. No Asciidoctor types are referenced here.
      module SirenaRenderer
        private

        def render_sirena(document, source, attrs)
          outdir = images_dir(document)
          target = attrs["target"]
          path = target && target_path(target, outdir)
          svg = Engine.render(source, format: "svg")
          unless target
            target = "diagram_#{hex_digest(svg)}.svg"
            path = target_path(target, outdir)
          end

          ::FileUtils.mkdir_p(::File.dirname(path))
          ::File.write(path, svg)
          target
        end

        def target_path(target, outdir)
          path = ::File.expand_path(target, outdir)
          unless path.start_with?("#{outdir}#{::File::SEPARATOR}")
            raise RenderError,
                  "target '#{target}' is outside the images directory"
          end

          path
        end

        def images_dir(document)
          base = ::File.expand_path(document.attr("docdir") || ".")
          ::File.expand_path(document.attr("imagesdir") || ".", base)
        end

        def hex_digest(str)
          ::Digest::SHA256.hexdigest(str)[0, 12]
        end
      end
    end
  end
end
