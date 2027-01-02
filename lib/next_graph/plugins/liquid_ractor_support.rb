# frozen_string_literal: true

require "set"

module NextGraph
  module Plugins
    # Worker-Ractor support for Liquid, which keeps state in class
    # variables and class instance variables that a non-main Ractor may
    # not read or write:
    #
    # * Liquid::Environment#initialize builds a new StrainerTemplate
    #   subclass, whose inherited hook writes a class instance variable;
    #   a worker initializes the environment's fields over the plugin's
    #   pre-built strainer template instead.
    # * Liquid::Condition reads @@operators and @@method_literals in
    #   class methods; a worker reads the shareable operator snapshot and
    #   builds the two method literals per Ractor.
    # * Liquid::Drop.invokable_methods memoises a Set on the class; a
    #   worker computes the whitelist in Ractor-local storage.
    #
    # In the main Ractor every override delegates to Liquid itself, so
    # main-Ractor rendering is unchanged.
    module LiquidRactorSupport
      INSTALLED_KEY = :next_graph_liquid_ractor_support_installed
      DROP_CACHE_KEY = :next_graph_liquid_drop_invokable_methods
      CONDITION_LITERALS_KEY = :next_graph_liquid_condition_literals
      ENVIRONMENT_DEFAULT_KEY = :next_graph_liquid_environment_default

      # Main-Ractor setup: resolve Liquid's state now and install the
      # worker-only overrides. Safe to call more than once.
      def self.prepare!
        require "liquid"
        return true if core_ractor_seal_active?

        install_overrides!
        @standard_tags ||= Ractor.make_shareable(::Liquid::Tags::STANDARD_TAGS)
        @condition_operators ||= Ractor.make_shareable(::Liquid::Condition.operators)
        @empty_hash ||= Ractor.make_shareable(::Liquid::Const::EMPTY_HASH)
        seal_liquid_constants!
        true
      rescue StandardError, Ractor::Error
        false
      end

      # Metanorma::Compile::RactorSeal already installs worker-safe Liquid
      # environment, condition and drop overrides after it seals; do not
      # prepend ours over them (the core environment carries Metanorma's
      # i18n filters, which HTML rendering requires).
      def self.core_ractor_seal_active?
        defined?(::Metanorma::Compile::RactorSeal) &&
          ::Metanorma::Compile::RactorSeal.sealed? == true
      rescue StandardError
        false
      end

      def self.standard_tags
        @standard_tags
      end

      def self.condition_operators
        @condition_operators
      end

      def self.empty_hash
        @empty_hash
      end

      # A worker reads Liquid's read-only tables as constants; make the
      # loaded Liquid namespace shareable (tolerating values that cannot
      # be frozen, as the metanorma core seal does).
      def self.seal_liquid_constants!
        queue = [::Liquid]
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
              queue << value if value.name&.start_with?("Liquid::")
            elsif !Ractor.shareable?(value)
              begin
                Ractor.make_shareable(value)
              rescue StandardError, Ractor::Error
                nil
              end
            end
          end
        end
        true
      end

      def self.install_overrides!
        return if Ractor.current[INSTALLED_KEY]

        return unless defined?(::Liquid::Environment)

        ::Liquid::Environment.prepend(EnvironmentWorkerSeal)
        ::Liquid::Environment.singleton_class.prepend(EnvironmentSingletonWorkerSeal)
        ::Liquid::Condition.singleton_class.prepend(ConditionWorkerSeal)
        ::Liquid::Drop.singleton_class.prepend(DropWorkerSeal)
        Ractor.current[INSTALLED_KEY] = true
      end

      module EnvironmentWorkerSeal
        def initialize
          return super if ::Ractor.current.equal?(::Ractor.main)

          @tags = LiquidRactorSupport.standard_tags.dup
          @error_mode = :lax
          @strainer_template = ::Liquid::StrainerTemplate
          @exception_renderer = ->(exception) { exception }
          @file_system = ::Liquid::BlankFileSystem.new
          @default_resource_limits = LiquidRactorSupport.empty_hash
          @strainer_template_class_cache = {}
        end
      end

      module EnvironmentSingletonWorkerSeal
        def default
          return super if ::Ractor.current.equal?(::Ractor.main)

          ::Ractor.current[ENVIRONMENT_DEFAULT_KEY] ||= new
        end

        def dangerously_override(environment)
          return super if ::Ractor.current.equal?(::Ractor.main)

          previous = ::Ractor.current[ENVIRONMENT_DEFAULT_KEY]
          ::Ractor.current[ENVIRONMENT_DEFAULT_KEY] = environment
          yield
        ensure
          unless ::Ractor.current.equal?(::Ractor.main)
            ::Ractor.current[ENVIRONMENT_DEFAULT_KEY] = previous
          end
        end
      end

      module ConditionWorkerSeal
        def operators
          return super if ::Ractor.current.equal?(::Ractor.main)

          LiquidRactorSupport.condition_operators
        end

        def parse_expression(parse_context, markup, safe: false)
          return super if ::Ractor.current.equal?(::Ractor.main)

          cache = (::Ractor.current[CONDITION_LITERALS_KEY] ||= {})
          case markup
          when "blank"
            cache[:blank] ||= ::Liquid::Condition::MethodLiteral.new(:blank?, "").freeze
          when "empty"
            cache[:empty] ||= ::Liquid::Condition::MethodLiteral.new(:empty?, "").freeze
          else
            parse_context.parse_expression(markup, safe: safe)
          end
        end
      end

      module DropWorkerSeal
        def invokable_methods
          return super if ::Ractor.current.equal?(::Ractor.main)

          cache = (::Ractor.current[DROP_CACHE_KEY] ||= {})
          cache[self] ||= begin
            blacklist = ::Liquid::Drop.public_instance_methods + [:each]
            if include?(::Enumerable)
              blacklist += ::Enumerable.public_instance_methods
              blacklist -= %i[sort count first min max]
            end
            ::Set.new(([:to_liquid] + (public_instance_methods - blacklist)).map(&:to_s))
          end
        end
      end
    end
  end
end
