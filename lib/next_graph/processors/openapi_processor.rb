# frozen_string_literal: true

module NextGraph
  # The openapi processor — OpenAPI document source → OpenAPI model.
  class OpenapiProcessor < Processor
    processor_name "openapi"
    actions OpenapiDocument
  end
end
