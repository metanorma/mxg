# frozen_string_literal: true

module NextGraph
  module Plugins
    class Etassia < Plugin
      # The Etassia rendering engine: the etassia gem and its PlantUML
      # notation, loaded lazily so this family loads (and its fallbacks run)
      # when the engine is absent from the bundle.
      module Engine
        FORMATS = %w[svg].freeze
        DEFAULT_FORMAT = "svg"

        class << self
          # Whether the etassia engine loads in this bundle.
          def available?
            load_engine!
            true
          rescue LoadError, RenderError
            false
          end

          # Render a diagram source to SVG through Etassia. Raises
          # RenderError for an unsupported format or when the engine is
          # unavailable or fails.
          def render(source, format: DEFAULT_FORMAT)
            validate_format!(format)
            load_engine!
            ::Etassia.render(source, format: "svg")
          rescue RenderError
            raise
          rescue StandardError => e
            raise RenderError, e.message
          end

          def validate_format!(format)
            fmt = format.to_s.strip.downcase
            return fmt if FORMATS.include?(fmt)

            raise RenderError, unsupported(format)
          end

          def unsupported(format)
            "Etassia renders SVG only; format '#{format}' is unsupported"
          end

          def load_engine!
            require "etassia"
            require "etassia/notation/plantuml"
          rescue LoadError => e
            raise RenderError,
                  "etassia engine is not available (#{e.message})"
          end
        end
      end
    end
  end
end
