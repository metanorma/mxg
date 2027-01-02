# frozen_string_literal: true

require "fileutils"
require "pathname"

module NextGraph
  # files.write — the files engine: write the input file or directory model
  # at the destination as an artifact. A set model whose children carry
  # relative_path writes each child's file at its relative path; a list of
  # models (an expansion output) writes every model into the destination.
  #
  # The written file paths (relative to the destination root) are recorded
  # on the produced model so lineage, the build report and stale-output GC
  # know exactly which files this artifact owns.
  class FilesWrite < GraphProcessAction
    method_name "write"

    def call
      model = inputs.fetch("model")
      destination = process.args["destination"] or
        raise GraphActionError, "files.write: #{process.id} passes no destination arg"
      dest = workspace.destination(destination)
      FileUtils.mkdir_p(dest) unless File.directory?(dest)

      @written = []
      models = Array(model)
      written = models.flat_map { |item| write_model(item, dest) }
      single = written.size == 1 && written.first != dest
      relative = @written.map { |path| relative_to(path, dest) }.compact.uniq.sort

      GraphModel.new(id: result_id, kind: models.first.kind,
                     path: single ? written.first : dest,
                     root: single ? nil : dest,
                     attributes: GraphRecord.new([["written_paths", relative]]),
                     provenance: provenance)
    end

    private

    # write one model: its set children at their relative paths, its
    # directory, or its file (at its declared relative_path when the
    # producer recorded one, else its basename); returns the written paths
    def write_model(model, dest)
      if model.children.any? { |child| child.attributes["relative_path"] }
        model.children.map { |child| write_child(child, dest) }
      elsif model.root && File.directory?(model.root)
        copy_directory(model.root, dest)
        [dest]
      else
        src = model.path or raise GraphActionError, "files.write: #{model.kind} model has no file"
        relative = safe_relative_path(model.attributes["relative_path"].to_s)
        target = relative.empty? ? File.basename(src) : relative
        write_file(src, File.join(dest, target))
      end
    end

    # a declared relative path is used only when it stays inside the
    # destination (no absolute path, no parent traversal, not the root)
    def safe_relative_path(relative)
      return "" if relative.empty?
      return "" if relative == "."
      return "" if relative.start_with?("/")
      return "" if relative.split(%r{[/\\]}).include?("..")

      relative
    end

    def write_child(child, dest)
      src = child.path or raise GraphActionError, "files.write: #{child.kind} child has no file"
      write_file(src, File.join(dest, child.attributes["relative_path"].to_s))
    end

    def write_file(src, path)
      directory = File.dirname(path)
      FileUtils.mkdir_p(directory) unless File.directory?(directory)
      @written << path
      # an unchanged output already carrying the source bytes needs no
      # rewrite: incremental builds leave untouched artifacts intact
      return path if File.file?(src) && File.file?(path) &&
                     FileUtils.compare_file(src, path)

      FileUtils.cp(src, path)
      path
    end

    # copy a directory's contents into the destination, entry by entry:
    # FileUtils.cp_r of a directory onto an existing one nests the source
    # inside it (dest/name/name); a file is overwritten, a directory is
    # descended into
    def copy_directory(source, dest)
      Dir.children(source).sort.each do |name|
        src = File.join(source, name)
        target = File.join(dest, name)
        if File.directory?(src)
          FileUtils.mkdir_p(target)
          copy_directory(src, target)
        else
          write_file(src, target)
        end
      end
    end

    def relative_to(path, dest)
      expanded = File.expand_path(path)
      expanded_dest = File.expand_path(dest)
      prefix = "#{expanded_dest}#{File::SEPARATOR}"
      return expanded.delete_prefix(prefix) if expanded.start_with?(prefix)
      return "." if expanded == expanded_dest

      Pathname.new(expanded)
              .relative_path_from(Pathname.new(expanded_dest)).to_s
    rescue ArgumentError
      nil
    end
  end
end
