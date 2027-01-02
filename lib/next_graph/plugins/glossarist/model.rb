# frozen_string_literal: true

module NextGraph
  module Plugins
    class Glossarist < Plugin
      # The model front-end document context adapters.
      module Model
        autoload :Document, "next_graph/plugins/glossarist/model/document"
        autoload :Source, "next_graph/plugins/glossarist/model/source"
      end
    end
  end
end
