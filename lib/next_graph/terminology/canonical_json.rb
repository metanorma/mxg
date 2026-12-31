# frozen_string_literal: true

require "json"

module NextGraph
  module Terminology
    # Deterministic JSON serialization: object keys sorted recursively,
    # pretty-printed, terminated by a newline. Arrays keep their order.
    # The same canonical form the Suma URN resolver emits.
    module CanonicalJson
      module_function

      def dump(value)
        "#{JSON.pretty_generate(canonicalize(value))}\n"
      end

      def canonicalize(value)
        case value
        when Hash
          value.keys.sort.to_h { |key| [key, canonicalize(value[key])] }
        when Array
          value.map { |item| canonicalize(item) }
        else
          value
        end
      end
    end
  end
end
