# Testing

## Commands

Full suite (parallel shards; integration specs need PostgreSQL):

```bash
make test
```

`make test` sets `INTEGRATION=1`. Without PostgreSQL, integration examples skip; unit specs still run.

Lint (RuboCop and RBS):

```bash
make lint
```

Focused runs:

```bash
bundle exec rspec spec/partition_gardener/plan_applier_spec.rb
INTEGRATION=1 bundle exec rspec spec/integration/
```

See `polyrun.yml`. Integration spec order is staged in `partition.paths_build.stages`. `make test` runs `hooks.before_suite` before specs.

## Layout

- `spec/partition_gardener/` — unit specs (planner, executor, CLI, strategies)
- `spec/integration/` — PostgreSQL maintenance workflows (skip without `INTEGRATION=1` and a live database)
- `spec/integration/support/` — database helpers and fixtures

## Guidelines

- Test plan, audit, and apply outcomes; mock connections only in unit specs.
- Integration specs require PostgreSQL; CI uses `script/create_postgres_shard_databases.sh`.
- Add or update specs before bugfixes; run `make lint && make test` before a PR.
- Coverage threshold: `config/polyrun_coverage.yml` when `POLYRUN_COVERAGE=1`.

## Maintenance invariants

The regular suite includes a bounded enumeration of day membership, disjoint ranges, unique names, occupancy order and heat selections. The database examples compare actual keys and payloads, inject errors at batch boundaries, and check retries after committed work. Run against a disposable test database. Check for skipped examples if PostgreSQL is unavailable.

```bash
bundle exec rspec spec/partition_gardener/window_invariants_spec.rb spec/partition_gardener/plan_report_spec.rb
INTEGRATION=1 bundle exec rspec spec/integration/row_conservation_spec.rb spec/integration/executor_move_spec.rb spec/integration/rebalance_recovery_spec.rb spec/integration/pg_connection_maintenance_spec.rb spec/integration/integer_window_maintenance_spec.rb spec/integration/composite_maintenance_spec.rb
```

See the [model and scope](../docs/plans/20261219233600_executable-partition-invariants.md). When an invariant fails, keep the smallest counterexample as a regression and replay database-dependent cases through the real adapter.

## Planner pressure

```bash
bundle exec ruby usr/scripts/plan_pressure.rb --self-test
bundle exec ruby usr/scripts/plan_pressure.rb > tmp/plan-samples.jsonl
bundle exec ruby usr/scripts/plan_pressure.rb --propose < tmp/plan-samples.jsonl > tmp/plan-limits.json
bundle exec ruby usr/scripts/plan_pressure.rb --gate config/plan_pressure.json
```

The probe builds and serializes reports for 64 and 512 daily buckets. Three fresh processes per load alternate order. Each warms up twice and measures ten reports. The adapter returns a synthetic empty catalog with three attached children per four days. It counts SQL executions, excluding table existence checks. No database or network is used. Stage times are nearest-rank p95 in milliseconds. Wall and process CPU cover all ten reports. RSS is the process lifetime peak from BSD or GNU `/usr/bin/time`. Bytes measure uncompressed JSON.

The checked-in ceilings are local reference values for arm64 macOS and Ruby 4.0.2. Run the self-test before measurement. The proposal requires at least three samples per load and uses the maximum times 1.15 rounded up, with exact query counts. The normal suite checks query counts independently of host speed.

On another runner class, collect fresh samples there and test its proposal with `bundle exec ruby usr/scripts/plan_pressure.rb --gate tmp/plan-limits.json` instead of gating against the macOS file. Record the runner class, Ruby version and samples together. Keep the proposal separate until ten measured changes and a successful independent gate justify adopting limits for that class.

## Rebalance contention

Use a disposable local PostgreSQL cluster. Set `PGHOST` to its absolute Unix socket directory and set `PGPORT` and `PGUSER` for that cluster. Create a dedicated database once. Each invocation creates and drops its own schema in `gardener_pressure`. Allow space for the source, staging, replacement child, temporary files and WAL.

```bash
set -e
createdb gardener_pressure
bundle exec ruby usr/scripts/rebalance_pressure.rb --self-test
for round in 1 2 3; do
  modes=(session transaction)
  if [[ $round = 2 ]]; then modes=(transaction session); fi
  for rows in 100000 1000000; do
    for mode in "${modes[@]}"; do
      /usr/bin/time -l bundle exec ruby usr/scripts/rebalance_pressure.rb "$mode" "$rows"
    done
  done
done
```

On Linux use GNU `/usr/bin/time -v` and convert peak RSS from KiB to bytes. RSS covers the Ruby process lifetime. CPU and wall time cover `run!` with the writers and observer active. CPU excludes PostgreSQL. `child_bytes` includes indexes. The original child has a composite primary key and 952 bytes of payload per row.

The probe shrinks a two-month current child to a one-month active window. Each source row moves through staging in batches of 10,000. Four connections each insert one late event through the parent into an unchanged month, then wait 10 ms after the statement returns. A 500 ms interval before maintenance supplies the reference latencies. The probe checks every original and acknowledged key and payload, including writes that finish after maintenance returns.

Compare the maximum insert latency as well as nearest-rank p95. Each writer has only one request outstanding, so a long stall can affect just four observations. `during` includes statements overlapping either boundary of the run. `peak_observed_wait_ms` is the largest age of a pending writer relation lock sampled from `pg_locks` at roughly 10 ms intervals. It can miss short waits. These observations have no timing gate. See the [local measurements](../docs/issues/20261219233837_partition-maintenance-hardening.md#concurrent-writers).
