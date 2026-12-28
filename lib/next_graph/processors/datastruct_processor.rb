# frozen_string_literal: true

module NextGraph
  # The datastruct processor — render structured data (JSON / YAML / CSV)
  # through a Liquid template.
  class DatastructProcessor < Processor
    processor_name "datastruct"
    actions DatastructData2text
  end
end
