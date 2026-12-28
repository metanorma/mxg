# frozen_string_literal: true

require "fileutils"

module NextGraph
  # files.write — the files engine: write the input file or directory model
  # at the destination as an artifact. A set model whose children carry
  # relative_path writes each child's file at its relative path; a list of
  # models (an expansion output) writes every model into the destination.
  class FilesWrite < GraphProcessAction
    method_name "write"

    def call
      model = inputs.fetch("model")
      destination = process.args["destination"] or
        raise GraphActionError, "files.write: #{process.id} passes no destination arg"
      dest = workspace.destination(destination)
      FileUtils.mkdir_p(dest)

      models = Array(model)
      written = models.flat_map { |item| write_model(item, dest) }
      single = written.size == 1 && written.first != dest

      GraphModel.new(id: result_id, kind: models.first.kind,
                     path: single ? written.first : dest,
                     root: single ? nil : dest,
                     provenance: provenance)
    end

    private

    # write one model: its set children at their relative paths, its
    # directory, or its file; returns the written paths
    def write_model(model, dest)
      if model.children.any? { |child| child.attributes["relative_path"] }
        model.children.map { |child| write_child(child, dest) }
      elsif model.root && File.directory?(model.root)
        copy_directory(model.root, dest)
        [dest]
      else
        src = model.path or raise GraphActionError, "files.write: #{model.kind} model has no file"
        path = File.join(dest, File.basename(src))
        FileUtils.cp(src, path)
        [path]
      end
    end

    def write_child(child, dest)
      src = child.path or raise GraphActionError, "files.write: #{child.kind} child has no file"
      path = File.join(dest, child.attributes["relative_path"])
      FileUtils.mkdir_p(File.dirname(path))
      FileUtils.cp(src, path)
      path
    end

    # copy a directory's contents into the destination, entry by entry:
    # FileUtils.cp_r of a directory onto an existing one nests the source
    # inside it (dest/name/name); a file is overwritten, a directory is
    # descended into
    def copy_directory(source, dest)
      Dir.children(source).each do |name|
        src = File.join(source, name)
        target = File.join(dest, name)
        if File.directory?(src)
          FileUtils.mkdir_p(target)
          copy_directory(src, target)
        else
          FileUtils.cp(src, target)
        end
      end
    end
  end
end
