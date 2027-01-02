# frozen_string_literal: true

require "digest"
require "fileutils"
require "pathname"
require "tmpdir"

module NextGraph
  # metanorma.compile-documents — compile every document in a
  # metanorma:document-set@1 (or a single ceradoc document model) to
  # Metanorma HTML (and, only when requested, semantic XML); each compiled
  # child carries its source id, relative path and presentation XML, so a
  # collection's site and PDF steps find the leaf's outputs. Semantic XML
  # is lazy/opt-in: the default is HTML only, with XML requested by --ext,
  # the process `extensions` arg, or the document's declared extensions.
  #
  # Independent documents over the bounded Ractor pool are opt-in via
  # MXG_RACTOR_COMPILE=1 (default sequential). Worker compiles copy their
  # input models and share the process GC, so they benefit many small
  # documents (schema docs) while large documents get a larger per-worker
  # memory share (MXG_RACTOR_COMPILE_WORKER_MB overrides the source-size
  # estimate) and fewer workers under MXG_MEMORY_BUDGET_MB (default 8 GiB).
  # Ractor:: failures fall back to the caller Ractor for exact parity.
  #
  # On Ruby 4.1 Unix, multi-document compiles use forked processes by
  # default (MXG_FORK_COMPILE=0 keeps them in the caller process):
  # the first document warms the compile stack in the parent, then the
  # rest run in bounded fork workers (MXG_FORK_COMPILE_WORKERS caps the
  # count; the same memory budget and per-worker estimate size the pool).
  # Each child exits with its own heap instead of copying models through
  # a Ractor port; a refused fork falls back to the sequential path.
  class MetanormaCompileDocuments < GraphProcessAction
    method_name "compile-documents"

    COMPILE_ENV = "MXG_RACTOR_COMPILE"
    COMPILE_PER_WORKER_ENV = "MXG_RACTOR_COMPILE_WORKER_MB"
    FORK_ENV = "MXG_FORK_COMPILE"
    FORK_WORKERS_ENV = "MXG_FORK_COMPILE_WORKERS"
    DEFAULT_COMPILE_PER_WORKER_MB = 1024.0
    COMPILE_PER_WORKER_MAX_MB = 4096.0
    COMPILE_PER_WORKER_BYTES_FACTOR = 2500

    # One document's compile plan: everything the compiler needs, prepared
    # on the caller Ractor (source selection, render key, output paths)
    # before the compiles run in parallel.
    CompilePlan = Struct.new(
      :child, :documents, :relative, :out_dir, :base_dir, :src,
      :extensions, :base, :expected, :key, :reused, keyword_init: true,
    )

    # The compile worker: runs on a Ractor worker (or on the caller
    # Ractor for the sequential/fallback path). A shareable job carries
    # plain data; the compiler errors and missing outputs raise the same
    # GraphActionError text as the sequential path.
    module CompileRun
      module_function

      def call(job)
        worker = !::Ractor.current.equal?(::Ractor.main)
        NextGraph::Plugins.install! if job[:plugins] && worker
        if worker && defined?(Metanorma::Context)
          # One Context per worker Ractor, reused across its documents like
          # the main Ractor does; resetting it per document re-runs the
          # per-document context/bootstrap work.
          Metanorma::Context.current
        end
        compiler = Metanorma::Compile.new
        begin
          compiler.compile(job[:src].to_s, mutable_options(job[:options]))
        rescue SystemExit => e
          unless e.success?
            raise GraphActionError,
                  "metanorma.compile-documents failed for #{job[:child_id]}: " \
                  "#{e.message.to_s.strip}"
          end
        end
        unless compiler.errors.empty?
          raise GraphActionError,
                "metanorma.compile-documents failed for #{job[:child_id]}: " \
                "#{compiler.errors.inspect}"
        end
        missing = Array(job[:expected]).reject { |path| File.file?(path) }
        unless missing.empty?
          raise GraphActionError,
                "metanorma.compile-documents: missing " \
                "#{missing.map { |path| File.basename(path) }.join(', ')} " \
                "for #{job[:child_id]}"
        end
        true
      end

      # The job's options are shareable (deep-frozen); the compiler
      # consumes and mutates its options hash.
      def mutable_options(value)
        case value
        when Hash
          value.each_with_object({}) do |(key, item), acc|
            acc[key] = mutable_options(item)
          end
        when Array then value.map { |item| mutable_options(item) }
        when String then value.dup
        else value
        end
      end
    end

    class << self
      # A Ractor compile capability failure is remembered for the
      # process so later compile steps of the same build stay sequential
      # instead of paying the failed worker startup again.
      def ractor_unavailable_reason
        @ractor_unavailable_reason
      end

      def ractor_unavailable!(reason)
        @ractor_unavailable_reason = reason.to_s
      end

      def reset_ractor_capability!
        @ractor_unavailable_reason = nil
      end

      # Worker-Ractor compiles are opt-in; an unset or false value keeps
      # every compile in the caller Ractor.
      def ractor_compile_enabled?(env = ENV)
        %w[1 true yes on].include?(env[COMPILE_ENV].to_s.strip.downcase)
      end

      # Worker-Ractor compiles are opt-in; fork compiles default on Ruby
      # 4.1 (a Unix fork gives each document process its own heap and COW
      # memory without the Ractor model-copy cost). Explicit values always
      # win, so MXG_FORK_COMPILE=0 keeps the caller-Ractor path.
      def fork_compile_enabled?(env = ENV, ruby_version: RUBY_VERSION)
        value = env[FORK_ENV].to_s.strip.downcase
        return true if %w[1 true yes on].include?(value)
        return false if %w[0 false off no].include?(value)

        ruby_at_least_4_1?(ruby_version)
      end

      def ruby_at_least_4_1?(ruby_version)
        parts = ruby_version.to_s.split(".").first(2).map(&:to_i)
        (parts <=> [4, 1]) != -1
      rescue StandardError
        false
      end

      # The fork worker cap from MXG_FORK_COMPILE_WORKERS: nil when unset
      # or "auto", 0 when disabled, a positive Integer when capped.
      def fork_workers_env(env = ENV)
        value = env[FORK_WORKERS_ENV].to_s.strip
        return nil if value.empty? || value.casecmp?("auto")
        return 0 if %w[0 false off no].include?(value.downcase)

        number = Integer(value, 10)
        number.negative? ? 0 : number
      rescue ArgumentError
        nil
      end
    end

    attr_reader :ractor_stats, :compile_stats

    # The model front end and the --ext build override are the compile
    # identity: a cache entry from another compile front end or another
    # requested extension set can never be reused. (A step's `extensions`
    # arg and a document's declared extensions are already part of the
    # process/input keys; the workspace --ext flag is not.)
    def self.cache_variant(workspace)
      ext = workspace&.build_options&.ext.to_s.strip
      ext.empty? ? "model" : "model:ext=#{ext.downcase}"
    end

    # a cached compile output drops the parsed presentation models carried
    # on its children: downstream site/PDF steps reload them from the
    # presentation XML beside each compiled leaf
    cache_content_omission true

    def call
      load_metanorma!
      documents = inputs.fetch("documents")
      children = document_set?(documents) ? documents.children : [documents]
      raise GraphActionError, "metanorma.compile-documents: document set is empty" if children.empty?

      load_document_flavors!(children)
      plans = children.map { |child| prepare_compile(child, documents) }
      run_compiles(plans)
      output_children = plans.map { |plan| finalize_compile(plan) }
      GraphModel.new(id: result_id, kind: result_kind,
                     root: step_dir, content: output_children,
                     children: output_children,
                     attributes: documents.attributes,
                     aliases: documents.aliases,
                     provenance: provenance)
    end

    # The include tree of an AsciiDoc source, resolved with the AsciiDoc
    # include rule the ceradoc model front end uses: a target is relative
    # to the directory of the file that carries the directive (not the
    # top-level document), and globs expand to their matches. The tree
    # stays inside the compile's include jail when every target resolves
    # inside the jail directory (the document directory); a target with a
    # document attribute reference or a remote URI cannot be resolved here
    # and counts as outside.
    class IncludeTree
      INCLUDE_DIRECTIVE = /\Ainclude::([^\[]*)\[/.freeze

      attr_reader :outside, :unresolved

      def initialize(source_path, base_dir)
        @base = File.expand_path(base_dir)
        @outside = []
        @unresolved = []
        walk(File.expand_path(source_path), {}.compare_by_identity)
      end

      def in_tree?
        @outside.empty? && @unresolved.empty?
      end

      private

      def walk(path, visited)
        return if visited[path]

        visited[path] = true
        return unless File.file?(path)

        File.foreach(path) do |line|
          match = line.match(INCLUDE_DIRECTIVE) or next

          resolve(match[1].to_s.strip, File.dirname(path), visited)
        end
      end

      def resolve(target, dir, visited)
        if target.empty? || target.match?(/\{|\}|:\/\//) ||
            target.start_with?("//", "/")
          @unresolved << target
          return
        end

        expanded = File.expand_path(target, dir)
        unless inside?(expanded)
          @outside << expanded
          return
        end

        if expanded.match?(/[*?]/)
          Dir.glob(expanded).sort.each { |match| walk(match, visited) }
        else
          walk(expanded, visited)
        end
      end

      def inside?(path)
        path == @base || path.start_with?("#{@base}#{File::SEPARATOR}")
      end
    end

    # The source a compile step reads for one document. A source whose
    # include:: tree stays inside the compile's include jail (the document
    # directory) compiles as the ORIGINAL source file — the ceradoc model
    # front end resolves those includes itself, what the production
    # Metanorma::Document::Collection::SourceCompiler does. Only an include
    # that leaves the jail is resolved through the parsed document model and
    # compiled from its AsciiDoc serialization written beside the outputs,
    # and only after the serialization passes the fidelity gate. A source
    # without include:: directives compiles as it is.
    class SourceSelection
      attr_reader :child, :relative, :base_dir, :step_dir

      def initialize(child:, relative:, base_dir:, step_dir:)
        @child = child
        @relative = relative
        @base_dir = base_dir
        @step_dir = step_dir
      end

      # the file the compile reads: the original source, or the serialized
      # copy under the step directory when the includes leave the jail
      def prepare
        return @prepared if defined?(@prepared)

        @prepared = select_source
      end

      # true when the compile reads the serialized document model rather
      # than the original source
      def serialized?
        prepare != original_source
      end

      # the original source file a parse copy was derived from (the
      # commentless parse copy under the step directory was never a compile
      # input)
      def original_source(fallback = child.path)
        source = child.source_path.to_s
        !source.empty? && File.file?(source) ? source : fallback
      end

      # the include tree of the source resolved against the compile jail
      def include_tree(original = original_source)
        IncludeTree.new(original, base_dir)
      end

      # the parse -> serialize -> parse fidelity report of the document
      # model against its AsciiDoc serialization
      def fidelity_report
        require "ceradoc"

        text = Ceradoc.serialize(child.content, to: :asciidoc)
        Ceradoc::Fidelity.report(child.content, from: :asciidoc,
                                 to: :asciidoc, output: text)
      end

      private

      def select_source
        require "ceradoc"

        path = child.path
        content = child.content
        return path unless path && File.file?(path) &&
          content.is_a?(Ceradoc::CoreModel::DocumentElement)
        return path unless File.read(path).match?(/^include::/)

        original = original_source(path)
        return original if include_tree(original).in_tree?

        serialized_source(original)
      end

      # a document whose include tree leaves its document directory: compile
      # from the parse step's resolved document model serialized beside the
      # outputs. The serialized copy is not at the source's directory, so the
      # header's file references (the imagesdir) are rebased onto it. The
      # serialization must pass the fidelity gate first.
      def serialized_source(original)
        src = File.join(step_dir, relative)
        FileUtils.mkdir_p(File.dirname(src))
        text = Ceradoc.serialize(child.content, to: :asciidoc)
        verify_fidelity!(text)
        rebased = MetanormaDocumentPreprocessor.rebase_file_references(
          text, File.dirname(original), File.dirname(src),
        )
        File.write(src, rebased)
        src
      end

      # The fidelity gate: parse -> serialize -> parse must give the same
      # Ceradoc document model before the serialization may be compiled
      # (ceradoc#727: the AsciiDoc serializer loses tables and block titles,
      # drops bibliography anchor punctuation, corrupts inline markup, and
      # replaces Metanorma's section ids with slug anchors — none of which
      # may reach compiled output). Every dropped or downgraded construct
      # fails the gate; the error names the constructs that changed.
      def verify_fidelity!(text)
        report = Ceradoc::Fidelity.report(child.content, from: :asciidoc,
                                          to: :asciidoc, output: text)
        return if report.lossless?

        raise GraphActionError, fidelity_error_message(report)
      end

      def fidelity_error_message(report)
        if report.unknown?
          "metanorma.compile-documents: cannot verify the serialized source " \
            "of #{child.id} (its includes leave the document directory): " \
            "#{report.note}"
        else
          losses = report.losses.reject(&:added?)
          constructs = losses.group_by { |loss| [loss.treatment, loss.element_class] }
                             .map { |(treatment, klass), items| "#{items.size} #{treatment} #{klass}" }
                             .join(", ")
          examples = losses.first(6).map(&:to_s).join("; ")
          "metanorma.compile-documents: the serialized source of #{child.id} " \
            "failed the fidelity gate (parse -> serialize -> parse: " \
            "#{report.summary}: #{constructs}): #{examples}"
        end
      end
    end

    private

    # Prepare one document's compile on the caller Ractor: resolve the
    # source selection (its include:: directives and images resolve
    # against its own directory), the output paths, the render key and
    # whether existing outputs may be reused. A document whose per-schema
    # render key is unchanged and whose outputs are present is reused
    # without recompiling; an incremental build's schema documents outside
    # the rebuild selection and a --no-compile build reuse whatever is
    # already on disk.
    def prepare_compile(child, documents)
      relative = relative_path(child, documents)
      out_dir = File.join(step_dir, File.dirname(relative))
      FileUtils.mkdir_p(out_dir)
      base_dir = compile_base_dir(child)
      src = SourceSelection.new(
        child: child, relative: relative, base_dir: base_dir,
        step_dir: step_dir,
      ).prepare
      prepared = workspace.prepared_source(src)
      if prepared == src && child.source_path
        prepared = workspace.prepared_source(child.source_path)
      end
      src = prepared
      extensions = compile_extensions(child)
      base = File.basename(src, ".adoc")
      expected = expected_outputs(extensions, out_dir, base)
      key = render_key(child, documents, src, base_dir, extensions)
      reused = reuse_render?(child, out_dir, key, expected)
      CompilePlan.new(
        child: child, documents: documents, relative: relative,
        out_dir: out_dir, base_dir: base_dir, src: src,
        extensions: extensions, base: base, expected: expected,
        key: key, reused: reused,
      )
    end

    # Run every document that needs compiling: over the bounded Ractor
    # pool when the runtime and the stack support it, sequentially
    # otherwise. Results are used in child order; a Ractor capability
    # failure inside the pool falls back to the caller Ractor. The stem
    # math cache directory is exposed for the duration of the compile.
    def run_compiles(plans)
      pending = plans.reject(&:reused)
      return if pending.empty?

      MathCache.with_dir(workspace) { compile_pending(pending) }
    end

    def compile_pending(pending)
      if ractor_compile?(pending)
        pending.each { |plan| restore_staged_figures!(plan) }
        jobs = pending.map { |plan| compile_job(plan) }
        pool = RactorPool.new(
          worker: CompileRun,
          requested: workspace.build_options.jobs,
          per_worker_kb: compile_per_worker_kb(pending),
          memory_budget_kb: RactorPool.memory_budget_kb(env: ENV),
          env: ENV,
        )
        pool.map(jobs)
        @ractor_stats = pool.stats
        if pool.fallback?
          self.class.ractor_unavailable!(pool.fallback_reason ||
                                        "Ractor compile fallback")
        end
        pending.each { |plan| SchemaRenderKey.write(plan.out_dir, plan.key) }
        return
      end

      if fork_compile?(pending)
        compile_pending_fork(pending)
        return
      end

      pending.each do |plan|
        run_compile!(plan)
        SchemaRenderKey.write(plan.out_dir, plan.key)
      end
    end

    # Fork-compiled documents run in separate processes: each child has
    # its own compile heap (handed back to the OS on exit) and copies the
    # parent's loaded gems copy-on-write, avoiding the per-document model
    # copy of the Ractor path. Workers are capped by the same CPU and
    # 8 GiB memory budget as the Ractor pool; a refused fork falls back to
    # the sequential compile.
    def fork_compile?(pending)
      return false if pending.length <= 1
      return false unless self.class.fork_compile_enabled?
      return false unless workspace.compile_enabled?
      return false unless ProcessIsolation.forkable?
      return false if self.class.fork_workers_env == 0

      fork_worker_count(pending) > 1
    rescue StandardError
      false
    end

    def fork_worker_count(pending)
      formula = RactorPool.planned_size(
        cores: RactorPool.cores,
        memory_budget_kb: RactorPool.memory_budget_kb(env: ENV),
        per_worker_kb: compile_per_worker_kb(pending),
      )
      caps = [pending.length]
      requested = workspace.build_options.jobs
      caps << Integer(requested) if requested && Integer(requested) > 0
      env_cap = self.class.fork_workers_env
      caps << env_cap if env_cap&.positive?
      count = [formula, *caps].min
      count.positive? ? count : 1
    rescue ArgumentError, TypeError
      1
    end

    def compile_pending_fork(pending)
      pending.each { |plan| restore_staged_figures!(plan) }
      workers = fork_worker_count(pending)
      @compile_stats = {
        "mode" => "fork",
        "workers" => workers,
        "items" => pending.length,
        "warmup" => true,
      }
      # The first document compiles in the parent: its one-time lazy
      # loads (the MML model graph and Ceradoc's native hydration plan)
      # are then inherited copy-on-write by every fork child, so each
      # child pays fork+compile instead of a per-child warmup.
      warmup = pending.first
      run_compile!(warmup)
      SchemaRenderKey.write(warmup.out_dir, warmup.key)
      rest = pending.drop(1)
      return if rest.empty?

      if rest.length == 1
        tail = rest.first
        run_compile!(tail)
        SchemaRenderKey.write(tail.out_dir, tail.key)
        return
      end
      results = run_fork_compiles(rest, [workers, rest.length].min)
      if results == :unavailable
        rest.each do |plan|
          run_compile!(plan)
          SchemaRenderKey.write(plan.out_dir, plan.key)
        end
        return
      end

      failures = []
      results.each_with_index do |entry, index|
        if entry[:ok]
          SchemaRenderKey.write(rest[index].out_dir, rest[index].key)
        else
          failures << [index, entry]
        end
      end
      return if failures.empty?

      index, entry = failures.min_by(&:first)
      raise fork_compile_error(rest[index], entry)
    end

    def run_fork_compiles(pending, workers)
      dir = Dir.mktmpdir("mxg-compile-fork-", workspace.work)
      queue = pending.each_with_index.sort_by do |plan, index|
        [-fork_source_bytes(plan), index]
      end
      live = {}
      completed = Array.new(pending.length)
      spawn_failed = false
      begin
        until queue.empty? && live.empty?
          while !spawn_failed && live.length < workers && !queue.empty?
            plan, index = queue.shift
            child_dir = File.join(dir, "child-#{index}")
            FileUtils.mkdir_p(child_dir)
            paths = fork_child_paths(child_dir)
            begin
              $stdout.flush
              $stderr.flush
              pid = ProcessIsolation.spawn do
                fork_compile_child(plan, paths)
              end
            rescue ProcessIsolation::Unavailable
              spawn_failed = true
              break
            end
            live[pid] = { index: index, plan: plan, paths: paths }
          end
          break if spawn_failed && live.empty?

          pid, status = Process.wait2
          info = live.delete(pid)
          result = ProcessIsolation.read_result(info[:paths][:result])
          completed[info[:index]] = {
            ok: status.success? && result["ok"] == true,
            status: status,
            result: result,
            paths: info[:paths],
          }
        end
        replay_fork_logs(completed)
        if spawn_failed
          return :unavailable if completed.compact.empty?

          raise GraphActionError,
                "metanorma.compile-documents: fork worker unavailable"
        end
        completed
      ensure
        finish_live_children(live) if live && !live.empty?
        FileUtils.remove_entry(dir) if dir && Dir.exist?(dir)
      end
    end

    def fork_child_paths(child_dir)
      {
        out: File.join(child_dir, "stdout.log"),
        err: File.join(child_dir, "stderr.log"),
        result: File.join(child_dir, "result.json"),
      }
    end

    def fork_compile_child(plan, paths)
      ProcessIsolation.capture_io(paths[:out], paths[:err])
      CompileRun.call(compile_job(plan))
      ProcessIsolation.write_result(paths[:result], "ok" => true)
      exit!(0)
    rescue Exception => e # rubocop:disable Lint/RescueException
      ProcessIsolation.write_result(
        paths[:result],
        "ok" => false,
        "error_class" => e.class.name,
        "error_message" => e.message,
        "backtrace" => Array(e.backtrace),
      )
      warn "#{e.class}: #{e.message}"
      exit!(1)
    end

    def fork_source_bytes(plan)
      File.file?(plan.src) ? File.size(plan.src) : 0
    rescue SystemCallError
      0
    end

    def replay_fork_logs(completed)
      completed.each do |entry|
        next unless entry

        ProcessIsolation.replay_stream(entry[:paths][:out], $stdout)
        ProcessIsolation.replay_stream(entry[:paths][:err], $stderr)
      end
    end

    # reap any children still live after an unexpected error so no orphan
    # worker outlives the action
    def finish_live_children(live)
      live.each_key do |pid|
        Process.waitpid(pid)
      rescue SystemCallError
        nil
      end
      live.clear
    end

    def fork_compile_error(plan, entry)
      result = entry[:result] || {}
      message = result["error_message"].to_s
      if message.empty?
        status = entry[:status]
        detail = status ? " (status #{status.exitstatus || status.inspect})" : ""
        return GraphActionError.new(
          "metanorma.compile-documents: compile worker for " \
          "#{plan.child.id} failed#{detail}",
        )
      end
      RactorPool.rebuild_error(
        result["error_class"], message, result["backtrace"],
      )
    end

    def ractor_compile?(pending)
      return false if pending.length <= 1
      return false unless self.class.ractor_compile_enabled?
      return false if self.class.ractor_unavailable_reason
      return false unless workspace.compile_enabled?
      return false unless RactorPool.enabled?
      return false unless defined?(Metanorma::Compile::RactorSeal)
      return false unless seal_metanorma_for_ractors!

      RactorCompat.prepare_metanorma!
      NextGraph::Plugins.prepare_ractors!
      # Resolve the constants a worker references before spawning it (a
      # worker of the pinned Ruby runtime does not autoload).
      [GraphActionError, CompileRun].size == 2
    rescue StandardError
      false
    end

    def seal_metanorma_for_ractors!
      return true if Metanorma::Compile::RactorSeal.sealed?

      Metanorma::Compile::RactorSeal.seal!
      true
    rescue StandardError => e
      self.class.ractor_unavailable!("#{e.class}: #{e.message}")
      false
    end

    # a cached upstream preprocessed document carries the staged figure
    # copies it needs: restore any copy missing from its destination from
    # the recorded snapshot before the compile reads the source (#131)
    def restore_staged_figures!(plan)
      StagedFigures.restore(plan.child.attributes)
    end

    def compile_job(plan)
      {
        child_id: plan.child.id.to_s,
        src: plan.src,
        expected: plan.expected,
        plugins: NextGraph::Plugins.installed?,
        options: compile_options(out_dir: plan.out_dir,
                                 base_dir: plan.base_dir,
                                 extensions: plan.extensions,
                                 child: plan.child),
      }
    end

    # Each compile worker's memory share: the explicit env override, else
    # an estimate from the largest pending source (the 6.8 MB Ceradoc model
    # / 13 MB presentation XML of a 1.2 MB preprocessed ISO document costs
    # ~3 GB of compile memory). Small schema documents get a small share so
    # a batch of 24 compiles can use several workers under the 8 GiB
    # process budget; large documents get a large share and fewer workers.
    def compile_per_worker_kb(pending)
      value = ENV[COMPILE_PER_WORKER_ENV]
      unless value.to_s.strip.empty?
        return (Float(value) * 1024).to_i
      end

      max_bytes = Array(pending).map do |plan|
        File.file?(plan.src) ? File.size(plan.src) : 0
      rescue SystemCallError
        0
      end.max.to_i
      base = (DEFAULT_COMPILE_PER_WORKER_MB * 1024).to_i
      estimate = base + (max_bytes * COMPILE_PER_WORKER_BYTES_FACTOR / 1024)
      max = (COMPILE_PER_WORKER_MAX_MB * 1024).to_i
      [[estimate, base].max, max].min
    rescue ArgumentError, TypeError
      (DEFAULT_COMPILE_PER_WORKER_MB * 1024).to_i
    end

    # Whether a document's existing render outputs may be reused: the
    # expected outputs are present and either the render key matches, the
    # incremental plan marked the document unselected, or --no-compile
    # skips compilation.
    def reuse_render?(child, out_dir, key, expected)
      return false unless expected.all? { |path| File.file?(path) }
      return true unless workspace.compile_enabled?
      return true if child.attributes["render_required"] == false

      SchemaRenderKey.current?(out_dir, key, expected)
    end

    # Invoke Metanorma for one document and verify every expected output
    # was written (the sequential path; the worker runs the same job).
    def run_compile!(plan)
      unless workspace.compile_enabled?
        raise GraphActionError,
              "metanorma.compile-documents: --no-compile has no existing " \
              "output for #{plan.child.id} under #{plan.out_dir}"
      end
      restore_staged_figures!(plan)
      CompileRun.call(compile_job(plan))
    end

    def finalize_compile(plan)
      child = plan.child
      out_dir = plan.out_dir
      expected = plan.expected
      primary = expected.find { |path| File.file?(path) && path.end_with?(".html") } ||
                expected.find { |path| File.file?(path) }
      unless primary
        raise GraphActionError,
              "metanorma.compile-documents: missing output for #{child.id} under #{out_dir}"
      end

      output_relative = plan.relative.sub(/\.adoc\z/, File.extname(primary))
      presentation = File.join(out_dir, "#{plan.base}.presentation.xml")
      presentation = primary.sub(/\.(html|xml)\z/, ".presentation.xml") unless File.exist?(presentation)
      flavor = MetanormaFlavors.document_flavor(child.content, path: child.path)
      attrs = child.attributes.map { |k, v| [k, v] } +
              [["relative_path", output_relative], ["presentation_xml", presentation],
               ["base_dir", plan.base_dir],
               ["source_id", child.attributes["source_id"].to_s.empty? ? child.id : child.attributes["source_id"]],
               ["render_reused", plan.reused], ["render_key", plan.key]]
      attrs << ["flavor", flavor] unless flavor.empty?
      # The compiled presentation model is not parsed here: downstream
      # payload consumers load it from presentation_xml on demand
      # (CollectionAction#leaf_payloads), and a cached compile output
      # already omits it (cache_content_omission). Parsing it eagerly made
      # a compile-documents step pay a full 13 MB ISO model parse even when
      # no consumer needs the typed model (e.g. a staged isolate render).
      GraphModel.new(id: "#{result_id}/#{child.id}",
                     kind: "file:metanorma+html", path: primary,
                     attributes: GraphRecord.new(attrs),
                     aliases: child.aliases,
                     provenance: provenance)
    end

    # The output extensions of one compiled document. Semantic XML is
    # lazy and opt-in: the collection site/PDF, collection graph, lineage
    # and parity consumers use the presentation XML or parsed models, not
    # the semantic document XML, so the default is HTML only (the core
    # compile derives presentation XML implicitly for HTML and, with the
    # lazy semantic XML front end, never materialises the semantic XML
    # text unless :xml is actually requested). Precedence:
    #   1. the --ext build flag (global runtime override)
    #   2. the process `extensions` (or `ext`) arg (pilot/process config)
    #   3. the document's declared extensions (schema template xml,html/xml)
    #   4. the default: [html]
    def compile_extensions(child = nil)
      override = workspace.build_options.ext.to_s.strip
      return parse_extensions(override) unless override.empty?

      configured = configured_extensions
      return configured unless configured.empty?

      declared = child && child.attributes["extensions"]
      return parse_extensions(declared) unless declared.to_s.strip.empty?

      BuildOptions::DEFAULT_COMPILE_EXTENSIONS.dup
    end

    def configured_extensions
      value = process.args["extensions"]
      value = process.args["ext"] if value.to_s.strip.empty?
      parse_extensions(value)
    end

    def parse_extensions(value)
      list = value.is_a?(Array) ? value : value.to_s.split(",")
      list.map { |ext| ext.to_s.strip.downcase.to_sym }
          .reject(&:empty?).uniq
    end

    # The output files a compile must produce for reuse/verification: the
    # requested extensions plus the implicit presentation XML that the
    # core emits for presentation-backed formats (HTML/Word/PDF). The
    # semantic XML file is only expected when :xml is requested.
    def expected_outputs(extensions, out_dir, base)
      paths = extensions.map { |ext| File.join(out_dir, "#{base}.#{ext}") }
      if presentation_extension?(extensions)
        presentation = File.join(out_dir, "#{base}.presentation.xml")
        paths << presentation unless paths.include?(presentation)
      end
      paths
    end

    def presentation_extension?(extensions)
      extensions.any? { |ext| %i[html doc docx pdf presentation].include?(ext.to_sym) }
    end

    # Options handed to Metanorma::Compile for one document. Public so the
    # build-flag contract (--ext, --no-valid, --unresolved-eref-markers) is
    # spec-able without compiling.
    def compile_options(out_dir:, base_dir:, extensions: nil, child: nil)
      extensions ||= compile_extensions(child)
      options = {
        extension_keys: extensions,
        frontend: "model",
        output_dir: out_dir,
        base_dir: base_dir,
        novalid: !process.args.fetch("validate") ||
          workspace.build_options.no_valid?,
        agree_to_terms: true,
        continue_without_fonts: true,
      }
      if workspace.build_options.unresolved_eref_markers?
        options[:unresolved_eref_markers] = true
      end
      options
    end
    public :compile_options

    # The per-schema render reuse key: the generated adoc, the compile
    # configuration (formats, validation, markers, template), the staged
    # figure copies the source resolves (their content digests), the
    # schema source and the rendering toolchain.
    def render_key(child, documents, src, base_dir,
                   extensions = compile_extensions(child))
      config_data = {
        "extensions" => extensions.map(&:to_s),
        "frontend" => "model",
        "validate" => process.args.fetch("validate"),
        "base_dir" => base_dir,
        "no_valid" => workspace.build_options.no_valid?,
        "unresolved_eref_markers" => workspace.build_options.unresolved_eref_markers?,
        "template" => template_digest(documents),
      }
      # a document whose figures were staged includes their content:
      # changing, restoring or losing a figure invalidates the rendered
      # outputs (a document with no staged figures keeps the same key)
      figures = StagedFigures.content_digests(child.attributes)
      config_data["staged_figures"] = figures unless figures.empty?
      config = GraphCanonical.json(config_data)
      source = child.attributes["schema_source"].to_s
      SchemaRenderKey.digest(
        adoc: File.file?(src) ? File.binread(src) : "",
        config: config,
        source: SchemaRenderKey.source_digest(source.empty? ? nil : source),
      )
    end

    def template_digest(documents)
      template = documents.attributes["template"]
      return nil if template.nil? || template.to_s.empty?

      path = template.to_s
      File.file?(path) ? Digest::SHA256.file(path).hexdigest : path
    end
    public :reuse_render?, :render_key

    # a document set's children are its documents; any other model (a
    # ceradoc document with attachments as children) is the document itself
    def document_set?(documents)
      documents.kind.to_s == "metanorma:document-set@1" && documents.children.any?
    end

    # The compile's include jail: the explicit base_dir arg, else the
    # document's own directory (the directory relative assets and includes
    # resolve against).
    def compile_base_dir(child)
      if process.args["base_dir"]
        File.expand_path(process.args["base_dir"], workspace.sample)
      else
        File.expand_path(File.dirname(child.source_path || child.path))
      end
    end

    def relative_path(child, documents)
      if documents.root && child.path
        Pathname.new(child.path).relative_path_from(Pathname.new(documents.root)).to_s
      else
        child.attributes["relative_path"] ||
          [child.attributes["schema_id"], File.basename(child.path.to_s)].compact.join("/")
      end
    end

    # load the flavor gems the compiled documents declare
    # (:mn-document-class:) — no flavor is hardcoded
    def load_document_flavors!(children)
      flavors = children.map do |child|
        MetanormaFlavors.document_flavor(child.content, path: child.path)
      end.reject(&:empty?).uniq
      MetanormaFlavors.load_document_classes(flavors)
    end

    def load_metanorma!
      require "relaton" unless defined?(Relaton)
      require "metanorma" unless defined?(Metanorma::Compile)
      require "metanorma/document"
      require "ceradoc"
    end
  end
end
