# frozen_string_literal: true

require "tmpdir"
require "fileutils"
require "zip"

module NextGraph
  module Delivery
    # A published delivery artifact — an SRL / SMOL / part2 site directory
    # or the zip the CI ships — verified as it stands, without rebuilding
    # the corpus. `verify-published` semantics: an expectations-only change
    # re-verifies the last published artifact (the zip carries a `_site/`
    # prefix; a bare site directory is used as is).
    class PublishedArtifact
      class << self
        # Yield the site directory of the published artifact (extracting a
        # zip into a temporary directory that is removed afterwards).
        def with_site(artifact)
          path = File.expand_path(artifact.to_s)
          return yield(path) if File.directory?(path)

          raise Error, "published artifact not found: #{artifact}" unless
            File.file?(path)

          Dir.mktmpdir("mxg-delivery-published") do |tmp|
            extract_zip(path, tmp)
            yield(site_root(tmp))
          end
        end

        # Extract a zip into dest, skipping entries that would escape it.
        def extract_zip(path, dest)
          Zip::File.open(path) do |zip|
            zip.each do |entry|
              target = safe_target(entry.name, dest)
              next unless target

              if entry.directory?
                FileUtils.mkdir_p(target)
              else
                entry.extract(entry.name, destination_directory: dest,
                                           create_parent_directories: true)
              end
            end
          end
        rescue Zip::Error => e
          raise Error, "published artifact is not a readable zip: #{path}: #{e.message}"
        end

        private

        # The zip ships the `_site/` prefix; a bare site zip has its pages
        # at the root.
        def site_root(directory)
          nested = File.join(directory, "_site")
          File.directory?(nested) ? nested : directory
        end

        def safe_target(name, dest)
          root = File.expand_path(dest)
          target = File.expand_path(name, root)
          return nil unless target == root ||
                            target.start_with?("#{root}#{File::SEPARATOR}")

          target
        end
      end
    end
  end
end
