# frozen_string_literal: true

require "lutaml/model"

module NextGraph
  # The build invocation flags (metanorma/mxg#108 build-flag parity with
  # Suma's `build` options): compile vs skip compile, the schema-doc output
  # formats, the generated all-schemas manifest path, Metanorma validation
  # and unresolved-eref markers, the export worker count, the incremental
  # plan and provenance/signing.
  #
  # One typed value is handed to Build and carried on the GraphWorkspace,
  # so the compile actions read the flags without re-parsing options.
  class BuildOptions < Lutaml::Model::Serializable
    DEFAULT_COMPILE_EXTENSIONS = %i[html xml].freeze

    attribute :compile, :boolean, default: true
    attribute :frontend, :string, default: "model"
    attribute :ext, :string
    attribute :schemas_all_path, :string
    attribute :no_valid, :boolean, default: false
    attribute :unresolved_eref_markers, :boolean, default: false
    attribute :jobs, :integer
    attribute :incremental, :boolean, default: false
    attribute :state_file, :string
    attribute :provenance, :string
    attribute :sign, :string
    attribute :sign_key, :string

    key_value do
      map "compile", to: :compile
      map "frontend", to: :frontend
      map "ext", to: :ext
      map "schemas_all_path", to: :schemas_all_path
      map "no_valid", to: :no_valid
      map "unresolved_eref_markers", to: :unresolved_eref_markers
      map "jobs", to: :jobs
      map "incremental", to: :incremental
      map "state_file", to: :state_file
      map "provenance", to: :provenance
      map "sign", to: :sign
      map "sign_key", to: :sign_key
    end

    def compile?
      compile != false
    end

    # the Metanorma compile front end (ceradoc model front end by default;
    # "legacy" selects the retired Asciidoctor path)
    def frontend_name
      value = frontend.to_s.strip
      value.empty? ? "model" : value
    end

    def no_valid?
      no_valid == true
    end

    def unresolved_eref_markers?
      unresolved_eref_markers == true
    end

    def incremental?
      incremental == true
    end

    # The compile extension keys: the comma-separated --ext override, or
    # the html+xml default pair.
    def compile_extensions
      list = ext.to_s.split(",")
                .map { |value| value.strip.downcase }
                .reject(&:empty?)
                .map(&:to_sym)
      list.empty? ? DEFAULT_COMPILE_EXTENSIONS.dup : list
    end
  end
end
