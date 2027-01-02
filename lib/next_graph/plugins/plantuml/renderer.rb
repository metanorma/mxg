# frozen_string_literal: true

require "tmpdir"

module NextGraph
  module Plugins
    class Plantuml < Plugin
      # The PlantUML rendering engine: the pure rendering classes of
      # metanorma-plugin-plantuml (the bundled plantuml.jar wrapper and the
      # image-block backend), loaded lazily so this family loads without the
      # gem and without Asciidoctor. The gem's Asciidoctor extension
      # registration is never invoked.
      class Renderer
        SUPPORTED_FORMATS = %w[png svg pdf txt eps].freeze
        DEFAULT_FORMAT = "png"

        class << self
          # Whether the PlantUML backend can render here (Java and the
          # bundled plantuml.jar are both available).
          def available?
            wrapper.available?
          rescue ::LoadError, RenderError
            false
          end

          # Render +source+ in +format+ and return the rendered file bytes.
          # When +output_file+ is given the image is also written there.
          # Raises RenderError when the format is unsupported, the source is
          # not a complete diagram, or the backend is unavailable or fails.
          def render(source, format: DEFAULT_FORMAT, output_file: nil,
                     includedirs: [], layout: nil)
            fmt = validate_format!(format)
            raise RenderError, "PlantUML not installed" unless available?

            begin
              backend.validate_source(source)
              options = { includedirs: Array(includedirs) }
              options[:layout] = layout if layout
              ::Dir.mktmpdir("next_graph_plantuml") do |dir|
                target = output_file || ::File.join(dir, "diagram.#{fmt}")
                result = wrapper.generate(source, format: fmt,
                                          output_file: target, **options)
                unless result[:success]
                  raise RenderError,
                        "PlantUML generation failed: #{result[:error]&.message}"
                end
                ::File.binread(target)
              end
            rescue RenderError
              raise
            rescue ::StandardError => e
              raise RenderError, e.message
            end
          end

          # The metanorma-plugin-plantuml image-block backend, used by the
          # document source preprocessor.
          def backend
            engine_module.const_get(:Backend)
          end

          def validate_format!(format)
            fmt = format.to_s.downcase
            return fmt if SUPPORTED_FORMATS.include?(fmt)

            raise RenderError,
                  "Invalid format '#{format}'. Available formats: " \
                  "#{SUPPORTED_FORMATS.join(', ')}"
          end

          private

          def wrapper
            engine_module.const_get(:Wrapper)
          end

          def engine_module
            require "metanorma-plugin-plantuml"
            ::Metanorma::Plugin::Plantuml
          rescue ::LoadError => e
            raise RenderError,
                  "PlantUML backend is not available (#{e.message})"
          end
        end
      end
    end
  end
end
