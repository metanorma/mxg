# frozen_string_literal: true

module NextGraph
  module Plugins
    class Etassia < Plugin
      # Raised when a diagram cannot be rendered: an unsupported format, an
      # unavailable or failing etassia engine, or a source Etassia cannot
      # render.
      class RenderError < StandardError; end
    end
  end
end
