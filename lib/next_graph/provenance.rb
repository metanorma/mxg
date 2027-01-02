# frozen_string_literal: true

require "digest"
require "json"
require "fileutils"
require "pathname"
require "lutaml/model"

module NextGraph
  # Build provenance (metanorma/mxg#108, Suma Provenance parity): the sha256
  # of every input and output artifact plus the toolchain versions that
  # produced them.
  #
  # Paths are recorded relative to the working directory so a manifest can
  # be moved with its build root. {.verify} recomputes the digests
  # independently and reports every file that appeared under a recorded
  # output root but was not recorded (with the documented build-metadata
  # exclusions).
  class Provenance
    SECTIONS = %w[inputs outputs].freeze

    # A provenance operation failed (signing tool missing, signer failed).
    class Error < GraphError
      DEFAULT_CODE = "mxg:provenance/error"
    end

    # The toolchain that produced a build: the interpreter, the EXPRESS
    # parser, the engine and (when loaded) Metanorma.
    class Toolchain < Lutaml::Model::Serializable
      attribute :ruby, :string
      attribute :expressir, :string
      attribute :mxg, :string
      attribute :metanorma, :string

      key_value do
        map "ruby", to: :ruby
        map "expressir", to: :expressir
        map "mxg", to: :mxg
        map "metanorma", to: :metanorma
      end
    end

    # The rendered-document toolchain: the provenance toolchain plus every
    # installed Metanorma/Isodoc gem, so a renderer or flavor update
    # invalidates cached renders even when the source is unchanged.
    class RenderToolchain < Lutaml::Model::Serializable
      attribute :ruby, :string
      attribute :expressir, :string
      attribute :mxg, :string
      attribute :metanorma, :string
      attribute :render, :string, collection: true

      key_value do
        map "ruby", to: :ruby
        map "expressir", to: :expressir
        map "mxg", to: :mxg
        map "metanorma", to: :metanorma
        map "render", to: :render
      end
    end

    # The provenance manifest document: canonical JSON carrying the
    # toolchain, the per-file digests of inputs and outputs, the recorded
    # output roots and the documented exclusions.
    class Manifest < Lutaml::Model::Serializable
      attribute :toolchain, Toolchain
      attribute :inputs, :hash
      attribute :outputs, :hash
      attribute :output_roots, :string, collection: true
      attribute :excluded, :string, collection: true

      key_value do
        map "toolchain", to: :toolchain
        map "inputs", to: :inputs
        map "outputs", to: :outputs
        map "output_roots", to: :output_roots
        map "excluded", to: :excluded
      end
    end

    # Gems whose versions and pinned revisions determine rendered document
    # bytes: the Metanorma/Isodoc gems plus the AsciiDoc parser (ceradoc),
    # the model/XML/engine stack (lutaml, moxml, leptris, yeptris,
    # parsanol, plurimath) and the bibliographic model (relaton).
    RENDER_GEM_PREFIXES = %w[
      metanorma- isodoc ceradoc lutaml moxml leptris yeptris parsanol
      plurimath relaton
    ].freeze

    class << self
      # Toolchain versions that determine the build output.
      def toolchain
        Toolchain.new(
          ruby: RUBY_VERSION,
          expressir: expressir_version,
          mxg: VERSION,
          metanorma: (defined?(Metanorma::VERSION) ? Metanorma::VERSION : nil),
        )
      end

      # Toolchain identity for cached rendered documents: the provenance
      # toolchain plus every installed Metanorma/Isodoc gem.
      def render_toolchain
        @render_toolchain ||= RenderToolchain.new(
          ruby: RUBY_VERSION,
          expressir: expressir_version,
          mxg: VERSION,
          metanorma: (defined?(Metanorma::VERSION) ? Metanorma::VERSION : nil),
          render: render_gems,
        )
      end

      # The render toolchain identity as cached artifacts compare it (the
      # render key, the site freshness key): a digest of the toolchain.
      def render_toolchain_digest
        @render_toolchain_digest ||=
          Digest::SHA256.hexdigest(render_toolchain_json)
      end

      # Record a provenance manifest: sha256 of every input and output
      # (files or directory trees) plus the toolchain.
      #
      # @param inputs [Array<String>] files or directories
      # @param outputs [Array<String>] files or directories
      # @param exclude [Array<String>] paths omitted from the manifest and
      #   from the unrecorded-output check
      # @return [Manifest]
      def record(inputs:, outputs:, exclude: [], base: nil)
        root = base_dir(base)
        excluded = Array(exclude).map { |path| File.expand_path(path.to_s) }
        Manifest.new(
          toolchain: toolchain,
          inputs: digests(inputs, exclude: excluded, base: root),
          outputs: digests(outputs, exclude: excluded, base: root),
          output_roots: output_roots(outputs, exclude: excluded, base: root),
          excluded: excluded.map { |path| relative(path, root) }.sort,
        )
      end

      # Write a provenance manifest as canonical JSON (sorted keys). Paths
      # are recorded relative to +base+ (the build root; default the
      # working directory).
      def write(path, inputs:, outputs:, exclude: [], base: nil)
        FileUtils.mkdir_p(File.dirname(path))
        manifest = record(inputs: inputs, outputs: outputs, exclude: exclude,
                          base: base)
        data = GraphCanonical.sorted(JSON.parse(manifest.to_json))
        File.write(path, "#{JSON.pretty_generate(data)}\n")
        path
      end

      # Load a provenance manifest from disk.
      def read(path)
        Manifest.from_json(File.read(path))
      end

      # Independently recompute every digest in the manifest and flag files
      # that appeared under a recorded output root but are not in the
      # manifest. Relative paths resolve against +base+ (default the
      # working directory).
      #
      # @return [Array<String>] problems (empty = verified)
      def verify(path, base: nil)
        root = base_dir(base)
        manifest = read(path)
        digest_problems(manifest, root) + unrecorded_outputs(manifest, root)
      end

      # Sign a provenance manifest with an external tool.
      #
      # @param path [String] provenance manifest
      # @param method [String] minisign or sigstore
      # @param key [String, nil] secret key path (minisign requires it;
      #   sigstore signs keylessly when omitted)
      # @return [String] signature artifact path
      def sign(path, method:, key: nil)
        binary, argv, signature = signing_command(
          method: method, path: path, key: key,
        )
        sign_with(binary, argv)
        signature
      end

      # The external command and signature path for a signing method.
      # Pure apart from filesystem-free validation.
      #
      # @return [Array(String, Array<String>, String)] binary, argv, signature
      def signing_command(method:, path:, key: nil)
        case method.to_s
        when "minisign"
          if key.nil? || key.to_s.empty?
            raise ArgumentError, "minisign signing requires a secret key"
          end

          signature = "#{path}.minisig"
          ["minisign", ["minisign", "-S", "-W", "-s", key, "-m", path,
                        "-x", signature], signature]
        when "sigstore"
          signature = "#{path}.bundle"
          argv = ["cosign", "sign-blob", "--yes", "--bundle", signature]
          argv += ["--key", key] if key
          argv << path
          ["cosign", argv, signature]
        else
          raise ArgumentError, "unsupported signing method: #{method}"
        end
      end

      # Whether the signing tool is on PATH.
      def signing_available?(method)
        case method.to_s
        when "minisign" then executable?("minisign")
        when "sigstore" then executable?("cosign")
        else false
        end
      end

      # The manifest's relative path from +base+ (the working directory
      # when nil).
      def relative(path, base = nil)
        Pathname.new(File.expand_path(path.to_s))
                .relative_path_from(Pathname.new(base_dir(base))).to_s
      rescue ArgumentError
        path.to_s
      end

      private

      def expressir_version
        require "expressir" unless defined?(Expressir::VERSION)
        Expressir::VERSION
      end

      def render_toolchain_json
        GraphCanonical.json(JSON.parse(render_toolchain.to_json))
      end

      def render_gems
        gem_specs.select { |spec| render_gem?(spec.name) }
                 .sort_by { |spec| [spec.name, spec.version.to_s] }
                 .map { |spec| render_gem_identity(spec) }
      end

      # A render gem's identity: its version, and for a git-sourced pin its
      # revision — a stack pin keeps the gem VERSION (3.6.17) across its
      # commits, so the version alone would not change when the pin moves
      # and a stale render would be reused.
      def render_gem_identity(spec)
        identity = "#{spec.name}-#{spec.version}"
        revision = render_gem_revision(spec)
        revision ? "#{identity}@#{revision}" : identity
      end

      def render_gem_revision(spec)
        source = spec.source
        return nil unless source.respond_to?(:revision)

        revision = source.revision.to_s
        revision.empty? ? nil : revision
      rescue StandardError
        nil
      end

      def render_gem?(name)
        name == "metanorma" ||
          RENDER_GEM_PREFIXES.any? { |prefix| name.start_with?(prefix) }
      end

      def gem_specs
        Gem::Specification.select { |spec| render_gem?(spec.name) }
      end

      def base_dir(base)
        File.expand_path((base || Dir.pwd).to_s)
      end

      def digest_problems(manifest, base)
        SECTIONS.flat_map do |section|
          section_digests(manifest, section).filter_map do |relative, digest|
            full = File.expand_path(relative, base)
            if !File.exist?(full)
              "#{section}: missing #{relative}"
            elsif Digest::SHA256.file(full).hexdigest != digest
              "#{section}: changed #{relative}"
            end
          end
        end
      end

      def section_digests(manifest, section)
        value = section == "inputs" ? manifest.inputs : manifest.outputs
        value.is_a?(Hash) ? value : {}
      end

      def unrecorded_outputs(manifest, base)
        recorded = section_digests(manifest, "outputs")
        excluded = Array(manifest.excluded)
                   .map { |path| File.expand_path(path, base) }
        Array(manifest.output_roots).flat_map do |root|
          output_files(root, base)
            .reject { |file| recorded.key?(file) || excluded?(file, excluded, base) }
            .map { |file| "outputs: unrecorded #{file}" }
        end.sort
      end

      def output_files(root, base)
        full_root = File.expand_path(root, base)
        return [] unless File.directory?(full_root)

        files([full_root]).map { |file| relative(file, base) }.uniq
      end

      def excluded?(relative_path, excluded, base = nil)
        full = File.expand_path(relative_path, base)
        excluded.any? do |path|
          full == path || full.start_with?("#{path}#{File::SEPARATOR}")
        end
      end

      def digests(paths, exclude:, base:)
        files(paths)
          .reject { |file| excluded?(file, exclude) }
          .uniq
          .sort_by { |file| relative(file, base) }
          .to_h do |file|
            [relative(file, base), Digest::SHA256.file(file).hexdigest]
          end
      end

      def files(paths)
        Array(paths).flat_map do |path|
          File.directory?(path) ? Dir.glob(File.join(path, "**/*")) : [path]
        end.select { |file| File.file?(file) }
      end

      def output_roots(outputs, exclude:, base:)
        Array(outputs).select { |path| File.directory?(path) }
                      .map { |path| relative(path, base) }
                      .reject { |path| excluded?(path, exclude, base) }
                      .uniq.sort
      end

      def sign_with(binary, argv)
        unless executable?(binary)
          raise Error, "#{binary} is not available on PATH"
        end
        return if system(*argv)

        raise Error, "#{binary} signing failed: #{argv.join(' ')}"
      end

      def executable?(binary)
        ENV.fetch("PATH", "").split(File::PATH_SEPARATOR).any? do |directory|
          File.executable?(File.join(directory, binary))
        end
      end
    end
  end
end
