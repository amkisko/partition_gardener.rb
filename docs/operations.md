# Operations runbook

Day-to-day maintenance for partitioned tables registered with Partition Gardener. Use this page when audit warnings fire, a nightly job fails, or you need to recover a single table without rereading the whole configuration reference.

## Daily rhythm

Two maintenance postures are common. Pick one per service; do not assume every registered table needs the same cadence ([decision_flow.md](decision_flow.md#maintenance-cadence)).

### Scheduled maintenance

1. Nightly `PartitionGardener.run!` (or CLI `apply` in non-Rails environments) after business-date rollover (`today_resolver`).
2. Morning check: audit JSON for default rows, horizon, and gaps ([audit_reference.md](audit_reference.md)).
3. Alert on `RunFailed`, sustained default growth, or horizon below threshold ([monitoring.md](monitoring.md)).

### Indicator-driven maintenance

1. Scheduled read-only `audit` (hourly or daily); no `apply` on a fixed calendar unless indicators demand it.
2. Enqueue `run!` for a table when audit warnings persist: default rows, horizon below threshold, heat above split threshold, or layout gaps.
3. Same alerts as scheduled maintenance; add snapshot drift and staleness when hot paths read rollups ([partition_landscape.md](partition_landscape.md#aggregates-totals-and-snapshots)).
4. After `apply`, recompute snapshot buckets affected by high `rows_moved` before treating the incident closed.

Indicator-driven services depend on efficient bucket-keyed snapshots on hot paths so deferred maintenance does not push reporting onto full partition scans.

See [background_job.md](background_job.md) for job concurrency and [retention.md](retention.md) for archive detach and drop policy.

## Commands by situation

Read-only audit: `bundle exec partition_gardener --rails audit TABLE --pretty`

Read-only layout diff: `bundle exec partition_gardener --rails plan TABLE --pretty`

Apply one table: `bundle exec partition_gardener --rails apply --confirm TABLE`

Apply full registry: `bundle exec partition_gardener --rails apply --all`

Ruby dry-run: `PartitionGardener.run!(dry_run: true, table_name: "events")`

Ruby single table: `PartitionGardener.run!(table_name: "events", job_class_name: "Ops")`

Always `plan` before the first `apply` after a registry or template change. In production, prefer the scheduled job; use CLI `apply` for targeted recovery.

When a plan replaces a large child, compare the longest blocked write with the application's timeout before scheduling the run. In a [local rebalance test](issues/20261219233837_partition-maintenance-hardening.md#concurrent-writers), inserts through the parent waited even when they targeted an unchanged month. Test with your own child sizes, indexes and write patterns. Schedule a maintenance window if the application cannot tolerate the measured pauses.

## RunSummary fields

`run!` and CLI `apply` return `RunSummary` JSON (`schema_version` 1.0):

`tables[].table_name` — parent table processed.

`tables[].duration_ms` — wall time for that table.

`tables[].plan_signature` — hash of target segments; changes when layout plan changes.

`tables[].rows_moved` — rows moved during default drain and tail rebalance.

`tables[].skipped` — true when the table was not maintained.

`tables[].skip_reason` — e.g. `lock_not_acquired`, `not_partitioned`, `pg_partman`.

`errors` — messages collected when `continue_on_error` is true; run still raises `RunFailed` at end if non-empty.

Interpretation:

- `lock_not_acquired` — another worker holds the advisory lock; usually harmless if one job owns maintenance. Investigate duplicate cron or overlapping deploy hooks.
- High `rows_moved` after a quiet period — default drain catching up, or first run after cutover. Expect elevated I/O; watch replica lag ([application_contract.md](application_contract.md)).
- `errors` non-empty — at least one table failed; other tables may have completed. Fix the failing table, then rerun that table only.

## Audit warnings to actions

Full catalog: [audit_reference.md](audit_reference.md). Quick map:

default partition has N rows (N > 0) — likely inserts outside bounds, premake lag, or wrong partition key on writes. Action: `plan` then `apply`; fix application inserts; check horizon.

default partition is missing — incomplete creation migration. Action: create default child; never leave parent without default on RANGE layouts that require it.

partition horizon is X days ahead (below 30) — premake or sliding-window rebalance behind. Action: `apply`; verify `active_months` / premake settings.

A gap can be intentional between the active window and a later attached range. Compare the attached and target bounds in `plan`. Rows without a matching range stay in DEFAULT. If a month is already partly occupied, maintenance fills the uncovered active ranges and skips any whole-month archive that would overlap the existing child.

no attached tail partition extends to MAXVALUE — missing `_future` or open tail. Action: `apply`; compare `attached_segments` vs `target_segments` in plan.

attached child count is N (high catalog pressure) — too many archive months attached or manual sprawl. Action: tighten `active_months`; enable `retention_months`; review [naming.md](naming.md) for orphan children.

table is not a partitioned table — registry typo or wrong connection. Action: fix registry; point `connection_resolver` at correct database.

## Failed or partial runs

Gardener persists checkpoints in `partition_gardener_checkpoints` when `run_record_enabled` is true (default). Override the table with `run_record_table_name`.

1. Read `errors` and notifier context (`table_name`, `action`).
2. `audit TABLE` — confirm default count and gaps unchanged or worse.
3. Check `plan TABLE`. Even with `changed: false`, rows may still be in `TABLE_rebalance_staging`. Inspect the checkpoint, staging and parent keys before assuming the run finished.
4. Retry `run!(table_name: TABLE)` after resolving the original failure. A matching checkpoint can resume after the target children are in place. In session mode each source detach, transfer to staging and removal runs in one transaction. Allow for locks lasting through that source's transfer.
5. On `OrphanedRebalanceStaging`, preserve the staging table. Check actual row locations, checkpoint phase, plan signature and catalog bounds before manual recovery. A populated staging table with no matching checkpoint blocks maintenance.

Set `continue_on_error: false` only when you want the job to stop on the first table failure.

## Check historical gaps on upgrade

If earlier maintenance could have drained a gap, identify each affected shard and half-open interval from the bounds at the time of the run. An empty DEFAULT today cannot establish whether those runs preserved rows. The fix cannot recover deleted rows.

On an isolated copy, prepare `history_keys` from an independent backup predating the suspect run or a complete change log. Account for legitimate deletes, key changes and retention through the comparison date. Use the complete unique key, including the partition key. Adapt both date filters and the table names below. Query the parent so rows that moved to another attached child still count.

```sql
BEGIN TRANSACTION ISOLATION LEVEL REPEATABLE READ READ ONLY;
WITH expected AS (
  SELECT id, occurred_on FROM history_keys
  WHERE occurred_on >= DATE '2026-10-01' AND occurred_on < DATE '2026-11-01'
), missing AS (
  SELECT id, occurred_on FROM expected
  EXCEPT
  SELECT id, occurred_on FROM events
  WHERE occurred_on >= DATE '2026-10-01' AND occurred_on < DATE '2026-11-01'
)
SELECT (SELECT count(*) FROM expected) AS historical_keys, count(*) AS missing_from_parent
FROM missing;
COMMIT;
```

If the history is unavailable, incomplete or empty, record the interval as unverified. Zero missing keys covers only the supplied history. For a positive count, inspect the missing keys privately and check staging, detached children and application changes before deciding whether to restore from backup. The difference alone cannot identify the cause.

## Retention during operations

When `retention_months` is set, gardener detaches (and optionally drops) archive children older than the cutoff after layout work. See [retention.md](retention.md) for legal hold, `retention_keep_table`, and backup checks before drop.

`retention_detach_concurrently: true` reduces lock duration on detach; requires PostgreSQL 14+ and no long transactions holding the partition.

## Index review after large layout changes

When `rows_moved` is high after rebalance, heat splits, or template upgrades, query plans may need new indexes on hot children. Review manually or run [Dexter](https://github.com/ankane/dexter) against recent workload ([related_postgres_tooling.md](related_postgres_tooling.md)). Gardener does not create indexes; `plan` / `apply` only change partition bounds and row placement.

## Sharded registries

Run maintenance per shard connection:

```ruby
ShardRecord.connected_to_all_shards do
  PartitionGardener.run!(job_class_name: self.class.name)
end
```

Or set `connection_resolver` on a shard-specific registry load. Audit and apply are per connection; there is no cross-shard summary in one CLI invocation.

## What not to do in incidents

- Do not hand-`DROP` archive children without retention policy and backup review.
- Do not attach overlapping RANGE children to fix gaps without reading `plan` output.
- Do not run two full `apply --all` jobs concurrently without concurrency limits.
- Do not disable default drain to “fix” slowness; fix bounds and inserts instead.

## Related

- [audit_reference.md](audit_reference.md) — warning and plan field reference
- [monitoring.md](monitoring.md) — metrics and alerts
- [cutover.md](cutover.md) — first-time migration and rollback
- [configuration.md](configuration.md) — registry options
- [cli.md](cli.md) — CLI flags
