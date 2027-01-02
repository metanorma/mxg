# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "json"
require "stringio"
require "tmpdir"
require "expressir"

RSpec.describe NextGraph::Provenance do
  let(:manifest) { File.expand_path("fixtures/corpus/schemas.yaml", __dir__) }
  let(:exp_file) do
    File.expand_path(
      "fixtures/corpus/resources/widget_schema/widget_schema.exp", __dir__
    )
  end
  let(:work_dir) { Dir.mktmpdir("mxg-provenance") }
  let(:output_dir) { File.join(work_dir, "out") }
  let(:provenance_file) { File.join(work_dir, "provenance.json") }

  before do
    FileUtils.mkdir_p(output_dir)
    File.write(File.join(output_dir, "artifact.txt"), "artifact")
  end

  after { FileUtils.remove_entry(work_dir) }

  describe ".render_toolchain" do
    it "covers the interpreter, the corpus parser and every render gem" do
      toolchain = described_class.render_toolchain
      expect(toolchain.ruby).to eq(RUBY_VERSION)
      expect(toolchain.expressir).to eq(Expressir::VERSION)
      expect(toolchain.mxg).to eq(NextGraph::VERSION)
      expect(toolchain.render).to all(
        match(/\A(?:metanorma|isodoc|ceradoc|lutaml|moxml|leptris|yeptris|parsanol|plurimath|relaton)/),
      )
    end

    it "records the pinned revision of a git-sourced render gem" do
      spec = Gem.loaded_specs["metanorma"]
      skip "metanorma is not git-sourced" unless spec&.source.respond_to?(:revision)

      toolchain = described_class.render_toolchain
      expect(toolchain.render).to include(
        "metanorma-#{spec.version}@#{spec.source.revision}",
      )
    end
  end

  describe ".render_toolchain_digest" do
    it "digests the toolchain identity stably" do
      first = described_class.render_toolchain_digest

      expect(described_class.render_toolchain_digest).to eq(first)
      expect(first).to match(/\A\h{64}\z/)
    end
  end

  describe ".record" do
    it "digests inputs and outputs and records toolchain versions" do
      record = described_class.record(
        inputs: [manifest, exp_file], outputs: [output_dir],
      )

      expect(record.toolchain.ruby).to eq(RUBY_VERSION)
      expect(record.toolchain.expressir).to eq(Expressir::VERSION)
      expect(record.toolchain.mxg).to eq(NextGraph::VERSION)
      expect(record.inputs.keys).to contain_exactly(
        described_class.relative(manifest),
        described_class.relative(exp_file),
      )
      expect(record.outputs.keys).to contain_exactly(
        described_class.relative(File.join(output_dir, "artifact.txt")),
      )
    end

    it "sorts entries for canonical output" do
      record = described_class.record(
        inputs: [manifest, exp_file], outputs: [output_dir],
      )

      expect(record.inputs.keys).to eq(record.inputs.keys.sort)
      expect(record.outputs.keys).to eq(record.outputs.keys.sort)
    end
  end

  describe ".write and .verify" do
    it "verifies an intact manifest independently" do
      described_class.write(provenance_file, inputs: [manifest, exp_file],
                                             outputs: [output_dir])

      expect(described_class.verify(provenance_file)).to eq([])
    end

    it "writes canonical JSON with sorted keys" do
      described_class.write(provenance_file, inputs: [manifest],
                                             outputs: [output_dir])
      data = JSON.parse(File.read(provenance_file))

      expect(data["inputs"]).to be_a(Hash)
      expect(data.keys).to eq(data.keys.sort)
      expect(data["inputs"].keys).to eq(data["inputs"].keys.sort)
      expect(data["toolchain"]).to include("ruby" => RUBY_VERSION,
                                           "mxg" => NextGraph::VERSION)
    end

    it "reports a changed artifact" do
      described_class.write(provenance_file, inputs: [manifest],
                                             outputs: [output_dir])
      File.write(File.join(output_dir, "artifact.txt"), "tampered")

      expect(described_class.verify(provenance_file))
        .to include(a_string_matching(/\Aoutputs: changed/))
    end

    it "reports a missing input" do
      missing = File.join(work_dir, "missing.txt")
      File.write(missing, "temporary")
      described_class.write(provenance_file, inputs: [missing],
                                             outputs: [output_dir])
      FileUtils.rm_f(missing)

      expect(described_class.verify(provenance_file))
        .to include(a_string_matching(/\Ainputs: missing/))
    end

    it "records output roots for completeness checks" do
      record = described_class.record(inputs: [manifest], outputs: [output_dir])

      expect(record.output_roots).to eq([described_class.relative(output_dir)])
    end

    it "reports files added to an output root after the build" do
      described_class.write(provenance_file, inputs: [manifest],
                                             outputs: [output_dir])
      File.write(File.join(output_dir, "extra.txt"), "later")

      expect(described_class.verify(provenance_file))
        .to include(a_string_matching(/\Aoutputs: unrecorded .*extra\.txt/))
    end

    it "ignores explicitly excluded build metadata" do
      state = File.join(output_dir, ".suma-site-build.json")
      File.write(state, "{}\n")
      described_class.write(provenance_file, inputs: [manifest],
                                             outputs: [output_dir],
                                             exclude: [state])
      File.write(state, "{\"key\":\"changed\"}\n")

      expect(described_class.verify(provenance_file)).to eq([])
      expect(described_class.record(inputs: [manifest],
                                    outputs: [output_dir]).outputs.keys)
        .not_to include(described_class.relative(state))
    end
  end

  describe "signing" do
    let(:sign_dir) { Dir.mktmpdir("mxg-sign") }
    let(:sign_manifest) { File.join(sign_dir, "provenance.json") }
    let(:argv_file) { File.join(sign_dir, "argv.txt") }

    before { File.write(sign_manifest, "{}\n") }

    after { FileUtils.remove_entry(sign_dir) }

    def fake_binary(name, script)
      path = File.join(sign_dir, name)
      File.write(path, "#!/bin/sh\n#{script}\n")
      File.chmod(0o755, path)
      path
    end

    def with_path(directory)
      original = ENV.fetch("PATH", "")
      ENV["PATH"] = "#{directory}#{File::PATH_SEPARATOR}#{original}"
      yield
    ensure
      ENV["PATH"] = original
    end

    describe ".signing_command" do
      it "builds a minisign command and requires a secret key" do
        binary, argv, signature = described_class.signing_command(
          method: "minisign", path: sign_manifest, key: "secret.key",
        )

        expect(binary).to eq("minisign")
        expect(signature).to eq("#{sign_manifest}.minisig")
        expect(argv).to eq(
          ["minisign", "-S", "-W", "-s", "secret.key",
           "-m", sign_manifest, "-x", "#{sign_manifest}.minisig"],
        )
        expect do
          described_class.signing_command(method: "minisign",
                                          path: sign_manifest)
        end.to raise_error(ArgumentError, /secret key/)
      end

      it "builds keyless and keyed sigstore commands" do
        binary, argv, signature = described_class.signing_command(
          method: "sigstore", path: sign_manifest,
        )

        expect(binary).to eq("cosign")
        expect(signature).to eq("#{sign_manifest}.bundle")
        expect(argv).to eq(
          ["cosign", "sign-blob", "--yes", "--bundle",
           "#{sign_manifest}.bundle", sign_manifest],
        )

        _, keyed, = described_class.signing_command(
          method: "sigstore", path: sign_manifest, key: "signing.key",
        )
        expect(keyed).to include("--key", "signing.key")
      end

      it "rejects unsupported signing methods" do
        expect do
          described_class.signing_command(method: "pgp", path: sign_manifest)
        end.to raise_error(ArgumentError, /unsupported signing method/)
      end
    end

    describe "execution" do
      before { skip "POSIX shell shims are Unix-only" if Gem.win_platform? }

      it "signs with minisign" do
        fake_binary("minisign", <<~SH)
          sig=""
          prev=""
          for arg in "$@"; do
            [ "$prev" = "-x" ] && sig="$arg"
            prev="$arg"
          done
          echo signed > "$sig"
        SH
        key = File.join(sign_dir, "minisign.key")
        File.write(key, "secret")

        with_path(sign_dir) do
          expect(described_class.sign(sign_manifest, method: "minisign",
                                                     key: key))
            .to eq("#{sign_manifest}.minisig")
        end
        expect(File).to exist("#{sign_manifest}.minisig")
      end

      it "signs with sigstore, keylessly or with a key" do
        fake_binary("cosign", <<~SH)
          bundle=""
          prev=""
          for arg in "$@"; do
            [ "$prev" = "--bundle" ] && bundle="$arg"
            prev="$arg"
          done
          printf '%s\\n' "$@" > "#{argv_file}"
          echo bundle > "$bundle"
        SH

        with_path(sign_dir) do
          expect(described_class.sign(sign_manifest, method: "sigstore"))
            .to eq("#{sign_manifest}.bundle")
        end
        keyless_args = File.read(argv_file).lines.map(&:chomp)
        expect(keyless_args).to include("sign-blob", "--yes", sign_manifest)
        expect(keyless_args).not_to include("--key")

        with_path(sign_dir) do
          described_class.sign(sign_manifest, method: "sigstore",
                                              key: "signing.key")
        end
        keyed_args = File.read(argv_file).lines.map(&:chomp)
        expect(keyed_args).to include("--key", "signing.key")
      end

      it "reports tool availability from PATH" do
        empty = File.join(sign_dir, "empty")
        FileUtils.mkdir_p(empty)
        original = ENV.fetch("PATH", "")
        begin
          ENV["PATH"] = empty
          expect(described_class.signing_available?("sigstore")).to be false
        ensure
          ENV["PATH"] = original
        end

        fake_binary("cosign", "exit 0")
        with_path(sign_dir) do
          expect(described_class.signing_available?("sigstore")).to be true
        end
      end
    end

    it "reports unknown signing methods as unavailable" do
      expect(described_class.signing_available?("pgp")).to be false
    end
  end
