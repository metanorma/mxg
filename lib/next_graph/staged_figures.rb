# frozen_string_literal: true

require "digest"
require "fileutils"
require "json"

module NextGraph
  # The orchestration of the LutaML plugin's staged EXPRESS-G figure copies
  # across build processes (metanorma/mxg#131).
  #
  # The plugin stages a schema's remark figures into the document's
  # imagesdir directory while the document is preprocessed, and removes
  # them when that process ends. The preprocessed document is a cached
  # target: when a later process compiles it from the cache, the staging
  # process is gone and the figures it staged are gone with it, so the
  # compile silently embeds empty image blocks (validation off) while the
  # figure counts still match.
  #
  # This module runs the plugin's deferred-cleanup manifest for a build.
  # Every process action runs with METANORMA_LUTAML_STAGED_FIGURES_MANIFEST
  # pointing at the build's manifest, so the plugin appends the copies it
  # stages instead of removing them at process exit. After each action the
  # copies recorded since it started are snapshotted beside the target's
  # outputs and recorded on the produced model (`staged_figures`:
  # destination + snapshot). A compile reading a cached upstream document
  # restores any recorded copy missing from its destination through the
  # plugin's StagedCopies recorder — deterministically, from the snapshot —
  # and rejects a record whose snapshot is gone. The build consumes the
  # manifest through the plugin's remove_staged_copies(manifest:) when it
  # ends, however it ends: the recorded copies, the folders they created
  # and the manifest are removed, and a second cleanup call is a safe
  # no-op.
  module StagedFigures
    # The plugin's deferred-cleanup manifest variable.
    ENV_VAR = "METANORMA_LUTAML_STAGED_FIGURES_MANIFEST"
    # The model attribute carrying the recorded copies.
    ATTRIBUTE = "staged_figures"
    # The snapshot directory beside a target's outputs.
    SNAPSHOT_DIR = ".staged-figures"
    # The default manifest file name under the workspace's build dir.
    MANIFEST_NAME = "staged-figures.manifest"
    # The staged-figure cache contract version folded into the preprocess
    # targets' cache keys: an entry produced before the staged-figure
    # records existed carries no snapshots, so it is re-preprocessed
    # rather than reused by a cached-upstream compile.
    CACHE_VARIANT = "staged-figures-1"

    module_function

    # The manifest in force: the caller-provided METANORMA_LUTAML_STAGED_
    # FIGURES_MANIFEST value when set, else the workspace's default
    # manifest under build/.
    def manifest_path(workspace)
      from_env = ENV.fetch(ENV_VAR, nil).to_s
      return from_env unless from_env.empty?

      leg_manifest_path(workspace)
    end

    # The manifest file of one build leg (a full build, a render shard or
    # isolate, a reinflate shard): distinct legs over one shared store
    # never consume each other's manifest.
    def leg_manifest_path(workspace, suffix = nil)
      name = suffix.to_s.empty? ? MANIFEST_NAME : "staged-figures-#{suffix}.manifest"
      File.join(workspace.work, name)
    end

    # Run a whole build with the plugin's deferred-cleanup manifest set:
    # the staged copies stay in place for the build's later processes and
    # are consumed (removed, with the directories staging created and the
    # manifest) when the build ends, however it ends.
    def with_build(workspace, manifest: nil)
      path = manifest || manifest_path(workspace)
      with_manifest_path(path) do
        begin
          yield path
        ensure
          cleanup(path)
        end
      end
    end

    # Run an action with the plugin manifest set, restoring the caller's
    # environment afterwards.
    def with_manifest(workspace)
      with_manifest_path(manifest_path(workspace)) { yield }
    end

    def with_manifest_path(path)
      FileUtils.mkdir_p(File.dirname(path)) unless path.nil? || path.empty?
      previous = ENV[ENV_VAR]
      ENV[ENV_VAR] = path
      yield path
    ensure
      if previous.nil?
        ENV.delete(ENV_VAR)
      else
        ENV[ENV_VAR] = previous
      end
    end

    # Run one process action with the manifest set and snapshot the copies
    # it staged: the copies recorded in the manifest since the action
    # started are copied into the target's `.staged-figures/` directory
    # and recorded on the produced model (recursively onto its child
    # documents when they reference the figure). The model is returned
    # unchanged when the action staged nothing.
    def track(workspace, target_id)
      path = manifest_path(workspace)
      offset = manifest_offset(path)
      model = with_manifest_path(path) { yield path }
      destinations = entry_destinations(path, offset)
      return model if destinations.empty? || !model.is_a?(GraphModel)

      existing = records(model.attributes)
      known = existing.each_with_object({}) do |record, map|
        map[record["destination"].to_s] = true
      end
      fresh = capture_entries(workspace, target_id,
                              destinations.reject { |dest| known[dest] })
      return model if fresh.empty?

      attach(model, existing + fresh)
    end

    # The staged-figure records of a model's attributes (or of an explicit
    # record list): a list of GraphRecord {destination, snapshot}.
    def records(value)
      return [] if value.nil?
      return normalize_records(value) if value.is_a?(Array)

      attributes = value
      return [] unless attributes.is_a?(GraphRecord) || attributes.is_a?(Hash)

      normalize_records(attributes[ATTRIBUTE])
    end

    # Restore the copies recorded on an input model's attributes before a
    # compile reads the cached preprocessed document: a missing
    # destination is staged again from its snapshot through the plugin's
    # StagedCopies recorder (so the build manifest records it for
    # cleanup). A destination already present is left untouched. A record
    # whose snapshot is gone is a stale cached upstream and is rejected.
    def restore(attributes)
      restore_records(records(attributes))
    end

    def restore_records(list)
      entries = normalize_records(list)
      entries.each do |record|
        destination = record["destination"].to_s
        next if destination.empty? || File.file?(destination)

        snapshot = record["snapshot"].to_s
        if snapshot.empty? || !File.file?(snapshot)
          raise GraphActionError,
                "staged figure #{destination} is missing and no recorded " \
                "snapshot is available (#{snapshot.empty? ? 'none recorded' : snapshot}); " \
                "the cached preprocessed document is stale — clear the cache " \
                "entry or rebuild without the cache"
        end

        stage(snapshot, destination)
      end
      entries.size
    end

    # The content digests of the recorded figures, sorted by destination:
    # folded into the compile render reuse key so a figure whose content
    # changed (or a restore) is never served from an older render.
    def content_digests(attributes)
      records(attributes).map do |record|
        destination = record["destination"].to_s
        snapshot = record["snapshot"].to_s
        path = [snapshot, destination].find do |candidate|
          !candidate.empty? && File.file?(candidate)
        end
        digest = path ? Digest::SHA256.file(path).hexdigest : "missing"
        [destination, digest]
      end.sort_by(&:first)
    end

    # Whether every recorded snapshot still exists: a cache entry whose
    # snapshot is gone cannot restore the copies a cached-upstream compile
    # reads, so the producing step must re-run.
    def snapshots_exist?(attributes)
      records(attributes).all? do |record|
        snapshot = record["snapshot"].to_s
        !snapshot.empty? && File.file?(snapshot)
      end
    end

    # Consume a manifest through the plugin: removes the recorded copies,
    # the directories staging created when empty, and the manifest. A
    # missing manifest (already consumed, or never written) is a no-op.
    def cleanup(manifest)
      return false if manifest.nil? || manifest.to_s.empty?
      return false unless File.file?(manifest)

      plugin = plugin_module
      return false if plugin.nil?

      plugin.remove_staged_copies(manifest: manifest)
      true
    end

    # Copy +source+ to +destination+ through the plugin's StagedCopies
    # recorder, so the copy is recorded in the manifest in force (or in
    # the process's own entries when no manifest is set).
    def stage(source, destination)
      plugin = plugin_module
      if plugin.nil?
        raise GraphActionError,
              "staged figures: metanorma-plugin-lutaml is unavailable to " \
              "restore #{destination}"
      end

      plugin.stage(source, destination)
    end

    # The plugin's ExpressRemarkFigures module, loading only the two files
    # the StagedCopies recorder needs (a cached-upstream compile process
    # never loaded the preprocessor pipeline).
    def plugin_module
      unless defined?(::Metanorma::Plugin::Lutaml::ExpressRemarkFigures) &&
             defined?(::Metanorma::Plugin::Lutaml::RactorStore)
        begin
          require "metanorma/plugin/lutaml/ractor_store"
          require "metanorma/plugin/lutaml/express_remark_figures"
        rescue LoadError
          return nil
        end
      end
      ::Metanorma::Plugin::Lutaml::ExpressRemarkFigures
    end

    # --- internals -------------------------------------------------------

    def normalize_records(value)
      Array(value).filter_map do |entry|
        record = case entry
                 when GraphRecord then entry
                 when Hash then GraphRecord.from(entry)
                 end
        next nil if record.nil?

        destination = record["destination"].to_s
        next nil if destination.empty?

        GraphRecord.new([
                          ["destination", destination],
                          ["snapshot", record["snapshot"].to_s],
                        ])
      end
    end

    def manifest_offset(path)
      File.file?(path) ? File.size(path) : 0
    rescue SystemCallError
      0
    end

    # The destinations recorded in +path+ after byte +offset+: one JSON
    # object a line, appended under a lock by the plugin. Malformed or
    # partial lines are ignored.
    def entry_destinations(path, offset)
      return [] unless File.file?(path)

      data = File.open(path, "rb") do |file|
        file.seek(offset)
        file.read
      end
      data.each_line.filter_map do |line|
        line = line.strip
        next if line.empty?

        entry = JSON.parse(line)
        next unless entry.is_a?(Hash)

        destination = entry["file"].to_s
        destination.empty? ? nil : destination
      rescue JSON::ParserError
        nil
      end.uniq
    rescue SystemCallError
      []
    end

    # Snapshot the staged destination files beside the target's outputs:
    # one copy per destination under `.staged-figures/`.
    def capture_entries(workspace, target_id, destinations)
      return [] if destinations.empty?

      dir = snapshot_dir(workspace, target_id)
      entries = destinations.filter_map do |destination|
        next unless File.file?(destination)

        snapshot = File.join(dir, snapshot_name(destination))
        FileUtils.mkdir_p(dir)
        FileUtils.cp(destination, snapshot)
        GraphRecord.new([
                          ["destination", destination],
                          ["snapshot", snapshot],
                        ])
      end
      entries.uniq { |record| record["destination"].to_s }
    end

    def snapshot_dir(workspace, target_id)
      File.join(workspace.target_dir(target_id.to_s), SNAPSHOT_DIR)
    end

    def snapshot_name(destination)
      digest = Digest::SHA256.hexdigest(destination)[0, 16]
      "#{digest}-#{File.basename(destination)}"
    end

    # Attach the records to a model (and to its child documents that
    # reference the figures, so a document-set's records travel with the
    # child a downstream step compiles).
    def attach(model, entries)
      return model unless model.is_a?(GraphModel)

      existing = records(model.attributes)
      combined = merge_records(existing, normalize_records(entries))
      return model if identical_records?(existing, combined)

      attached = rebuild(model, combined)
      attach_children(attached, combined)
    end

    def merge_records(existing, entries)
      result = []
      (existing + entries).each do |record|
        destination = record["destination"].to_s
        next if destination.empty?
        next if result.any? { |item| item["destination"].to_s == destination }

        result << record
      end
      result
    end

    def identical_records?(left, right)
      pairs = lambda do |list|
        list.map { |record| [record["destination"].to_s, record["snapshot"].to_s] }
      end
      pairs.call(left) == pairs.call(right)
    end

    def rebuild(model, records_list)
      base = if model.attributes.is_a?(GraphRecord)
               model.attributes
             else
               GraphRecord.from(model.attributes || {})
             end
      GraphModel.new(
        id: model.id, kind: model.kind, content: model.content,
        path: model.path, root: model.root, source_path: model.source_path,
        emission: model.emission,
        attributes: base.merge(GraphRecord.new([[ATTRIBUTE, records_list]])),
        aliases: model.aliases, children: model.children,
        attach_to: model.attach_to, needs: model.needs,
        provides: model.provides, provenance: model.provenance,
        origin: model.origin,
      )
    end

    def attach_children(model, records_list)
      children = model.children
      return model if children.empty?

      updated = children.map do |child|
        next child unless child.is_a?(GraphModel)

        matching = records_list.select { |record| references_figure?(child, record) }
        matching.empty? ? child : attach(child, matching)
      end
      return model if updated.each_with_index.all? do |child, index|
        child.equal?(children[index])
      end

      content = model.content.equal?(model.children) ? updated : model.content
      GraphModel.new(
        id: model.id, kind: model.kind, content: content,
        path: model.path, root: model.root, source_path: model.source_path,
        emission: model.emission, attributes: model.attributes,
        aliases: model.aliases, children: updated,
        attach_to: model.attach_to, needs: model.needs,
        provides: model.provides, provenance: model.provenance,
        origin: model.origin,
      )
    end

    # Whether a child document references the staged figure: the figure's
    # basename appears in its content text. A child with non-text content
    # receives every record.
    def references_figure?(model, record)
      content = model.content
      return true unless content.is_a?(String)

      name = File.basename(record["destination"].to_s)
      !name.empty? && content.include?(name)
    end
  end
end
