# Changelog

## [Unreleased]

- Added `WORKER_TIMEOUT_FAIL_BUFFER` so in-run retries after `agent_timed_out` increase the worker soft timeout without changing ticket size.
- Changed the generated `BASE_BRANCH` default to `dev`.
- Changed `.goldfish/config.env` and adapter override loading to parse inert key/value assignments instead of executing config files as shell scripts.
- Changed malformed values for documented config keys to fail fast instead of silently falling back to defaults.
- Changed adapter-operation and worker prompts to redact project adapter override values while still showing documented override keys.
- Changed `goldfish update` to stop executing remote installer scripts automatically when the install is not a git checkout.
- Changed `install.sh` to reject stray flags/arguments and use the same sparse git install shape as adjacent tools.
- Hardened stale worker recovery so already-integrated success results can repair state, while pre-integration worker success must recover through completion-report integration before a ticket is marked done.
- Added structured visibility for unexpected stale-attempt recovery errors.
- `goldfish clean` preserves non-temp failed-run evidence even when disposable `run/tmp` is locked and must be retained outside the archive.
- Replaced `goldfish context` with `goldfish scan` for coding-agent project context generation/source distillation and `goldfish spec --from` for the v1.0.0 import-only future-state spec pointer.
- Moved worker-to-worker lessons and Research-ticket summaries under `.goldfish/internal/worker/`, while keeping project context, spec, and the run changelog visible at `.goldfish/`.
- Documented and enforced Bash 4.3+ as the shell baseline so stock macOS `/bin/bash` fails fast with modern Bash install guidance instead of failing mid-command.

## [1.0.0] - 2026-04-29

### Overview

Goldfish v1.0.0 is the first release baseline for the standalone execution orchestrator. Goldfish executes already-defined tickets through adapter boundaries, launches short-lived coding-agent workers, records durable run state, and keeps planning or ticket generation outside core.

### Command Surface

- `goldfish init` creates project-local `.goldfish/` runtime state with a generated, documented config template.
- `goldfish scan` creates execution-facing project context from the repo or supplied source material; `goldfish spec --from` imports the shared future-state spec pointer.
- `goldfish run` orchestrates ready tickets, manages run/worktree state, streams progress markers, and writes JSON summaries.
- `goldfish retry` prepares failed, blocked, stale, approval-pending, or timeout-affected work for another run.
- `goldfish clean` prepares broken or abandoned run state for a fresh explicit run without launching workers.
- `goldfish check` reports run status, issues, evidence paths, and recommended next steps.
- `goldfish review` dispatches a targeted worker for review feedback.
- `goldfish cancel` stops live Goldfish worker/adapter process trees recorded for the current project without mutating tickets or archiving runs.
- `goldfish install`, `goldfish update`, `goldfish uninstall`, and `goldfish version` manage the local tool install.

### Runtime Model

- Goldfish runs workers on the same machine and OS as the target project.
- `.goldfish/config.env` stores project runtime config; defaults come from `funcs/config_vars.sh` and render through the same designed template used by `.goldfish.example/config.env`.
- `.goldfish/internal/orchestrator/runs/<id>/state.json` is the per-run coordinator ledger.
- `.goldfish/internal/orchestrator/runs/<id>/scratchpad/` is durable cross-worker memory.
- `.goldfish/internal/worker/temp/` stores worker changelog, lessons, event streams, and timeout metadata before Goldfish merges or archives them; run-scoped disposable proof caches live under `.goldfish/internal/orchestrator/runs/<id>/tmp/`.
- Registered process state lets retry, reset, cancel, and check reason about live or stale work.

### Adapter Model

- Ticket manager adapters live under `adapters/ticket_managers/<adapter>/`.
- Coding agent adapters live under `adapters/coding_agents/<adapter>/`.
- Goldfish core treats `ADAPTER`, `CODING_AGENT_DEFAULT`, and discipline-specific coding-agent routes as opaque folder names and resolves them through adapter selection helpers.
- Ticket data crossing into core must use Goldfish's canonical ticket and comment schema.
- Atoshell is supported as a command-backed ticket manager adapter without a required Goldfish-specific config template.
- Codex, Claude, Cursor, and a documented `custom` template are available coding-agent adapter folders.

### Prompt Backbone

- Durable prompt roles now live under `prompts/worker/`, `prompts/tasks/`, `prompts/check/`, `prompts/adapter/`, and `prompts/shared/`.
- `prompts/shared/PROGRESS_MARKERS.md` remains the shared progress-marker contract.
- Shell prompt builders append runtime context only: ticket data, project context, spec, research context, adapter notes, state files, scratchpad memory, and report destinations.
- Worker, synthesis, verification, final reevaluation, recovery, and adapter-operation prompts document purpose, success criteria, and failure signals.

### Example And Test Fixtures

- `.goldfish.example/` includes a full static example run instead of placeholder-only runtime folders.
- `tests/fixtures/sample_project/` provides a tiny offline project used by the example run.
- `tests/fixtures/goldfish_example/` mirrors the example ticket data for parity checks.
- Adapter-specific tests and fixtures stay under `tests/unit/adapters/<kind>/<adapter>/`.
- `tests/README.md` documents core suites, adapter suites, fixture rules, prompt verification, and OS-specific test notes.

### Documentation And License

- `AGENTS.md` documents Goldfish's product model, hard boundaries, worker environment, adapter contract, canonical schema, and cross-platform test guidance.
- OS-specific testing guidance is organized under Windows, macOS, and Linux subsections.
- Goldfish ships with the GeekKingCloud proprietary software notice.

### Compatibility Notes

- `goldfish` and the short alias `gf` are the supported CLI names.
- Legacy project-path flags on `run` are not part of the v1 contract; run Goldfish from the target project root or pass project paths only to commands that document them.
- Goldfish does not create queues, decompose tickets, bridge across operating systems, or hardcode external planning-tool runtime state into core.
