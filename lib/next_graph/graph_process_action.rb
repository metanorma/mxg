# frozen_string_literal: true

module NextGraph
  # A graph process action — the implementation of one processor method
  # (`metanorma.html`, `ceradoc.parse`, …). One class per action, one file
  # per class; the processor class lists its action classes.
  #
  # The executor instantiates the action with the process instance (a
  # GraphProcess step or a GraphOutput), the resolved input port values
  # (GraphPortValues) and the GraphWorkspace, and calls #call; #call
  # returns the produced GraphModel.
  class GraphProcessAction
    class << self
      def method_name(name = nil)
        @method_name = name if name
        @method_name
      end

      # whether a cached output may drop its content (the model object is
      # not serializable) because downstream steps can rehydrate it from
      # the output files (metanorma.compile-documents reloads presentation
      # XML when a child carries no parsed model)
      def cache_content_omission(omit = nil)
        @cache_content_omission = omit unless omit.nil?
        @cache_content_omission == true
      end
    end

    attr_reader :process, :inputs, :workspace

    def initialize(process, inputs, workspace)
      @process = process
      @inputs = inputs
      @workspace = workspace
    end

    # the model an action produces; an action class with no implementation
    # raises
    def call
      raise NotImplementedError, "#{self.class.name} is not implemented by the reference runner"
    end

    private

    # the id of the produced model: the step's output target, or the
    # artifact id of an output
    def result_id
      @process.is_a?(GraphOutput) ? @process.id : @process.output
    end

    def provenance
      if @process.is_a?(GraphOutput)
        GraphProvenance.new(processor: @process.processor.name,
                            method: @process.method.name, output: @process.id)
      else
        GraphProvenance.new(processor: @process.processor.name,
                            method: @process.method.name, step: @process.id)
      end
    end

    def step_dir
      workspace.step_dir(result_id)
    end
  end
end
