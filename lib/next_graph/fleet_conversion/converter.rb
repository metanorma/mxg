# frozen_string_literal: true

module NextGraph
  module FleetConversion
    # The per-target conversion step executor: maps the source flavor/taste
    # payload into the v1 package layout (#32), writes the `flavor.yaml`
    # manifest from the typed FlavorPackage model and verifies the package
    # through FlavorPackage. Every step has a deterministic input digest and
    # reports the files it wrote so the runner can resume safely.
    class Converter
      MEDIA_EXTENSIONS = %w[
        .svg .png .jpg .jpeg .gif .pdf .emf .woff .woff2 .ttf .otf
      ].freeze

      DOCX_EXTENSIONS = %w[.docx .dotx .docm].freeze

      DOCX_DATA_FILES = %w[
        cover_layout numbering sections style_inventory style_mapping
        doctype_overrides document_properties doc_defaults
        document_metadata styles
      ].freeze

      KNOWN_DATA_DIRS = %w[
        ladl i18n boilerplate presentation inputs model validation site
        theme docx sts pdf epub assets templates outputs
      ].freeze

      CODE_EXTENSIONS = %w[.rb .rake .gemspec].freeze

      SITE_SOURCE_YAML = %w[site.yaml site.yml].freeze

      attr_reader :target, :source_dir, :package_dir, :signer, :trust_policy,
                  :signed_at

      def initialize(target:, source_dir:, package_dir:, signer: nil,
                     trust_policy: nil, signed_at: nil)
        @target = target
        @source_dir = File.expand_path(source_dir.to_s)
        @package_dir = File.expand_path(package_dir.to_s)
        if !signer.nil? && !signer.is_a?(SignedPackage::Signer)
          raise ArgumentError,
                "signer must be a SignedPackage::Signer, got #{signer.class}"
        end
        @signer = signer
        @trust_policy = trust_policy
        @signed_at = signed_at
      end

      # the deterministic digest of the inputs a step consumes
      def input_digest(step)
        case step.to_s
        when "manifest" then manifest_input_digest
        when "sign" then sign_input_digest
        when "verify" then verify_input_digest
        else copy_input_digest(copy_plan(step))
        end
      end

      # the source → destination copy plan of a step, sorted by destination;
      # source paths are absolute (declared paths of an existing worktree
      # manifest may live outside the package directory)
      def copy_plan(step)
        plan = base_copy_plan(step)
        layout_pairs(step).each do |source_path, dest_rel|
          plan[dest_rel] = source_path unless plan.key?(dest_rel)
        end
        merge_legacy_pairs(plan, step)
        plan.to_a.sort_by { |dest, _src| dest }
            .map { |dest, src| [src, dest] }
      end

      def execute(step)
        case step.to_s
        when "manifest" then execute_manifest
        when "sign" then execute_sign
        when "verify" then execute_verify
        else execute_copy(step)
        end
      end

      def package_files
        return [] unless File.directory?(package_dir)

        GraphCanonical.directory_files(package_dir)
      end

      private

      def execute_copy(step)
        pairs = copy_plan(step)
        if pairs.empty?
          return StepOutcome.new(
            status: "skipped",
            detail: "no source files for #{step}",
            outputs: [],
            output_digest: nil,
          )
        end
        outputs = []
        pairs.each do |source_path, dest_rel|
          dest_path = File.join(package_dir, dest_rel)
          FileUtils.mkdir_p(File.dirname(dest_path))
          FileUtils.cp(source_path, dest_path)
          outputs << dest_rel
        end
        outputs = outputs.uniq.sort
        rows = outputs.map do |rel|
          [rel, GraphCanonical.file_sha256(File.join(package_dir, rel))]
        end
        StepOutcome.new(
          status: "done",
          detail: "copied #{outputs.size} file(s)",
          outputs: outputs,
          output_digest: GraphCanonical.digest(rows),
        )
      end

      def execute_manifest
        package = build_package
        FileUtils.mkdir_p(package_dir)
        path = File.join(package_dir, FlavorPackage::MANIFEST_FILE)
        File.write(path, package.to_yaml)
        StepOutcome.new(
          status: "done",
          detail: "wrote #{FlavorPackage::MANIFEST_FILE}",
          outputs: [FlavorPackage::MANIFEST_FILE],
          output_digest: GraphCanonical.file_sha256(path),
        )
      end

      # Sign the converted package with the configured signer (#49): the
      # SignedPackage envelope covers the generated manifest and every
      # payload file. Without a signer the step is skipped (the package
      # stays unsigned data).
      def execute_sign
        if signer.nil?
          return StepOutcome.new(
            status: "skipped",
            detail: "no signer configured",
            outputs: [],
            output_digest: nil,
          )
        end
        SignedPackage.sign_directory(
          package_dir,
          signer: signer,
          package_id: target.resolved_package_id,
          signed_at: signed_at,
        )
        path = File.join(package_dir, SignedPackage::ENVELOPE_FILENAME)
        StepOutcome.new(
          status: "done",
          detail: "signed with #{signer.key_id} (#{signer.algorithm})",
          outputs: [SignedPackage::ENVELOPE_FILENAME],
          output_digest: GraphCanonical.file_sha256(path),
        )
      end

      # Verify the generated package manifest and, when the package carries
      # a signature envelope, its integrity (and the full signature against
      # the configured trust policy, which also requires a signature when
      # the policy does).
      def execute_verify
        package = FlavorPackage.load(package_dir)
        verification = verify_package
        if verification && !verification.valid?
          errors = verification.errors
          raise SignedPackage::Error.new(
            "package verification failed: " \
            "#{errors.map(&:message).join('; ')}",
            code: errors.first&.code || SignedPackage::Error::DEFAULT_CODE,
          )
        end
        detail = if verification
                   "package manifest valid, signed with " \
                     "#{verification.signature&.key_id} " \
                     "(#{verification.signature&.algorithm})"
                 else
                   "package manifest valid (#{package_files.size} file(s))"
                 end
        StepOutcome.new(
          status: "done",
          detail: detail,
          outputs: [],
          output_digest: nil,
        )
      end

      def verify_package
        envelope = File.join(package_dir, SignedPackage::ENVELOPE_FILENAME)
        if trust_policy
          SignedPackage.verify(package_dir, trust_policy: trust_policy)
        elsif File.file?(envelope)
          SignedPackage.verify_integrity(package_dir)
        end
      end

      # The verify step's input digest: every package file (including the
      # signature envelope when present) and the trust policy the signature
      # is checked against, so a changed package or policy reruns the check.
      def verify_input_digest
        rows = package_files.map do |rel|
          [rel, GraphCanonical.file_sha256(File.join(package_dir, rel))]
        end
        policy = if trust_policy
                   GraphCanonical.digest(GraphCanonical.value(trust_policy.to_hash))
                 end
        GraphCanonical.digest([rows, policy])
      end

      # The sign step's input digest: the payload files (excluding the
      # envelope), the signing key identity and algorithm, and the explicit
      # signing time when one was configured. Auto-timestamped signs keep a
      # stable digest so a rerun resumes, while an output-digest mismatch
      # (tampered envelope) or changed payload re-signs.
      def sign_input_digest
        return GraphCanonical.digest([]) if signer.nil?

        rows = package_files.reject do |rel|
          rel == SignedPackage::ENVELOPE_FILENAME
        end.map do |rel|
          [rel, GraphCanonical.file_sha256(File.join(package_dir, rel))]
        end
        explicit = signed_at.nil? ? nil : SignedPackage.normalize_time(signed_at)
        GraphCanonical.digest(
          [signer.key_id.to_s, signer.algorithm.to_s, explicit, rows],
        )
      end

      def build_package
        declarations = build_declarations
        FlavorPackage.new(
          schema_version: FlavorPackage::SCHEMA_VERSION,
          id: target.resolved_package_id,
          version: target.version.to_s,
          name: target.name.to_s,
          authors: Array(target.authors).map(&:to_s),
          license: target.license.to_s,
          lifecycle: target.lifecycle.to_s.empty? ? "active" : target.lifecycle.to_s,
          capabilities: package_capabilities(declarations),
          declarations: declarations,
          provenance: target.provenance_record,
        )
      end

      # Existing manifests keep their declared capabilities; a converted
      # legacy source derives its capabilities from the declarations the
      # converter produced.
      def package_capabilities(declarations)
        return Array(target.capabilities).map(&:to_s) if target.manifest?

        derived = []
        derived << "inputs" if declarations.inputs
        derived << "model" if declarations.model
        derived << "validation" if declarations.validation
        derived << "labels" if Array(declarations.labels).any?
        derived << "presentation" if declarations.presentation
        derived << "i18n" if declarations.i18n
        derived << "boilerplate" if declarations.boilerplate
        derived << "site" if declarations.site
        derived << "theme" if declarations.theme
        derived << "docx" if declarations.docx
        derived << "sts" if declarations.sts
        derived << "pdf" if declarations.pdf
        derived << "epub" if declarations.epub
        derived = Array(target.capabilities).map(&:to_s) if derived.empty?
        derived.uniq
      end

      def build_declarations
        declarations = {
          inputs: declared_directory("inputs"),
          model: declared_directory("model"),
          validation: declared_directory("validation"),
          ladl: declared_directory("ladl"),
          labels: label_entries,
          presentation: declared_directory("presentation"),
          i18n: declared_i18n,
          boilerplate: declared_directory("boilerplate"),
          label_selection: declared_file("ladl/selection.yaml"),
          site: declared_directory("outputs/site"),
          theme: declared_directory("outputs/theme"),
          docx: declared_directory("outputs/docx"),
          sts: declared_directory("outputs/sts"),
          pdf: declared_directory("outputs/pdf"),
          epub: declared_directory("outputs/epub"),
          assets: declared_directory("outputs/theme/assets"),
        }
        FlavorDeclarations.new(**declarations)
      end

      def declared_directory(relative)
        File.directory?(File.join(package_dir, relative)) ? relative : nil
      end

      def declared_file(relative)
        File.file?(File.join(package_dir, relative)) ? relative : nil
      end

      def declared_i18n
        return "i18n.yaml" if File.file?(File.join(package_dir, "i18n.yaml"))
        return "i18n" if File.directory?(File.join(package_dir, "i18n"))

        nil
      end

      def label_entries
        directory = File.join(package_dir, "ladl")
        return [] unless File.directory?(directory)

        names = {}
        GraphCanonical.directory_files(directory)
                      .select { |rel| rel.end_with?(".lml") }
                      .sort
                      .map do |rel|
          base = File.basename(rel).delete_suffix(".lml")
          name = if base == "label_style"
                   target.resolved_package_id
                 else
                   base.delete_suffix("_label_style")
                 end
          name = base if name.empty?
          if names.key?(name)
            count = names[name] + 1
            names[name] = count
            name = "#{name}-#{count}"
          else
            names[name] = 1
          end
          profile = FlavorLabelProfile.new(
            name: name,
            path: "ladl/#{rel}",
            extends: existing_label_extends(name, rel),
          )
          profile
        end
      end

      # preserve the label-profile inheritance declared by an existing
      # flavor.yaml manifest when the source already carries one
      def existing_label_extends(name, rel)
        return nil unless target.declarations.is_a?(FlavorDeclarations)

        labels = Array(target.declarations.labels)
        match = labels.find do |label|
          File.basename(label.path.to_s) == File.basename(rel.to_s)
        end
        match ||= labels.find { |label| label.name.to_s == name.to_s }
        match&.extends
      end

      def manifest_input_digest
        paths = package_files.reject do |rel|
          rel == FlavorPackage::MANIFEST_FILE
        end
        provenance = target.provenance_record
        values = [
          target.resolved_package_id,
          target.version.to_s,
          target.name.to_s,
          Array(target.authors).map(&:to_s),
          target.license.to_s,
          target.lifecycle.to_s.empty? ? "active" : target.lifecycle.to_s,
          Array(target.capabilities).map(&:to_s),
          provenance&.source.to_s,
          provenance&.gem.to_s,
          provenance&.version.to_s,
          provenance&.repository.to_s,
          provenance&.revision.to_s,
          provenance&.path.to_s,
          paths,
        ]
        GraphCanonical.digest(values)
      end

      def package_checksum
        return GraphCanonical.digest([]) unless File.directory?(package_dir)

        GraphCanonical.directory_sha256(package_dir)
      end

      def copy_input_digest(pairs)
        rows = pairs.map do |source_path, dest_rel|
          sha = File.file?(source_path) ? GraphCanonical.file_sha256(source_path) : nil
          [dest_rel, sha]
        end
        GraphCanonical.digest(rows)
      end

      # --- copy plans -------------------------------------------------------

      def base_copy_plan(step)
        return {} if legacy_primary?

        case step.to_s
        when "ladl" then ladl_plan
        when "i18n" then i18n_plan
        when "boilerplate" then boilerplate_plan
        when "presentation" then presentation_plan
        when "outputs"
          docx_payload_source? ? docx_payload_plan : outputs_plan
        when "inputs" then directory_plan("inputs")
        when "model" then model_plan
        when "validation" then directory_plan("validation")
        else {}
        end
      end

      def legacy_source_dir
        path = target.legacy_source.to_s
        File.directory?(path) ? File.expand_path(path) : nil
      end

      # the legacy gem layout is the only source: the legacy mapping supplies
      # every step instead of the flat data-directory plans
      def legacy_primary?
        legacy_source_dir == source_dir
      end

      def legacy_mapping
        @legacy_mapping ||= LegacyLayoutMapping.new(
          source_dir: legacy_source_dir,
          id: target.resolved_package_id,
        )
      end

      # Merge the legacy gem layout pairs into a step's plan. A file whose
      # content is already planned for the step (for example a label style
      # mirrored in both data/ and lib/) is not copied twice. Manifest
      # targets use their declared paths instead of the legacy layout.
      def merge_legacy_pairs(plan, step)
        return if target.manifest?
        return if legacy_source_dir.nil?

        known = plan.values.filter_map do |path|
          GraphCanonical.file_sha256(path) if File.file?(path)
        end
        legacy_mapping.pairs_for_step(step).each do |source_path, dest_rel|
          next if plan.key?(dest_rel)
          next unless File.file?(source_path)

          sha = GraphCanonical.file_sha256(source_path)
          next if known.include?(sha)

          plan[dest_rel] = source_path
          known << sha
        end
      end

      def layout_mapping
        @layout_mapping ||= LayoutMapping.new(target: target,
                                              source_dir: source_dir)
      end

      def layout_pairs(step)
        return [] unless target.manifest?

        layout_mapping.pairs_for_step(step)
      end

      def add_pair(plan, dest, source_rel)
        add_absolute_pair(plan, dest, File.join(source_dir, source_rel))
      end

      def add_absolute_pair(plan, dest, source_path)
        return if plan.key?(dest)
        return unless File.file?(source_path)
        return unless data_file?(File.basename(source_path))

        plan[dest] = source_path
      end

      # package payload is data only: Ruby shims and gem files stay in the
      # legacy gem
      def data_file?(name)
        return false if name.start_with?(".")
        return false if %w[Gemfile Rakefile].include?(name)

        !CODE_EXTENSIONS.include?(File.extname(name))
      end

      def source_directory_files(relative)
        directory = File.join(source_dir, relative)
        return [] unless File.directory?(directory)

        GraphCanonical.directory_files(directory)
      end

      def root_files(pattern)
        Dir.glob(File.join(source_dir, pattern)).select { |path| File.file?(path) }
           .map { |path| File.basename(path) }.sort
      end

      def ladl_plan
        plan = {}
        Dir.glob(File.join(source_dir, "*.lml")).sort.each do |path|
          add_pair(plan, "ladl/#{File.basename(path)}", File.basename(path))
        end
        source_directory_files("ladl").each do |rel|
          add_pair(plan, "ladl/#{rel}", "ladl/#{rel}")
        end
        plan
      end

      def i18n_plan
        plan = {}
        exact = %w[i18n.yaml i18n.yml].find do |name|
          File.file?(File.join(source_dir, name))
        end
        if exact
          add_pair(plan, "i18n.yaml", exact)
        end
        others = root_files("i18n*.yaml") + root_files("i18n*.yml")
        others = others.map { |name| File.basename(name) }.uniq
                         .reject { |name| name == exact }
        if exact.nil? && others.size == 1
          add_pair(plan, "i18n.yaml", others.first)
        else
          others.each { |name| add_pair(plan, "i18n/#{name}", name) }
        end
        source_directory_files("i18n").each do |rel|
          add_pair(plan, "i18n/#{rel}", "i18n/#{rel}")
        end
        plan
      end

      def boilerplate_plan
        plan = {}
        %w[copyright.adoc boilerplate.adoc].each do |name|
          add_pair(plan, "boilerplate/#{name}", name)
        end
        (root_files("copyright*.adoc") + root_files("boilerplate*.adoc") +
          root_files("boilerplate*.xml") + root_files("colophon.adoc")).uniq.each do |name|
          add_pair(plan, "boilerplate/#{name}", name)
        end
        source_directory_files("boilerplate").each do |rel|
          add_pair(plan, "boilerplate/#{rel}", "boilerplate/#{rel}")
        end
        plan
      end

      def presentation_plan
        plan = {}
        %w[presentation.yaml presentation.yml].each do |name|
          add_pair(plan, "presentation/#{name}", name)
        end
        source_directory_files("presentation").each do |rel|
          add_pair(plan, "presentation/#{rel}", "presentation/#{rel}")
        end
        root_files("*.yml").each do |name|
          add_pair(plan, "presentation/#{name}", name) if style_config?(name)
        end
        root_files("*.yaml").each do |name|
          add_pair(plan, "presentation/#{name}", name) if style_config?(name)
        end
        plan
      end

      def style_config?(name)
        return false unless name.match?(/\.ya?ml\z/)

        name.include?("-style") || name.include?("style-") ||
          name.include?("footnotes") ||
          name == "relaton-render-config.yaml"
      end

      def outputs_plan
        plan = {}
        source_directory_files("outputs").each do |rel|
          add_pair(plan, "outputs/#{rel}", "outputs/#{rel}")
        end
        source_directory_files("assets").each do |rel|
          add_pair(plan, "outputs/theme/assets/#{rel}", "assets/#{rel}")
        end
        source_directory_files("templates").each do |rel|
          dest = docx_file?(rel) ? "outputs/docx/templates/#{rel}" :
                                   "outputs/theme/templates/#{rel}"
          add_pair(plan, dest, "templates/#{rel}")
        end
        %w[site theme pdf docx sts epub].each do |kind|
          source_directory_files(kind).each do |rel|
            add_pair(plan, "outputs/#{kind}/#{rel}", "#{kind}/#{rel}")
          end
        end
        SITE_SOURCE_YAML.each do |name|
          add_pair(plan, "outputs/site/site.yaml", name)
        end
        %w[theme.yaml theme.yml].each do |name|
          add_pair(plan, "outputs/theme/theme.yaml", name)
        end
        %w[metanorma.yml metanorma.yaml].each do |name|
          add_pair(plan, "outputs/theme/#{name}", name)
        end
        root_files("*.css").each { |name| add_pair(plan, "outputs/theme/#{name}", name) }
        root_files("*.scss").each { |name| add_pair(plan, "outputs/theme/#{name}", name) }
        root_files("*.xsl").each { |name| add_pair(plan, "outputs/pdf/#{name}", name) }
        %w[html htm liquid].each do |ext|
          root_files("*.#{ext}").each do |name|
            add_pair(plan, "outputs/theme/templates/#{name}", name)
          end
        end
        %w[docx dotx docm].each do |ext|
          root_files("*.#{ext}").each do |name|
            add_pair(plan, "outputs/docx/#{name}", name)
          end
        end
        (root_files("*.yml") + root_files("*.yaml")).uniq.each do |name|
          add_pair(plan, "outputs/docx/#{name}", name) if docx_data_file?(name)
        end
        Dir.glob(File.join(source_dir, "*")).sort.each do |path|
          next unless File.file?(path)

          name = File.basename(path)
          next unless MEDIA_EXTENSIONS.include?(File.extname(name).downcase)

          add_pair(plan, "outputs/theme/assets/#{name}", name)
        end
        other_data_directories.each do |dir|
          source_directory_files(dir).each do |rel|
            full = "#{dir}/#{rel}"
            dest = other_data_destination(full)
            add_pair(plan, dest, full) if dest
          end
        end
        plan
      end

      # A data directory that is purely a DOCX engine payload (templates and
      # style mappings, no theme profile or label style): the whole payload
      # keeps its relative paths under outputs/docx.
      def docx_payload_source?
        return @docx_payload_source unless @docx_payload_source.nil?

        names = root_files("*")
        has_docx = GraphCanonical.directory_files(source_dir)
                                  .any? { |rel| docx_file?(rel) }
        @docx_payload_source = has_docx &&
          root_files("*.lml").empty? &&
          !names.include?("theme.yaml") && !names.include?("theme.yml")
      end

      def docx_payload_plan
        plan = {}
        GraphCanonical.directory_files(source_dir).each do |rel|
          next if rel == FlavorPackage::MANIFEST_FILE
          next if %w[config.yaml config.yml].include?(rel)

          add_pair(plan, "outputs/docx/#{rel}", rel)
        end
        plan
      end

      def other_data_directories
        Dir.glob(File.join(source_dir, "*")).sort.filter_map do |path|
          next unless File.directory?(path)

          name = File.basename(path)
          name unless KNOWN_DATA_DIRS.include?(name) || name.start_with?(".")
        end
      end

      # data directories outside the canonical set (for example a flavor's
      # DOCX template directory) are routed by file type
      def other_data_destination(relative)
        extension = File.extname(relative).downcase
        return "outputs/docx/#{relative}" if DOCX_EXTENSIONS.include?(extension)
        if MEDIA_EXTENSIONS.include?(extension)
          return "outputs/theme/assets/#{relative}"
        end
        return "outputs/theme/templates/#{relative}" if %w[.html .htm .liquid].include?(extension)
        return "outputs/pdf/#{relative}" if extension == ".xsl"
        return "outputs/theme/#{relative}" if %w[.css .scss].include?(extension)
        return "outputs/docx/#{relative}" if docx_data_file?(relative)

        nil
      end

      def docx_file?(relative)
        DOCX_EXTENSIONS.include?(File.extname(relative).downcase)
      end

      def docx_data_file?(name)
        base = File.basename(name, File.extname(name))
        DOCX_DATA_FILES.include?(base)
      end

      def model_plan
        plan = directory_plan("model")
        %w[config.yaml config.yml].each do |name|
          add_pair(plan, "model/config.yaml", name)
        end
        plan
      end

      def directory_plan(name)
        plan = {}
        source_directory_files(name).each do |rel|
          add_pair(plan, "#{name}/#{rel}", "#{name}/#{rel}")
        end
        plan
      end
    end
  end
end