end

RSpec.describe "provenance, incremental plan and flags in Build" do
  let(:fixture_corpus) { File.expand_path("fixtures/corpus", __dir__) }
  let(:manifest) { File.join(fixture_corpus, "schemas.yaml") }
  let(:dir) { Dir.mktmpdir("mxg-corpus-build") }

  after { FileUtils.remove_entry(dir) }

  def write(relative, content)
    path = File.join(dir, relative)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, content)
    path
  end

  def write_config
    write("input.yml", <<~YAML)
      schema_version: "1"
      id: corpus
      data_sources:
        - {id: schemas, file: "#{manifest}", kind: express:schema-manifest@1}
    YAML
    write("processes.yml", <<~YAML)
      schema_version: "1"
      id: corpus-processes
      models:
        - {id: collection, kind: express:collection@1}
        - {id: plain, kind: express:plain-schema-set@1}
      processes:
        - id: parse-schemas
          processor: expressir
          method: collection
          input:
            manifest: schemas
          output: collection
        - id: export-schemas
          processor: expressir
          method: export
          input:
            collection: collection
          output: plain
          args:
            source_root: "#{fixture_corpus}"
            jobs: 2
    YAML
    write("output.yml", <<~YAML)
      schema_version: "1"
      id: corpus-output
      outputs:
        - id: plain-schemas
          processor: files
          method: write
          input:
            model: plain
          args:
            destination: plain_schemas
    YAML
    File.join(dir, "input.yml")
  end

  def quiet
    original = $stdout
    $stdout = StringIO.new
    yield
  ensure
    $stdout = original
  end

  def run_build(input, **options)
    quiet { NextGraph::Build.new([input], cache: false, **options).run }
  end

  it "writes a verifiable provenance manifest for a build" do
    input = write_config
    provenance = File.join(dir, "provenance.json")
    run_build(input, provenance: provenance)

    expect(File.file?(provenance)).to be(true)
    expect(NextGraph::Provenance.verify(provenance, base: dir)).to eq([])

    data = JSON.parse(File.read(provenance))
    expect(data["inputs"].keys).to include("input.yml", "processes.yml",
                                           "output.yml")
    expect(data["outputs"].keys)
      .to include("plain_schemas/resources/widget_schema/widget_schema.exp")
    expect(data["toolchain"]).to include("mxg" => NextGraph::VERSION)
  end

  it "verify detects a tampered output and an unrecorded extra file" do
    input = write_config
    provenance = File.join(dir, "provenance.json")
    run_build(input, provenance: provenance)

    output = File.join(dir, "plain_schemas", "resources", "widget_schema",
                       "widget_schema.exp")
    File.write(output, "#{File.read(output)}\n-- tampered\n")
    expect(NextGraph::Provenance.verify(provenance, base: dir))
      .to include(a_string_matching(/\Aoutputs: changed/))

    run_build(input, provenance: provenance)
    File.write(File.join(dir, "plain_schemas", "extra.txt"), "extra")
    expect(NextGraph::Provenance.verify(provenance, base: dir))
      .to include(a_string_matching(/\Aoutputs: unrecorded .*extra\.txt/))
  end

  it "excludes build metadata from the unrecorded-output check" do
    input = write_config
    provenance = File.join(dir, "provenance.json")
    run_build(input, provenance: provenance, incremental: true)
    state = File.join(dir, NextGraph::BuildPlan::DEFAULT_STATE_FILE)
    expect(File.file?(state)).to be(true)
    File.write(File.join(dir, "plain_schemas",
                         NextGraph::SiteBuild::STATE_FILE), "{}\n")

    expect(NextGraph::Provenance.verify(provenance, base: dir)).to eq([])
  end

  it "records the dependency-aware incremental plan and state" do
    input = write_config
    run_build(input, incremental: true)

    state_path = File.join(dir, NextGraph::BuildPlan::DEFAULT_STATE_FILE)
    expect(File.file?(state_path)).to be(true)
    state = JSON.parse(File.read(state_path))
    expect(state.keys).to contain_exactly(
      "ap_gizmo_arm", "ap_gizmo_mim", "gizmo_arm", "leaf_schema",
      "widget_schema",
    )

    root = NextGraph::CorpusGraph.from_manifest(manifest)
    current = NextGraph::BuildPlan.new(
      entries: Expressir::SchemaManifest.from_file(manifest).schemas,
      graph: root,
    ).current_state
    plan = NextGraph::BuildPlan.new(
      entries: Expressir::SchemaManifest.from_file(manifest).schemas,
      graph: root,
      previous_state: current.merge("widget_schema" => "stale"),
    )
    expect(plan.rebuild).to contain_exactly(
      "widget_schema", "ap_gizmo_arm", "ap_gizmo_mim",
    )
  end

  it "honors --state-file and reports the plan in the build report" do
    input = write_config
    state_file = File.join(dir, "custom-state.json")
    run_build(input, incremental: true, state_file: state_file)

    expect(File.file?(state_file)).to be(true)
    report = JSON.parse(File.read(File.join(dir, "build", "report.json")))
    expect(report["incremental"]["enabled"]).to be(true)
    expect(report["incremental"]["state_file"]).to eq(state_file)
    expect(report["incremental"]["rebuild"]).to contain_exactly(
      "ap_gizmo_arm", "ap_gizmo_mim", "gizmo_arm", "leaf_schema",
      "widget_schema",
    )
  end

  it "writes the merged all-schemas manifest for --schemas-all-path" do
    input = write_config
    all_path = File.join(dir, "schemas-all.yml")
    run_build(input, schemas_all_path: all_path)

    expect(File.file?(all_path)).to be(true)
    merged = Expressir::SchemaManifest.from_file(all_path)
    expect(merged.schemas.map(&:id)).to eq(
      %w[ap_gizmo_arm ap_gizmo_mim gizmo_arm leaf_schema widget_schema],
    )
    merged.schemas.each do |entry|
      expect(File.file?(entry.path.to_s)).to be(true)
    end
  end

  it "canonicalizes root XML artifacts after writing them" do
    input = write_config
    destination = File.join(dir, "plain_schemas")
    FileUtils.mkdir_p(destination)
    File.write(File.join(destination, "root.xml"), <<~XML)
      <metanorma xmlns="https://www.metanorma.org/ns/standoc" type="ABCDEFGH">
        <identifier>11111111-1111-4111-8111-111111111111</identifier>
      </metanorma>
    XML

    run_build(input)

    xml = File.read(File.join(destination, "root.xml"))
    expect(xml).to include('type="MXGMXGMX"')
    expect(xml).not_to include("11111111-1111-4111-8111-111111111111")
    expect(xml).to match(NextGraph::OutputCanonicalizer::UUID_PATTERN)
  end
