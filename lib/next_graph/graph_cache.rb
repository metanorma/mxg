# frozen_string_literal: true

require "digest"
require "json"
require "fileutils"
require "lutaml/model"

module NextGraph
  # The content-addressed target cache: one entry per produced target keyed
  # by the digest of its processor method, args, engine/catalogue version
  # and input keys (which, recursively, makes the key a content hash of the
  # source inputs, including AsciiDoc include trees and profile checksums).
  # A cache hit rehydrates the built GraphModel from the entry (provided
  # the files it references still exist); a miss runs the action and writes
  # the entry.
  #
  # Models whose content is a live model object are cached by serializing
  # the LUTAML model (its own to_yaml/from_yaml mapping) when the serialization
  # is a faithful fixed point; a model that cannot be represented faithfully
  # is not cacheable unless its action declares `cache_content_omission`
  # (metanorma.compile-documents: its children reload from their
  # presentation XML downstream).
  #
  # Cache entries are written atomically (temp file in the cache directory,
  # then rename). A corrupt, truncated, mismatched or file-less entry is
  # ignored — never deleted — and counted in `invalid_reads`; the next
  # build rewrites the entry from a fresh action run. Stale entries for old
  # keys stay on disk and are ignored.
  class GraphCache
    SCHEMA_VERSION = "2"
    # The compact cache index (#36): one file mapping every entry's cache
    # key to its target, kind, entry file and digest. It is flushed once per
    # run (flush_index) after all writes, and loaded once instead of
    # scanning/decoding every entry JSON; read_meta answers cache-hit
    # metadata lookups without parsing the entry payload.
    INDEX_FILE = "index.cache"
    INDEX_SCHEMA_VERSION = "1"

    class InvalidEntry < StandardError; end
    private_constant :InvalidEntry

    attr_reader :dir, :enabled, :invalid_reads

    def initialize(dir, enabled: true)
      @dir = dir
      @enabled = enabled
      @invalid_reads = 0
      @index_entries = nil
      @pending_entries = {}
      @index_dirty = false
    end

    def enabled?
      @enabled == true
    end

    def entry_path(key)
      File.join(@dir, "#{key}.json")
    end

    def index_path
      File.join(@dir, INDEX_FILE)
    end

    # the compact index entries (key => {target, kind, file, digest})
    def index_entries
      @index_entries ||= load_index_entries
    end

    # the index metadata of one cache entry without decoding the entry
    # JSON: nil when disabled, unindexed or its entry file is gone
    def read_meta(key)
      return nil unless enabled?

      meta = index_entries[key.to_s]
      return nil unless meta.is_a?(Hash)
      return nil unless meta["file"] == "#{key}.json"
      return nil unless File.file?(entry_path(key))

      meta
    end

    # whether the compact index has a usable entry for key (optionally of
    # the given model kind) without reading the entry JSON
    def cached?(key, kind: nil)
      meta = read_meta(key)
      return false if meta.nil?

      kind.nil? || meta["kind"].to_s == kind.to_s
    end

    # Re-read the compact index from disk: a forked child that stored
    # entries through its inherited copy of the cache flushed the index,
    # so the parent adopts the entries the child added before it flushes
    # its own writes.
    def reload_index
      fresh = load_index_entries
      @index_entries = fresh.merge(@pending_entries)
      true
    end

    # Write the compact index once (after the build's cache writes); no-op
    # when nothing was written since the index was loaded. Concurrent
    # processes share one cache directory (#134), so the flush re-reads the
    # on-disk index under a lock and merges only this process's pending
    # writes into it: entries flushed by other processes and newer digests
    # for keys rewritten elsewhere are preserved.
    def flush_index
      return false unless enabled? && @index_dirty

      FileUtils.mkdir_p(@dir)
      with_index_lock do
        current = load_index_entries
        pending = @pending_entries.each_with_object({}) do |(key, meta), map|
          map[key] = current_entry_meta(key, meta)
        end
        merged = current.merge(pending)
        payload = {
          "schema_version" => INDEX_SCHEMA_VERSION,
          "entries" => GraphCanonical.sorted(merged),
        }
        write_atomic(index_path, JSON.pretty_generate(payload))
        @index_entries = merged
        @pending_entries = {}
        @index_dirty = false
      end
      true
    rescue SystemCallError
      false
    end

    # read one cache entry; nil when absent, disabled, malformed, stale
    # (different schema/key) or when the model's files are gone
    def read(key)
      return nil unless enabled?

      path = entry_path(key)
      return nil unless File.file?(path)

      content = read_content(path)
      return nil if content.nil?

      digest = Digest::SHA256.hexdigest(content)
      meta = index_entries[key.to_s]
      stale_digest = meta.is_a?(Hash) && meta["digest"].to_s != "" &&
                     digest != meta["digest"].to_s

      data = parse_content(content)
      unless valid_entry?(data, key)
        @invalid_reads += 1
        return nil
      end

      model = decode_entry(data)
      unless model && files_exist?(model)
        @invalid_reads += 1
        return nil
      end

      # A valid entry rewritten under the same key after this process
      # loaded the index is not corrupt; adopt its digest and repair the
      # metadata when this cache flushes.
      repair_index_entry(key, digest, data) if stale_digest
      model
    end

    # write one cache entry; returns true when stored, false when the model
    # cannot be represented
    def write(key, model, allow_content_omission: false)
      return false unless enabled?

      descriptor = encode_model(model, allow_content_omission: allow_content_omission,
                                       memo: {}.compare_by_identity)
      return false if descriptor.nil?

      FileUtils.mkdir_p(@dir)
      payload = {
        "schema_version" => SCHEMA_VERSION,
        "key" => key,
        "target" => model.id,
        "kind" => model.kind,
        "model" => descriptor,
      }
      content = JSON.pretty_generate(payload)
      write_atomic(entry_path(key), content)
      meta = {
        "target" => model.id,
        "kind" => model.kind,
        "file" => "#{key}.json",
        "digest" => Digest::SHA256.hexdigest(content),
      }
      index_entries[key.to_s] = meta
      @pending_entries[key.to_s] = meta
      @index_dirty = true
      true
    rescue SystemCallError
      false
    end

    # remove only entries this cache wrote (valid schema_version/model
    # payload in the cache's own directory); foreign files stay untouched
    def clear
      return unless File.directory?(@dir)

      Dir.children(@dir).each do |name|
        next unless name.end_with?(".json")

        path = File.join(@dir, name)
        next unless File.file?(path)

        data = parse_entry(path)
        File.delete(path) if own_entry?(data)
      end
      File.delete(index_path) if File.file?(index_path)
      lock_path = index_lock_path
      File.delete(lock_path) if File.file?(lock_path)
      @index_entries = {}
      @pending_entries = {}
      @index_dirty = false
    end

    private

    def index_lock_path
      "#{index_path}.lock"
    end

    def with_index_lock
      File.open(index_lock_path, File::RDWR | File::CREAT, 0o644) do |lock|
        lock.flock(File::LOCK_EX)
        begin
          yield
        ensure
          lock.flock(File::LOCK_UN)
        end
      end
    end

    # The metadata this cache should flush for a pending key: if another
    # process has rewritten the same entry file since our write, adopt the
    # actual file's metadata/digest so the index never points a valid entry
    # at a stale digest.
    def current_entry_meta(key, fallback)
      path = entry_path(key)
      content = File.read(path)
      digest = Digest::SHA256.hexdigest(content)
      return fallback if digest == fallback["digest"].to_s

      data = parse_content(content)
      return fallback unless valid_entry?(data, key)

      {
        "target" => data["target"],
        "kind" => data["kind"],
        "file" => "#{key}.json",
        "digest" => digest,
      }
    rescue SystemCallError
      fallback
    end

    def repair_index_entry(key, digest, data)
      meta = {
        "target" => data["target"],
        "kind" => data["kind"],
        "file" => "#{key}.json",
        "digest" => digest,
      }
      index_entries[key.to_s] = meta
      @pending_entries[key.to_s] = meta
      @index_dirty = true
    end

    def load_index_entries
      return {} unless File.file?(index_path)

      data = JSON.parse(File.read(index_path))
      return {} unless data.is_a?(Hash) &&
                       data["schema_version"] == INDEX_SCHEMA_VERSION &&
                       data["entries"].is_a?(Hash)

      data["entries"].each_with_object({}) do |(key, meta), map|
        map[key.to_s] = meta if meta.is_a?(Hash)
      end
    rescue JSON::ParserError, SystemCallError
      {}
    end

    def read_content(path)
      File.read(path)
    rescue SystemCallError
      nil
    end

    def write_atomic(path, content)
      temp = "#{path}.tmp-#{Process.pid}-#{Thread.current.object_id}"
      File.write(temp, content)
      File.rename(temp, path)
    end

    def own_entry?(data)
      data.is_a?(Hash) &&
        data["schema_version"] == SCHEMA_VERSION &&
        data["key"].is_a?(String) &&
        data["model"].is_a?(Hash)
    end

    def parse_entry(path)
      parse_content(File.read(path))
    rescue SystemCallError
      nil
    end

    def parse_content(content)
      JSON.parse(content)
    rescue JSON::ParserError
      nil
    end

    def valid_entry?(data, key)
      data.is_a?(Hash) &&
        data["schema_version"] == SCHEMA_VERSION &&
        data["key"] == key &&
        data["model"].is_a?(Hash) &&
        data["target"] == data["model"]["id"] &&
        data["kind"] == data["model"]["kind"]
    end

    def decode_entry(data)
      model = decode_model(data["model"])
      return nil if model.nil?
      return nil if model.id.nil? || model.kind.nil?

      model
    rescue InvalidEntry, ArgumentError, TypeError
      nil
    end

    def files_exist?(model)
      path_ok = model.path.nil? || File.exist?(model.path)
      root_ok = model.root.nil? || File.exist?(model.root)
      listed_ok = written_paths_exist?(model)
      staged_ok = StagedFigures.snapshots_exist?(model.attributes)
      children_ok = model.children.all? do |child|
        child.is_a?(GraphObject) ? files_exist?(child) : true
      end
      path_ok && root_ok && listed_ok && staged_ok && children_ok
    end

    # a model that lists its written paths must still have them
    def written_paths_exist?(model)
      listed = model.attributes["written_paths"]
      return true if listed.nil?

      base = model.root || (model.path && File.directory?(model.path) ? model.path : nil)
      return true if base.nil?

      Array(listed).all? do |relative|
        candidate = File.expand_path(relative.to_s, base)
        candidate.start_with?("#{File.expand_path(base)}#{File::SEPARATOR}") &&
          File.exist?(candidate)
      end
    end

    # --- encoding --------------------------------------------------------

    def encode_model(model, allow_content_omission:, memo: nil)
      return nil unless model.is_a?(GraphModel)

      children = []
      model.children.each do |child|
        return nil unless child.is_a?(GraphModel)

        encoded = encode_model(child, allow_content_omission: allow_content_omission,
                                     memo: memo)
        return nil if encoded.nil?

        children << encoded
      end

      needs = encode_roles(model.needs)
      provides = encode_roles(model.provides)
      return nil if needs.nil? || provides.nil?

      content, content_ok = encode_content(
        model.content, model.children,
        allow_content_omission: allow_content_omission, memo: memo,
      )
      return nil if !content_ok && !allow_content_omission
      content = nil unless content_ok

      emission, emission_ok = encode_emission(model.emission)
      return nil unless emission_ok

      {
        "id" => model.id,
        "kind" => model.kind,
        "path" => model.path,
        "root" => model.root,
        "source_path" => model.source_path,
        "attributes" => GraphCanonical.value(model.attributes),
        "aliases" => model.aliases,
        "attach_to" => model.attach_to,
        "provenance" => encode_provenance(model.provenance),
        "needs" => needs,
        "provides" => provides,
        "children" => children,
        "content" => content,
        "emission" => emission,
      }
    end

    UNENCODABLE = Object.new
    private_constant :UNENCODABLE

    def encode_roles(roles)
      roles.map do |role|
        encoded = encode_role(role)
        return nil if encoded.nil?

        encoded
      end
    end

    def encode_role(role)
      reference = role.reference
      return nil unless encodable_reference?(reference)

      clause = encode_json_value(role.clause)
      return nil if clause.equal?(UNENCODABLE)

      {
        "class" => reference.class.name,
        "kind" => reference.kind.to_s,
        "id" => reference.id.to_s,
        "namespace" => reference.namespace,
        "clause" => clause,
      }
    end

    # only references whose exact class reconstructs are cached, so a warm
    # cache hit links needs x provides exactly like a clean build
    def encodable_reference?(reference)
      return false unless reference.is_a?(GraphReference)

      reference.instance_of?(GraphReference) ||
        reference.instance_of?(NextGraph::MetanormaProcessor::Anchor) ||
        reference.instance_of?(NextGraph::MetanormaProcessor::BibEntry)
    end

    def encode_content(content, children, allow_content_omission: false, memo: nil)
      if content.is_a?(Array) && !children.empty? &&
          content.all? { |item| children.any? { |child| child.equal?(item) } }
        return [{ "$children" => true }, true]
      end
      return [nil, true] if allow_content_omission

      unless content.nil? || children.empty?
        shared = children.index do |child|
          child.is_a?(GraphModel) && child.content.equal?(content)
        end
        return [{ "$child_content" => shared }, true] if shared
      end

      encoded = encode_value(content, memo)
      return [nil, false] if encoded.equal?(UNENCODABLE)

      [encoded, true]
    end

    def encode_value(content, memo = nil)
      case content
      when nil, true, false, String, Integer, Float
        content
      when Array
        encode_json_value(content)
      when GraphRecord
        encode_json_value(content)
      when Hash
        { "$hash" => encode_json_value(content) }
      when Lutaml::Model::Serializable
        return memo.fetch(content) { memo[content] = encode_lutaml(content) } if memo

        encode_lutaml(content)
      else
        UNENCODABLE
      end
    end

    def encode_json_value(value)
      case value
      when nil, true, false, String, Integer, Float then value
      when Symbol then value.to_s
      when GraphRecord
        pairs = value.map { |key, item| [key.to_s, encode_json_value(item)] }
        return UNENCODABLE if pairs.any? { |_, item| item.equal?(UNENCODABLE) }

        { "$record" => pairs }
      when Array
        values = value.map { |item| encode_json_value(item) }
        values.any? { |item| item.equal?(UNENCODABLE) } ? UNENCODABLE : values
      when Hash
        map = {}
        value.each do |key, item|
          encoded = encode_json_value(item)
          return UNENCODABLE if encoded.equal?(UNENCODABLE)

          map[key.to_s] = encoded
        end
        map
      else
        UNENCODABLE
      end
    end

    # Serialize a LUTAML model through its own YAML mapping. The earlier
    # fixed-point check (to_yaml -> from_yaml -> to_yaml -> from_yaml ->
    # to_yaml) cost five full model passes — ~34 s for the 6.8 MB Ceradoc
    # document model of ISO 10303-41 — and is unnecessary: a cache read
    # reconstructs the model with from_yaml and rejects an entry it cannot
    # reconstruct as InvalidEntry.
    def encode_lutaml(content)
      yaml = content.to_yaml
      return UNENCODABLE unless yaml.is_a?(String)

      {
        "$lutaml" => {
          "class" => content.class.name,
          "yaml" => yaml,
        },
      }
    rescue StandardError
      UNENCODABLE
    end

    def encode_provenance(provenance)
      return nil unless provenance

      {
        "processor" => provenance.processor,
        "method" => provenance.method,
        "step" => provenance.step,
        "source" => provenance.source,
        "output" => provenance.output,
      }.compact
    end

    def encode_emission(emission)
      return [nil, true] if emission.nil?

      encoded = encode_json_value(emission)
      encoded.equal?(UNENCODABLE) ? [nil, false] : [encoded, true]
    end

    # --- decoding --------------------------------------------------------

    def decode_model(descriptor)
      ensure_hash!(descriptor)
      id = descriptor["id"]
      kind = descriptor["kind"]
      raise InvalidEntry unless id.is_a?(String) && kind.is_a?(String)

      children = decode_children(descriptor["children"])
      content = decode_content(descriptor["content"], children)
      needs = decode_roles(descriptor["needs"], InformationNodeNeed)
      provides = decode_roles(descriptor["provides"], InformationNodeProvide)
      GraphModel.new(
        id: id,
        kind: kind,
        path: string_or_nil(descriptor["path"]),
        root: string_or_nil(descriptor["root"]),
        source_path: string_or_nil(descriptor["source_path"]),
        attributes: decode_attributes(descriptor["attributes"]),
        aliases: decode_string_list(descriptor["aliases"]),
        attach_to: string_or_nil(descriptor["attach_to"]),
        children: children,
        content: content,
        needs: needs,
        provides: provides,
        provenance: decode_provenance(descriptor["provenance"]),
        emission: decode_json_value(descriptor["emission"]),
      )
    end

    def decode_children(value)
      return [] if value.nil?
      raise InvalidEntry unless value.is_a?(Array)

      value.map do |child|
        decoded = decode_model(child)
        raise InvalidEntry if decoded.nil?

        decoded
      end
    end

    def decode_roles(value, role_class)
      return [] if value.nil?
      raise InvalidEntry unless value.is_a?(Array)

      value.map do |item|
        ensure_hash!(item)
        reference = decode_reference(item)
        clause = decode_json_value(item["clause"])
        role_class.new(reference: reference, clause: clause)
      end
    end

    def decode_reference(item)
      id = item["id"]
      raise InvalidEntry unless id.is_a?(String)

      namespace = string_or_nil(item["namespace"])
      case item["class"]
      when "NextGraph::GraphReference"
        GraphReference.new(kind: item["kind"].to_s, id: id, namespace: namespace)
      when "NextGraph::MetanormaProcessor::Anchor"
        NextGraph::MetanormaProcessor::Anchor.new(id: id, namespace: namespace)
      when "NextGraph::MetanormaProcessor::BibEntry"
        NextGraph::MetanormaProcessor::BibEntry.new(id: id)
      else
        raise InvalidEntry
      end
    end

    def decode_content(value, children)
      return nil if value.nil?

      if value.is_a?(Hash)
        return children if value["$children"] == true
        if value.key?("$child_content")
          index = value["$child_content"]
          return nil unless index.is_a?(Integer) && index >= 0 && index < children.size

          return children[index].content
        end
        if value.key?("$record")
          return GraphRecord.new(value["$record"].map { |key, item| [key, decode_json_value(item)] })
        end
        if value.key?("$hash")
          return decode_json_value(value["$hash"])
        end
        if value.key?("$lutaml")
          return decode_lutaml(value["$lutaml"])
        end
      end
      decode_json_value(value)
    end

    def decode_lutaml(data)
      ensure_hash!(data)
      name = data["class"]
      yaml = data["yaml"]
      raise InvalidEntry unless name.is_a?(String) && yaml.is_a?(String)

      klass = resolve_lutaml_class(name)
      raise InvalidEntry if klass.nil?

      klass.from_yaml(yaml)
    rescue InvalidEntry
      raise
    rescue StandardError
      raise InvalidEntry
    end

    def resolve_lutaml_class(name)
      klass = lutaml_constant(name)
      return klass if klass

      lutaml_require_candidates(name).each do |path|
        begin
          require path
        rescue LoadError, StandardError
          next
        end
        klass = lutaml_constant(name)
        return klass if klass
      end
      nil
    end

    def lutaml_constant(name)
      return nil unless name.match?(/\A[A-Z]\w*(::[A-Z]\w*)*\z/)

      klass = Object.const_get(name)
      klass.is_a?(Class) && klass < Lutaml::Model::Serializable ? klass : nil
    rescue NameError
      nil
    end

    # a fresh process reading a cached model has not loaded the gem that
    # owns the model class; try progressively longer require paths from the
    # class name (Metanorma::Document::… → metanorma, metanorma/document, …)
    def lutaml_require_candidates(name)
      segments = name.split("::")
      return [] if segments.first == "NextGraph"

      (1..segments.size).map do |count|
        segments.first(count).map { |segment| underscore(segment) }.join("/")
      end
    end

    def underscore(word)
      word.gsub(/([A-Z]+)([A-Z][a-z])/, '\1_\2')
          .gsub(/([a-z\d])([A-Z])/, '\1_\2')
          .downcase
    end

    def decode_json_value(value)
      case value
      when Array
        value.map { |item| decode_json_value(item) }
      when Hash
        if value.key?("$record")
          GraphRecord.new(value["$record"].map { |key, item| [key, decode_json_value(item)] })
        elsif value.key?("$lutaml")
          decode_lutaml(value["$lutaml"])
        else
          value.each_with_object({}) { |(key, item), map| map[key] = decode_json_value(item) }
        end
      else
        value
      end
    end

    def decode_attributes(value)
      return GraphRecord.new if value.nil?
      raise InvalidEntry unless value.is_a?(Hash)

      GraphRecord.from(value)
    end

    def decode_string_list(value)
      return [] if value.nil?
      raise InvalidEntry unless value.is_a?(Array)

      value.map(&:to_s)
    end

    def string_or_nil(value)
      return nil if value.nil?
      raise InvalidEntry unless value.is_a?(String)

      value
    end

    def ensure_hash!(value)
      raise InvalidEntry unless value.is_a?(Hash)
    end

    def decode_provenance(data)
      return nil if data.nil?
      ensure_hash!(data)

      GraphProvenance.new(
        processor: data["processor"], method: data["method"],
        step: data["step"], source: data["source"], output: data["output"],
      )
    end
  end
end
