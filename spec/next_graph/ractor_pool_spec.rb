# frozen_string_literal: true

require "spec_helper"

# The worker callables the pool runs inside its Ractors. They reference no
# outer state: a Ractor block may capture only shareable data.
module RactorPoolSpecWorker
  def self.call(item)
    item * 2
  end
end

module RactorPoolSpecTimedWorker
  def self.call(item)
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    sleep(item[:sleep])
    finished = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    { index: item[:index], started: started, finished: finished }
  end
end

module RactorPoolSpecIsolationWorker
  def self.call(item)
    if Ractor.current.equal?(Ractor.main)
      { "value" => item["value"], "ractor" => false }
    else
      raise Ractor::IsolationError, "simulated isolation failure"
    end
  end
end

module RactorPoolSpecRaisingWorker
  def self.call(item)
    raise ArgumentError, "boom #{item}" if item == 2

    item * 2
  end
end

module RactorPoolSpecUnshareableWorker
  def self.call(item)
    if item.key?("proc")
      item["proc"].call(item["value"])
    else
      item["value"] * 3
    end
  end
end

RSpec.describe NextGraph::RactorPool do
  def overlapping_peak(intervals)
    events = intervals.flat_map { |interval| [[interval[:started], 1], [interval[:finished], -1]] }
    events.sort_by! { |time, delta| [time, -delta] }
    active = 0
    peak = 0
    events.each do |_, delta|
      active += delta
      peak = active if active > peak
    end
    peak
  end

  let(:generous_budget) { 16 * 1024 * 1024 }
  let(:generous_per_worker) { 1024 * 1024 }

  it "maps items in input order with one worker as the sequential path" do
    pool = described_class.new(worker: RactorPoolSpecWorker, size: 1)
    expect(pool.map([1, 2, 3])).to eq([2, 4, 6])
    expect(pool.mode).to eq(:sequential)
    expect(pool.ractor_used?).to be(false)
    expect(pool.stats).to include("mode" => "sequential", "workers" => 0)
  end

  it "maps items in input order with several Ractor workers" do
    skip "Ractors are unavailable on this runtime" unless described_class.available?

    pool = described_class.new(worker: RactorPoolSpecWorker, size: 3,
                               per_worker_kb: generous_per_worker,
                               memory_budget_kb: generous_budget)
    expect(pool.map((1..10).to_a)).to eq((1..10).map { |value| value * 2 })
    expect(pool.mode).to eq(:parallel)
    expect(pool.ractor_used?).to be(true)
    expect(pool.stats).to include("mode" => "parallel", "items" => 10,
                                  "workers" => 3)
    expect(pool.stats["peak_rss_kb"]).to be_a(Integer).and be > 0
  end

  it "bounds concurrency to the pool size" do
    skip "Ractors are unavailable on this runtime" unless described_class.available?

    items = (0...4).map { |index| { index: index, sleep: 0.1 } }
    pool = described_class.new(worker: RactorPoolSpecTimedWorker, size: 2,
                               per_worker_kb: generous_per_worker,
                               memory_budget_kb: generous_budget)

    results = pool.map(items)

    expect(results.map { |item| item[:index] }).to eq([0, 1, 2, 3])
    peak = overlapping_peak(results)
    expect(peak).to be <= 2
    expect(peak).to eq(2)
    expect(pool.stats["workers"]).to eq(2)
  end

  it "falls back to the caller Ractor when a worker raises a Ractor error" do
    skip "Ractors are unavailable on this runtime" unless described_class.available?

    pool = described_class.new(worker: RactorPoolSpecIsolationWorker, size: 2,
                               per_worker_kb: generous_per_worker,
                               memory_budget_kb: generous_budget)
    items = [{ "value" => 1 }, { "value" => 2 }, { "value" => 3 }]

    results = pool.map(items)

    expect(results.map { |result| result["value"] }).to eq([1, 2, 3])
    expect(results).to all(include("ractor" => false))
    expect(pool.mode).to eq(:fallback)
    expect(pool.fallback?).to be(true)
    expect(pool.stats["fallback_reason"]).to include("Ractor::IsolationError")
  end

  it "propagates a non-Ractor worker error with its class and message" do
    skip "Ractors are unavailable on this runtime" unless described_class.available?

    pool = described_class.new(worker: RactorPoolSpecRaisingWorker, size: 2,
                               per_worker_kb: generous_per_worker,
                               memory_budget_kb: generous_budget)
    expect { pool.map([1, 2, 3]) }.to raise_error(ArgumentError, "boom 2")
  end

  it "runs non-shareable items on the caller Ractor and keeps input order" do
    skip "Ractors are unavailable on this runtime" unless described_class.available?

    items = [
      { "value" => 1 },
      { "value" => 2, "proc" => proc { |value| value + 10 } },
      { "value" => 3 },
    ]
    pool = described_class.new(worker: RactorPoolSpecUnshareableWorker, size: 2,
                               per_worker_kb: generous_per_worker,
                               memory_budget_kb: generous_budget)

    expect(pool.map(items)).to eq([3, 12, 9])
    expect(pool.stats["local_items"]).to eq(1)
  end

  it "disables the pool through the environment" do
    skip "Ractors are unavailable on this runtime" unless described_class.available?

    pool = described_class.new(worker: RactorPoolSpecWorker, size: 4,
                               env: { "MXG_RACTOR_WORKERS" => "0" },
                               per_worker_kb: generous_per_worker,
                               memory_budget_kb: generous_budget)
    expect(pool.map([1, 2, 3])).to eq([2, 4, 6])
    expect(pool.mode).to eq(:sequential)
    expect(pool.stats["fallback_reason"]).to include("MXG_RACTOR_WORKERS")
  end

  it "reports an explicit environment disable over runtime unavailability" do
    pool = described_class.new(worker: RactorPoolSpecWorker, available: false,
                               size: 4,
                               env: { "MXG_RACTOR_WORKERS" => "0" },
                               per_worker_kb: generous_per_worker,
                               memory_budget_kb: generous_budget)
    expect(pool.map([1, 2, 3])).to eq([2, 4, 6])
    expect(pool.mode).to eq(:sequential)
    expect(pool.stats["fallback_reason"]).to include("MXG_RACTOR_WORKERS")
  end

  it "falls back to sequential when Ractors are unavailable" do
    pool = described_class.new(worker: RactorPoolSpecWorker, available: false,
                               size: 4, per_worker_kb: generous_per_worker,
                               memory_budget_kb: generous_budget)
    expect(pool.map([1, 2, 3])).to eq([2, 4, 6])
    expect(pool.mode).to eq(:sequential)
    expect(pool.stats["fallback_reason"]).to include("Ractors unavailable")
  end

  it "runs sequentially when the memory budget is below one worker share" do
    pool = described_class.new(worker: RactorPoolSpecWorker, size: 4,
                               per_worker_kb: 1024 * 1024,
                               memory_budget_kb: 512 * 1024)
    expect(pool.map([1, 2, 3])).to eq([2, 4, 6])
    expect(pool.mode).to eq(:sequential)
    expect(pool.memory_capped?).to be(true)
    expect(pool.stats["memory_capped"]).to be(true)
  end

  it "enforces the memory budget before dispatching to Ractors" do
    skip "Ractors are unavailable on this runtime" unless described_class.available?

    pool = described_class.new(worker: RactorPoolSpecWorker, size: 2,
                               per_worker_kb: 1, memory_budget_kb: 2)
    expect(pool.map([1, 2, 3])).to eq([2, 4, 6])
    expect(pool.mode).to eq(:fallback)
    expect(pool.memory_capped?).to be(true)
    expect(pool.stats["fallback_reason"]).to include("memory budget")
  end

  it "computes the default size as min(cores, memory_budget / per_worker)" do
    expect(described_class.planned_size(
             cores: 8, memory_budget_kb: 8192 * 1024,
             per_worker_kb: 4096 * 1024,
           )).to eq(2)
    expect(described_class.planned_size(
             cores: 4, memory_budget_kb: 8192 * 1024,
             per_worker_kb: 512 * 1024,
           )).to eq(4)
    expect(described_class.planned_size(
             cores: 8, memory_budget_kb: 256 * 1024,
             per_worker_kb: 512 * 1024,
           )).to eq(1)
  end

  it "caps the pool size by the requested jobs" do
    skip "Ractors are unavailable on this runtime" unless described_class.available?

    pool = described_class.new(worker: RactorPoolSpecWorker, size: 6,
                               requested: 2, cores: 8,
                               per_worker_kb: generous_per_worker,
                               memory_budget_kb: generous_budget)
    expect(pool.size).to eq(2)
  end

  it "parses the environment worker cap" do
    expect(described_class.workers_env({ "MXG_RACTOR_WORKERS" => "0" })).to eq(0)
    expect(described_class.workers_env({ "MXG_RACTOR_WORKERS" => "auto" })).to be_nil
    expect(described_class.workers_env({ "MXG_RACTOR_WORKERS" => "3" })).to eq(3)
    expect(described_class.workers_env({})).to be_nil
  end
end
