# frozen_string_literal: true

require "json"
require_relative "nested_context_block"

module NextGraph
  module Plugins
    class Datastruct
      module Liquid
        # `{% with_json_nested_context file_variable, name %} ... {% end... %}`:
        # loads the JSON file whose path +file_variable+ holds into +name+.
        class WithJsonNestedContext < NestedContextBlock
          private

          def load_content(file_path)
            JSON.parse(File.read(file_path, encoding: "utf-8"))
          end
        end
      end
    end
  end
end
