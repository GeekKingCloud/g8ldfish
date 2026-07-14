# g8ldfish Tests

The test suite uses temporary git repos, canonical ticket-schema fixtures, and stub coding-agent commands. It does not require real coding-agent or external service access.

## Layout

- `tests/unit/` covers g8ldfish core commands, orchestration, retry, cancellation, config, prompt assembly, and shared runtime behavior.
- `tests/unit/package.bats` covers npm-compatible package metadata, launcher dispatch, version parity, and tarball contents.
- `tests/unit/adapters/ticket_managers/<adapter>/` contains ticket-manager adapter contract tests and adapter-specific fixtures.
- `tests/unit/adapters/coding_agents/<adapter>/` contains coding-agent adapter launcher tests and adapter-specific fixtures.
- Shared adapter fixtures, such as the common coding-agent prompt fixture, may live one level above concrete adapter folders when every adapter test uses the same file.
- `tests/fixtures/` contains durable example data, including the sample project and `.g8ldfish.example` run fixtures.

## Unit Test Ownership

- **`unit/adapter_boundaries.bats`** — adapter namespace isolation and public adapter contract boundaries.
- **`unit/adapter_operations.bats`** — ticket-manager adapter operation request/response files, environment filtering, and prompt dispatch.
- **`unit/agent_capabilities.bats`** — coding-agent capability probing and capability contract parsing.
- **`unit/agent_contracts.bats`** — worker completion reports, prompt contracts, and required worker output shapes.
- **`unit/agent_launchers.bats`** — worker launch setup, environment exports, timeouts, and resume/session behavior.
- **`unit/agent_prompts.bats`** — worker prompt assembly and injected context.
- **`unit/agent_tasks.bats`** — run-level coding-agent tasks such as scan/spec aggregation, reports, and non-ticket agent work.
- **`unit/cancel.bats`** — project-scoped cancellation and live process cleanup.
- **`unit/check.bats`** — deterministic guidance and report generation, dependency-only collapsing, non-circular exact commands, quiet output, bounded concurrent report allocation, lock-boundary proof, adapter-error redaction, regular link-free run-artifact containment, sealed report-cache reuse, poisoned-path/main-checkout/dirty canonical Git-worktree guards, alphanumeric exact-head validation, canonical reviewed-artifact freshness, and deterministic post-fix evidence.
- **`unit/clean.bats`** — unfinished/finalized eligibility, all-active selector resolution, protection provenance, static preflight ordering, authoritative multi-run cohort boundaries, cleanup and retry preparation, archive-before-mutation ordering, branch closeout, backlog handling, and dangerous-mode guards.
- **`unit/command_lock.bats`** — project command-lock acquisition, stale-lock cleanup, and lock ownership reporting.
- **`unit/config.bats`** — config parsing, generated config templates, adapter/coding-agent routing, and timestamp settings.
- **`unit/dispatch.bats`** — top-level `g8ldfish.sh` command routing, aliases, version/help output, and wrappers.
- **`unit/example_layout.bats`** — checked-in `.g8ldfish.example` runtime layout and example artifact shape.
- **`unit/git.bats`** — branch/worktree helpers and integration-branch behavior.
- **`unit/init.bats`** — project initialization, config/example syncing, and runtime layout creation.
- **`unit/install.bats`** — installer behavior, wrappers, dependency checks, and package-managed install guards.
- **`unit/package.bats`** — npm-compatible package metadata, tarball contents, and package launcher dispatch.
- **`unit/prompts.bats`** — prompt asset presence and static prompt-library expectations.
- **`unit/recovery.bats`** — recovery analysis, repair prompts, and broken run-state handling.
- **`unit/retry.bats`** — retry cohort isolation, source integration lineage, selected-run scratch preservation, queue preparation, and fresh-run relaunch behavior.
- **`unit/run.bats`** — main orchestration loop, scheduling, worker results, verification, integration, scratch lifecycle, and summaries.
- **`unit/run_restart.bats`** — full-cohort restart restoration, selected and resumed execution scope, original-base lineage, destructive guards, meaningful local-state restoration, verified rollback, live signal handling, and interrupted-transaction recovery.
- **`unit/runtime_cleanup.bats`** — runtime temp/process residue cleanup.
- **`unit/scan.bats`** — project-context scan command behavior and source reference preservation.
- **`unit/spec.bats`** — future-state spec aggregation and preserved spec references.
- **`unit/stale_attempt_recovery.bats`** — stale worker attempt recovery before scheduling.
- **`unit/state.bats`** — run-state JSON helpers and state mutation safety.
- **`unit/style.bats`** — shell section-banner attachment, common lifecycle banner casing, and dispatcher alias alignment.
- **`unit/tickets.bats`** — canonical ticket schema, filtering, dependency ordering, and ticket-policy helpers.
- **`unit/uninstall.bats`** — uninstall behavior and command-wrapper removal.
- **`unit/update.bats`** — git/package update paths, project sync, config template sync, and install metadata.

