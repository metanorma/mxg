# frozen_string_literal: true

require "pathname"

module NextGraph
  module SvgQuality
    module Formatters
      autoload :TerminalFormatter,
               "next_graph/svg_quality/formatters/terminal_formatter"
      autoload :JsonFormatter, "next_graph/svg_quality/formatters/json_formatter"
      autoload :YamlFormatter, "next_graph/svg_quality/formatters/yaml_formatter"
    end
  end
end
