# frozen_string_literal: true

module NextGraph
  # A loaded config file in the composition: its absolute path, its
  # directory and its Config::File declaration.
  class GraphConfigDocument
    attr_reader :path, :dir, :declaration

    def initialize(path:, declaration:)
      @path = path
      @dir = File.dirname(path)
      @declaration = declaration
    end

    def id
      @declaration.id
    end
  end
end
