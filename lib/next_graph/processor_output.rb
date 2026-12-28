# frozen_string_literal: true

module NextGraph
  # A typed output port of a processor method — the port name and the model
  # kinds the method produces.
  class ProcessorOutput
    attr_reader :name, :kinds, :description

    def initialize(name:, kinds:, description: nil)
      @name = name
      @kinds = Array(kinds)
      @description = description
    end

    # an output port accepts any of the kinds it declares
    def accepts?(kind)
      @kinds.include?(kind)
    end
  end
end
