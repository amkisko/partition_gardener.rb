# Preserve rows through partition maintenance

## Participants

Andrei Makarov (@amkisko)

## Decisions

Protect the only copy of each key and recover pending moves even when the target layout is already attached. Keep existing named ranges intact. Give their bounds priority over heat splits. Keep unroutable rows in DEFAULT until a destination exists.

## Effects

- Skip the final drain when DEFAULT is still attached. In the [upgrade replay](../issues/20261219233434_default-drain-deletes-gap-row.md#upgrade-replay), both lock modes preserved the gap row on a clean run. Rerunning maintenance after the old code deleted the row left the key missing.
- Lock selected source rows. When an insert skips a duplicate, delete the source row only if another physical table holds the key. Preserve values in columns such as `original` whose names match SQL aliases.
- Raise `UnmovedRowsRemaining` even if only part of the batch remains. Select `last_cursor` by ordering every cursor column in descending order.
- Check staging and the checkpoint even when the layout matches. Resume matching moves, clear a completed checkpoint after cleanup and raise `OrphanedRebalanceStaging` when required staging is missing, populated staging is inconsistent with the checkpoint or attached targets have changed since creation.
- Commit each source detach, transfer to staging and removal together in session mode. In the [concurrent writer runs](../issues/20261219233837_partition-maintenance-hardening.md#concurrent-writers), inserts into an unchanged month waited on locks in both modes. All original and acknowledged rows retained their keys and payloads.
- Keep standalone PostgreSQL maintenance inside the caller's transaction. Use savepoints for `requires_new: true` and recheck the checkpoint table after a rollback of its initial creation.
- Fill uncovered intervals around attached date ranges, reject duplicate target names and preserve gaps beyond the active window. Skip overlapping whole-month archives at rollover. Count integer bands from `active_id_lo` and exclude keys at or beyond the upper bound.
- Refresh attached bounds for each plan and audit. Reuse the catalog within a date plan to avoid per-partition attachment queries and repeated gap scans. Keep [planner measurements](../../spec/README.md#planner-pressure) separate from database lock timings.

## Next

- Cut into CHANGELOG under `## 0.3.11 (2026-12-20)`.
- Commit, tag `0.3.11`, push, and run `make release`. Hosts should [check historical keys on upgrade](../operations.md#check-historical-gaps-on-upgrade).

## Source

- [Partial-month reproduction](../issues/20261219233143_partial-month-occupancy.md) and [interrupted rebalance reproduction](../issues/20261219233356_unchanged-layout-skips-recovery.md)
- [Maintenance invariants](../../spec/README.md#maintenance-invariants) and [rebalance contention probe](../../spec/README.md#rebalance-contention)
- [Recovery steps](../operations.md#failed-or-partial-runs) and [historical key comparison](../operations.md#check-historical-gaps-on-upgrade)
