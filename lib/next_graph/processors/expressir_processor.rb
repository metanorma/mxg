# frozen_string_literal: true

module NextGraph
  # The expressir processor — EXPRESS (ISO 10303-11) parser.
  class ExpressirProcessor < Processor
    processor_name "expressir"
    actions ExpressirParse, ExpressirCollection, ExpressirSchema,
            ExpressirClause, ExpressirClauses, ExpressirExport,
            ExpressirSchemaDocuments, ExpressirOwl, ExpressirJsonschema,
            ExpressirValidateClosure, ExpressirValidateLinks,
            ExpressirValidateAnchors, ExpressirValidateSvgmap,
            ExpressirValidateMappings, ExpressirValidateLoad,
            ExpressirCoverage
  end
end
