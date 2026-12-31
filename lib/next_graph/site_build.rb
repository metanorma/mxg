# frozen_string_literal: true

require "digest"
require "json"
require "fileutils"
require "pathname"
require "lutaml/model"

module NextGraph
  # Freshness decision for the rendered collection site
  # (metanorma/mxg#107, Suma SiteBuild parity).
  #
  # The collection render is expensive: Metanorma compiles every member
  # document. Its output is a pure function of the source tree under the
  # site root and the rendering toolchain, so this class keys those
  # inputs, remembers the key and the produced files in the output
  # directory (`_site/.suma-site-build.json`) and lets the build skip the
  # render when nothing changed.
  #
  # Generated trees, per-document render copies, the Relaton cache and the
  # build's own metadata are never inputs: the render writes those itself.
  class SiteBuild
    STATE_FILE = ".suma-site-build.json"

    # Emitted manifests the build itself regenerates deterministically
    # from the sources; whether they exist yet must not change the key.
    GENERATED_FILES = %w[collection-output.yaml schemas.yml].freeze

    # Generated trees excluded from the source scan.
    EXCLUDED_DIRS = %w[
      schema_docs plain_schemas .git .bundle vendor/bundle
      .suma-cache .metanorma-collection-cache .glossarist-cache
      relaton .relaton
    ].freeze

    # The persisted build state: the freshness key, the files the previous
    # render produced in the output directory, and the files the render
    # emitted into the source tree (never inputs of the next build).
    class State < Lutaml::Model::Serializable
      attribute :key, :string
      attribute :outputs, :string, collection: true
      attribute :emitted_files, :string, collection: true
      attribute :emission, :hash

      key_value do
        map "key", to: :key
        map "outputs", to: :outputs
        map "emitted_files", to: :emitted_files
        map "emission", to: :emission
      end
    end

    attr_reader :root, :output_directory

    def initialize(root:, output_directory:, inputs: [], exclude: [])
      @root = File.expand_path(root)
      @output_directory = File.expand_path(output_directory)
      @extra_inputs = Array(inputs).map { |path| File.expand_path(path.to_s) }
      @extra_excludes = Array(exclude).map { |path| File.expand_path(path.to_s) }
    end

    # Source files determining the rendered site.
    def source_files
      @source_files ||= scan_sources
    end

    # The freshness key's inputs: the source scan minus the files the
    # previous build emitted into the source tree (render-extracted images
    # beside their documents). Those are outputs of the previous build and
    # never inputs of the next.
    def key_files
      emitted = Array(read_state&.emitted_files)
      return source_files if emitted.empty?

      source_files.reject { |file| emitted.include?(relative(file)) }
    end

    # Digest of every source file and the render toolchain.
    def key
      @key ||= begin
        digest = Digest::SHA256.new
        key_files.each do |file|
          digest << relative(file) << "\0"
          digest << Digest::SHA256.file(file).hexdigest << "\0"
        end
        digest << Provenance.render_toolchain_digest
        digest.hexdigest
      end
    end

    # True when the previous render used the same inputs and every file it
    # produced is still present.
    def current?
      state = read_state
      return false unless state && state.key == key

      outputs = Array(state.outputs)
      !outputs.empty? &&
        outputs.all? { |file| File.file?(File.join(@output_directory, file)) }
    end

    # Persist the key and the produced files for the next build. The
    # optional emission summary lets a skipped render still report what
    # the previous render emitted.
    def record(emission: nil)
      write_state(State.new(
        key: key, outputs: output_files, emitted_files: emitted_files,
        emission: emission,
      ))
      self
    end

    # The recorded emission summary when the state matches the current
    # key (nil when the state is stale or absent).
    def state_emission
      state = read_state
      return nil unless state && state.key == key

      state.emission
    end

    def state_path
      File.join(@output_directory, STATE_FILE)
    end

    # The relative path of a file under +base+; the fast path avoids a
    # Pathname allocation for the common case of a path already under the
    # base.
    def relative_to(path, base)
      prefix = "#{base}#{File::SEPARATOR}"
      return path.delete_prefix(prefix) if path.start_with?(prefix)

      Pathname.new(path).relative_path_from(Pathname.new(base)).to_s
    end

    private

    def scan_sources
      files = @extra_inputs.select { |file| File.file?(file) }
      (files + tree_files).uniq.sort
    end

    # Files present after the build that the starting scan did not see:
    # what the render wrote into the source tree.
    def emitted_files
      (scan_sources - source_files).map { |file| relative(file) }
    end

    def tree_files
      excluded = excluded_paths
      Dir.glob(File.join(@root, "**", "*")).select do |file|
        File.file?(file) &&
          excluded.none? { |path| under?(file, path) } &&
          !generated?(relative(file).tr("\\", "/"))
      end
    end

    # Files the collection render writes next to its sources: outputs of
    # the previous build, never inputs, so including them would change the
    # key on every run.
    def generated?(relative)
      base = File.basename(relative)
      GENERATED_FILES.include?(relative) ||
        relative.start_with?("relaton/") ||
        base.start_with?("tmp_document") ||
        base.end_with?("_index.html", ".err.html", ".log.txt") ||
        document_artifact?(relative, base)
    end

    def document_artifact?(relative, base)
      return false unless relative.start_with?("documents/")

      base == "cover.html" || base == "document.xml" ||
        (base.start_with?("document.") && base.include?(".xml"))
    end

    # Generated trees are derived from the sources above and never feed
    # the site render as inputs of their own. Bundler's install directory
    # is a dependency artifact, and the schema cache lives wherever the
    # environment points it.
    def excluded_paths
      fixed = EXCLUDED_DIRS.map { |dir| File.join(@root, dir) }
      env = [ENV.fetch(SchemaCache::ENV_VAR, nil),
             ENV.fetch("BUNDLE_PATH", nil)]
        .compact
        .reject(&:empty?)
        .map { |dir| File.expand_path(dir, @root) }
      [@output_directory] + fixed + env + @extra_excludes
    end

    def under?(file, path)
      file == path || file.start_with?("#{path}#{File::SEPARATOR}")
    end

    def read_state
      return nil unless File.file?(state_path)

      State.from_json(File.read(state_path))
    rescue JSON::ParserError, Lutaml::Model::Error, SystemCallError
      nil
    end

    def write_state(state)
      FileUtils.mkdir_p(@output_directory)
      temp = "#{state_path}.#{Process.pid}.tmp"
      File.write(temp, "#{JSON.pretty_generate(JSON.parse(state.to_json))}\n")
      File.rename(temp, state_path)
    ensure
      File.delete(temp) if temp && File.exist?(temp)
    end

    def output_files
      Dir.glob(File.join(@output_directory, "**", "*"))
        .select do |file|
          File.file?(file) && File.basename(file) != STATE_FILE
        end
        .map { |file| relative_to(file, @output_directory) }
        .sort
    end

    def relative(path)
      relative_to(path, @root)
    end
  end
end
