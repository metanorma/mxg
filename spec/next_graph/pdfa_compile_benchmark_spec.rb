# frozen_string_literal: true

require "spec_helper"
require "metanorma/standoc"
require "tmpdir"

RSpec.describe NextGraph::PdfaCompileBenchmark do
  let(:document_source) do
    <<~ADOC
      = Example
      :mn-document-class: standoc
      :docfile: document.adoc

      == Scope

      A paragraph with a formula stem:[x^2 + y^2] and a repeated stem:[x^2 + y^2].
    ADOC
  end

  it "compiles through the model front end and reports the stage timings" do
    Dir.mktmpdir("pdfa-bench-spec") do |dir|
      source = File.join(dir, "document.adoc")
      File.write(source, document_source)
      out = File.join(dir, "out")

      benchmark = described_class.new(source: source, output_dir: out)
      result = benchmark.run
      report = result.report

      expect(result.passed?).to be(true)
      expect(report["schema_version"]).to eq("1")
      expect(report["status"]).to eq("ok")
      expect(report["extensions"]).to eq(%w[xml presentation])
      expect(report["wall_seconds"]).to be_a(Numeric).and be > 0
      expect(report["cpu_seconds"]).to be_a(Numeric).and be >= 0
      expect(report["startup_seconds"]).to be_a(Numeric).and be >= 0
      expect(report["peak_rss_mb"]).to be_a(Numeric).and be > 0
      expect(File.file?(File.join(out, "document.xml"))).to be(true)
      expect(File.file?(File.join(out, "document.presentation.xml")))
        .to be(true)

      stages = report["stages"].map { |stage| stage["name"] }
      expect(stages).to include("semantic", "presentation")
      expect(report["stages"]).to all(include("completed" => true))
      expect(report["errors"]).to eq([])
      expect(report["error"]).to be_nil
      expect(result.summary).to include("wall:", "peak RSS:")
    end
  end

  it "passes the runner's compile options to Metanorma::Compile" do
    Dir.mktmpdir("pdfa-bench-options") do |dir|
      source = File.join(dir, "document.adoc")
      File.write(source, document_source)
      benchmark = described_class.new(source: source,
                                      output_dir: File.join(dir, "out"),
                                      extensions: "xml, presentation")
      options = benchmark.compile_options

      expect(benchmark.extensions).to eq(%w[xml presentation])
      expect(options).to include(
        frontend: "model",
        extension_keys: %i[xml presentation],
        novalid: true,
        install_fonts: false,
        agree_to_terms: true,
        base_dir: dir,
      )
    end
  end

  it "records a compile failure on the result" do
    Dir.mktmpdir("pdfa-bench-failure") do |dir|
      source = File.join(dir, "document.adoc")
      File.write(source, "= Example\n:mn-document-class: no-such-flavor\n\nText.\n")
      result = described_class.new(source: source,
                                   output_dir: File.join(dir, "out")).run

      expect(result.passed?).to be(false)
      expect(result.report["status"]).to eq("failed")
    end
  end
end
