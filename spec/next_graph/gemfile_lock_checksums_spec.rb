# frozen_string_literal: true

require "spec_helper"

RSpec.describe "Gemfile.lock CHECKSUMS" do
  let(:lock_path) { File.expand_path("../../Gemfile.lock", __dir__) }

  it "records a sha256 for every rubygems-sourced gem spec" do
    section = nil
    in_checksums = false
    gem_specs = []
    checksums = {}
    File.readlines(lock_path, chomp: true).each do |line|
      if !line.empty? && !line.start_with?(" ")
        section = line.strip
        in_checksums = section == "CHECKSUMS"
        next
      end
      if section == "GEM" && line =~ /\A    \S.* \(.+\)\z/
        gem_specs << line.strip
      elsif in_checksums && line =~ /\A  (.+?)(?: sha256=([0-9a-f]+))?\z/
        checksums[Regexp.last_match(1)] = Regexp.last_match(2)
      end
    end

    missing = gem_specs.reject do |spec|
      checksums[spec].to_s.match?(/\A[0-9a-f]{64}\z/)
    end
    expect(missing).to be_empty,
      "Gemfile.lock is missing CHECKSUMS sha256 entries for: " \
      "#{missing.join(', ')}"
  end
end
