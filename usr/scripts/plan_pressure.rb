require "json"
require "open3"
require_relative "../../lib/partition_gardener"

# Exercise the real report path against a repeatable, empty daily catalog.
class Catalog
  attr_reader :queries

  def initialize(start, days)
    @queries = 0
    @partitions = days.times.filter_map do |offset|
      day = start + offset
      next if offset % 4 == 3

      name = (offset % 4 == 1) ? "events_open_#{offset}" : day.strftime("events_%Y_%m_%d")
      {"partition_name" => name, "bound_expression" => "FOR VALUES FROM ('#{day}') TO ('#{day + 1}')"}
    end
  end

  def quote(value)
    "'#{value}'"
  end
  alias_method :quote_table_name, :quote
  alias_method :quote_column_name, :quote

  def table_exists?(_name)
    false
  end

  def execute(sql)
    @queries += 1
    return @partitions if sql.include?("bound_expression")
    return [] if sql.include?("GROUP BY")
    return [{"count" => sql.include?("events_open_") ? 1 : 0}] if sql.include?("pg_inherits")

    raise "unexpected query: #{sql}"
  end
end

def percentiles(samples)
  samples.first.keys.to_h do |name|
    values = samples.map { |sample| sample.fetch(name) }.sort
    [name, values.fetch((values.length * 0.95).ceil - 1)]
  end
end

def clock
  Process.clock_gettime(Process::CLOCK_MONOTONIC, :float_millisecond)
end

def measure(days)
  start = Date.new(2026, 1, 1)
  catalog = Catalog.new(start, days)
  PartitionGardener.configure do |config|
    config.today_resolver = -> { start }
    config.connection_resolver = -> { catalog }
  end
  config = PartitionGardener::Templates.sliding_window_daily(table_name: "events",
    partition_key_column: "occurred_on", conflict_key: %w[id occurred_on], active_days: days)
  run = lambda do
    PartitionGardener::Connection.clear_attached_partitions_cache!
    before = clock
    report = PartitionGardener.plan(config: config)
    middle = clock
    json = report.to_json
    after = clock
    raise "incomplete plan" unless report.target_segments.length == days + 1

    {plan_ms: (middle - before).round(3), render_ms: (after - middle).round(3), bytes: json.bytesize}
  end
  2.times { run.call }
  queries = catalog.queries
  cpu = Process.clock_gettime(Process::CLOCK_PROCESS_CPUTIME_ID, :float_millisecond)
  wall = clock
  samples = Array.new(10) { run.call }
  elapsed = clock - wall
  used = Process.clock_gettime(Process::CLOCK_PROCESS_CPUTIME_ID, :float_millisecond) - cpu
  percentiles(samples).merge(days: days, wall_ms: elapsed.round(3), cpu_ms: used.round(3),
    queries: (catalog.queries - queries) / samples.size)
end

def sample(days)
  darwin = RUBY_PLATFORM.include?("darwin")
  output, stats, status = Open3.capture3({"LC_ALL" => "C"}, "/usr/bin/time", darwin ? "-l" : "-v",
    RbConfig.ruby, __FILE__, "--sample", days.to_s)
  abort stats unless status.success?
  peak = if darwin
    Integer(stats[/^\s*(\d+)\s+maximum resident set size/, 1])
  else
    Integer(stats[/Maximum resident set size \(kbytes\):\s*(\d+)/, 1]) * 1024
  end
  JSON.parse(output).merge("rss_bytes" => peak)
end

LOADS = [64, 512].freeze
METRICS = %w[plan_ms render_ms bytes wall_ms cpu_ms queries rss_bytes].freeze

def propose(samples)
  LOADS.to_h do |days|
    rows = samples.select { |row| row.fetch("days") == days }
    abort "need at least three samples for #{days} days" if rows.size < 3

    limits = METRICS.to_h do |metric|
      maximum = rows.map { |row| row.fetch(metric) }.max
      [metric, (metric == "queries") ? maximum : (maximum * 1.15).ceil]
    end
    [days, limits]
  end
end

case ARGV.first
when "--self-test"
  test = percentiles((1..20).map { |i| {plan_ms: i, render_ms: 100 - i} })
  abort "bad percentiles" unless test == {plan_ms: 19, render_ms: 98}
  puts test.to_json
when "--sample"
  puts measure(Integer(ARGV.fetch(1))).to_json
when "--propose"
  puts JSON.pretty_generate(propose($stdin.each_line.map { |line| JSON.parse(line) }))
when nil, "--gate"
  limits = JSON.parse(File.read(ARGV.fetch(1))) if ARGV.first == "--gate"
  failures = []
  3.times do |index|
    loads = index.odd? ? LOADS.reverse : LOADS
    loads.each do |days|
      result = sample(days)
      puts result.to_json
      next unless limits

      METRICS.each do |metric|
        maximum = limits.fetch(days.to_s).fetch(metric)
        failures << [days, metric, result.fetch(metric), maximum] if result.fetch(metric) > maximum
      end
    end
  end
  abort failures.inspect unless failures.empty?
else
  abort "usage: plan_pressure.rb [--self-test | --gate FILE | --propose]"
end
