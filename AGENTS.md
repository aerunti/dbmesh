# AGENTS.md — project rules

Read the workspace-level `../../AGENTS.md` and `../../COLLABORATING.md`
(relative to the Seed workspace root) before changing code.

## Scripting standard

- Do not add new `.sh` or `.py` scripts; write Seed `.sd` scripts instead.
- Convert existing `.sh`/`.py` files when touching them, remove the old file
  and update callers/docs.
- Use `seed`/`seedc` and `seed-libs` packages (`process`, `fs`, `text`,
  `json`, `testkit`, ...); invoke external tools through argv-structured
  process APIs, never `/bin/sh -c` or `python3 -c`.
- Only `seed-lang/tools/install.sh` is a bootstrap exception; legacy
  `seed-bench/devtime/` scratch is outside the migration.
- Keep project docs/commands in sync and run `seedc --check` plus the
  affected tests before finishing.

This standard exists for portability across supported targets and to exercise
Seed itself in a wider range of real scenarios.
