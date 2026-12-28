# frozen_string_literal: true

module NextGraph
  # A typed input port of a processor method — the port name a step binds,
  # the model kinds the port ingests, and whether the port may be left
  # unbound (an optional port).
  class ProcessorInput
    attr_reader :name, :kinds, :description

    def initialize(name:, kinds:, description: nil, optional: false)
      @name = name
      @kinds = Array(kinds)
      @description = description
      @optional = optional == true
    end

    def optional?
      @optional
    end

    # an input port ingests the model kinds it declares
    def accepts?(kind)
      @kinds.include?(kind)
    end
  end
end
