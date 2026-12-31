#!/usr/bin/env ruby
# frozen_string_literal: true

# Emit provenance for a release build (metanorma/mxg#108): sha256 of the
# release inputs (the dependency lockfile, the processor/model catalogues
# and the generated configuration schemas) and outputs (the runner sources)
# plus the toolchain versions. Run in CI with MXG_PROVENANCE_SIGN=sigstore
# to sign the manifest keylessly with cosign.

$LOAD_PATH.unshift(File.expand_path("../lib", __dir__))
require "next_graph"

ROOT = File.expand_path("..", __dir__)

Dir.chdir(ROOT) do
  manifest_path = File.join(Dir.pwd, "provenance.json")
  NextGraph::Provenance.write(
    manifest_path,
    inputs: [
      File.join(ROOT, "Gemfile.lock"),
      File.join(ROOT, "processors.yml"),
      File.join(ROOT, "models.yml"),
      File.join(ROOT, "schemas"),
    ],
    outputs: [File.join(ROOT, "lib")],
  )

  problems = NextGraph::Provenance.verify(manifest_path)
  unless problems.empty?
    warn "release_provenance: verification failed: #{problems.join('; ')}"
    exit 1
  end
  puts "Wrote #{manifest_path}"

  sign_method = ENV.fetch("MXG_PROVENANCE_SIGN", nil)
  sign_method = nil if sign_method.to_s.empty?
  if sign_method
    sign_key = ENV.fetch("MXG_PROVENANCE_SIGN_KEY", nil)
    sign_key = nil if sign_key.to_s.empty?
    signature = NextGraph::Provenance.sign(
      manifest_path, method: sign_method, key: sign_key,
    )
    puts "Signed provenance (#{sign_method}): #{signature}"
  end
end
