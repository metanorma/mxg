# frozen_string_literal: true

module NextGraph
  # A graph input — a data-source model declaration from input.yml: its id
  # (the target name), its model kind, its location (`file:` one file, or
  # `root:` a directory of same-kind files) and the base directory its
  # location resolves against (the declaring file's source_root, or its
  # directory).
  class GraphInput < GraphObject
    attr_reader :file, :root, :aliases, :base_dir, :config_dir

    def initialize(id:, kind:, file: nil, root: nil, base_dir: nil, config_dir: nil, attributes: nil, aliases: nil, attach_to: nil)
      super(id: id, kind: kind, attributes: attributes, attach_to: attach_to)
      @file = file
      @root = root
      @base_dir = base_dir
      @config_dir = config_dir
      @aliases = aliases || []
    end

    def located?
      !@file.nil? || !@root.nil?
    end
  end
end
