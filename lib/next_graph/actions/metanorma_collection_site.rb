# frozen_string_literal: true

require "fileutils"
require "json"
require "tmpdir"

module NextGraph
  # metanorma.collection-site — the collection's site rendered through the
  # Metanorma document-collection pipeline: the collection graph, the
  # rendering configuration (views, layouts, outputs, profiles) and the
  # compiled HTML of the leaf documents as the site payloads. The `output`
  # arg names the site output the configuration declares (site-spa: the
  # single-page application bundle; site-static: one page per route).
  class MetanormaCollectionSite < GraphProcessAction
    include CollectionAction

    method_name "collection-site"

    # a sliced (reinflate-shard) build writes one shard of the site, not the
    # whole site: the cache key carries the [index, total] slice
    def self.cache_variant(workspace)
      workspace&.reinflate_slice
    end

    # The leaf output content digests folded into the site cache key
    # (#131): the compiled HTML sets and schema sets the site renders
    # from. Replacing a leaf's outputs (or its cache entry) invalidates a
    # previously rendered site even when the upstream key is unchanged.
    def self.cache_input_digest(workspace, process)
      CollectionAction.leaf_output_digest(workspace, process)
    end

    def call
      require_metanorma!

      configuration = configuration(inputs.fetch("configuration").path)
      load_profile_flavors!(configuration)
      apply_alias_redirects!(inputs["graph"], configuration)
      name = process.args.fetch("output")
      slice = workspace.reinflate_slice
      kind = configuration.outputs.find { |item| item.name.to_s == name.to_s }&.kind.to_s
      if !slice.nil? && kind != "site-static"
        raise GraphActionError,
              "metanorma.collection-site: a staged reinflate shard renders " \
              "site-static outputs only (output #{name.inspect} is #{kind})"
      end
      root = File.expand_path(output_destination(configuration, name), step_dir)
      site_build = slice.nil? ? site_build_for(root) : nil
      unless workspace.compile_enabled?
        unless File.directory?(root)
          raise GraphActionError,
                "metanorma.collection-site: --no-compile has no existing " \
                "site under #{root}"
        end
        return GraphModel.new(id: result_id, kind: result_kind,
                              path: root, root: root,
                              emission: site_build&.state_emission,
                              provenance: provenance)
      end
      if site_build&.current?
        puts "collection-site #{name}: site is up to date; render skipped"
        return GraphModel.new(id: result_id, kind: result_kind,
                              path: root, root: root,
                              emission: site_build.state_emission,
                              provenance: provenance)
      end
      emission = render_isolated(configuration: configuration, name: name,
                                 kind: kind, root: root, slice: slice)
      site_build&.record(
        emission: emission ? GraphCanonical.value(emission) : nil,
      )

      GraphModel.new(id: result_id, kind: result_kind,
                     path: root, root: root, emission: emission,
                     provenance: provenance)
    end

    private

    # Render the output and return its emission record. The render holds
    # the collection's leaf payload models and the built site model in
    # memory (several GB for a full collection); where the platform can
    # fork, it runs in a child process that exits with its heap, so the
    # build process stays small for the outputs that follow and the
    # process tree holds one output's peak at a time.
    def render_isolated(configuration:, name:, kind:, root:, slice:)
      unless ProcessIsolation.forkable?
        return render_site(configuration: configuration, name: name,
                           kind: kind, root: root, slice: slice)
      end

      begin
        render_in_child(configuration: configuration, name: name, kind: kind,
                        root: root, slice: slice)
      rescue ProcessIsolation::Unavailable
        render_site(configuration: configuration, name: name, kind: kind,
                    root: root, slice: slice)
      end
    end

    def render_in_child(configuration:, name:, kind:, root:, slice:)
      FileUtils.mkdir_p(workspace.work)
      dir = Dir.mktmpdir("mxg-site-", workspace.work)
      result_path = File.join(dir, "result.json")
      out_path = File.join(dir, "stdout.log")
      err_path = File.join(dir, "stderr.log")
      status = ProcessIsolation.run do
        run_site_child(result_path, out_path, err_path,
                       configuration: configuration, name: name, kind: kind,
                       root: root, slice: slice)
      end
      replay_child_output(out_path, err_path)
      return read_child_emission(result_path) if status.success?

      raise_child_error(result_path)
    ensure
      FileUtils.remove_entry(dir) if dir && File.directory?(dir)
    end

    def run_site_child(result_path, out_path, err_path, configuration:, name:,
                       kind:, root:, slice:)
      redirect_child_output(out_path, err_path)
      emission = render_site(configuration: configuration, name: name,
                             kind: kind, root: root, slice: slice)
      File.write(result_path, JSON.generate(
        "emission" => emission ? GraphCanonical.value(emission) : nil,
      ))
      exit!(0)
    rescue Exception => e # rubocop:disable Lint/RescueException
      File.write(result_path, JSON.generate(
        "error_class" => e.class.name, "error_message" => e.message,
      ))
      warn "#{e.class}: #{e.message}"
      exit!(1)
    end

    # The child's Ruby-level and descriptor-level output is captured to
    # files and replayed by the parent after it exits, so the build's own
    # streams (and a spec's stdout matcher) see the render's warnings.
    def redirect_child_output(out_path, err_path)
      STDOUT.reopen(out_path, "w")
      STDERR.reopen(err_path, "w")
      STDOUT.sync = true
      STDERR.sync = true
      $stdout = STDOUT
      $stderr = STDERR
    rescue StandardError
      nil
    end

    def replay_child_output(out_path, err_path)
      replay_stream(out_path, $stdout)
      replay_stream(err_path, $stderr)
    end

    def replay_stream(path, stream)
      return unless File.file?(path) && File.size(path).positive?

      stream.write(File.read(path))
      stream.flush
    rescue StandardError
      nil
    end

    def read_child_emission(result_path)
      return nil unless File.file?(result_path)

      data = JSON.parse(File.read(result_path))
      value = data["emission"]
      value.nil? ? nil : GraphRecord.from(value)
    end

    def raise_child_error(result_path)
      data = begin
        File.file?(result_path) ? JSON.parse(File.read(result_path)) : {}
      rescue StandardError
        {}
      end
      message = data["error_message"].to_s
      unless message.empty?
        klass = error_class(data["error_class"].to_s)
        raise klass, message if klass

        raise GraphActionError, message
      end
      raise GraphActionError, "metanorma.collection-site: site render failed"
    end

    def error_class(name)
      return nil if name.empty?

      klass = Object.const_get(name)
      klass if klass.is_a?(Class) && klass <= StandardError
    rescue NameError
      nil
    end

    # the output's render through the collection pipeline: payloads, the
    # built site model, emission and output writing; returns the emission
    # record of the rendered site model
    def render_site(configuration:, name:, kind:, root:, slice:)
      keys = slice_payload_keys(slice)
      payloads, roots = leaf_payloads(payload: process.args["payload"], keys: keys)
      if slice.nil? && payloads.empty?
        raise GraphActionError, "metanorma.collection-site: no leaf document among the html sets"
      end
      restore_staged_figures!

      nav = process.args["nav"]
      attachments = SchemaAttachments.from_inputs(inputs).site_files
      builder_options = { payloads: payloads, payload_roots: roots }
      builder_options.merge!(
        CollectionLocaleVariants.new(
          configuration_path: inputs.fetch("configuration").path,
          graph: inputs.fetch("graph").content,
          kind: kind,
        ).builder_options,
      )
      serializer_options = {}
      serializer_options[:asset_files] = attachments unless attachments.empty?
      slice_option = nil
      unless slice.nil?
        slice_option = {
          index: slice["index"], total: slice["total"], payload_keys: keys,
        }
        builder_options[:slice_payloads] = keys
        serializer_options[:slice] = slice_option
      end
      result = pipeline(inputs.fetch("graph"), configuration,
                        builder_options: builder_options,
                        serializer_options: serializer_options)
                       .build(output: name, destination_root: step_dir,
                              write: nav.nil?)
      report_unresolved_links(result)
      model = result.model(name)
      warn_unresolved_links!(result, model)
      report_omitted_fragments(result, model)
      failures = failing_diagnostics(result)
      unless failures.empty?
        raise GraphActionError, "metanorma.collection-site #{name.inspect} failed: " \
                                "#{failures.map(&:message).join('; ')}"
      end

      missing = fragment_entries_without_content(model, keys: keys)
      unless missing.empty?
        raise GraphActionError, "metanorma.collection-site #{name.inspect}: " \
                                "#{missing.size} clause/section page(s) have no content " \
                                "(node not located in a payload model tree): " \
                                "#{missing.map(&:id).join(', ')}"
      end
      emission = model ? emission_record(model, configuration, name) : nil
      if nav
        model or
          raise GraphActionError, "metanorma.collection-site: no site model for #{name.inspect}"
        model.navigation = MetanormaProcessor::SiteNavigation.new(
          model: model, graph: inputs.fetch("graph").content, nav: nav,
        ).build
      end
      # the pipeline emits and writes a valid model itself; a model whose
      # only errors were downgraded unresolved-link warnings (or a model
      # carrying the nav overlay) is written here through the output's
      # artifact kind — the static site streams file by file to +root+
      if nav || result.emit_result(name).nil?
        model or
          raise GraphActionError, "metanorma.collection-site: no site model for #{name.inspect}"
        emitted = site_serializer_write(model, configuration, name, roots, root,
                                        slice: slice_option,
                                        extra_assets: attachments)
        unless emitted.valid?
          raise GraphActionError, "metanorma.collection-site #{name.inspect} failed: " \
                                  "#{emitted.errors.map(&:message).join('; ')}"
        end
      end

      unless File.directory?(root)
        summary = result.output(name)
        diagnostics = Array(summary&.diagnostics).map do |diagnostic|
          "#{diagnostic.code}: #{diagnostic.message}"
        end
        detail = diagnostics.empty? ? "" : " (#{diagnostics.join('; ')})"
        raise GraphActionError, "metanorma.collection-site: nothing written under #{root} " \
                                "(status #{summary&.status.inspect}, #{summary&.entry_count.inspect} entries, " \
                                "#{summary&.route_count.inspect} routes, #{summary&.file_count.inspect} files)#{detail}"
      end
      emission
    end

    # The site freshness gate: the source tree under the sample root (the
    # work tree excluded) plus the render toolchain, recorded beside the
    # site in <site>/.suma-site-build.json. The leaf targets' output files
    # are inputs too: the site renders from the compiled leaves, so a
    # replaced leaf output invalidates the recorded site even though the
    # source tree did not change (#131).
    def site_build_for(root)
      SiteBuild.new(
        root: workspace.sample,
        output_directory: root,
        exclude: [workspace.work],
        inputs: CollectionAction.leaf_output_files(workspace, process),
      )
    end

    # The payload keys this reinflate shard owns: the leaf payloads of the
    # slice's members (a member id is a path segment of its leaf payload
    # refs — member iso-10303-41 owns iso-10303-41/document and the
    # parts/iso-10303-41/schema-docs-adoc/<schema> schema documents). The
    # members come from StagedBuild's balanced-bin slice selection.
    def slice_payload_keys(slice)
      return nil if slice.nil?

      members = Array(slice["members"]).map(&:to_s)
      leaf_children.filter_map do |child|
        ref = child.attributes["source_id"].to_s
        next if ref.empty?

        ref if members.any? { |member| member_matches?(member, ref) }
      end
    end

    def member_matches?(member, ref)
      !member.empty? &&
        (ref == member || ref.start_with?("#{member}/") ||
          ref.split("/").include?(member))
    end
  end
end
