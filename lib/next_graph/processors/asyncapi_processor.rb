# frozen_string_literal: true

module NextGraph
  # The asyncapi processor — AsyncAPI document source → AsyncAPI model.
  class AsyncapiProcessor < Processor
    processor_name "asyncapi"
    actions AsyncapiDocument
  end
end
