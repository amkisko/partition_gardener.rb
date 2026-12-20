# CHANGELOG

## Unreleased

## 0.3.11 (2026-12-20)

- Prevent maintenance from deleting the only copy of a row in `DEFAULT` when no other partition covers its key. [Check historical keys on upgrade](docs/operations.md#check-historical-gaps-on-upgrade) if earlier runs may have drained gaps. The fix cannot restore deleted rows.
- Stop partially completed batches and expose the last selected composite key through `UnmovedRowsRemaining#last_cursor`.
- Resume interrupted row moves even when `plan` reports `changed: false`. Stop for inspection if staging, the checkpoint or the attached partitions disagree.
- Keep each source partition attached if its transfer to staging fails. Allow for longer write pauses during large rebalances, even for inserts into other partitions.
- Preserve the caller's transaction during standalone PostgreSQL maintenance and allow retries after checkpoint table creation rolls back.
- Fill uncovered parts of the active date window and skip whole-month archives that would overlap existing partitions. Reject duplicate target partition names.
- Count integer bands from `active_id_lo` and exclude rows beyond the active window from the final band.
- Show current partition bounds in `plan` and `audit` immediately after maintenance and reduce catalog queries for large date windows.

## 0.3.10 (2026-11-19)

- Fix monthly premake so overlapping rows already in the default partition are moved into the new month child and attached under a parent write lock before create, instead of failing with a partition check violation

## 0.3.9 (2026-11-13)

- Make Railtie, CLI, HotSwitchConcern, and Integer duration helpers opt-in requires instead of loading them from the default `partition_gardener` require; hosts that need Rails defaults must require `partition_gardener/railtie`, and hot-switch migrations must require `partition_gardener/migration/hot_switch_concern`
- Fix register-time `partman.part_config` probe so a missing relation does not abort an open Postgres transaction (`PG::InFailedSqlTransaction` after Ruby rescued `StatementInvalid`)

## 0.3.8 (2026-11-05)

- Fix hot-switch migrations aborting with `SystemStackError` when included into `ActiveRecord::Migration` on Rails 8 (private `connection` override recursed through `DefaultStrategy`)

## 0.3.7 (2026-10-29)

- Fix rebalance resume so phase `detach` still runs detach and drain until the record advances to `segments`
- Refuse `CREATE TABLE IF NOT EXISTS … PARTITION OF` when a detached table already owns the planned child name
- Drop detached remove candidates only when they hold zero rows
- Rename hot-switch children when the live table name is a suffix of the shadow prefix (for example `p_events` → `events`)
- Repoint serial sequences after hot-switch by setting `nextval` default and `setval` on the live table
- Fail closed in `sync_delta_data` when `sync_stale_column` is missing from source or target
- Sort gap detection bounds with native `Comparable` order so integer windows are not lexicographic
- Advance `DateCalendar.add_years` through leap days via `Date#>>`
- Notify detach versus drop for archive retention when `retention_keep_table` is set
- Export and accept `active_id_lo`, `active_id_width`, `current_band_size`, and `archive_band_size` in JSON registry documents
- Align README Ruby requirement and RBS `statement_timeout` types with the gemspec

## 0.3.6 (2026-10-05)

- Store rebalance checkpoints in `partition_gardener_checkpoints` by default (previously `partition_gardener_run_records`)
- Add `run_record_table_name` so a host can keep another checkpoint table name
- Rename leftover `partition_gardener_runs` or `partition_gardener_run_records` on first use of the default table name
- Document public identifiers for partitioned rows: four contracts, Rails signed_id versus scalar primary_key, fail-closed decode ([application_contract.md](docs/application_contract.md#public-identifiers))

## 0.3.5 (2026-09-09)

- Keep attached monthly children that already cover the start of the sliding-window active range, and fill the remainder as `_open` rather than overlapping `_current`
- Start `_future` after premade months that occupy keys at or after the active window end, and skip `_future` when an occupying child already ends at MAXVALUE
- Add the RFC process (RFC 0001) and a Proposed occupancy-first contract for `_current`, `_open`, and `_future` (RFC 0002)
- Specify shipped registry, plan, CLI, layout, rebalance, lock, hot-switch, and column-align contracts as Stable RFCs 0003 through 0015

## 0.3.4 (2026-09-02)

- Align LIKE and detached children with additive parent columns before `ATTACH PARTITION`, preserving type, collation, default, and `NOT NULL` atomically. Audit warns when a managed child still lags. Set `align_child_columns: false` to fail fast instead.

## 0.3.3 (2026-08-13)

- Roll the sliding-window current partition before attaching the prior month's archive so a month rollover detaches the old current span and attaches that month as its own child
- Skip archive attach when a monthly bucket starts at or after the attached current partition lower bound
- Expand routing documentation: routing layers, recovery ladder, parent timestamp example, window sizing, global index tables, time-embedded ids, two-tier composite hints, and post-maintenance cache invalidation ([partition_landscape.md](docs/partition_landscape.md))
- Documentation audit: remove duplicate portable routing section from partition engines guide; consolidate sharded-app guidance; tighten cross-links between decision flow, application contract, and landscape docs

## 0.3.2 (2026-07-13)

- Route `HotSwitchConcern` DDL through `connection.execute` instead of `ActiveRecord::Migration#execute` so migration safety tools such as Strong Migrations do not intercept hot-switch SQL.

## 0.3.1 (2026-07-09)

- Add partition engines guide mapping portable maintenance patterns to MySQL, Oracle, SQL Server, Db2, YugabyteDB, and Aurora
- Link the new guide from decision flow, partition landscape, and related tooling docs

## 0.3.0 (2026-07-08)

- Remove `suggest_template`, `recommend`, and register-time layout reliability warnings
- Add structured branch predicates for list-split layouts so operators declare column, operator, and value instead of raw SQL fragments
- Add shorthand list-branch filters from partition key column plus branch value at registration time
- Document materialized view limits, manual per-slice patterns, and rollup table alternatives in the partition landscape guide
- Clarify Gardener maintenance scope applies to declarative partitioned tables, not materialized views

## 0.2.0 (2026-07-06)

- Add configuration, background job, and CLI guides under `docs/`
- Add `partition_gardener` CLI with `plan`, `audit`, and `apply` for dry-run planning, layout audit, and maintenance
- Add dry-run plan reports with gap detection and JSON schema export
- Add hot-switch migration helpers for zero-downtime cutover to partitioned tables
- Add layout recommendations for date partition keys
- Add per-table advisory locks during maintenance runs
- Add `continue_on_error` so one failing table does not block the rest
- Add run summaries with per-table duration, plan signature, and rows moved
- Add sliding-window retention policies with optional concurrent detach
- Add incremental rebalance and resume checkpoints after partial rebalance failure
- Add per-table statement timeouts during maintenance
- Add conflict-index verification before row moves
- Add durable run records when ActiveRecord is available
- Fix default advisory lock to transaction-scoped try-lock and skip locked tables
- Fix hash partition layouts to omit unsupported default partitions
- Fix hot-switch delta sync when there are no updatable columns
- Fix batch row moves to avoid `ON CONFLICT` stalls during rebalance

## 0.1.0 (2026-07-05)

- Initial release of PostgreSQL partition lifecycle maintenance
- Add templates for sliding-window monthly, calendar year, integer window, list split, composite, and hash layouts
- Add injectable notifier, connection, statement timeout, and today resolver
- Add Rails railtie for ActiveRecord connection defaults
