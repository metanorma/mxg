# frozen_string_literal: true

require "spec_helper"
require "digest"
require "fileutils"
require "json"
require "rbconfig"
require "stringio"
require "tmpdir"

RSpec.describe NextGraph::StagedBuild do
  let(:dir) { Dir.mktmpdir("mxg-staged") }
  after { FileUtils.remove_entry(dir) }

  def write(relative, content)
    path = File.join(dir, relative)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, content)
    path
  end

  # A two-member collection: each member is a nested descriptor whose
  # `document` source is rendered by the lightweight datastruct.data2text
  # step (no metanorma boot); the collection-site step consumes the
  # expansion's html port. With `schema_sets: true` the member component
  # also exposes a schema-set leaf target the site process consumes.
  # The fixture is resolved, not validated — the staged build only
  # compiles member targets, the site step never runs.
  def write_collection(member_sizes: { "m1" => 200, "m2" => 100 },
                       schema_sets: false)
    member_sizes.each do |id, size|
      write("documents/#{id}/input.yml", <<~YAML)
        schema_version: "1"
        id: #{id}
        data_sources:
          - {id: document, file: document.yaml, kind: file:yaml}
      YAML
      write("documents/#{id}/document.yaml",
            "title: #{id}\nbody: #{'x' * size}\n")
    end
    write("graph.yaml", "collection: staged\n")
    write("views.yaml", "views: []\n")
    write("input.yml", <<~YAML)
      schema_version: "1"
      id: staged-demo
      data_sources:
    #{member_sizes.keys.map { |id| "    - {id: #{id}, file: documents/#{id}/input.yml, kind: metanorma:collection@1}" }.join("\n")}
        - {id: views, file: views.yaml, kind: file:yaml}
        - {id: graph-source, file: graph.yaml, kind: file:yaml}
    YAML
    write("processes.yml",
          processes_yaml(member_sizes.keys, schema_sets: schema_sets))
    File.join(dir, "input.yml")
  end

  def processes_yaml(member_ids, schema_sets:)
    schema_ports = schema_sets ? "\n        schema: rendered-schema" : ""
    schema_models = if schema_sets
      "\n        - {id: rendered-schema, kind: express:plain-schema-set@1}"
    else
      ""
    end
    schema_steps = if schema_sets
      "\n        - id: render-schema\n" \
        "          processor: datastruct\n          method: data2text\n" \
        "          input:\n            data: $in.document\n" \
        "          output: rendered-schema"
    else
      ""
    end
    schema_input = schema_sets ? "\n        schema_sets: \"\$expansion.parts.schema\"" : ""
    members = member_ids.map { |id| "        - #{id}" }.join("\n")
    <<~YAML
      schema_version: "1"
      id: staged-demo-processes
      components:
        - id: member
          inputs:
            document:
              kind: file:yaml
          outputs:
            html: rendered#{schema_ports}
          models:
            - {id: rendered, kind: file:metanorma+adoc}#{schema_models}
          processes:
            - id: render
              processor: datastruct
              method: data2text
              input:
                data: $in.document
              output: rendered#{schema_steps}
      models:
        - {id: site, kind: metanorma:site-static@1}
      processes:
        - id: render-site
          processor: metanorma
          method: collection-site
          args:
            output: site_static
          input:
            graph: graph-source
            configuration: views
            html: "$expansion.parts.html"#{schema_input}
          output: site
      expansions:
        - id: parts
          component: member
          members:
    #{members}
    YAML
  end

  def context_for(member_sizes: { "m1" => 200, "m2" => 100 },
                  schema_sets: false)
    config = write_collection(member_sizes: member_sizes,
                              schema_sets: schema_sets)
    resolver = NextGraph::GraphResolver.new([config])
    workspace = NextGraph::GraphWorkspace.new(
      sample: dir, source_root: resolver.source_root || dir, out_root: dir,
    )
    dag = resolver.dag(["site"])
    [resolver, workspace, config, dag]
  end

  def stage(staged, resolver, workspace, config, dag)
    out = StringIO.new
    selected = staged.stage(resolver: resolver, workspace: workspace,
                            config_paths: [config], dag: dag, out: out)
    [selected, out.string]
  end

  def members(weights)
    weights.map do |id, weight|
      described_class::Member.new(id: id, target: "parts/#{id}/rendered",
                                  weight: weight)
    end
  end

  describe "option validation" do
    it "rejects isolate and exclude together" do
      expect { described_class.new(isolate: "m1", exclude: "m2") }
        .to raise_error(NextGraph::GraphConfigError, /alternatives/)
    end

    it "requires a shard for exclude" do
      expect { described_class.new(exclude: "m2") }
        .to raise_error(NextGraph::GraphConfigError, /requires --staged-shard/)
    end

    it "rejects malformed shard ratios" do
      expect { described_class.new(shard: "8/8") }
        .to raise_error(NextGraph::GraphConfigError, /INDEX\/TOTAL/)
      expect { described_class.new(shard: "nope") }
        .to raise_error(NextGraph::GraphConfigError, /INDEX\/TOTAL/)
    end

    it "rejects an isolate slug that matches no member" do
      staged = described_class.new(isolate: "iso-10303-999")
      expect { staged.selection(members("m1" => 1, "m2" => 2)) }
        .to raise_error(NextGraph::GraphConfigError, /matched no member/)
    end

    it "parses the reinflate shard ratio without skipping reinflation" do
      staged = described_class.new(reinflate_shard: "1/4")
      expect(staged.reinflate_shard).to eq([1, 4])
      expect(staged.skip_reinflate?).to be(false)
      expect { described_class.new(reinflate_shard: "4/4") }
        .to raise_error(NextGraph::GraphConfigError, /INDEX\/TOTAL/)
    end
  end

  describe "#selection" do
    it "LPT-packs shards heaviest-first and keeps collection order in a bin" do
      rows = members("a" => 5000, "b" => 10, "c" => 10, "d" => 10)
      shard0 = described_class.new(shard: "0/2")
      shard1 = described_class.new(shard: "1/2")
      expect(shard0.selection(rows).map(&:id)).to eq(["a"])
      expect(shard1.selection(rows).map(&:id)).to eq(["b", "c", "d"])
    end

    it "drops excluded slugs from the shard's bin and isolates the slug leg" do
      rows = members("m1" => 200, "m2" => 100, "m3" => 50)
      # bins: m1 -> 0, m2 -> 1, m3 -> 1 (so shard 0 holds m1, shard 1 m2+m3)
      staged = described_class.new(shard: "1/2", exclude: "m2")
      expect(staged.selection(rows).map(&:id)).to eq(["m3"])
      isolate = described_class.new(isolate: "m2")
      expect(isolate.selection(rows).map(&:id)).to eq(["m2"])
    end

    it "stages the whole collection with no shard or isolate" do
      rows = members("m1" => 200, "m2" => 100)
      staged = described_class.new
      expect(staged.selection(rows).map(&:id)).to eq(["m1", "m2"])
      expect(staged.skip_reinflate?).to be(false)
      expect(described_class.new(shard: "0/2").skip_reinflate?).to be(true)
    end
  end

  describe "#reinflate_slice" do
    it "partitions the members across the reinflate slices (balanced bins, disjoint and complete)" do
      rows = members("a" => 500, "b" => 20, "c" => 20, "d" => 20, "e" => 5,
                     "f" => 5)
      slices = (0...4).map do |index|
        described_class.new(reinflate_shard: "#{index}/4")
                       .balanced_bins(rows, 4)[index].map(&:id)
      end
      expect(slices.flatten.sort).to eq(rows.map(&:id).sort)
      expect(slices.flatten.uniq.size).to eq(rows.size)
      expect(slices.combination(2).all? { |a, b| (a & b).empty? }).to be(true)
    end

    it "selects the reinflate slice from the balanced bins of the staged members" do
      resolver, workspace, config, dag = context_for
      staged = described_class.new(reinflate_shard: "1/2")
      stage(staged, resolver, workspace, config, dag)
      slice = staged.reinflate_slice
      expect(slice["index"]).to eq(1)
      expect(slice["total"]).to eq(2)
      rows = staged.members(resolver, workspace, dag)
      expect(slice["members"]).to eq(staged.balanced_bins(rows, 2)[1].map(&:id))
      expect(slice["members"]).to eq(["m2"])
    end
  end

  describe "#members" do
    it "discovers the expansion members in collection order with source weights" do
      resolver, workspace, _config, dag = context_for
      staged = described_class.new
      rows = staged.members(resolver, workspace, dag)
      expect(rows.map(&:id)).to eq(["m1", "m2"])
      expect(rows.map(&:target))
        .to eq(["parts/m1/rendered", "parts/m2/rendered"])
      expect(rows.map(&:leaf_targets))
        .to eq([["parts/m1/rendered"], ["parts/m2/rendered"]])
      expect(rows.map(&:weight))
        .to eq([File.size(File.join(dir, "documents/m1/document.yaml")),
                File.size(File.join(dir, "documents/m2/document.yaml"))])
    end

    it "groups the schema-set leaf targets with their member" do
      resolver, workspace, _config, dag = context_for(schema_sets: true)
      rows = described_class.new.members(resolver, workspace, dag)
      expect(rows.map(&:id)).to eq(["m1", "m2"])
      expect(rows.map(&:target))
        .to eq(["parts/m1/rendered", "parts/m2/rendered"])
      expect(rows.map(&:leaf_targets)).to eq([
        ["parts/m1/rendered", "parts/m1/rendered-schema"],
        ["parts/m2/rendered", "parts/m2/rendered-schema"],
      ])
    end
  end

  describe ".stage" do
    it "renders each member in its own child process and warm-skips the next run" do
      resolver, workspace, config, dag = context_for
      selected, output = stage(described_class.new, resolver, workspace, config, dag)
      expect(selected.map(&:id)).to eq(["m1", "m2"])
      expect(output).to include("[staged] 2 members; workers: 1; batch size: 25")
      expect(output).to include("[staged] m1: rendering")
      expect(output).to include("[staged] m2: rendering")
      expect(output).to include("[staged] 1 batches over 1 workers")
      expect(File.directory?(File.join(dir, "build/cache"))).to be(true)
      expect(Dir.children(File.join(dir, "build/cache")).count { |n| n.end_with?(".json") })
        .to be >= 2
      expect(File).not_to exist(File.join(dir, "build/staged/batch-0.json"))

      warmed = described_class.new
      _selected, second = stage(warmed, resolver, workspace, config, dag)
      expect(second).to include("m1: restored from store")
      expect(second).to include("m2: restored from store")
      expect(second).not_to include("rendering")
      expect(second).not_to include("batches over")
      expect(warmed.staged_steps).to be_empty
    end

    it "renders a member's schema-set leaf target beside its document" do
      resolver, workspace, config, dag = context_for(schema_sets: true)
      staged = described_class.new
      selected, output = stage(staged, resolver, workspace, config, dag)
      expect(selected.map(&:id)).to eq(["m1", "m2"])
      expect(output).to include("[staged] m1: rendering")
      expect(output).to include("[staged] m2: rendering")
      cache = NextGraph::GraphCache.new(workspace.cache_dir)
      keys = NextGraph::GraphExecutor.new(resolver, workspace,
                                          cache: cache).keys(dag)
      schema_keys = keys.select { |target, _| target.end_with?("rendered-schema") }
      expect(schema_keys.keys).to contain_exactly(
        "parts/m1/rendered-schema", "parts/m2/rendered-schema"
      )
      expect(schema_keys.values.all? { |key| cache.read(key) }).to be(true)
      expect(staged.staged_steps.map(&:target))
        .to include("parts/m1/rendered-schema", "parts/m2/rendered-schema")

      _selected, second = stage(described_class.new, resolver, workspace,
                                config, dag)
      expect(second).to include("m1: restored from store")
      expect(second).to include("m2: restored from store")
      expect(second).not_to include("rendering")
    end

    it "records the child's steps and stages only the shard's bin" do
      resolver, workspace, config, dag = context_for(
        member_sizes: { "m1" => 5000, "m2" => 10 },
      )
      staged = described_class.new(shard: "0/2")
      selected, output = stage(staged, resolver, workspace, config, dag)
      expect(selected.map(&:id)).to eq(["m1"])
      expect(output).to include("shard 0/2: staging 1, skipping reinflate")
      expect(output).to include("[staged] m1: rendering")
      expect(output).not_to include("[staged] m2")
      built = staged.staged_steps.select { |step| step.target == "parts/m1/rendered" }
      expect(built.map(&:status)).to eq(["built"])
      expect(built.first.duration_ms).to be_a(Numeric)
    end

    it "fails on a worker batch that exits nonzero" do
      resolver, workspace, config, dag = context_for(
        member_sizes: { "m1" => 50 },
      )
      File.delete(File.join(dir, "documents/m1/document.yaml"))
      expect do
        stage(described_class.new, resolver, workspace, config, dag)
      end.to raise_error(NextGraph::GraphExecutionError, /\[staged\] 1 batch render/)
    end
  end

  describe "concurrent legs on one out-root (#134)" do
    it "isolates batch files, attributes reports and preserves the cache index" do
      resolver, workspace, config, dag = context_for(
        member_sizes: { "m1" => 200, "m2" => 100 },
      )
      barrier = File.join(dir, "barrier")
      FileUtils.mkdir_p(barrier)
      lib_dir = File.expand_path("../../lib", __dir__)
      script = <<~RUBY
        require "next_graph"
        # this lightweight fixture resolves but does not type-check against
        # the real metanorma collection ports; only its staging runs here
        class NextGraph::GraphValidator
          def diagnostics
            []
          end
        end
        class NextGraph::StagedBuild::Worker
          alias_method :original_run, :run
          def run
            dir = ENV.fetch("MXG_TEST_STAGED_BARRIER")
            slug = ENV.fetch("MXG_TEST_STAGED_SLUG")
            other = ENV.fetch("MXG_TEST_STAGED_OTHER")
            File.write(File.join(dir, "\#{slug}.ready"), Process.pid.to_s)
            deadline = Time.now + 30
            until File.exist?(File.join(dir, "\#{other}.ready"))
              raise "timed out waiting for staged sibling worker" if Time.now > deadline
              sleep 0.01
            end
            original_run
          end
        end
        build = NextGraph::Build.new([ARGV[0]], out_root: ARGV[1],
                                     targets: ["site"],
                                     staged: NextGraph::StagedBuild.new(isolate: ARGV[2]))
        $stdout.reopen(File::NULL, "w")
        build.run
      RUBY
      pids = %w[m1 m2].map do |slug|
        other = slug == "m1" ? "m2" : "m1"
        log = File.join(dir, "leg-#{slug}.log")
        pid = Process.spawn(
          { "MXG_TEST_STAGED_BARRIER" => barrier,
            "MXG_TEST_STAGED_SLUG" => slug,
            "MXG_TEST_STAGED_OTHER" => other },
          RbConfig.ruby, "-I#{lib_dir}", "-e", script,
          config, workspace.out_root, slug,
          out: log, err: [:child, :out],
        )
        [slug, pid, log]
      end
      pids.each do |slug, pid, log|
        _, status = Process.wait2(pid)
        expect(status.success?).to be(true),
          "leg #{slug} failed:\n#{File.read(log)}"
      end

      %w[m1 m2].each do |slug|
        other = slug == "m1" ? "m2" : "m1"
        report_path = File.join(dir, "build", "report-isolate-#{slug}.json")
        expect(File.file?(report_path)).to be(true)
        report = JSON.parse(File.read(report_path))
        expect(report["status"]).to eq("ok")
        expect(report["staged"]).to eq(
          "isolate" => slug, "members" => [slug],
        )
        targets = Array(report["steps"]).map { |step| step["target"] }
        expect(targets).to include("parts/#{slug}/rendered")
        expect(targets).not_to include("parts/#{other}/rendered")
      end
      expect(Dir.glob(File.join(dir, "build/staged/*"))).to be_empty

      cache = NextGraph::GraphCache.new(workspace.cache_dir)
      keys = NextGraph::GraphExecutor.new(resolver, workspace, cache: cache).keys(dag)
      %w[m1 m2].each do |slug|
        key = keys.fetch("parts/#{slug}/rendered")
        expect(cache.index_entries).to have_key(key)
        expect(cache.read(key)).not_to be_nil
      end
      expect(cache.invalid_reads).to eq(0)
      cache.index_entries.each do |key, meta|
        path = cache.entry_path(key)
        next unless File.file?(path)

        expect(meta["digest"]).to eq(Digest::SHA256.hexdigest(File.read(path)))
      end
    end
  end

  describe "Build integration" do
    it "records the staged selection in the build report" do
      diagnostic = NextGraph::GraphDiagnosticReport.new(config_paths: [])
      shard_report = NextGraph::GraphBuildReport.new(
        config_paths: [],
        staged: { "shard" => { "index" => 0, "total" => 8,
                               "exclude" => ["iso-10303-104"] },
                  "members" => ["iso-10303-41"] },
        diagnostic_report: diagnostic,
      ).report
      expect(shard_report["staged"]).to eq(
        "shard" => { "index" => 0, "total" => 8,
                     "exclude" => ["iso-10303-104"] },
        "members" => ["iso-10303-41"],
      )
      expect(shard_report["slice"]).to be_nil

      isolate_report = NextGraph::GraphBuildReport.new(
        config_paths: [],
        staged: { "isolate" => "iso-10303-104",
                  "members" => ["iso-10303-104"] },
        diagnostic_report: diagnostic,
      ).report
      expect(isolate_report["staged"]).to eq(
        "isolate" => "iso-10303-104", "members" => ["iso-10303-104"]
      )
    end

    it "raises when the requested targets carry no collection members" do
      write("input.yml", <<~YAML)
        schema_version: "1"
        id: no-members
        data_sources:
          - {id: data-a, file: a.yaml, kind: file:yaml}
      YAML
      write("processes.yml", <<~YAML)
        schema_version: "1"
        id: no-members-processes
        models:
          - {id: out-a, kind: file:metanorma+adoc}
        processes:
          - id: render-a
            processor: datastruct
            method: data2text
            input:
              data: data-a
            output: out-a
      YAML
      write("output.yml", <<~YAML)
        schema_version: "1"
        id: no-members-output
        outputs:
          - id: out-a
            processor: files
            method: write
            input:
              model: out-a
            args:
              destination: out-a
      YAML
      write("a.yaml", "title: A\n")
      config = File.join(dir, "input.yml")
      build = NextGraph::Build.new([config], staged: described_class.new)
      original = $stdout
      $stdout = StringIO.new
      begin
        expect { build.run }.to raise_error(NextGraph::GraphConfigError, /no collection members/)
      ensure
        $stdout = original
      end
    end
  end
end
