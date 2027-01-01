# frozen_string_literal: true

module NextGraph
  # The persistent stem MathML cache directory handed to in-process
  # Metanorma compiles (Metanorma::Document::StemMathCache reads
  # METANORMA_MATH_CACHE_DIR at conversion time and is a pass-through when
  # it is unset).
  #
  # By default each workspace uses <cache_dir>/math so a build and its
  # rebuilds reuse Plurimath conversions across documents; an explicit
  # METANORMA_MATH_CACHE_DIR (a shared corpus cache root) is respected
  # unchanged. The caller's environment is restored after the compile, and
  # no directory is created until a formula conversion is cached.
  module MathCache
    ENV_KEY = "METANORMA_MATH_CACHE_DIR"

    module_function

    def dir_for(workspace, env: ENV)
      configured = env[ENV_KEY].to_s
      return configured unless configured.empty?

      File.join(workspace.cache_dir, "math")
    end

    def with_dir(workspace, env: ENV)
      previous = env[ENV_KEY]
      dir = dir_for(workspace, env: env)
      env[ENV_KEY] = dir
      yield dir
    ensure
      if previous.nil?
        env.delete(ENV_KEY)
      else
        env[ENV_KEY] = previous
      end
    end
  end
end
