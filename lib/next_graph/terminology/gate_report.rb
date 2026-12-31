# frozen_string_literal: true

require "json"
require "lutaml/model"

module NextGraph
  module Terminology
    # The result of a terminology gate: the dataset-never-committed gate
    # or the STANDOC_27 term-reference integrity gate.
    class GateReport < Lutaml::Model::Serializable
      attribute :gate, :string
      attribute :passed, :boolean
      attribute :count, :integer
      attribute :baseline, :integer
      attribute :max, :integer
      attribute :tracked, :string, collection: true
      attribute :violations, :string, collection: true

      key_value do
        map "gate", to: :gate
        map "passed", to: :passed
        map "count", to: :count
        map "baseline", to: :baseline
        map "max", to: :max
        map "tracked", to: :tracked
        map "violations", to: :violations
      end

      def render_json
        JSON.pretty_generate(JSON.parse(to_json))
      end

      def passed?
        passed == true
      end
    end
  end
end
