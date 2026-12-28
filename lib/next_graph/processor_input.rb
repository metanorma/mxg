# frozen_string_literal: true

module NextGraph
  # A typed input port of a processor method — the port name a step binds,
  # and the model kinds the port ingests.
  class ProcessorInput
    attr_reader :name, :kinds, :description

    def initialize(name:, kinds:, description: nil)
      @name = name
      @kinds = Array(kinds)
      @description = description
    end

    # an input port ingests the model kinds it declares
    def accepts?(kind)
      @kinds.include?(kind)
    end
  end
end
