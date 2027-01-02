# frozen_string_literal: true

require "lutaml/model"

module NextGraph
  module Delivery
    # build-info.json — the merged site's build metadata (the schema the
    # wg12-ci post-receive hook reads).
    class BuildInfo < Lutaml::Model::Serializable
      include PrettyJson

      attribute :source_repo, :string
      attribute :source_commit, :string
      attribute :source_branch, :string
      attribute :build_timestamp, :string
      attribute :build_result, :string
      attribute :parts_count, :integer
      attribute :stitcher, :string

      key_value do
        map "source_repo", to: :source_repo
        map "source_commit", to: :source_commit
        map "source_branch", to: :source_branch
        map "build_timestamp", to: :build_timestamp
        map "build_result", to: :build_result
        map "parts_count", to: :parts_count
        map "stitcher", to: :stitcher
      end
    end

    # stitch_summary.json — the stitch audit record: the merged parts and
    # registry/xref counts.
    class StitchSummary < Lutaml::Model::Serializable
      include PrettyJson

      attribute :version, :integer, default: -> { 1 }
      attribute :stitch_timestamp, :string
      attribute :build_commit, :string
      attribute :inject_target, :string
      attribute :parts_stitched, :string, collection: true
      attribute :anchor_registry_size, :integer
      attribute :doc_registry_size, :integer
      attribute :xrefs_resolved, :integer
      attribute :xrefs_broken, :integer

      key_value do
        map "version", to: :version
        map "stitch_timestamp", to: :stitch_timestamp
        map "build_commit", to: :build_commit
        map "inject_target", to: :inject_target, value_map: { to: { nil: :nil } }
        map "parts_stitched", to: :parts_stitched, value_map: EMPTY
        map "anchor_registry_size", to: :anchor_registry_size
        map "doc_registry_size", to: :doc_registry_size
        map "xrefs_resolved", to: :xrefs_resolved
        map "xrefs_broken", to: :xrefs_broken
      end
    end

    # One unresolved cross-document reference found at stitch time.
    class BrokenXrefEntry < Lutaml::Model::Serializable
      attribute :source_file, :string
      attribute :bibitemid, :string
      attribute :display_text, :string

      key_value do
        map "source_file", to: :source_file
        map "bibitemid", to: :bibitemid
        map "display_text", to: :display_text
      end
    end

    # broken_xrefs.json — the broken-xref audit record (empty on success).
    class BrokenXrefs < Lutaml::Model::Serializable
      include PrettyJson

      attribute :version, :integer, default: -> { 1 }
      attribute :count, :integer
      attribute :entries, BrokenXrefEntry, collection: true

      key_value do
        map "version", to: :version
        map "count", to: :count
        map "entries", to: :entries, value_map: EMPTY
      end
    end

    # One cross-document eref span rewritten to a resolved link.
    class XrefRewriteEntry < Lutaml::Model::Serializable
      attribute :source_file, :string
      attribute :bibitemid, :string
      attribute :href, :string
      attribute :display_text, :string

      key_value do
        map "source_file", to: :source_file
        map "bibitemid", to: :bibitemid
        map "href", to: :href
        map "display_text", to: :display_text
      end
    end

    # xref_rewrite_table.json — the cross-document xref rewrite audit
    # table.
    class XrefRewriteTable < Lutaml::Model::Serializable
      include PrettyJson

      attribute :version, :integer, default: -> { 1 }
      attribute :count, :integer
      attribute :entries, XrefRewriteEntry, collection: true

      key_value do
        map "version", to: :version
        map "count", to: :count
        map "entries", to: :entries, value_map: EMPTY
      end
    end

    # One part's reorganization into the merged site.
    class ReorganizationEntry < Lutaml::Model::Serializable
      attribute :part_dir, :string
      attribute :iso_name, :string
      attribute :sections, :string, collection: true
      attribute :schema_docs, :string, collection: true
      attribute :plain_schemas, :string, collection: true

      key_value do
        map "part_dir", to: :part_dir
        map "iso_name", to: :iso_name
        map "sections", to: :sections, value_map: EMPTY
        map "schema_docs", to: :schema_docs, value_map: EMPTY
        map "plain_schemas", to: :plain_schemas, value_map: EMPTY
      end
    end

    # reorganization_log.json — the merged site's per-part reorganization
    # log: every part directory and the sections/shared attachments merged
    # into the site.
    class ReorganizationLog < Lutaml::Model::Serializable
      include PrettyJson

      attribute :version, :integer, default: -> { 1 }
      attribute :entries, ReorganizationEntry, collection: true

      key_value do
        map "version", to: :version
        map "entries", to: :entries, value_map: EMPTY
      end
    end
  end
end
