# frozen_string_literal: true

require "thor"
require "json"

module NextGraph
  # `mxg provenance ...` (metanorma/mxg#108): verify a build provenance
  # manifest (recompute every digest; report tampered/missing files and
  # unrecorded files under the recorded output roots) or sign one with the
  # minisign or keyless sigstore tooling.
  class ProvenanceCommand < Thor
    namespace "provenance"

    def self.exit_on_failure?
      true
    end

    desc "verify FILE",
         "Recompute the provenance manifest's digests and report changed, " \
         "missing or unrecorded files"
    option :json, type: :boolean,
                  desc: "print the verification result as JSON"
    option :base, type: :string,
                  desc: "build root the manifest's relative paths resolve against (default: the working directory)"
    def verify(file)
      path = File.expand_path(file)
      unless File.file?(path)
        raise Provenance::Error, "provenance manifest not found: #{file}"
      end
      problems = Provenance.verify(path, base: options[:base])
      if options[:json]
        puts JSON.pretty_generate(
          "path" => path, "verified" => problems.empty?,
          "problems" => problems,
        )
      else
        problems.each { |problem| puts problem }
        puts "provenance: ok" if problems.empty?
      end
      return if problems.empty?

      raise Provenance::Error,
            "provenance verification failed: #{problems.size} problem(s)"
    end

    desc "sign FILE", "Sign a provenance manifest (minisign or sigstore)"
    option :method, type: :string, required: true,
                    desc: "signing method: minisign or sigstore"
    option :key, type: :string,
                 desc: "signing key (minisign requires it; sigstore signs keylessly when omitted)"
    def sign(file)
      path = File.expand_path(file)
      unless File.file?(path)
        raise Provenance::Error, "provenance manifest not found: #{file}"
      end
      signature = Provenance.sign(
        path, method: options[:method], key: options[:key],
      )
      puts "provenance: signed (#{options[:method]}): #{signature}"
    end
  end
end
