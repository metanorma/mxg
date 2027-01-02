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

      # A build-invocation variant the action's output depends on outside
      # the process args and inputs (a sliced site build writes one shard
      # of the site, not the whole site): the executor folds the variant
      # into the process cache key so a sliced output never aliases the
      # full output. nil means the default key.
      def cache_variant(_workspace)
        nil
      end

      # The content digest material of the input targets' output files
      # this action reads in addition to its input keys (a site rendered
      # from the leaf output files): a canonical value the executor folds
      # into the process cache key, so replacing an upstream output under
      # an unchanged upstream key invalidates this target. nil when the
      # action's output is a function of its inputs' keys, args and build
      # variant only.
      def cache_input_digest(_workspace, _process)
        nil
      end

      # Whether the action's target is built in its own forked process:
      # the executor materializes the target's inputs and runs the action
      # in a child that stores the produced model in the shared cache and
      # exits with its heap, then reloads the cached model — a step that
      # would hold the whole collection's inputs in memory
      # (metanorma.collection-graph loads every member's attached
      # document model) never grows the build process, whose heap Ruby
      # does not return to the OS. Needs an enabled target cache; the
      # executor falls back to the in-process run when the platform cannot
      # fork, the cache is unavailable, or the model is not cacheable.
      def process_isolated(flag = nil)
        @process_isolated = flag unless flag.nil?
        @process_isolated == true
      end

      # Whether the action may run in a worker Ractor for an independent
      # DAG node. The executor builds a shareable job from the process,
      # its resolved inputs and a workspace descriptor and runs it through
      # RactorPool; a Ractor::* failure falls back to the caller Ractor.
      def ractor_parallel(flag = nil)
        @ractor_parallel = flag unless flag.nil?
        @ractor_parallel == true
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

    # the kind of the model an action produces: the step target's declared
    # kind (falling back to the processor method's output kind), or the
    # output method's kind for an artifact definition
    def result_kind
      process.output_kind
    end

    # the declared kind of the step target (nil for an artifact definition
    # or a target with no models.yml declaration)
    def target_kind
      process.is_a?(GraphProcess) ? process.target_kind : nil
    end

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
