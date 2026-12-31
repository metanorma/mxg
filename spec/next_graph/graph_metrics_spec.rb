# frozen_string_literal: true

require "spec_helper"

RSpec.describe NextGraph::GraphMetrics do
  def now
    Process.clock_gettime(Process::CLOCK_MONOTONIC)
  end

  it "samples the process RSS and refreshes on demand" do
    described_class.refresh_rss!
    sample = described_class.rss_kb
    expect(sample).to be_nil.or be_a(Integer)
    expect(sample).to be_nil.or be_positive

    refreshed = described_class.sample_rss!
    expect(refreshed).to be_nil.or be_a(Integer)
    expect(refreshed).to be_nil.or be_positive
  end

  it "caches the RSS sample instead of spawning a probe per call" do
    described_class.refresh_rss!
    described_class.rss_kb

    started = now
    200.times { described_class.rss_kb }
    elapsed = now - started

    # an uncached probe spawns ps(1) per call on macOS (seconds for 200
    # calls); the cached sample is a plain read
    expect(elapsed).to be < 0.5
  end
end
