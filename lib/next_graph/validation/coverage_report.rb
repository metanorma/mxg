# frozen_string_literal: true

require "lutaml/model"

module NextGraph
  module Validation
    # One undocumented EXPRESS element in a coverage report.
    class CoverageElement < Lutaml::Model::Serializable
      attribute :type, :string
      attribute :name, :string

      key_value do
        map "type", to: :type
        map "name", to: :name
      end
    end

    # One file row of the expressir coverage report.
    class CoverageFileReport < Lutaml::Model::Serializable
      attribute :file, :string
      attribute :file_basename, :string
      attribute :directory, :string
      attribute :total, :integer
      attribute :documented, :integer
      attribute :undocumented, CoverageElement, collection: true
      attribute :coverage, :float
      attribute :ignored, :boolean
      attribute :matched_pattern, :string

      key_value do
        map "file", to: :file
        map "file_basename", to: :file_basename
        map "directory", to: :directory
        map "total", to: :total
        map "documented", to: :documented
        map "undocumented", to: :undocumented, value_map: EMPTY
        map "coverage", to: :coverage
        map "ignored", to: :ignored
        map "matched_pattern", to: :matched_pattern
      end
    end

    # One directory row of the expressir coverage report.
    class CoverageDirectoryReport < Lutaml::Model::Serializable
      attribute :directory, :string
      attribute :total, :integer
      attribute :documented, :integer
      attribute :undocumented, :integer
      attribute :coverage, :float
      attribute :files, :integer

      key_value do
        map "directory", to: :directory
        map "total", to: :total
        map "documented", to: :documented
        map "undocumented", to: :undocumented
        map "coverage", to: :coverage
        map "files", to: :files
      end
    end

    # The overall row of the expressir coverage report.
    class CoverageOverall < Lutaml::Model::Serializable
      attribute :total_entities, :integer
      attribute :documented_entities, :integer
      attribute :undocumented_entities, :integer
      attribute :coverage_percentage, :float
      attribute :ignored_files_count, :integer
      attribute :ignored_entities_count, :integer

      key_value do
        map "total_entities", to: :total_entities
        map "documented_entities", to: :documented_entities
        map "undocumented_entities", to: :undocumented_entities
        map "coverage_percentage", to: :coverage_percentage
        map "ignored_files_count", to: :ignored_files_count
        map "ignored_entities_count", to: :ignored_entities_count
      end
    end

    # The documentation coverage report in the `expressir coverage
    # --format=json` shape: the overall statistics, the per-file and
    # per-directory rows, and the ignored files.
    class CoverageReport < Lutaml::Model::Serializable
      include PrettyJson

      attribute :overall, CoverageOverall
      attribute :files, CoverageFileReport, collection: true
      attribute :directories, CoverageDirectoryReport, collection: true
      attribute :ignored_files, CoverageFileReport, collection: true

      key_value do
        map "overall", to: :overall
        map "files", to: :files, value_map: EMPTY
        map "directories", to: :directories, value_map: EMPTY
        map "ignored_files", to: :ignored_files
      end
    end
  end
end
