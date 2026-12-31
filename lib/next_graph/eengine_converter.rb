# frozen_string_literal: true

module NextGraph
  # Converts eengine comparison XML to an Expressir::Changes::SchemaChange
  # model (the `.changes.yaml` intermediate). Pure converter: it takes the
  # XML content as a string (no I/O).
  class EengineConverter
    attr_reader :schema_name, :xml_content

    def initialize(schema_name, xml_content)
      @schema_name = schema_name
      @xml_content = xml_content
    end

    # Convert the eengine XML to a change schema, optionally appending to
    # (or replacing the version in) an existing one.
    #
    # @param version [String, Integer] version number for this change
    # @param existing_change_schema [Expressir::Changes::SchemaChange, nil]
    # @return [Expressir::Changes::SchemaChange]
    def convert(version:, existing_change_schema: nil)
      require "lutaml/model"
      require "expressir"
      require "expressir/changes"
      require "expressir/commands"

      Expressir::Commands::ChangesImportEengine.from_xml(
        xml_content, schema_name, version.to_i,
        existing_schema: existing_change_schema,
      )
    end
  end
end
