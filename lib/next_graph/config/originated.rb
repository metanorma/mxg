# frozen_string_literal: true

module NextGraph
  module Config
    # Runtime origin metadata on a config declaration: the GraphOrigin
    # (file/line) the declaration was read from. Not part of the YAML
    # mapping — assigned by the loader from the source positions.
    module Originated
      attr_accessor :origin
    end
  end
end
