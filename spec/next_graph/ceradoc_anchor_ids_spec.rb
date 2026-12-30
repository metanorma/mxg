# frozen_string_literal: true

require "spec_helper"
require_relative "../../lib/next_graph/ceradoc_anchor_ids"

RSpec.describe NextGraph::CeradocAnchorIds do
  def inline_anchor(id)
    Ceradoc::CoreModel::InlineElement.new(format_type: "anchor", target: id)
  end

  def text(value)
    Ceradoc::CoreModel::TextContent.new(text: value)
  end

  it "collects inline anchor targets and anchored node ids in document order" do
    document = Ceradoc::CoreModel::DocumentElement.new(
      children: [
        Ceradoc::CoreModel::HeaderElement.new(id: "_doc", title: "Doc"),
        Ceradoc::CoreModel::SectionElement.new(
          id: "sec-1", title: "Section",
          children: [
            Ceradoc::CoreModel::ParagraphBlock.new(
              id: "para-1",
              children: [
                text("see "),
                inline_anchor("inline-1"),
                Ceradoc::CoreModel::BoldElement.new(
                  children: [
                    text("bold "),
                    inline_anchor("inline-bold"),
                  ],
                ),
                Ceradoc::CoreModel::ItalicElement.new(
                  nested_elements: [inline_anchor("inline-legacy-nested")],
                ),
              ],
            ),
          ],
        ),
      ],
    )

    expect(described_class.from_document(document)).to eq(
      %w[sec-1 para-1 inline-1 inline-bold inline-legacy-nested],
    )
  end

  it "descends into lists, nested lists, table cells and definition items" do
    document = Ceradoc::CoreModel::DocumentElement.new(
      children: [
        Ceradoc::CoreModel::ListBlock.new(
          items: [
            Ceradoc::CoreModel::ListItem.new(
              id: "item-1",
              children: [text("one")],
              nested_list: Ceradoc::CoreModel::ListBlock.new(
                items: [
                  Ceradoc::CoreModel::ListItem.new(
                    id: "item-2",
                    children: [inline_anchor("nested-anchor")],
                  ),
                ],
              ),
            ),
          ],
        ),
        Ceradoc::CoreModel::Table.new(
          rows: [
            Ceradoc::CoreModel::TableRow.new(
              cells: [
                Ceradoc::CoreModel::TableCell.new(
                  id: "cell-1",
                  children: [inline_anchor("cell-anchor")],
                ),
              ],
            ),
          ],
        ),
        Ceradoc::CoreModel::DefinitionList.new(
          items: [
            Ceradoc::CoreModel::DefinitionItem.new(
              term: "term",
              attached_children: [
                Ceradoc::CoreModel::ParagraphBlock.new(
                  id: "def-para",
                  children: [inline_anchor("def-anchor")],
                ),
              ],
            ),
          ],
        ),
      ],
    )

    expect(described_class.from_document(document)).to eq(
      %w[item-1 item-2 nested-anchor cell-1 cell-anchor def-para def-anchor],
    )
  end

  it "deduplicates anchor ids and keeps the first-seen order" do
    document = Ceradoc::CoreModel::DocumentElement.new(
      children: [
        Ceradoc::CoreModel::ParagraphBlock.new(
          id: "dup",
          children: [
            inline_anchor("inline-1"),
            inline_anchor("inline-1"),
          ],
        ),
        Ceradoc::CoreModel::ParagraphBlock.new(
          children: [inline_anchor("dup")],
        ),
      ],
    )

    expect(described_class.from_document(document)).to eq(%w[dup inline-1])
  end

  it "skips the generated document title id" do
    document = Ceradoc::CoreModel::DocumentElement.new(
      children: [
        Ceradoc::CoreModel::HeaderElement.new(id: "_doc_title", title: "Doc"),
      ],
    )

    expect(described_class.from_document(document)).to eq([])
  end

  it "reads the anchors of a parsed CoreModel document" do
    document = Ceradoc.parse(
      "= Doc\n\n== Section One\n\n[[block-anchor]]\nA paragraph.\n",
      format: :asciidoc,
    )

    expect(described_class.from_document(document)).to eq(
      %w[_section_one block-anchor],
    )
  end

  it "descends into section title inline children when the model carries them" do
    unless Ceradoc::CoreModel::SectionElement.method_defined?(:title_children)
      skip "CoreModel SectionElement has no title_children"
    end

    document = Ceradoc::CoreModel::DocumentElement.new(
      children: [
        Ceradoc::CoreModel::SectionElement.new(
          id: "sec-1", title: "Sec",
          title_children: [inline_anchor("title-anchor")],
        ),
      ],
    )

    expect(described_class.from_document(document)).to eq(
      %w[sec-1 title-anchor],
    )
  end
end
