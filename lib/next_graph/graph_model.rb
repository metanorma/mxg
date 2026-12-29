# frozen_string_literal: true

module NextGraph
  # A graph model — the in-flight model node of a target: a graph object
  # carrying the model content (`content` — e.g. the parsed document or the
  # rendered text), the file it is read from / written to (`path`), the
  # directory a directory-backed model comes from (`root`), and the source
  # document path of a parsed document model (`source_path`).
  class GraphModel < GraphObject
    attr_accessor :path, :root, :source_path, :emission

    def initialize(path: nil, root: nil, source_path: nil, emission: nil, **object)
      super(**object)
      @path = path
      @root = root
      @source_path = source_path
      @emission = emission
    end
  end
end
