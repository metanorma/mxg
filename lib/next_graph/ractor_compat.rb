# frozen_string_literal: true

module NextGraph
  # Worker-Ractor preparation for the metanorma model front end.
  #
  # Metanorma::Compile::RactorSeal publishes the core registries, but the
  # pinned core/flavor stack still leaves a few read-only constants and
  # per-Ractor caches in the model front end that a worker Ractor cannot
  # read or write. This module adds the narrow missing preparation so an
  # ISO/schema document compiles in a worker Ractor with the same output
  # as the main Ractor:
  #
  # * seals the loaded Metanorma::Document constants (ClauseTypes data and
  #   pack paths, BibliographySort data path);
  # * gives Labels and ClauseTypes per-Ractor caches in workers (their
  #   class-ivar memos cannot be written by a non-main Ractor);
  # * gives MIME::Types per-Ractor registries;
  # * gives Lutaml liquefiable models a worker-side to_liquid that uses the
  #   drop class registered in main (Lutaml's lazy registration writes
  #   class ivars a worker cannot write, which Liquid turns into
  #   "Liquid error: internal").
  #
  # Every override delegates to the original implementation in the main
  # Ractor; main-Ractor behavior is unchanged. The preparation is
  # idempotent and only runs in the main Ractor.
  module RactorCompat
    module_function

    def prepare_metanorma!
      return true unless defined?(::Ractor) && ::Ractor.current.equal?(::Ractor.main)
      return true if @prepared

      prepare_document_constants!
      prepare_labels!
      prepare_clause_types!
      prepare_mime_types!
      prepare_lutaml_liquefiable!
      @prepared = true
      true
    rescue StandardError, Ractor::Error
      false
    end

    def prepared?
      @prepared == true
    end

    # Seal the read-only Metanorma::Document constants the model front end
    # reads in workers. Only loaded namespaces are walked; no full autoload
    # sweep is done.
    def prepare_document_constants!
      return unless defined?(::Metanorma::Document)

      %w[metanorma/document/clause_types
         metanorma/document/bibliography_sort].each do |path|
        require path
      rescue LoadError
        nil
      end
      roots = [::Metanorma::Document]
      ObjectSpace.each_object(Module) do |mod|
        name = module_name(mod)
        next unless name
        next unless name == "Metanorma::Document" ||
                    name.start_with?("Metanorma::Document::")

        roots << mod
      end
      roots.uniq.each { |mod| seal_namespace_constants!(mod) }
    end

    def seal_namespace_constants!(root)
      queue = [root]
      seen = {}
      until queue.empty?
        mod = queue.shift
        next if mod.nil? || seen[mod]

        seen[mod] = true
        mod.constants(false).each do |name|
          next if mod.autoload?(name, false)

          value = begin
            mod.const_get(name, false)
          rescue NameError, LoadError
            next
          end
          if value.is_a?(Module)
            queue << value if module_name(value)&.start_with?("#{root.name}::")
          elsif !::Ractor.shareable?(value)
            begin
              ::Ractor.make_shareable(value)
            rescue StandardError, ::Ractor::Error
              nil
            end
          end
        end
      end
      true
    end

    def prepare_labels!
      return unless defined?(::Metanorma::Document) &&
                    ::Metanorma::Document.const_defined?(:Builder, false)

      require "metanorma/document/builder/labels"
      labels = ::Metanorma::Document::Builder::Labels
      pack_dirs = labels.pack_dirs.map(&:to_s)
      @labels_pack_dirs = ::Ractor.make_shareable(pack_dirs) unless pack_dirs.empty?
      mod = Module.new do
        def default
          return super if ::Ractor.current.equal?(::Ractor.main)

          store = (::Ractor.current[:next_graph_ractor_labels] ||= {})
          store[:default] ||= new
        end

        def reset!
          return super if ::Ractor.current.equal?(::Ractor.main)

          store = (::Ractor.current[:next_graph_ractor_labels] ||= {})
          store[:default] = nil
        end

        def pack_dirs
          return super if ::Ractor.current.equal?(::Ractor.main)

          store = (::Ractor.current[:next_graph_ractor_labels] ||= {})
          store[:pack_dirs] ||=
            (Array(RactorCompat.labels_pack_dirs).map(&:to_s) +
             [::Metanorma::Document::Builder::Labels::CORE_PACK_DIR]).uniq
        end

        def register_pack_dir(dir)
          return super if ::Ractor.current.equal?(::Ractor.main)

          dir = File.expand_path(dir.to_s)
          return if pack_dirs.include?(dir)

          pack_dirs << dir
          reset!
        end
      end
      labels.singleton_class.prepend(mod) unless labels.singleton_class.ancestors.include?(mod)
    end

    def labels_pack_dirs
      @labels_pack_dirs || []
    end

    def prepare_clause_types!
      return unless defined?(::Metanorma::Document) &&
                    ::Metanorma::Document.const_defined?(:ClauseTypes, false)

      clause_types = ::Metanorma::Document::ClauseTypes
      mod = Module.new do
        def default
          return super if ::Ractor.current.equal?(::Ractor.main)

          store = (::Ractor.current[:next_graph_ractor_clause_types] ||= {})
          store[:default] ||= new
        end

        def reset!
          return super if ::Ractor.current.equal?(::Ractor.main)

          store = (::Ractor.current[:next_graph_ractor_clause_types] ||= {})
          store[:default] = nil
        end
      end
      clause_types.singleton_class.prepend(mod) unless clause_types.singleton_class.ancestors.include?(mod)
    end

    def prepare_mime_types!
      require "mime/types"
      seal_namespace_constants!(::MIME::Types)
      mod = Module.new do
        def __types__
          return super if ::Ractor.current.equal?(::Ractor.main)

          ::Ractor.current[:next_graph_ractor_mime_types] ||=
            MIME::Types::Cache.load || MIME::Types::Loader.load(columnar: false)
        end

        def __instances__
          return super if ::Ractor.current.equal?(::Ractor.main)

          ::Ractor.current[:next_graph_ractor_mime_instances] ||= Set.new
        end
      end
      mod.send(:private, :__types__, :__instances__)
      mime = ::MIME::Types.singleton_class
      mime.prepend(mod) unless mime.ancestors.include?(mod)
    rescue LoadError
      nil
    end

    # Lutaml registers a Liquid drop class lazily on first #to_liquid; the
    # registration writes class ivars and defines methods on the drop
    # class, which a worker Ractor may not do. Register the loaded model
    # classes in main (their drop classes are then constants), and in a
    # worker build the drop directly without touching class ivars.
    def prepare_lutaml_liquefiable!
      return unless defined?(::Lutaml::Model::Liquefiable)

      register_lutaml_drop_classes!
      liquefiable = ::Lutaml::Model::Liquefiable
      instance_mod = Module.new do
        def to_liquid
          return super if ::Ractor.current.equal?(::Ractor.main)

          drop = self.class.base_drop_class
          drop ? drop.new(self) : super
        end
      end
      liquefiable.prepend(instance_mod) unless liquefiable.ancestors.include?(instance_mod)

      class_mod = Module.new do
        def drop_class_name
          return super if ::Ractor.current.equal?(::Ractor.main)

          name ? "#{name.split('::').last}Drop" : "Drop"
        end
      end
      methods_mod = ::Lutaml::Model::Liquefiable::ClassMethods
      methods_mod.prepend(class_mod) unless methods_mod.ancestors.include?(class_mod)
    end

    def register_lutaml_drop_classes!
      ObjectSpace.each_object(Class) do |klass|
        name = klass.name
        next unless name
        next unless name.start_with?("Relaton::") || name.start_with?("Metanorma::")
        next unless klass.ancestors.include?(::Lutaml::Model::Liquefiable)
        next unless klass.respond_to?(:to_liquid_class)

        klass.to_liquid_class
      rescue StandardError
        nil
      end
    end

    def module_name(mod)
      mod.name
    rescue StandardError
      nil
    end
  end
end
