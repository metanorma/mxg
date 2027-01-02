# frozen_string_literal: true

require "lutaml/model"

module NextGraph
  module Config
    # An output definition of output.yml `outputs:` — a process instance
    # over a processor method: the artifact id, the processor and method,
    # the target its input ports bind and its args.
    class Output < Lutaml::Model::Serializable
      include Originated

      attribute :id, :string
      attribute :processor, :string
      attribute :processor_method, :string
      attribute :input, :hash
      attribute :args, :hash

      key_value do
        map "id", to: :id
        map "processor", to: :processor
        map "method", to: :processor_method
        map "input", to: :input
        map "args", to: :args
      end
    end
  end
end
