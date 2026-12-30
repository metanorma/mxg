# frozen_string_literal: true

module NextGraph
  module Plugins
    class Plantuml < Plugin
      # Raised when a PlantUML diagram cannot be rendered: an unsupported
      # format, an incomplete diagram source, or an unavailable or failing
      # PlantUML backend.
      class RenderError < StandardError; end
    end
  end
end
