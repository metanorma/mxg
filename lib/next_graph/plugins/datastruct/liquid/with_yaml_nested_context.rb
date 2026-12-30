# frozen_string_literal: true

require "date"
require "yaml"
require_relative "nested_context_block"

module NextGraph
  module Plugins
    class Datastruct
      module Liquid
        # `{% with_yaml_nested_context file_variable, name %} ... {% end... %}`:
        # loads the YAML file whose path +file_variable+ holds into +name+.
        class WithYamlNestedContext < NestedContextBlock
          private

          def load_content(file_path)
            YAML.safe_load(
              File.read(file_path, encoding: "utf-8"),
              permitted_classes: [Date, Time],
              aliases: true,
            )
          end
        end
      end
    end
  end
end
