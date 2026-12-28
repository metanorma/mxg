# frozen_string_literal: true

module NextGraph
  # The plantuml processor — PlantUML diagram source → rendered diagram.
  class PlantumlProcessor < Processor
    processor_name "plantuml"
    actions PlantumlDiagram
  end
end
