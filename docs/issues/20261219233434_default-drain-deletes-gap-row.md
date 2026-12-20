# Default drain deletes the only copy of a row in a gap

## Participants

Andrei Makarov (@amkisko)

## Effects

Critical, high confidence. Reproduced on f5601cc with PostgreSQL 18.1, a date key, no retention and no concurrent writers. A monthly plan can intentionally leave a gap between the window end and a later attached month. A row in that gap can remain in DEFAULT until the final drain.

With the layout already in place, `plan` reported the October gap and `changed: false`. In both lock modes `run!` reported one row moved, no skip and no errors. An AFTER DELETE trigger on DEFAULT recorded deletion of the October row. The parent returned only the November row. A separate control with no gap moved a September row from DEFAULT to current and kept it visible.

Before the fix, `DateRangeMaintenance#drain_remaining_default_rows!` selected keys from the window start onwards. In `Executor#execute_move_batch`, inserting through the parent routed the October row back to its source. `ON CONFLICT DO NOTHING` skipped the insert. The parent lookup in `duplicates_at_target` saw the source row itself, so `removable_rows` qualified the only copy for deletion.

## Regression

[Row conservation](../../spec/integration/row_conservation_spec.rb) reproduces the gap in both lock modes, including a second pass and an unchanged catalog. [Executor moves](../../spec/integration/executor_move_spec.rb) also covers a genuine duplicate in a separate table and a partially suppressed insert. All now pass.

## Upgrade replay

On PostgreSQL 18.1, the [upgrade comparison](../operations.md#check-historical-gaps-on-upgrade) used a separate expected-key table with the same id on October 16 and November 1. In both lock modes, f5601cc left DEFAULT empty and one of one October keys missing from the parent. Rerunning the corrected code on each damaged table still reported one missing key. Starting with both rows and running only the corrected code left one row in DEFAULT and zero missing keys. The November row cannot satisfy the October key.

No deployment history was available for comparison. Prior loss on a particular installation remains unknown.

## Source

- [Default drain](../../lib/partition_gardener/date_range_maintenance.rb), [batch SQL](../../lib/partition_gardener/executor.rb), [move tests](../../spec/integration/executor_move_spec.rb)
- [Keyset rebalance](../../rfcs/0010-keyset-rebalance.md), [high-end gaps](../../rfcs/0002-tail-slots.md)
- PostgreSQL documents [conflict handling](https://www.postgresql.org/docs/18/sql-insert.html#SQL-ON-CONFLICT), [the shared statement snapshot](https://www.postgresql.org/docs/18/queries-with.html#QUERIES-WITH-MODIFYING) and [the physical relation identified by tableoid](https://www.postgresql.org/docs/18/ddl-system-columns.html).
