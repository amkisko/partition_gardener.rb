# An unchanged layout can hide an unfinished rebalance

## Participants

Andrei Makarov (@amkisko)

## Effects

High severity, high confidence. On f5601cc with PostgreSQL 18.1, the retry reported success while the only row remained in detached staging. The row was recoverable but invisible through the parent. This test used session locking and SQL checkpoints. It does not show that the same cut persists across a single database transaction.

Before the fix, `PlanApplier#apply!` returned on equal segment signatures before loading the checkpoint or checking staging. The original resume examples covered the detach phase using an existing plan. Here the catalog already matched a freshly computed plan.

## Reproduction

1. In a disposable database, use `PgConnection`, `:session`, `SqlRunRecordStore`, today 2026-09-09 and a one-month sliding window. Create a parent partitioned on `occurred_on date`, primary and conflict key `(id, occurred_on)`, and only a DEFAULT child.
2. Insert `(1, '2026-09-08')`. Add a statement-level BEFORE INSERT trigger to the parent that raises an exception. Run `PartitionGardener.run!` for the table. The first insert back through the parent fails after target creation.
3. Reconnect, clear the catalog cache and remove the trigger. Read the checkpoint and rebuild the plan. The phase was `segments`, the signatures matched and `changed` was false.
4. Retry through `run!`. Observe the committed parent and staging rows separately. Before and after retry, parent count was 0 and staging count was 1. The checkpoint stayed at `segments`. No error or skip was reported.

## Regression

[Recovery examples](../../spec/integration/rebalance_recovery_spec.rb) cover interrupted detach, three commit boundaries, missing staging, inconsistent records, catalog changes and cleanup. The retry now restores the original keys or stops with the evidence intact. [Operations](../operations.md#failed-or-partial-runs) describes the checks.

## Source

- [Apply and resume](../../lib/partition_gardener/plan_applier.rb), [resume tests](../../spec/integration/rebalance_resume_spec.rb)
- [Run records](../../rfcs/0011-advisory-lock-run-records.md), [keyset rebalance](../../rfcs/0010-keyset-rebalance.md)
