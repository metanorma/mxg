# frozen_string_literal: true

module NextGraph
  # A config declaration's origin — the file and line it was declared on,
  # and the section/id it belongs to. Used to report diagnostics with a
  # position and to show where a resolved declaration came from.
  class GraphOrigin
    attr_reader :path, :line, :section, :id

    def initialize(path:, line: nil, section: nil, id: nil)
      @path = path
      @line = line
      @section = section
      @id = id
    end

    # "path:line" when a line is known, the path otherwise
    def position
      @line ? "#{@path}:#{@line}" : @path
    end

    def to_s
      position
    end
  end
end
