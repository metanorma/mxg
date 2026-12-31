# frozen_string_literal: true

module NextGraph
  # A graph processor — a tool in the catalogue (processors.yml): its name,
  # its description, its typed methods (ProcessorMethod). The class
  # per processor (MetanormaProcessor, CeradocProcessor, …) declares the
  # action classes that implement its methods.
  #
  # The output engines (files.write) are processors of the same interface.
  class Processor
    class << self
      def processor_name(name = nil)
        @processor_name = name if name
        @processor_name
      end

      def actions(*list)
        @actions = list unless list.empty?
        @actions || []
      end

      def action(method_name)
        actions.find { |action_class| action_class.method_name == method_name }
      end

      # the processor implementations: every processor class, keyed by its
      # processor name
      def implementations
        @implementations ||= GraphCollection.new(key: :processor_name).tap do |collection|
          collection << AsyncapiProcessor
          collection << CeradocProcessor
          collection << DatastructProcessor
          collection << DeliveryProcessor
          collection << EtassiaProcessor
          collection << ExpressirProcessor
          collection << FilesProcessor
          collection << GlossaristProcessor
          collection << LiquidProcessor
          collection << LutamlProcessor
          collection << MetanormaProcessor
          collection << OpenapiProcessor
          collection << PlantumlProcessor
          collection << TerminologyProcessor
        end
      end

      def for_name(name)
        implementations[name]
      end
    end

    attr_reader :name, :description, :methods

    def initialize(name:, description: nil)
      @name = name
      @description = description
      @methods = []
    end

    def add_method(method)
      @methods << method
    end

    def method(name)
      @methods.find { |m| m.name == name }
    end

    # the action class that implements one of this processor's methods
    def action(method_name)
      self.class.action(method_name)
    end
  end
end
