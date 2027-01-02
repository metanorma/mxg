# frozen_string_literal: true

module NextGraph
  module Plugins
    class Glossarist < Plugin
      # Namespace for per-kind AsciiDoc formatters for dataset-level
      # non-verbal entities. Adding a new kind = adding a new formatter
      # class and registering it in NonVerbalRenderer::FORMATTERS.
      module NonVerbalFormatters
        autoload :Base, "next_graph/plugins/glossarist/non_verbal_formatters/base"
        autoload :Figure,
                 "next_graph/plugins/glossarist/non_verbal_formatters/figure"
        autoload :Table,
                 "next_graph/plugins/glossarist/non_verbal_formatters/table"
        autoload :Formula,
                 "next_graph/plugins/glossarist/non_verbal_formatters/formula"
      end
    end
  end
end
