# frozen_string_literal: true

module NextGraph
  # Content digests of graph data sources for the build cache and the
  # preview/watch manifest. A plain file hashes its bytes; a directory
  # hashes its sorted relative manifest (GraphCanonical.directory_sha256);
  # an AsciiDoc source additionally hashes the local files reachable
  # through its recursive include:: directives, resolved relative to the
  # including file's directory (the Asciidoctor default and what
  # ceradoc.resolve_includes uses). A missing target contributes a
  # "missing" marker so the digest changes when it appears or disappears.
  module GraphSourceDigest
    module_function

    INCLUDE_DIRECTIVE = /^include::([^\[]*)\[/.freeze
    INCLUDE_DEPTH = 64
    ADOC_EXTENSIONS = %w[.adoc .asciidoc .ad].freeze

    # the digest of a source path: directory manifest, AsciiDoc source with
    # its include tree, or plain file bytes; "missing" when absent
    def digest(path, adoc: false)
      return "missing" if path.nil?

      if File.directory?(path)
        GraphCanonical.directory_sha256(path)
      elsif File.file?(path)
        adoc ? include_tree_digest(path) : GraphCanonical.file_sha256(path)
      else
        "missing"
      end
    end

    # the digest of a source path chosen by its kind or extension
    def path_digest(path)
      adoc = File.extname(path.to_s).downcase
      digest(path, adoc: ADOC_EXTENSIONS.include?(adoc))
    end

    # the content digest of an AsciiDoc file together with every local file
    # its include:: directives (recursively) reach; attribute-parameterised
    # and remote targets are not locally resolvable and stay represented by
    # the including file's own bytes only
    def include_tree_digest(path, depth: 0, seen: [])
      expanded = File.expand_path(path)
      return "missing" unless File.file?(expanded)
      return "cycle" if depth > INCLUDE_DEPTH || seen.include?(expanded)

      entries = include_entries(expanded, depth + 1, seen + [expanded])
      GraphCanonical.digest(
        "sha256" => GraphCanonical.file_sha256(expanded),
        "includes" => entries,
      )
    rescue SystemCallError
      "missing"
    end

    def include_entries(path, depth, seen)
      targets = []
      File.foreach(path) do |line|
        match = line.match(INCLUDE_DIRECTIVE) or next

        target = match[1].to_s.strip
        next if target.empty?
        next if target.match?(/\{|\}|:\/\//) || target.start_with?("//", "/")

        resolved = expand_target(target, File.dirname(path))
        if resolved.empty?
          targets << [target, "missing"]
        else
          resolved.each do |candidate|
            targets << [target, include_tree_digest(candidate, depth: depth, seen: seen)]
          end
        end
      end
      targets
    end

    # the existing files an include target names: a glob expands sorted, a
    # plain path resolves to itself when it exists
    def expand_target(target, dir)
      expanded = File.expand_path(target, dir)
      candidates = expanded.match?(/[*?]/) ? Dir.glob(expanded).sort : [expanded]
      candidates.select { |candidate| File.file?(candidate) }
    end
  end
end
