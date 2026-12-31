# frozen_string_literal: true

require "digest"

module NextGraph
  # Removes nondeterminism from collection output (metanorma/mxg#108, Suma
  # OutputCanonicalizer parity).
  #
  # Metanorma assigns a random UUID to every collection manifest node that
  # lacks an identifier and stamps each rendered document with a random
  # 8-letter type marker. Both leak into the emitted manifest and the root
  # XML, so two identical builds produce different bytes.
  #
  # Manifest identifiers are replaced IN THE MODEL before serialization
  # (patching the dumped YAML afterwards would preserve Psych's random
  # quoting decision); identifiers written in the source YAML are
  # preserved. In root XML documents, generated UUIDs become
  # position-derived UUIDv5s and the random `<metanorma type="...">` marker
  # becomes the fixed canonical marker.
  class OutputCanonicalizer
    UUID_PATTERN =
      /[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/
    FULL_UUID_PATTERN = /\A#{UUID_PATTERN.source}\z/
    CANONICAL_TYPE = "MXGMXGMX"
    # RFC 4122 namespace UUID (the DNS namespace) for the position-derived
    # name-based UUIDv5s.
    NAMESPACE = "6ba7b810-9dad-11d1-80b4-00c04fd430c8"

    def initialize(output_directory:, sources: [])
      @output_directory = File.expand_path(output_directory.to_s)
      @sources = Array(sources).map { |path| File.expand_path(path.to_s) }
    end

    # Replace generated manifest identifiers with deterministic UUIDv5s.
    # Must run before the manifest is serialized and the site key computed.
    def canonicalize_manifest(manifest)
      canonicalize_node(manifest, "collection-manifest")
      self
    end

    # Canonicalize the rendered output's root XML documents.
    def canonicalize_documents
      Dir.glob(File.join(@output_directory, "*.xml")).sort.each do |file|
        canonicalize_document(file)
      end
      self
    end

    # Canonicalize one XML document in place.
    def canonicalize_document(file)
      content = File.read(file)
      canonical = replace_type(replace_uuids(content, File.basename(file)))
      File.write(file, canonical) if canonical != content
      self
    end

    # The UUIDv5 of +name+ under the module namespace (RFC 4122 SHA-1
    # name-based UUID).
    def uuid_v5(name)
      namespace = [NAMESPACE.delete("-")].pack("H*")
      bytes = Digest::SHA1.digest(namespace + name.to_s).bytes[0, 16]
      bytes[6] = (bytes[6] & 0x0f) | 0x50
      bytes[8] = (bytes[8] & 0x3f) | 0x80
      hex = bytes.pack("C*").unpack1("H*")
      [hex[0, 8], hex[8, 4], hex[12, 4], hex[16, 4], hex[20, 12]].join("-")
    end

    private

    def canonicalize_node(node, seed)
      return if node.nil?

      if generated_uuid?(node.identifier)
        node.identifier = uuid_v5("mxg-manifest:#{seed}")
      end
      Array(node.entry).each_with_index do |child, index|
        canonicalize_node(child, "#{seed}/#{index}")
      end
    end

    def generated_uuid?(value)
      value.to_s.match?(FULL_UUID_PATTERN) && !preserved.include?(value.to_s)
    end

    def replace_uuids(content, seed)
      index = 0
      content.gsub(UUID_PATTERN) do |uuid|
        next uuid if preserved.include?(uuid)

        index += 1
        uuid_v5("mxg-document:#{seed}:#{index}")
      end
    end

    def replace_type(content)
      content.sub(/(<metanorma\b[^>]*\btype=")[A-Z]{8}(")/) do
        "#{Regexp.last_match(1)}#{CANONICAL_TYPE}#{Regexp.last_match(2)}"
      end
    end

    # UUIDs that occur in the source YAML: identifiers the author wrote
    # must survive; only generated ones are replaced. YAML is read as
    # bytes so an author-supplied file with non-UTF-8 bytes cannot fail the
    # build.
    def preserved
      @preserved ||= yaml_sources.flat_map do |file|
        File.binread(file).scan(UUID_PATTERN)
      end.uniq
    end

    def yaml_sources
      @sources.select do |file|
        file.match?(/\.ya?ml\z/i) && File.file?(file)
      end
    end
  end
end
