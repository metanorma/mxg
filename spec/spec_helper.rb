# frozen_string_literal: true

$LOAD_PATH.unshift(File.expand_path("../lib", __dir__))
require "next_graph"
require "metanorma/document"

RSpec.configure do |config|
  config.disable_monkey_patching!
end

# The pilot render configurations (mxg-pilot-data): checked out beside the
# runner, via MXG_PILOT_DATA, or in CI's `pilot-data` checkout.
module PilotData
  ROOTS = [
    ENV["MXG_PILOT_DATA"],
    File.expand_path("../mxg-pilot-data", NextGraph::ROOT),
    File.join(NextGraph::ROOT, "pilot-data"),
  ].compact.freeze

  def self.path(relative)
    ROOTS.map { |root| File.join(root, relative) }
         .find { |candidate| File.file?(candidate) }
  end
end
