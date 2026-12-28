# frozen_string_literal: true

module NextGraph
  # The lutaml processor — the LutaML plugin family: source file → LutaML
  # model.
  class LutamlProcessor < Processor
    processor_name "lutaml"
    actions LutamlExpress, LutamlDiagram, LutamlEaXmi, LutamlEaUml,
            LutamlGmlDictionary, LutamlXsd, LutamlJsonschema, LutamlData
  end
end
