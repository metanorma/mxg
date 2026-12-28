# frozen_string_literal: true

module NextGraph
  # The files processor — the output engine: write the input file model at
  # the destination as it is (no rendering).
  class FilesProcessor < Processor
    processor_name "files"
    actions FilesWrite
  end
end
