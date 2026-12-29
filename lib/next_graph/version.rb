# frozen_string_literal: true

module NextGraph
  # The runner engine version — recorded in build reports, lineage records
  # and lock files so a build is attributable to the engine that produced it.
  VERSION = "0.1.0"

  # The configuration schema version the loader accepts.
  SCHEMA_VERSION = "1"
end
