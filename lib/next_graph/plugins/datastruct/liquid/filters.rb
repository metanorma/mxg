# frozen_string_literal: true

module NextGraph
  module Plugins
    class Datastruct
      module Liquid
        # The plugin's custom Liquid filters: file loading
        # (`loadfile` / `load_file`), regular-expression replacement, and
        # the `values` filter the structured-text shorthand lowers
        # `{data.items.values}` to.
        module Filters
          include Content

          # Load a data file, resolving +path+ against +parent_folder+
          # (the document directory when the renderer passes one, else the
          # root directory registered for the render).
          def loadfile(path, parent_folder = ".")
            root = parent_folder
            if root == "." && @context.registers[:base_dir]
              root = @context.registers[:base_dir].to_s
            end
            load_content_from_file(File.expand_path(path, root))
          end

          def load_file(path, parent_folder = ".")
            loadfile(path, parent_folder)
          end

          def replace_regex(text, regex_search, replace_value)
            regex = /#{regex_search}/
            text.to_s.gsub(regex, replace_value)
          end

          def values(list)
            return list unless list.is_a?(Hash)

            list.values
          end
        end
      end
    end
  end
end