end

RSpec.describe NextGraph::ProvenanceCommand do
  let(:dir) { Dir.mktmpdir("mxg-provenance-cli") }

  after { FileUtils.remove_entry(dir) }

  def run_cli(*args)
    original = $stdout
    $stdout = StringIO.new
    error = nil
    begin
      NextGraph::CLI.start(args)
    rescue StandardError => e
      error = e
    end
    [$stdout.string, error]
  ensure
    $stdout = original
  end

  it "verifies an intact manifest and fails on a tampered one" do
    input_file = File.join(dir, "input.txt")
    File.write(input_file, "x\n")
    out_dir = File.join(dir, "out")
    FileUtils.mkdir_p(out_dir)
    File.write(File.join(out_dir, "a.txt"), "a\n")
    manifest = File.join(dir, "provenance.json")
    NextGraph::Provenance.write(manifest, inputs: [input_file],
                                          outputs: [out_dir])

    output, error = run_cli("provenance", "verify", manifest)
    expect(error).to be_nil
    expect(output).to include("provenance: ok")

    File.write(File.join(out_dir, "a.txt"), "tampered\n")
    output, error = run_cli("provenance", "verify", manifest, "--json")
    expect(error).to be_a(NextGraph::Provenance::Error)
    expect(JSON.parse(output)["verified"]).to be(false)
    expect(output).to include("outputs: changed")
  end
end