## Common Commands

On Unix-like shells:

```bash
bats tests/unit
bats tests/unit/adapters/ticket_managers/<adapter>
bats tests/unit/adapters/coding_agents/<adapter>
```

On macOS, install modern Bash before running the suite:

```bash
brew install bash bats-core jq git
```

On Windows, prefer `bats.cmd` from the repo root so the harness uses the local Git Bash/MSYS install:

```bat
bats.cmd --print-output-on-failure tests/unit
```

## Focused Suites

For config/template changes:

```bash
bats tests/unit/config.bats tests/unit/init.bats tests/unit/update.bats
```

For package/install changes:

```bash
bats tests/unit/package.bats tests/unit/install.bats tests/unit/update.bats
```

Use direct wrapper smoke or exact `dispatch.bats --filter` cases for package entrypoint changes instead of starting with the full dispatch file on Windows.

For prompt changes, start narrow:

```bash
bats tests/unit/prompts.bats
bats tests/unit/agent_prompts.bats
bats tests/unit/adapter_operations.bats
```

If `adapter_operations.bats` is slow or times out, isolate the exact prompt or adapter-operation case with `--filter`.

For example layout changes:

```bash
bats tests/unit/example_layout.bats
```

For adapter boundary changes:

```bash
bats tests/unit/adapter_boundaries.bats
bats tests/unit/adapters/ticket_managers/<adapter>
bats tests/unit/adapters/coding_agents/<adapter>
```

## Release Confidence Pass

For local release signoff, start with focused checks that cover the release-facing surfaces most likely to regress:

These examples use the Windows `bats.cmd` wrapper; on Unix-like shells, use `bats` with the same file list.

```bash
bats.cmd --print-output-on-failure tests/unit/package.bats
bats.cmd --print-output-on-failure tests/unit/adapter_operations.bats
bats.cmd --print-output-on-failure tests/unit/agent_tasks.bats
bats.cmd --print-output-on-failure --filter "quality review|runtime|summary|timeout|retry|startup|integrates" tests/unit/run.bats
git diff --check
```

For development-role or post-worker gate changes, keep the expensive orchestration pass focused until the end:

```bash
bats.cmd --print-output-on-failure tests/unit/agent_prompts.bats
bats.cmd --print-output-on-failure tests/unit/agent_tasks.bats
bats.cmd --print-output-on-failure --filter "verification level policy|quality review|quality reviewer|independent verifier|independent verification|immutable verifier candidate|ignored verifier|shell-owned verification|already satisfied" tests/unit/run.bats
bats.cmd --print-output-on-failure --filter "resume sends a recovered candidate" tests/unit/stale_attempt_recovery.bats
bats.cmd --print-output-on-failure --filter "check ticket diagnoses one ticket|state-only independent verification" tests/unit/check.bats
bats.cmd --print-output-on-failure --filter "example worker results use the current result" tests/unit/example_layout.bats
```

These tests cover role prompt contracts, shared medium-risk gating, candidate-SHA binding, structured verdict semantics, verifier immutability, retry handoff evidence, and recovered candidates. They intentionally avoid unrelated run orchestration groups.

Treat local release confidence as the combination of focused local evidence plus GitHub Actions unit shards, package smoke, and OS smoke jobs. The filtered `run.bats` command is a representative local orchestration check, not a substitute for CI shard coverage. On Windows, do not block release only because a broad Bats command times out before producing a useful assertion; block on a reproducible failing assertion, broken package smoke, broken OS smoke, or missing workflow coverage for a Bats file.

## Fixture Rules

- Keep adapter-specific tests and fixtures under their adapter kind and adapter name.
- Keep core tests adapter-neutral unless the behavior being tested is explicitly adapter-owned.
- Keep `.g8ldfish.example` and `tests/fixtures/g8ldfish_example` aligned when changing the checked-in example run.
- CLI help and human-output expectations should stay aligned with shipped command scripts rather than temporary debug formatting.
- Progress-log tests should verify that orchestration remains visible for humans while `--quiet` suppresses logs and `--json` keeps machine-readable stdout parseable.
- CI groups package-manager install proof under `Package smoke` and native platform shell/install proof under `OS smoke`.

## Windows Notes

If Git Bash, `bats.cmd`, or a shell-backed launcher fails before a test starts with `Win32 error 5`, `CreateFileMapping`, or `couldn't create signal pipe`, treat that as a harness or process-isolation issue first. Confirm with the smallest raw Git Bash smoke check before changing product code.
