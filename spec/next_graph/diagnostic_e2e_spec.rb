# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "json"
require "stringio"
require "tmpdir"

RSpec.describe "fail-nice diagnostics end to end" do
  def write(dir, relative, content)
    path = File.join(dir, relative)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, content)
    path
  end

  def quiet
    original = $stdout
    $stdout = StringIO.new
    yield
  ensure
    $stdout = original
  end

  def write_document_project(dir, profile: nil, diagnostics_block: nil)
    NextGraph::ConfigScaffold.new(dir: dir, id: "demo").write
    input = File.join(dir, "input.yml")
    extra = ""
    extra += "execution_profile: #{profile}\n" if profile
    extra += diagnostics_block if diagnostics_block
    File.write(input, File.read(input).sub("id: demo\n", "id: demo\n#{extra}"))
    input
  end

  def write_data_project(dir, bad_name:, bad_content:, kind:, profile: nil)
    write(dir, "input.yml", <<~YAML)
      schema_version: "1"
      id: data-demo
      #{profile ? "execution_profile: #{profile}" : ""}
      data_sources:
        - {id: bad, file: #{bad_name}, kind: #{kind}}
    YAML
    write(dir, "processes.yml", <<~YAML)
      schema_version: "1"
      id: data-demo-processes
      models: []
      processes: []
    YAML
    write(dir, "output.yml", <<~YAML)
      schema_version: "1"
      id: data-demo-output
      outputs:
        - id: bad-out
          processor: files
          method: write
          input:
            model: bad
          args:
            destination: out
    YAML
    write(dir, bad_name, bad_content)
    File.join(dir, "input.yml")
  end

  def run_build(input)
    build = NextGraph::Build.new([input], cache: false)
    error = nil
    quiet do
      begin
        build.run
      rescue NextGraph::GraphError => e
        error = e
      end
    end
    { build: build, error: error, dir: File.dirname(input) }
  end

  def diagnostics_json(result)
    path = File.join(result[:dir], "build", "diagnostics.json")
    return nil unless File.file?(path)

    JSON.parse(File.read(path))
  end

  def precono_events(result)
    path = File.join(result[:dir], "build", "diagnostics.precono.jsonl")
    return [] unless File.file?(path)

    File.readlines(path).map { |line| JSON.parse(line) }
  end

  def artifact_text(result, name = "document.html")
    path = File.join(result[:dir], "build", name)
    File.file?(path) ? File.read(path) : nil
  end

  def expect_no_stack_trace(error)
    return if error.nil?

    expect(error.message).not_to include(".rb:")
    expect(error.message).not_to include("backtrace")
  end

  describe "missing referenced image/asset" do
    def project(dir, profile)
      input = write_document_project(dir, profile: profile)
      write(dir, "document.adoc", <<~ADOC)
        = Example
        :mn-document-class: standoc
        :docfile: document.adoc
        :novalid:
        :no-isobib:

        == Scope

        image::missing.png[Missing picture]

        A paragraph.
      ADOC
      input
    end

    %w[release strict].each do |profile|
      it "aborts cleanly with no artifact under #{profile}" do
        Dir.mktmpdir("mxg-fail-nice") do |dir|
          result = run_build(project(dir, profile))
          expect(result[:error]).to be_a(NextGraph::GraphValidationError)
          expect(result[:error].exit_code).to eq(1)
          expect_no_stack_trace(result[:error])
          expect(result[:error].diagnostics.map(&:code))
            .to include("data.missing_asset")
          expect(File.exist?(File.join(dir, "build", "document.html"))).to be(false)
          doc = diagnostics_json(result)
          expect(doc["exit_code"]).to eq(1)
          diagnostic = doc["diagnostics"].find { |item| item["rule_id"] == "data.missing_asset" }
          expect(diagnostic).to include(
            "category" => "data.missing_asset",
            "severity" => 1,
            "policy" => "error",
            "remediation" => include("missing.png"),
          )
          expect(diagnostic["source_span"]["file"]).to end_with("document.adoc")
          expect(diagnostic["source_span"]["line"]).to eq(9)
          expect(precono_events(result).map { |event| event["rule_id"] })
            .to include("data.missing_asset")
        end
      end
    end

    %w[preview editor].each do |profile|
      it "renders a visible placeholder and continues under #{profile}" do
        Dir.mktmpdir("mxg-fail-nice") do |dir|
          result = run_build(project(dir, profile))
          if profile == "preview"
            expect(result[:error]).to be_a(NextGraph::GraphValidationError)
            expect(result[:error].exit_code).to eq(1)
            expect_no_stack_trace(result[:error])
          else
            expect(result[:error]).to be_nil
          end
          html = artifact_text(result)
          expect(html).not_to be_nil
          expect(html).to include("Missing picture")
          expect(html).to include("MISSING IMAGE: missing.png")
          doc = diagnostics_json(result)
          expect(doc["exit_code"]).to eq(profile == "preview" ? 1 : 0)
          expect(doc["diagnostics"].map { |item| item["rule_id"] })
            .to include("data.missing_asset")
        end
      end
    end
  end

  describe "missing anchor/xref" do
    def project(dir, profile)
      input = write_document_project(dir, profile: profile)
      write(dir, "document.adoc", <<~ADOC)
        = Example
        :mn-document-class: standoc
        :docfile: document.adoc
        :novalid:
        :no-isobib:

        [[existing]]

        == Scope

        See <<existing>> and <<missing-anchor>>.

        A paragraph.
      ADOC
      input
    end

    %w[release strict].each do |profile|
      it "aborts cleanly with no artifact under #{profile}" do
        Dir.mktmpdir("mxg-fail-nice") do |dir|
          result = run_build(project(dir, profile))
          expect(result[:error]).to be_a(NextGraph::GraphValidationError)
          expect(result[:error].exit_code).to eq(1)
          expect_no_stack_trace(result[:error])
          expect(File.exist?(File.join(dir, "build", "document.html"))).to be(false)
          diag = diagnostics_json(result)["diagnostics"]
                  .find { |item| item["rule_id"] == "data.missing_anchor" }
          expect(diag).to include(
            "category" => "data.missing_anchor",
            "stage" => "validation",
            "params" => include("target" => "missing-anchor"),
            "remediation" => include("missing-anchor"),
          )
          expect(diag["source_span"]["line"]).to eq(11)
        end
      end
    end

    %w[preview editor].each do |profile|
      it "leaves a visible unresolved marker and continues under #{profile}" do
        Dir.mktmpdir("mxg-fail-nice") do |dir|
          result = run_build(project(dir, profile))
          expect(result[:error]&.exit_code).to eq(profile == "preview" ? 1 : nil)
          html = artifact_text(result)
          expect(html).not_to be_nil
          expect(html).to include("UNRESOLVED XREF: missing-anchor")
          doc = diagnostics_json(result)
          expect(doc["exit_code"]).to eq(profile == "preview" ? 1 : 0)
          expect(doc["diagnostics"].map { |item| item["rule_id"] })
            .to include("data.missing_anchor")
        end
      end
    end
  end

  describe "invalid SVG" do
    def project(dir, profile, svg)
      input = write_document_project(dir, profile: profile)
      write(dir, "bad.svg", svg)
      write(dir, "document.adoc", <<~ADOC)
        = Example
        :mn-document-class: standoc
        :docfile: document.adoc
        :novalid:
        :no-isobib:

        == Scope

        image::bad.svg[Bad diagram]

        A paragraph.
      ADOC
      input
    end

    describe "unrepaired" do
      let(:svg) { "<svg xmlns=\"http://www.w3.org/2000/svg\"><g></svg>" }

      %w[release strict].each do |profile|
        it "aborts cleanly with typed data.invalid_svg under #{profile}" do
          Dir.mktmpdir("mxg-fail-nice") do |dir|
            result = run_build(project(dir, profile, svg))
            expect(result[:error]).to be_a(NextGraph::GraphValidationError)
            expect(result[:error].exit_code).to eq(1)
            expect_no_stack_trace(result[:error])
            expect(File.exist?(File.join(dir, "build", "document.html"))).to be(false)
            diag = diagnostics_json(result)["diagnostics"]
                    .find { |item| item["rule_id"] == "data.invalid_svg" }
            expect(diag).to include(
              "category" => "data.invalid_svg",
              "severity" => 1,
              "policy" => "error",
              "params" => include("asset" => "bad.svg"),
              "remediation" => include("SVG"),
            )
          end
        end
      end

      %w[preview editor].each do |profile|
        it "renders a visible placeholder and continues under #{profile}" do
          Dir.mktmpdir("mxg-fail-nice") do |dir|
            result = run_build(project(dir, profile, svg))
            expect(result[:error]&.exit_code).to eq(profile == "preview" ? 1 : nil)
            html = artifact_text(result)
            expect(html).not_to be_nil
            expect(html).to include("Bad diagram")
            expect(html).to include("MISSING IMAGE: bad.svg")
            doc = diagnostics_json(result)
            expect(doc["exit_code"]).to eq(profile == "preview" ? 1 : 0)
            expect(doc["diagnostics"].map { |item| item["rule_id"] })
              .to include("data.invalid_svg")
          end
        end
      end
    end

    describe "repaired" do
      let(:svg) do
        "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 10 10\">" \
          "<text>\u0001</text></svg>"
      end

      it "records the deterministic repaired copy under release" do
        Dir.mktmpdir("mxg-fail-nice") do |dir|
          result = run_build(project(dir, "release", svg))
          expect(result[:error]).to be_nil
          expect(artifact_text(result)).not_to be_nil
          doc = diagnostics_json(result)
          expect(doc["exit_code"]).to eq(0)
          diag = doc["diagnostics"].find { |item| item["rule_id"] == "data.svg_repaired" }
          expect(diag).to include(
            "category" => "data.invalid_svg_repaired",
            "severity" => 2,
            "policy" => "warning",
          )
          repaired_path = diag["params"]["repaired_path"]
          expect(File.file?(repaired_path)).to be(true)
          expect(File.read(repaired_path)).to include(
            'xmlns="http://www.w3.org/2000/svg"'
          )
          expect(diag["params"]["sha256"]).to match(/\A[0-9a-f]{64}\z/)
        end
      end

      it "aborts under strict because the repaired warning escalates" do
        Dir.mktmpdir("mxg-fail-nice") do |dir|
          result = run_build(project(dir, "strict", svg))
          expect(result[:error]).to be_a(NextGraph::GraphValidationError)
          expect(result[:error].exit_code).to eq(1)
          expect(File.exist?(File.join(dir, "build", "document.html"))).to be(false)
          expect(diagnostics_json(result)["diagnostics"].map { |item| item["rule_id"] })
            .to include("data.svg_repaired")
        end
      end

      %w[preview editor].each do |profile|
        it "uses the repaired copy and continues under #{profile}" do
          Dir.mktmpdir("mxg-fail-nice") do |dir|
            result = run_build(project(dir, profile, svg))
            expect(result[:error]).to be_nil
            expect(artifact_text(result)).not_to be_nil
            doc = diagnostics_json(result)
            expect(doc["exit_code"]).to eq(0)
            expect(doc["diagnostics"].map { |item| item["rule_id"] })
              .to include("data.svg_repaired")
          end
        end
      end
    end
  end

  describe "malformed YAML/JSON/LML data sources" do
    cases = {
      yaml: { name: "bad.yaml", kind: "file:yaml", content: "a: [\n",
              code: "data.invalid_yaml" },
      json: { name: "bad.json", kind: "file:json", content: "{\"a\": }\n",
              code: "data.invalid_json" },
      lml: { name: "bad.lml", kind: "file:lml", content: "bad {\n",
             code: "data.invalid_lml" },
    }

    %w[release strict preview editor].each do |profile|
      cases.each do |format, spec|
        it "handles bad #{format} under #{profile} without a stack trace" do
          Dir.mktmpdir("mxg-fail-nice") do |dir|
            input = write_data_project(
              dir, bad_name: spec[:name], bad_content: spec[:content],
              kind: spec[:kind], profile: profile,
            )
            result = run_build(input)
            aborting = %w[release strict].include?(profile)
            if aborting
              expect(result[:error]).to be_a(NextGraph::GraphValidationError)
              expect(result[:error].exit_code).to eq(1)
              expect_no_stack_trace(result[:error])
              expect(File.exist?(File.join(dir, "out", spec[:name]))).to be(false)
              expect(diagnostics_json(result)["exit_code"]).to eq(1)
            else
              if profile == "preview"
                expect(result[:error]).to be_a(NextGraph::GraphValidationError)
                expect(result[:error].exit_code).to eq(1)
              else
                expect(result[:error]).to be_nil
              end
              expect(File.file?(File.join(dir, "out", spec[:name]))).to be(true)
              expect(diagnostics_json(result)["exit_code"])
                .to eq(profile == "preview" ? 1 : 0)
            end
            doc = diagnostics_json(result)
            diag = doc["diagnostics"].find { |item| item["rule_id"] == spec[:code] }
            expect(diag).to include(
              "category" => spec[:code],
              "stage" => "parse",
              "severity" => 1,
            )
            expect(diag["source_span"]["file"]).to end_with(spec[:name])
            event = precono_events(result).find { |item| item["rule_id"] == spec[:code] }
            expect(event).not_to be_nil
            expect(event).to include("category" => spec[:code], "policy" => "error")
          end
        end
      end
    end
  end

  describe "suppression rules wired into the build" do
    it "suppresses before policy and keeps the suppressed diagnostic audited" do
      Dir.mktmpdir("mxg-fail-nice") do |dir|
        write(dir, "suppressions.yml", <<~YAML)
          schema: metanorma-validation-suppression/1
          rules:
            data.invalid_yaml:
              severity: off
        YAML
        input = write_data_project(
          dir, bad_name: "bad.yaml", bad_content: "a: [\n",
          kind: "file:yaml", profile: "release",
        )
        File.write(input, File.read(input) +
          "diagnostics:\n  suppression: suppressions.yml\n")
        result = run_build(input)
        expect(result[:error]).to be_nil
        expect(File.file?(File.join(dir, "out", "bad.yaml"))).to be(true)
        doc = diagnostics_json(result)
        expect(doc["exit_code"]).to eq(0)
        suppressed = doc["diagnostics"].find { |item| item["rule_id"] == "data.invalid_yaml" }
        expect(suppressed["policy"]).to eq("suppressed")
        expect(doc["summary"]["counts"]["suppressed"]).to eq(1)
        expect(doc["summary"]["audit"].first).to include(
          "rule_id" => "data.invalid_yaml",
          "action" => "suppressed",
          "reason" => include("data.invalid_yaml"),
        )
      end
    end
  end

  describe "CLI profiles, console summary and exit codes" do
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

    it "prints a concise summary by default and exits 1 on abort" do
      Dir.mktmpdir("mxg-fail-nice-cli") do |dir|
        input = write_document_project(dir, profile: "release")
        write(dir, "document.adoc", <<~ADOC)
          = Example
          :mn-document-class: standoc
          :docfile: document.adoc
          :novalid:
          :no-isobib:

          == Scope

          image::missing.png[Missing]

          Text.
        ADOC
        output, error = run_cli(
          "build", input, "--diagnostics-json", File.join(dir, "diag.json"),
        )
        expect(error).to be_a(NextGraph::GraphValidationError)
        expect(error.exit_code).to eq(1)
        expect(output).to include("error: missing image asset")
        expect(output).to include("diagnostics: 1 error(s)")
        expect(JSON.parse(File.read(File.join(dir, "diag.json")))["exit_code"])
          .to eq(1)
      end
    end

    it "silences the editor console and reports only through structured sinks" do
      Dir.mktmpdir("mxg-fail-nice-cli") do |dir|
        input = write_data_project(
          dir, bad_name: "bad.yaml", bad_content: "a: [\n",
          kind: "file:yaml", profile: "editor",
        )
        output, error = run_cli(
          "build", input, "--diagnostics-json", File.join(dir, "diag.json"),
          "--diagnostics-precono", File.join(dir, "events.jsonl"),
        )
        expect(error).to be_nil
        expect(output).to eq("")
        doc = JSON.parse(File.read(File.join(dir, "diag.json")))
        expect(doc["exit_code"]).to eq(0)
        expect(doc["diagnostics"].map { |item| item["rule_id"] })
          .to include("data.invalid_yaml")
        events = File.readlines(File.join(dir, "events.jsonl"))
                      .map { |line| JSON.parse(line) }
        expect(events.map { |event| event["rule_id"] })
          .to include("data.invalid_yaml")
      end
    end

    it "applies CLI overrides over project config" do
      Dir.mktmpdir("mxg-fail-nice-cli") do |dir|
        input = write_data_project(
          dir, bad_name: "bad.yaml", bad_content: "a: [\n",
          kind: "file:yaml", profile: "release",
        )
        File.write(input, File.read(input) +
          "diagnostics:\n  on_level:\n    error: abort\n")
        # release would abort, but --keep-going overrides the level action
        output, error = run_cli(
          "build", input, "--keep-going",
          "--diagnostics-json", File.join(dir, "diag.json"),
        )
        expect(error).to be_a(NextGraph::GraphValidationError)
        expect(error.exit_code).to eq(1)
        expect(File.file?(File.join(dir, "out", "bad.yaml"))).to be(true)
        expect(output).to include("error: invalid YAML in bad.yaml")
      end
    end
  end
  describe "mxg executable exit codes" do
    require "open3"
    require "rbconfig"

    def run_executable(*args)
      Open3.capture3(
        { "BUNDLE_GEMFILE" => File.join(NextGraph::ROOT, "Gemfile") },
        "bundle", "exec", RbConfig.ruby, "-I#{File.join(NextGraph::ROOT, 'lib')}",
        File.join(NextGraph::ROOT, "mxg"), *args,
        chdir: NextGraph::ROOT,
      )
    end

    it "exits 1 on an aborted diagnostic, 2 on a config usage error, 3 on internal errors" do
      Dir.mktmpdir("mxg-fail-nice-exit") do |dir|
        input = write_document_project(dir, profile: "release")
        write(dir, "document.adoc", <<~ADOC)
          = Example
          :mn-document-class: standoc
          :docfile: document.adoc
          :novalid:
          :no-isobib:

          == Scope

          image::missing.png[Missing]

          Text.
        ADOC
        out, err, status = run_executable("build", input)
        expect(status.exitstatus).to eq(1)
        expect(out).not_to include(".rb:")
        expect(err).not_to include("backtrace")

        bad = write(dir, "bad-input.yml", "schema_version: \"1\"\ndata_sources: [\n")
        _out, err, status = run_executable("validate", bad)
        expect(status.exitstatus).to eq(2)
        expect(err).not_to include(".rb:")

        # exit code 3 is the internal-error class: exercise the policy
        internal = NextGraph::DiagnosticPolicy.evaluate(
          "release",
          [NextGraph::Diagnostic.from_exception(RuntimeError.new("boom"))],
        )
        expect(internal.exit_code).to eq(3)
      end
    end
  end

end
