# frozen_string_literal: true

module NextGraph
  # The etassia processor — diagram renderer: diagram source (mermaid,
  # plantuml) → SVG.
  class EtassiaProcessor < Processor
    processor_name "etassia"
    actions EtassiaRender
  end
end
