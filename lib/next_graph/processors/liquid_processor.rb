# frozen_string_literal: true

module NextGraph
  # The liquid processor — render a model node through a Liquid adoc
  # template to AsciiDoc source text.
  class LiquidProcessor < Processor
    processor_name "liquid"
    actions LiquidRender
  end
end
