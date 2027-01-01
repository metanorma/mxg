# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "tmpdir"

RSpec.describe NextGraph::Plugins::LiquidRactorSupport do
  it "renders the yaml2text structured-text directives identically in a Ractor" do
    skip "Ractors are unavailable on this runtime" unless NextGraph::RactorPool.available?

    Dir.mktmpdir("mxg-liquid-ractor") do |dir|
      File.write(File.join(dir, "data.yaml"), <<~YAML)
        title: Demo table
        rows:
          - name: A
            note: alpha
          - name: B
            note: beta
      YAML
      document = File.join(dir, "document.adoc")
      File.write(document, "= Demo\n")
      source = <<~ADOC
        [yaml2text,data.yaml,table]
        ----
        *{{ table.title }}*
        {% for row in table.rows %}
        | {{ row.name }}{% if row.note %} ({{ row.note }}){% endif %}
        {% endfor %}
        ----
      ADOC

      NextGraph::Plugins.install!
      NextGraph::Plugins.prepare_ractors!

      main_output = NextGraph::Plugins.with_context(
        base_dir: dir, docfile: document,
      ) do
        NextGraph::Plugins.preprocess_source(source, "asciidoc")
      end

      worker = Ractor.new(source, dir, document) do |text, base, doc|
        NextGraph::Plugins.with_context(base_dir: base, docfile: doc) do
          NextGraph::Plugins.preprocess_source(text, "asciidoc")
        end
      end
      ractor_output = worker.value

      expect(main_output).to include("*Demo table*", "A (alpha)", "B (beta)")
      expect(main_output).not_to include("yaml2text", "{%")
      expect(ractor_output).to eq(main_output)
    end
  end
end
