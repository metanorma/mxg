# frozen_string_literal: true

module NextGraph
  # The delivery processor (#72): verify a built delivery site against the
  # delivery contract and its expectations manifest.
  class DeliveryProcessor < Processor
    processor_name "delivery"
    actions DeliveryVerify
  end
end
