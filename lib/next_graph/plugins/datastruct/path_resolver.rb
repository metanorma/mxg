# frozen_string_literal: true

module NextGraph
  module Plugins
    class Datastruct
      # Resolves a path referenced inside a structured-text block against
      # the document's own directory.
      module PathResolver
        def relative_file_path(document, file_path)
          docfile_directory = File.dirname(
            document.attributes["docfile"] || ".",
          )
          document
            .path_resolver
            .system_path(file_path, docfile_directory)
        end
      end
    end
  end
end
