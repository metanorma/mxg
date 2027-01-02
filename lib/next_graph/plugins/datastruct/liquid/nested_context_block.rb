# frozen_string_literal: true

require "liquid"

module NextGraph
  module Plugins
    class Datastruct
      module Liquid
        # The base of the nested-context tags: loads the data file named by
        # +context_file_variable+ (a Liquid variable holding the resolved
        # path) and binds it to +context_name+ for the block body.
        class NestedContextBlock < ::Liquid::Block
          def initialize(tag_name, markup, tokens)
            super
            @context_file_variable, @context_name =
              markup.split(",").map(&:strip)
          end

          def render(context)
            context_file = context[@context_file_variable].to_s.strip
            context[@context_name] = load_content(context_file)
            super
          end

          private

          def load_content(_file_path)
            raise NotImplementedError
          end
        end
      end
    end
  end
end
