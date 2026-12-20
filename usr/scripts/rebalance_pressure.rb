require "json"
require "pg"
require "securerandom"
require_relative "../../lib/partition_gardener"

WRITERS = 4

def clock
  Process.clock_gettime(Process::CLOCK_MONOTONIC, :float_millisecond)
end

def latency(samples)
  ordered = samples.sort
  {count: ordered.size, p95_ms: ordered.fetch((ordered.size * 0.95).ceil - 1).round(3),
   max_ms: ordered.last.round(3)}
end

def summarize(writes, start, finish)
  before, overlapping = writes.select { |at, _| at < finish }.partition { |at, duration| at + duration <= start }
  {before: latency(before.map(&:last)), during: latency(overlapping.map(&:last))}
end

if ARGV == ["--self-test"]
  writes = (1..20).flat_map { |i| [[0, i], [100, 100 - i]] }
  result = summarize(writes + [[200, 999]], 100, 200)
  abort "incorrect latency" unless result == {before: {count: 20, p95_ms: 19, max_ms: 20},
                                             during: {count: 20, p95_ms: 98, max_ms: 99}}
  abort "missed blocked write" unless summarize([[0, 1], [90, 150]], 100, 200)[:during][:max_ms] == 150
  puts result.to_json
  exit
end

def fixture(database, rows, mode, schema)
  connection = PartitionGardener::PgConnection.new(database)
  PartitionGardener.configure do |config|
    config.schema_name = schema
    config.connection_resolver = -> { connection }
    config.advisory_lock_mode = mode
    config.run_record_store = PartitionGardener::SqlRunRecordStore.new
    config.today_resolver = -> { Date.new(2026, 9, 9) }
  end
  PartitionGardener::Registry.register_template(:sliding_window_monthly,
    table_name: "events", partition_key_column: "occurred_on", conflict_key: %w[occurred_on id], active_months: 1)
  database.exec(<<~SQL)
    CREATE TABLE events (id bigint, occurred_on date, payload text, PRIMARY KEY (occurred_on, id))
      PARTITION BY RANGE (occurred_on);
    CREATE TABLE events_default PARTITION OF events DEFAULT;
    CREATE TABLE events_2026_08 PARTITION OF events FOR VALUES FROM ('2026-08-01') TO ('2026-09-01');
    CREATE TABLE events_current PARTITION OF events FOR VALUES FROM ('2026-09-01') TO ('2026-11-01');
    INSERT INTO events SELECT id, '2026-09-09', repeat('x', 952) FROM generate_series(1, #{rows}) id;
    ANALYZE events_current;
  SQL
  database.exec("SELECT pg_total_relation_size('events_current'), pg_indexes_size('events_current')")
    .values.first.map(&:to_i)
end

def write_events(client, index, stop)
  writes = []
  until stop.closed?
    id = writes.size * WRITERS + index
    start = clock
    client.exec_params("INSERT INTO events VALUES ($1, '2026-08-09', 'late')", [id])
    writes << [start, clock - start]
    sleep 0.01
  end
  writes
end

def observe(observer, writers, stop)
  peak = 0.0
  until stop.closed?
    wait = observer.exec(<<~SQL).getvalue(0, 0)
      SELECT max(extract(epoch FROM clock_timestamp() - waitstart) * 1000)
      FROM pg_locks WHERE NOT granted AND locktype = 'relation' AND pid IN (#{writers.map(&:backend_pid).join(",")})
    SQL
    peak = [peak, wait.to_f].max
    sleep 0.01
  end
  peak.round(3)
end

def verify(database, rows, writes, start, finish)
  raise "missing concurrent client" unless writes.all? { |samples| samples.any? { |at, duration| at < finish && at + duration > start } }

  counts = writes.map(&:size)
  expected = counts.each_with_index.map { |count, index| "(#{index}, #{count})" }.join(", ")
  actual = database.exec(<<~SQL).getvalue(0, 0).to_i
    WITH expected(id, occurred_on, payload) AS (
      SELECT id, date '2026-09-09', repeat('x', 952) FROM generate_series(1, #{rows}) id
      UNION ALL
      SELECT writer + n * #{WRITERS}, date '2026-08-09', 'late'
      FROM (VALUES #{expected}) writers(writer, total), LATERAL generate_series(0, total - 1) n
    )
    SELECT count(*) FROM expected JOIN events USING (id, occurred_on, payload)
  SQL
  raise "row mismatch" unless actual == rows + counts.sum && database.exec("SELECT count(*) FROM events").getvalue(0, 0).to_i == actual
end

def measure(database, observer, writers, rows)
  stop = Queue.new
  # Each simulated client owns one connection and must finish before schema cleanup.
  # rubocop:disable ThreadSafety/NewThread
  workers = writers.each_with_index.map { |client, index| Thread.new { write_events(client, index, stop) } }
  monitor = Thread.new { observe(observer, writers, stop) }
  # rubocop:enable ThreadSafety/NewThread
  begin
    sleep 0.5
    cpu = Process.clock_gettime(Process::CLOCK_PROCESS_CPUTIME_ID, :float_millisecond)
    start = clock
    result = PartitionGardener.run!(table_name: "events", continue_on_error: false).tables.fetch(0)
    finish = clock
    cpu = Process.clock_gettime(Process::CLOCK_PROCESS_CPUTIME_ID, :float_millisecond) - cpu
  ensure
    stop.close
    (workers + [monitor]).each(&:join)
  end
  raise "incomplete rebalance" unless result.rows_moved == rows * 2 && !result.skipped

  writes = workers.map(&:value)
  verify(database, rows, writes, start, finish)
  summarize(writes.flatten(1), start, finish).merge(wall_ms: (finish - start).round(3), cpu_ms: cpu.round(3),
    peak_observed_wait_ms: monitor.value, verified_rows: rows + writes.sum(&:size))
end

mode, load = ARGV
abort "usage: rebalance_pressure.rb session|transaction 100000|1000000" unless %w[session transaction].include?(mode) && %w[100000 1000000].include?(load)
rows = Integer(load)
socket = ENV.fetch("PGHOST")
abort "use a local Unix socket" unless socket.start_with?("/") && !socket.include?(",")
schema = "pressure_#{SecureRandom.hex(8)}"
PG.connect(host: socket, dbname: "gardener_pressure") do |database|
  database.exec("SET client_min_messages = warning")
  database.exec("CREATE SCHEMA #{schema}")
  clients = []
  begin
    (WRITERS + 1).times { clients << PG.connect(host: socket, dbname: "gardener_pressure") }
    [database, *clients].each { |client| client.exec("SET search_path = #{schema}") }
    bytes, indexes = fixture(database, rows, mode.to_sym, schema)
    sample = measure(database, clients.first, clients.drop(1), rows)
    puts sample.merge(mode: mode, rows: rows, writers: WRITERS, child_bytes: bytes, index_bytes: indexes).to_json
  ensure
    clients.each(&:close)
    database.exec("DROP SCHEMA #{schema} CASCADE")
  end
end
