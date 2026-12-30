# frozen_string_literal: true

require "fileutils"
require "pathname"

module NextGraph
  module Plugins
    class Etassia < Plugin
      # Rendering shared by the model front end and the public plugin API:
      # format selection and validation, include expansion, Etassia
      # rendering, output naming, and the image attributes of the emitted
      # image block. No Asciidoctor types are referenced here.
      module PlantumlRenderer
        KNOWN_FORMATS = %w[png svg pdf txt eps].freeze
        RENDERABLE_FORMATS = %w[svg].freeze
        DEFAULT_FORMAT = "svg"
        IMAGE_ATTRS = %w[id align float title role width height alt].freeze
        IMAGES_SUBDIR = "_plantuml_images"
        MAX_NAME_LENGTH = 100

        private

        # Renders +source+ in every renderable format requested and returns
        # the image block attributes (target, data-formats, data-files).
        def render_plantuml(document, source, attrs, extra_dirs: [])
          formats = renderable(parse_formats(attrs, document))
          validate_source(source)
          Engine.load_engine!
          stem = base_name(document, source)
          files = formats.map do |format|
            generate_file(document, source, format, attrs, stem, extra_dirs)
          end
          image_attrs(attrs, files, formats)
        end

        def parse_formats(attrs, document)
          requested = if attrs["formats"]
                        attrs["formats"].split(",").map { |f| normalise(f) }
                      elsif attrs["format"]
                        [normalise(attrs["format"])]
                      else
                        [normalise(document.attr("plantuml-image-format") ||
                                   DEFAULT_FORMAT)]
                      end
          known = requested.select { |f| KNOWN_FORMATS.include?(f) }
          known.empty? ? [DEFAULT_FORMAT] : known
        end

        # Drops (with a warning) the formats Etassia cannot produce so the
        # others still render; raises when none is left.
        def renderable(formats)
          kept, dropped = formats.partition do |f|
            RENDERABLE_FORMATS.include?(f)
          end
          dropped.each { |f| warn unsupported(f) } unless kept.empty?
          raise unsupported(dropped.first) if kept.empty?

          kept
        end

        def unsupported(format)
          Engine.unsupported(format)
        end

        def normalise(format)
          format.to_s.strip.downcase
        end

        def generate_file(document, source, format, attrs, stem, extra_dirs)
          unless RENDERABLE_FORMATS.include?(format)
            raise RenderError, unsupported(format)
          end

          svg = Engine.render(preprocess(source, document, attrs,
                                         extra_dirs), format: format)
          localdir, relative = output_dirs(document)
          filename = "#{stem}.#{format}"
          ::File.write(::File.join(localdir, IMAGES_SUBDIR, filename), svg)
          ::File.join(relative, filename)
        end

        def preprocess(source, document, attrs, extra_dirs)
          dirs = [localdir(document), *include_dirs(document, attrs),
                  *extra_dirs]
          PlantumlPreprocessor.new(dirs).expand(source)
        end

        # `includedirs` (block) and `plantuml-includedirs` (document) are
        # semicolon-separated and relative to the document directory.
        def include_dirs(document, attrs)
          base = localdir(document)
          [document.attr("plantuml-includedirs"), attrs["includedirs"]]
            .compact.flat_map { |list| list.split(";") }
            .map(&:strip).reject(&:empty?)
            .map { |dir| ::File.expand_path(dir, base) }
        end

        def validate_source(source)
          match = source.match(/^@start(\w+)/i)
          unless match
            raise RenderError,
                  "PlantUML content must start with @start... directive!"
          end

          return if source.downcase.include?("@end#{match[1].downcase}")

          raise RenderError,
                "@start#{match[1].downcase} without matching " \
                "@end#{match[1].downcase} in PlantUML!"
        end

        # The file stem for one diagram: its PlantUML name, sanitised, made
        # unique within the document; a timestamp when it has no usable name.
        def base_name(document, source)
          name = sanitize(::Etassia::Notation::PlantUML::DiagramName
                            .read(source).to_s)
          if name.empty?
            return "plantuml_#{Time.now.strftime('%Y%m%d_%H%M%S_%L')}"
          end

          unique(document, name)
        end

        def unique(document, name)
          used = document.used_names
          candidate = name
          suffix = 1
          candidate = "#{name}_#{suffix += 1}" while used.include?(candidate)
          used << candidate
          candidate
        end

        # The name is untrusted (`../x`, slashes, quotes): only word
        # characters, `-` and `.` survive, so the result stays one file name
        # inside the images directory.
        def sanitize(name)
          cleaned = name.delete_prefix('"').delete_suffix('"')
                        .delete_prefix("'").delete_suffix("'")
                        .gsub(/[^\w\-.]/, "_").gsub(/\.{2,}/, ".")
                        .gsub(/_{2,}/, "_")
          cleaned = cleaned.gsub(/\A[_.-]+(?=.)|(?<=.)[_.-]+\z/, "")
          cleaned = cleaned[0, MAX_NAME_LENGTH]
          cleaned.match?(/\A[.\-_]*\z/) ? "" : cleaned
        end

        # Returns [absolute dir that contains _plantuml_images, that
        # subdir's path relative to the document's imagesdir].
        def output_dirs(document)
          localdir = localdir(document)
          unless ::File.writable?(localdir)
            raise RenderError, "Destination directory #{localdir} not " \
                               "writable for PlantUML!"
          end

          target = ::Pathname.new(::File.join(localdir, IMAGES_SUBDIR))
          target.mkpath
          base = imagesdir(document, localdir)
          [localdir, target.relative_path_from(::Pathname.new(base)).to_s]
        end

        def localdir(document)
          attrs = document.attributes
          dir = attrs["docfile"] && ::File.dirname(attrs["docfile"])
          ::File.expand_path(dir || attrs["docdir"] || attrs["localdir"] || ".")
        end

        def imagesdir(document, localdir)
          dir = document.attr("imagesdir")
          return localdir unless dir
          return dir if ::Pathname.new(dir).absolute?

          ::File.expand_path(dir, localdir)
        end

        def image_attrs(attrs, files, formats)
          through = IMAGE_ATTRS.each_with_object({}) do |key, memo|
            memo[key] = attrs[key] if attrs.key?(key)
          end
          through["target"] = files.first
          if files.length > 1
            through["data-formats"] = formats.join(",")
            through["data-files"] = files.join(",")
          end
          through
        end
      end
    end
  end
end
