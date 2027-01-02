# frozen_string_literal: true

require "json"
require "digest"

module NextGraph
  # Canonical JSON and content digests: same inputs → same bytes (sorted
  # keys, no timestamps). Used for cache keys, lineage and lock checksums.
  module GraphCanonical
    module_function

    # convert a graph value (GraphRecord, Hash, Array, scalars) into a
    # plain JSON-compatible value
    def value(object)
      case object
      when nil, true, false, String, Integer, Float then object
      when Symbol then object.to_s
      when GraphRecord
        object.each_with_object({}) { |(key, item), map| map[key.to_s] = value(item) }
      when Hash
        object.each_with_object({}) { |(key, item), map| map[key.to_s] = value(item) }
      when Array
        object.map { |item| value(item) }
      else
        object.to_s
      end
    end

    # sorted keys at every level
    def sorted(object)
      case object
      when Hash
        object.keys.sort.each_with_object({}) do |key, map|
          map[key] = sorted(object[key])
        end
      when Array
        object.map { |item| sorted(item) }
      else
        object
      end
    end

    def json(object)
      JSON.generate(sorted(value(object)))
    end

    def digest(object)
      Digest::SHA256.hexdigest(json(object))
    end

    def file_sha256(path)
      Digest::SHA256.file(path).hexdigest
    end

    # a directory's content digest: sorted relative path → file digest (or
    # a directory marker); independent of mtimes and listing order
    def directory_sha256(dir)
      entries = directory_entries(dir)
      manifest = entries.map do |relative|
        full = File.join(dir, relative)
        File.directory?(full) ? "#{relative}/" : "#{relative}: #{file_sha256(full)}"
      end.join("\n")
      Digest::SHA256.hexdigest(manifest)
    end

    # every file under a directory, relative paths sorted
    def directory_files(dir)
      directory_entries(dir).reject { |relative| File.directory?(File.join(dir, relative)) }
    end

    def directory_entries(dir)
      base = File.expand_path(dir)
      found = []
      walk = lambda do |current, prefix|
        Dir.children(current).sort.each do |name|
          full = File.join(current, name)
          relative = prefix.empty? ? name : "#{prefix}/#{name}"
          if File.directory?(full)
            found << relative
            walk.call(full, relative)
          else
            found << relative
          end
        end
      end
      walk.call(base, "")
      found.sort
    end

    # the digest of a file or directory path
    def path_sha256(path)
      return nil if path.nil? || !File.exist?(path)

      File.directory?(path) ? directory_sha256(path) : file_sha256(path)
    end

    # a model's content digest: its file/directory when it has one, else
    # the digest of its serializable content
    def model_sha256(model)
      if model.path && File.exist?(model.path)
        return directory_sha256(model.path) if File.directory?(model.path)

        return file_sha256(model.path)
      end
      if model.root && File.directory?(model.root)
        return directory_sha256(model.root)
      end

      content = model.content
      if defined?(Lutaml::Model::Serializable) && content.is_a?(Lutaml::Model::Serializable)
        digest(content.to_yaml)
      elsif content.is_a?(Array) && content.all? { |item| item.is_a?(GraphObject) }
        digest(content.map { |item| item.is_a?(GraphModel) ? model_sha256(item) : item.id.to_s })
      elsif content.nil?
        digest([model.id.to_s, model.kind.to_s] + Array(model.children).map { |c| c.id.to_s })
      elsif content.is_a?(String) || content.is_a?(Array) || content.is_a?(GraphRecord)
        digest(content)
      else
        digest([model.id.to_s, model.kind.to_s] + Array(model.children).map { |c| c.id.to_s })
      end
    end
  end
end
