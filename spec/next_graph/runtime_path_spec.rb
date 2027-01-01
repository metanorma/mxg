# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "tmpdir"

RSpec.describe NextGraph::RuntimePath do
  let(:fixture_root) { File.join(__dir__, "fixtures", "runtime_path") }
  let(:xslt_root) { File.join(fixture_root, "xslt") }
  let(:fo_path) { File.join(fixture_root, "metanorma.fo") }
  let(:fo_xml) { File.read(fo_path) }

  def xslt_file(name)
    File.join(xslt_root, name)
  end

  def presentation_xml
    File.read(xslt_file("presentation.xml"))
  end

  describe NextGraph::RuntimePath::Xslt do
    it "detects the declared XSLT version of a stylesheet" do
      expect(described_class.declared_version(xslt_file("metanorma_style_2.0.xsl")))
        .to eq("2.0")
      expect(described_class.declared_version(xslt_file("metanorma_style_3.0.xsl")))
        .to eq("3.0")
      expect(described_class.declared_version(xslt_file("legacy_xalan_1.0.xsl")))
        .to eq("1.0")
      expect(described_class.lanes).to eq(%i[leptris portable])
    end

    it "runs the Metanorma-shaped XSLT 2.0 stylesheet on the portable lane" do
      output = described_class.transform(
        xslt_file("metanorma_style_2.0.xsl"), presentation_xml,
        lane: :portable,
      )
      expect(output).to include(
        '<fo:title id="clause-1" slug="scope">1: Scope</fo:title>',
      )
      expect(output).to include(
        '<fo:title id="clause-2" slug="terms">2: Terms</fo:title>',
      )
      expect(output).to include('<fo:group obligation="normative" count="2"/>')
      expect(output).to include("<fo:lookup>Terms</fo:lookup>")
      expect(output).to include("http://www.w3.org/1999/XSL/Format")
    end

    it "runs the Metanorma-shaped XSLT 3.0 stylesheet on the Leptris lane" do
      output = described_class.transform(
        xslt_file("metanorma_style_3.0.xsl"), presentation_xml,
        lane: :leptris,
      )
      expect(output).to include("<ids>clause-1,clause-2</ids>")
      expect(output).to include("<sequence>1 2 3</sequence>")
      expect(output).to include('<group key="p" count="2"/>')
      expect(output).to include(">Scope</title>")
      expect(output).to include("<sorted>")
      expect(output).to include(">Terms</title>")
    end

    it "passes stylesheet parameters on both lanes" do
      stylesheet = <<~XSL
        <xsl:stylesheet version="2.0" xmlns:xsl="http://www.w3.org/1999/XSL/Transform">
          <xsl:param name="label" select="'default'"/>
          <xsl:template match="/"><out><xsl:value-of select="$label"/></out></xsl:template>
        </xsl:stylesheet>
      XSL
      leptris = described_class.transform(stylesheet, "<r/>", lane: :leptris,
                                                       params: { "label" => "'leptris'" })
      portable = described_class.transform(stylesheet, "<r/>", lane: :portable,
                                                       params: { "label" => "portable" })
      expect(leptris).to include("<out>leptris</out>")
      expect(portable).to include("<out>portable</out>")
    end

    it "reports the legacy Xalan extension functions as a blocker on both lanes" do
      expect do
        described_class.transform(
          xslt_file("legacy_xalan_1.0.xsl"), presentation_xml,
          lane: :leptris,
        )
      end.to raise_error(Leptris::XML::XPathError,
                         /Unknown function: xalan:nodeset/)

      expect do
        described_class.transform(
          xslt_file("legacy_xalan_1.0.xsl"), presentation_xml,
          lane: :portable,
        )
      end.to raise_error(Moxml::XsltError, /xalan:nodeset/)
    end

    it "rejects an unknown lane with a typed error" do
      expect do
        described_class.transform(xslt_file("metanorma_style_2.0.xsl"),
                                  presentation_xml, lane: :saxon)
      end.to raise_error(NextGraph::RuntimePath::Error) do |error|
        expect(error.code).to eq("mxg:runtime/unknown-xslt-lane")
      end
    end

    it "runs the data-driven XSLT 2.0/3.0 conformance suite" do
      conformance = NextGraph::RuntimePath::XsltConformance.load(
        File.join(xslt_root, "conformance.yml"),
      )
      report = conformance.report
      results = conformance.run

      expect(report["summary"]).to include(
        "cases" => 14, "failed" => 0,
      )
      expect(report["summary"]["supported"] + report["summary"]["blocked"] +
             report["summary"]["fixed"]).to eq(14)
      expect(results).to all(be_passed)

      supported = results.select { |result| result.declared_status == "supported" }
      expect(supported.size).to eq(9)
      expect(supported.map(&:outcome).uniq).to eq(["supported"])

      blocked = results.select { |result| result.declared_status == "blocked" }
      expect(blocked.size).to eq(5)
      expect(blocked.map(&:issue).compact).to all(be_a(String))
      expect(blocked.all? { |result| result.blocked? || result.fixed? })
        .to be(true)

      function_case = results.find do |result|
        result.case_id == "leptris-2.0-xsl-function"
      end
      expect(function_case.lane).to eq("leptris")
      expect(function_case.error).to include("Unknown function: f:double")
      expect(function_case.issue).to eq("leptris/leptris#2703")

      portable_function = results.find do |result|
        result.case_id == "portable-2.0-xsl-function"
      end
      expect(portable_function.outcome).to eq("supported")

      xalan = results.find { |result| result.case_id == "leptris-1.0-xalan-nodeset" }
      expect(xalan.outcome).to eq("blocked")
      expect(xalan.error).to include("xalan:nodeset")
    end
  end

  describe NextGraph::RuntimePath::FlavorXsltAudit do
    it "audits the fixture stylesheets deterministically" do
      audit = described_class.from_roots([xslt_root])

      expect(audit.entries.map(&:name)).to eq(
        %w[
          legacy_xalan_1.0.xsl
          metanorma_style_2.0.xsl
          metanorma_style_3.0.xsl
        ],
      )
      expect(audit.summary).to include(
        "stylesheets" => 3, "compiled" => 3, "compile_failed" => 0,
        "with_java" => 1, "with_xalan" => 1, "with_xsl_function" => 1,
        "runnable_on_native_engine" => 1, "with_blockers" => 2,
      )
      expect(audit.summary["declared_versions"])
        .to eq("1.0" => 1, "2.0" => 1, "3.0" => 1)

      function_sheet = audit.entry("metanorma_style_2.0.xsl")
      expect(function_sheet.compiled?).to be(true)
      expect(function_sheet.version).to eq("2.0")
      expect(function_sheet.xsl_functions).to eq(1)
      expect(function_sheet.java?).to be(false)

      legacy = audit.entry("legacy_xalan_1.0.xsl")
      expect(legacy.compiled?).to be(true)
      expect(legacy.java_calls).to be > 0
      expect(legacy.xalan_calls).to be > 0
      expect(legacy.xalan_functions).to include("xalan:nodeset")
      expect(legacy.java_functions).to include("java:toUpperCase")
      expect(legacy.blockers).to include(
        a_string_including("java-extension-functions"),
        a_string_including("xalan-extensions"),
      )
      expect(legacy.runnable_on_native_engine?).to be(false)

      report = audit.report
      expect(report["digest"]).to match(/\A[0-9a-f]{64}\z/)
      expect(report["stylesheets"].map { |entry| entry["sha256"] })
        .to all(match(/\A[0-9a-f]{64}\z/))
      expect(described_class.from_roots([xslt_root]).digest)
        .to eq(report["digest"])
      expect(described_class.from_roots([xslt_root]).report)
        .to eq(report)
    end

    it "audits the installed Metanorma flavor XSLT stylesheets" do
      audit = described_class.installed

      expect(audit.entries).not_to be_empty
      expect(audit.summary["stylesheets"]).to be >= 10
      expect(audit.summary["stylesheets"]).to eq(
        audit.summary["compiled"] + audit.summary["compile_failed"],
      )
      expect(audit.summary["compiled"]).to be >= 1
      expect(audit.summary["with_java"]).to be >= 1
      expect(audit.summary["with_xalan"]).to be >= 1
      expect(audit.summary["declared_versions"]).to include("1.0")
      expect(audit.entries.map(&:version).uniq).to all(be_a(String))

      iho = audit.entries.find do |entry|
        entry.name.end_with?("iho.specification.xsl")
      end
      expect(iho).not_to be_nil
      expect(iho.compiled?).to be(true)
      expect(iho.xalan?).to be(true)
      expect(iho.runnable_on_native_engine?).to be(false)

      expect(audit.report["digest"]).to match(/\A[0-9a-f]{64}\z/)
      expect(described_class.installed.digest).to eq(audit.digest)
    end
  end

  describe NextGraph::RuntimePath::FoPdf do
    it "summarizes the Metanorma XSL-FO 1.1 interface fixture" do
      summary = described_class.summary(fo_xml)

      expect(summary.page_masters).to eq(3)
      expect(summary.page_sequences).to eq(1)
      expect(summary.tables).to eq(1)
      expect(summary.lists).to eq(1)
      expect(summary.footnotes).to eq(1)
      expect(summary.images).to eq(1)
      expect(summary.links).to eq(1)
      expect(summary.page_number_expressions).to eq(2)
      expect(summary.markers).to eq(0)
      expect(summary.blocks).to be >= 15
      expect(summary.vendor_extensions).to eq(
        %w[fox:destination fox:shrink-to-fit],
      )
      expect(summary.writing_modes).to eq(["tb-rl"])

      report = summary.to_report
      expect(report["page_masters"]).to eq(3)
      expect(report["vendor_extensions"]).to include("fox:shrink-to-fit")
    end

    it "rejects malformed or non-FO documents with a typed error" do
      expect { described_class.summary("<not-fo/>") }
        .to raise_error(NextGraph::RuntimePath::FoPdf::Error) do |error|
          expect(error.code).to eq("mxg:runtime/invalid-fo")
        end
      expect { described_class.summary("<fo:root") }
        .to raise_error(NextGraph::RuntimePath::FoPdf::Error) do |error|
          expect(error.code).to eq("mxg:runtime/invalid-fo")
        end
    end

    it "provides the Arrolio backend and reports its absence with a typed error" do
      backend = NextGraph::RuntimePath::ArrolioFoBackend.new
      expect(backend.name).to eq(:arrolio)
      expect(described_class.backends.keys).to include(:arrolio)

      Dir.mktmpdir("mxg-fo-pdf") do |dir|
        output = File.join(dir, "document.pdf")
        if backend.available?
          result = described_class.render(fo_xml: fo_xml, output_path: output,
                                          backend: :arrolio)
          expect(result.backend).to eq("arrolio")
          expect(result.pdf.start_with?("%PDF-")).to be(true)
        else
          expect(described_class.available_backends).to be_empty
          expect do
            described_class.render(fo_xml: fo_xml, output_path: output)
          end.to raise_error(NextGraph::RuntimePath::FoPdf::Error) do |error|
            expect(error.code).to eq("mxg:runtime/backend-unavailable")
          end
          expect do
            described_class.render(fo_xml: fo_xml, output_path: output,
                                   backend: :arrolio)
          end.to raise_error(NextGraph::RuntimePath::FoPdf::Error) do |error|
            expect(error.code).to eq("mxg:runtime/backend-unavailable")
          end
          expect(File.file?(output)).to be(false)
        end
      end
    end

    it "renders the FO fixture through a registered real backend" do
      backend_class = Class.new(NextGraph::RuntimePath::FoPdf::Backend) do
        def name
          :eikogram
        end

        def render(fo_xml:, output_path:, assets_dir: nil, fonts: [])
          require "moxml"
          require "eikogram/pdf"

          context = Moxml.new(:leptris)
          document = context.parse(fo_xml)
          sequences = document.xpath(
            "//fo:page-sequence",
            { "fo" => NextGraph::RuntimePath::FO_NAMESPACE },
          ).size
          pdf = Eikogram::Pdf::Document.new
          sequences.times do
            pdf.pages.add(media_box: [0, 0, 595, 842])
          end
          File.open(output_path, "wb") do |io|
            pdf.write(nil, io: io)
          end
          [{
            "code" => "ARO-FO-003",
            "severity" => "warning",
            "message" => "vendor extension fox:shrink-to-fit passed through",
          }]
        end
      end

      Dir.mktmpdir("mxg-fo-pdf-backend") do |dir|
        described_class.register(:eikogram, backend_class.new)
        begin
          output = File.join(dir, "nested", "document.pdf")
          result = described_class.render(
            fo_xml: fo_xml, output_path: output, backend: :eikogram,
            assets_dir: dir, fonts: ["Helvetica"],
          )

          expect(result.backend).to eq("eikogram")
          expect(result.pdf_path).to eq(File.expand_path(output))
          expect(result.pdf.start_with?("%PDF-")).to be(true)
          expect(result.bytesize).to be > 0
          expect(result.pdf_sha256)
            .to eq(NextGraph::GraphCanonical.file_sha256(output))
          expect(result.report).to include(
            "backend" => "eikogram",
            "pdf_path" => File.expand_path(output),
            "pdf_sha256" => result.pdf_sha256,
          )
          expect(result.report["diagnostics"]).to eq([
            {
              "code" => "ARO-FO-003",
              "severity" => "warning",
              "message" => "vendor extension fox:shrink-to-fit passed through",
            },
          ])
          expect(described_class.available_backends.keys).to include(:eikogram)
        ensure
          described_class.unregister(:eikogram)
        end
      end
    end

    it "rejects an unknown backend and a non-backend registration" do
      Dir.mktmpdir("mxg-fo-pdf-unknown") do |dir|
        expect do
          described_class.render(fo_xml: fo_xml,
                                 output_path: File.join(dir, "x.pdf"),
                                 backend: :nope)
        end.to raise_error(NextGraph::RuntimePath::FoPdf::Error) do |error|
          expect(error.code).to eq("mxg:runtime/unknown-backend")
        end
      end
      expect { described_class.register(:bad, Object.new) }
        .to raise_error(ArgumentError, /Backend/)
    end
  end
end
