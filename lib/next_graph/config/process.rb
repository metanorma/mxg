# frozen_string_literal: true

require "lutaml/model"

module NextGraph
  module Config
    # A workflow step of processes.yml `processes:` — its own id, the
    # processor and method it calls, the targets its input ports require,
    # its args, and the target its `output` names.
    class Process < Lutaml::Model::Serializable
      include Originated

      attribute :id, :string
      attribute :processor, :string
      attribute :processor_method, :string
      attribute :input, :hash
      attribute :args, :hash
      attribute :output, :string

      key_value do
        map "id", to: :id
        map "processor", to: :processor
        map "method", to: :processor_method
        map "input", to: :input
        map "args", to: :args
        map "output", to: :output
      end
    end
  end
end
