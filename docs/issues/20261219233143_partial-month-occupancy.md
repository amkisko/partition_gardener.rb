# Partial monthly occupancy produces overlapping or incomplete plans

## Participants

Andrei Makarov (@amkisko)

## Effects

High severity, high confidence for overlap. At f5601cc, a monthly window from 2026-09-01 to 2026-10-01 with an attached child from September 15 to October 1 produced both that child and a full September `_current`. PostgreSQL 18.1 rejected the overlap on `run!`. With a child from September 1 to 15, the target instead omitted the rest of September. DEFAULT can receive these keys. See the [separate drain defect](20261219233434_default-drain-deletes-gap-row.md).

The original `ZoneSegments` checked occupancy at bucket starts. An occupant can start later or end earlier than the next bucket boundary. The former `finish_with_high_end` appended remaining occupants without reconciling intersections.

## Regression

[Window invariants](../../spec/partition_gardener/window_invariants_spec.rb) enumerate every nonempty day-aligned subinterval of September 2026 as the only occupant. The original probe found 435 overlaps, 29 gaps and one valid result among 465 intervals for each heat setting. Both sets now pass. These counts describe the fixture only.

The examples also cover paired occupants in both input orders, MAXVALUE and duplicate target names. [Row conservation](../../spec/integration/row_conservation_spec.rb) replays partial occupation through PostgreSQL and advances the window. An existing partial occupant prevents a whole-bucket split. Fillers cover the rest of the active range.

## Source

- [Stable window contract](../../rfcs/0003-sliding-window-layout.md), [proposed occupancy rules](../../rfcs/0002-tail-slots.md)
- [Segments](../../lib/partition_gardener/layout/zone_segments.rb), [occupancy](../../lib/partition_gardener/layout/occupied_window.rb), [examples](../../spec/partition_gardener/date_range_occupied_window_spec.rb)
- PostgreSQL defines [inclusive lower and exclusive upper bounds and prohibits overlapping partitions](https://www.postgresql.org/docs/current/sql-createtable.html).
