# frozen_string_literal: true

require "lutaml/model"

module NextGraph
  module Delivery
    # One unresolved cross-document eref span captured from a part's
    # rendered pages: the bibitemid, its parsed schema/entity reference
    # and the display text.
    class UnresolvedXref < Lutaml::Model::Serializable
      attribute :source_file, :string
      attribute :bibitemid, :string
      attribute :schema_ref, :string
      attribute :entity_ref, :string
      attribute :display_text, :string
      attribute :citeas, :string

      key_value do
        map "source_file", to: :source_file
        map "bibitemid", to: :bibitemid
        map "schema_ref", to: :schema_ref
        map "entity_ref", to: :entity_ref
        map "display_text", to: :display_text
        map "citeas", to: :citeas
      end
    end

    # A part's stitcher-ready bundle (bundle.json): the per-doc directory
    # name, the anchors index per rendered page (literal id= values), the
    # unresolved cross-document eref spans, the owned schema lists and the
    # build metadata from the plan.
    class Bundle < Lutaml::Model::Serializable
      include PrettyJson

      attribute :version, :integer, default: -> { 1 }
      attribute :part_dir, :string
      attribute :iso_name, :string
      attribute :source_dir, :string
      attribute :build_timestamp, :string
      attribute :build_commit, :string
      attribute :doc_id, :string
      attribute :year, :string
      attribute :doc_hash, :string
      attribute :deps_hash, :string
      attribute :input_files, :string, collection: true
      attribute :exp_files, :string, collection: true
      attribute :sections, :string, collection: true
      attribute :schema_docs, :string, collection: true
      attribute :plain_schemas, :string, collection: true
      attribute :anchors, :hash
      attribute :unresolved_xrefs, UnresolvedXref, collection: true
      attribute :errors, :hash

      key_value do
        map "version", to: :version
        map "part_dir", to: :part_dir
        map "iso_name", to: :iso_name
        map "source_dir", to: :source_dir
        map "build_timestamp", to: :build_timestamp
        map "build_commit", to: :build_commit
        map "doc_id", to: :doc_id
        map "year", to: :year
        map "doc_hash", to: :doc_hash
        map "deps_hash", to: :deps_hash
        map "input_files", to: :input_files, value_map: EMPTY
        map "exp_files", to: :exp_files, value_map: EMPTY
        map "sections", to: :sections, value_map: EMPTY
        map "schema_docs", to: :schema_docs, value_map: EMPTY
        map "plain_schemas", to: :plain_schemas, value_map: EMPTY
        map "anchors", to: :anchors, value_map: EMPTY
        map "unresolved_xrefs", to: :unresolved_xrefs, value_map: EMPTY
        map "errors", to: :errors, value_map: EMPTY
      end
    end
  end
end
