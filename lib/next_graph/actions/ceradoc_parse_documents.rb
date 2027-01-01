# frozen_string_literal: true

require "pathname"

module NextGraph
  # ceradoc.parse-documents — every adoc source in the port parsed into its
  # ceradoc document model, collected into one metanorma:document-set@1.
  # Each child keeps its needs and provides; the set is rooted at the
  # sources' common directory so relative_path places each document.
  #
  # Documents are independent. With MXG_RACTOR_PARSE=1 (opt-in: at the
  # pinned stack a worker Ractor pays a per-Ractor plugin/Liquid setup and
  # a whole-model copy per document, which is slower for the largest
  # PDF-reference documents) and more than one source, each document
  # parses in its own worker Ractor bounded by the build's CPU and memory
  # budget; results assemble in source order. A runtime that cannot run
  # the parse in a Ractor falls back to the caller Ractor without changing
  # output. The default is the sequential path.
  class CeradocParseDocuments < CeradocDocumentAction
    method_name "parse-documents"

    PARSE_ENV = "MXG_RACTOR_PARSE"
    PARSE_PER_WORKER_ENV = "MXG_RACTOR_PARSE_WORKER_MB"
    DEFAULT_PARSE_PER_WORKER_MB = 1024.0

    attr_reader :ractor_stats

    def call
      sources = Array(inputs.fetch("sources"))
      raise GraphActionError, "ceradoc.parse-documents: no source documents" if sources.empty?

      root = common_directory(sources.map(&:path))
      parsed = parse_sources(sources)
      children = sources.zip(parsed).map do |source, source_parsed|
        parse_child(source, root, source_parsed)
      end
      provides = children.flat_map(&:provides).uniq do |provide|
        [provide.reference.class, provide.reference.namespace, provide.reference.id]
      end
      GraphModel.new(id: result_id, kind: result_kind,
                     root: root, content: children, children: children,
                     provides: provides, provenance: provenance)
    end

    private

    # Parse every source in order: in a bounded Ractor pool over plain
    # data jobs when possible, on the caller Ractor otherwise. A fallback
    # inside the pool is transparent — the results are always in source
    # order.
    def parse_sources(sources)
      return sources.map { |source| parse_source_document(source) } unless ractor_parse?(sources)

      jobs = sources.each_with_index.map { |source, index| parse_job(source, index) }
      pool = RactorPool.new(
        worker: CeradocParseWorker,
        requested: workspace.build_options.jobs,
        per_worker_kb: parse_per_worker_kb,
        memory_budget_kb: RactorPool.memory_budget_kb(env: ENV),
        env: ENV,
      )
      results = pool.map(jobs)
      @ractor_stats = pool.stats
      sources.zip(results).map do |source, result|
        resolved, needs, provides = result
        [resolved, needs, provides, source.path, source.source_path || source.path]
      end
    end

    def ractor_parse?(sources)
      return false if sources.length <= 1
      return false unless parse_ractor_enabled?
      return false unless RactorPool.enabled?

      CeradocParseWorker.prepare!
    rescue StandardError
      false
    end

    def parse_ractor_enabled?
      %w[1 true yes on].include?(ENV.fetch(PARSE_ENV, "").to_s.strip.downcase)
    end

    def parse_job(source, index)
      path = source.path or raise GraphActionError, "ceradoc: source model has no file"
      {
        path: path,
        aliases: Array(source.aliases).map(&:to_s),
        format: CeradocSourceParser.source_document_format(kind: source.kind, path: path),
        resolve_includes: process.args.fetch("resolve_includes"),
        missing_include: process.args.fetch("missing_include").to_s,
        max_depth: process.args.fetch("max_depth"),
        allow_unsafe: process.args.fetch("allow_unsafe"),
        parse_copy_path: File.join(step_dir, "parse-worker-#{index}",
                                   "parse-#{File.basename(path)}"),
      }
    end

    def parse_per_worker_kb
      value = ENV.fetch(PARSE_PER_WORKER_ENV, DEFAULT_PARSE_PER_WORKER_MB.to_s)
      (Float(value) * 1024).to_i
    rescue ArgumentError, TypeError
      (DEFAULT_PARSE_PER_WORKER_MB * 1024).to_i
    end

    def parse_child(source, root, parsed_source)
      resolved, needs, provides, compile_path, source_path = parsed_source
      relative = Pathname.new(compile_path)
                         .relative_path_from(Pathname.new(root)).to_s
      attributes = source.attributes.merge(
        GraphRecord.new([["source_id", source_target_id(source)],
                         ["relative_path", relative]]),
      )
      GraphModel.new(id: "#{result_id}/#{source.id}", kind: "ceradoc:document@1",
                     content: resolved, path: compile_path,
                     source_path: source_path,
                     attributes: attributes, aliases: source.aliases,
                     needs: needs, provides: provides, provenance: provenance)
    end

    def common_directory(paths)
      dirs = paths.map do |path|
        File.dirname(File.expand_path(path)).split(File::SEPARATOR)
      end
      common = dirs.reduce do |first, other|
        first.zip(other).take_while { |a, b| a == b }.map(&:first)
      end
      common.empty? ? File::SEPARATOR : common.join(File::SEPARATOR)
    end
  end
end
