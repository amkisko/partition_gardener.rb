# Prayfile picks up missing essential prayers

## Participants

Andrei Makarov

## Decisions

- Declare the catalog packages this gem tree was missing: `delivery-budgets`, `efficiency-priorities`, `usr/templates` from `docs-conventions`, and the skills `preferred-stack`, `planned-release`, `infer-conventions`, `pressure-benchmarking`, and `security-audit`.
- Pin current catalog minors on packages already in use.
- Keep `planned-release` as a skill. Compose that fragment when the tree collects work under a period label and forge milestone. This gem ships patch versions.
- Stage `library-framework` under `group :library` so it provisions with `PRAY_ENV=library` or `--env library`.
- Leave `keep-the-work`, `background-jobs`, and `durable-cache` undeclared. The published surfaces here are the gem API, CLI, and host-owned jobs. Catalog reads use a process-local memo.

## Effects

- `pray install`, `pray apply`, `pray verify`, and `pray drift` exited 0 with `pray 1.29.0`.
- Default apply wrote the new fragments, skills, and `usr/templates/note/` skeletons. `AGENTS.md` is 33735 bytes.
- `PRAY_ENV=library pray apply` rendered the library-framework fragment and skill. A later default `pray apply` removed them.

## Next

- Commit when ready. Leave `CHANGELOG.md` without a prayer-only bullet; this change is maintainer guidance.
- `0.3.11` ships the maintenance payload. Prayer and skill files stay out of the published gem.

## Source

- `Prayfile`
- `Prayfile.lock`
- `AGENTS.md`
- `usr/templates/note/`
- `.agents/skills/`
