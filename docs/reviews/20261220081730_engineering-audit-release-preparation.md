# Engineering audit and release preparation

## Participants

Andrei Makarov (@amkisko)

## Decisions

- Continue on `main`. Do not switch branch. Do not commit, tag, push, or publish in this session.
- Cut patch release version 0.3.11 for the partition-maintenance row-preservation and recovery fixes. Set the CHANGELOG heading date to 2026-12-20.
- Skip planned-release milestone collection. This tree ships patch versions on `main`.
- Re-check lint, executable coverage, workflow YAML parse, package boundaries, planner pressure, and cold-require cost after the cut.

## Effects

- Bump `PartitionGardener::VERSION` and path-gem lockfiles to 0.3.11. Move the Unreleased bullets under `## 0.3.11 (2026-12-20)`.
- Commands and observed results:
  - `bundle install` completed. `bundle exec appraisal install` reported the rails72, rails8ruby34, and rails8ruby4 gemfiles satisfied.
  - `ruby usr/bin/license_audit.rb` wrote `docs/THIRD_PARTY_LICENSE_MANIFEST.tsv`. The file stayed unchanged in git.
  - `make lint`: rubocop inspected 126 files, no offenses. `bundle exec rbs validate` exited 0.
  - `INTEGRATION=1 DATABASE_URL=postgres://postgres:postgres@127.0.0.1:5432/partition_gardener_test POLYRUN_COVERAGE=1 bundle exec polyrun parallel-rspec --workers 5 --merge-failures`: 5 workers, exit 0.
  - `INTEGRATION=1 DATABASE_URL=postgres://postgres:postgres@127.0.0.1:5432/partition_gardener_test bundle exec rspec --format json --out tmp/rspec-serial.json --format progress`: 230 examples, 0 failures, 0 pending.
  - Merged coverage for `lib/` after the same reject patterns as `config/polyrun_coverage.yml`: 2400/2748 lines, 87.34 percent, minimum 85.
  - `bundle exec ruby usr/scripts/plan_pressure.rb --self-test` printed `{"plan_ms":19,"render_ms":98}`. `bundle exec ruby usr/scripts/plan_pressure.rb --gate config/plan_pressure.json` exited 0. Observed 512-day plan p95 values: 9.836, 10.764, 8.135 ms. Query counts stayed 49 at 64 days and 385 at 512 days.
  - Default require loaded 52 files under `lib/partition_gardener`. The boot contract remains `< 55`.
  - Parsed `.github/workflows/_labels.yml`, `_trunk_check.yml`, `dependency-audit.yml`, `scorecard.yml`, and `test.yml`. `git diff --check` exited 0.
  - Lockfile own-gem versions are 0.3.11. RubyGems latest is 0.3.10. Version 0.3.11 is absent from RubyGems and from local git tags.
- `ReleaseVersionCheck.require_changelog_version!` and `require_changelog_notes!` accepted 0.3.11.
- Environment: Ruby 4.0.2, Bundler 4.0.16, PostgreSQL 18.1 on arm64 macOS, local TCP 5432.
- Database-boundary mode applies to PostgreSQL maintenance DDL, DEFAULT drain, staging resume, and session-mode detach transactions. The previously recorded gap-row deletion, hidden staging after a matching layout, and partial-month overlap now have passing regressions in this suite.
- Contract mode: `UnmovedRowsRemaining#last_cursor` is a published error field. `OrphanedRebalanceStaging` stops maintenance when staging and the checkpoint disagree. Hosts should follow `docs/operations.md`.
- Application reliability: recovery after an interrupted rebalance is in this payload. Serial and parallel integration runs covered the recovery examples.
- `gem build partition_gardener.gemspec` produced `partition_gardener-0.3.11.gem`. `Gem::Package#verify` succeeded. Compressed package: 145408 bytes. Source payload: 493093 bytes across 132 packaged paths. Compressed versus uncompressed sizes are distinct quantities. Both release notes are in the package.
- Cold process measurement on macOS arm64 with `/usr/bin/time -p` and `bundle exec ruby -Ilib -e 'require "partition_gardener"'`: 0.15 user seconds, 0.05 sys seconds, 0.25 elapsed seconds. Peak RSS via `/usr/bin/time -l`: 33423360 bytes. Local smoke ceilings: 1 MiB compressed gem, 128 MiB RSS, 2 CPU seconds. Measured gem size, RSS, and user-plus-sys CPU fit those ceilings. CPU seconds are the energy proxy. Electricity use was not measured.
- `0.3.10` compressed package was 128000 bytes across 122 packaged paths. This payload adds library, spec, and docs files. The gem stays under the 1 MiB local smoke ceiling.

## Next

- Commit, tag 0.3.11, push, and publish remain operator steps. When the tree is clean, `make release` runs gem push, tag, and GitHub release.
- Hosts that ran earlier maintenance should check historical keys on upgrade. The fix cannot restore deleted rows.
- Local tests used PostgreSQL 18.1. Hosted GitHub Actions and the CI PostgreSQL 16 matrix were not executed in this session.
- The tree composes `delivery-budgets` and has no CI size or build-timing gate. Local smoke ceilings remain 1 MiB compressed gem, 128 MiB RSS, and 2 CPU seconds.
- `.github/workflows/_labels.yml` still pins `mschilde/auto-label-merge-conflicts` to commit `3fdaf1c8b3f8e5b0f88753d9cb3c9c779370b3ef` with comment `master`. That pin predates this payload.
- Scope limits: production traffic, production database size and query plans, external service retention, and co-located resource interference were not measured. Local byte and CPU results do not establish those properties.
- Product surface: CLI `plan`, `audit`, and `apply` remain the operator commands. No new screen. Learned-system and cloud-deployment modes do not apply. Privacy mode: the gem moves host table rows and does not collect person records of its own. Trace review follows local files and protocol emissions. No live customer identities or credentials were used.
- Observability stays host-owned through `RunSummary`, notifier context, and audit JSON.

## Source

- AGENTS.md
- .agents/skills/engineering-audit/SKILL.md
- .agents/skills/changelog-update/SKILL.md
- CHANGELOG.md
- Makefile
- spec/README.md
- docs/changelogs/20261220081730_cut-patch-release-0-3-11.md
- docs/changelogs/20261219235435_preserve-rows-through-rebalance.md
- docs/issues/20261219233837_partition-maintenance-hardening.md
- docs/issues/20261219233434_default-drain-deletes-gap-row.md
- docs/issues/20261219233356_unchanged-layout-skips-recovery.md
- docs/issues/20261219233143_partial-month-occupancy.md
