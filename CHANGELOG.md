# Changelog

## [1.0.0] - 2026-08-10

- Isolated implementation, research-synthesis, independent-verification, and shell-proof agents in standalone exact-commit repositories so fresh runs cannot enumerate prior run refs or objects, while retries inherit only the selected source integration state.
- Removed fetch provenance before agent launch, reset run-generated research continuity for each fresh run, limited worker scratchpad context to the assigned ticket and declared dependencies, removed coordinator-wide paths and continuity notes from worker environments, and added explicit fresh-versus-retry lineage guidance.
- Removed terminal worker, verifier, and proof repositories as soon as their evidence is durable while retaining only checkouts required for continuation, approval, or capability recovery.

- Stabilized final review on real projects with accumulated runtime history: volatile `.g8ldfish` scratch and Git object storage no longer enter the whole-project byte walk, repository metadata and integration state remain independently sealed, transient pre-launch snapshot failures use the remaining review attempts, recovered reviews allocate fresh attempt identifiers without overwriting old evidence, and containment evidence now reports only checks that actually completed.
- Made long-running orchestration execute from a private `run.sh` snapshot so updating the installed checkout cannot corrupt shell parsing during finalization.

- Removed public `scan`/`spec` commands and aliases, moved repeatable context inputs to fresh `run --scan`/`--spec`, added broad `run --backlog`, simplified retry to its source run plus authorization/output controls, and limited `clean` to history/artifact management.
- Clarified development responsibilities across orchestration: the run-level brief now acts as Technical Product Owner and Chief Architect, workers receive discipline-specific Development Specialist guidance, quality review acts as a bounded QA Lead, and independent verification acts as an immutable-candidate Verification Engineer.
- Bound medium-risk quality review and independent verification to one shared full-candidate-range decision, added exact candidate-SHA and bounded structured verdict validation, isolated shell-owned proof from verifier inspection state, rejected verifier mutations, and preserved actionable findings and closure conditions for retries.
- Added bounded autonomous repair for diagnosed acceptance and product-behavior failures, carrying validated repair context into a preserved-candidate retry before a fresh-candidate retry.
- Preserved verified integrated work when the ticket-manager completion mutation fails; `resume` now retries only adapter synchronization instead of rerunning the implementation worker.
- Hardened capability recovery by rejecting unsupported request types, capping repeated grants, and allowing tickets unaffected by a missing preflight capability to continue.
- Expanded normal failure output with plain-language statuses, automatic-attempt history, remaining obligations, reusable agent prompts, exact source-run retry commands, and collapsed dependency-only blockers while retaining technical artifacts in JSON and verbose output.
- Made `check` diagnosis and reporting fully deterministic, normalized complete issue guidance and non-circular executable commands, kept quiet mode silent, redacted raw adapter errors, and replaced the unconstrained `--fix` agent with narrowly locked final-review recovery, clean link-free Git-derived canonical worktree validation, reviewer-mutation rejection, canonical exact-commit artifact binding, fail-closed readiness persistence, bounded atomic report allocation, and structured before/after evidence.
- Sealed final-review prompts and evidence inputs, required adapter-attested read-only containment, bound review to an exact detached standalone clone, verified every tracked path directly against the trusted commit, failed closed on incomplete inventories, linked sources, Git-topology changes, packet or authoritative-tree mutation, and deferred finalized worktree cleanup until ready summary and state are durable.
- Isolated built-in Codex final review from ambient user and project config, MCP servers, hooks, rules, and plugins with an auth-only temporary home plus effective-command attestation of the documented read-only CLI flags.
- Rejected linked, out-of-root, or malformed deterministic-check artifacts and completion-report paths, verified cached report JSON and rendered content before reuse, and kept agent-authored final-review prose and absolute artifact paths out of normal run output.
- Changed `g8ldfish clean` to target unfinished and unknown runs by default, with explicit `--completed` opt-in for finalized runs and per-run interactive confirmation.
- Expanded `clean --keep` to accept repeated, comma-separated, and space-separated selectors with numeric normalization, all-active locked-snapshot `latest` resolution, harmless finalized-run retention, deduplication, all-or-nothing static preflight, and unioned protection across process, recovery, transaction, ticket, and cleanup paths.
- Split clean JSON protection provenance into protected, explicitly kept, interactively declined, and automatically excluded run ids, and constrained summary/failure-ledger candidates to the authoritative cleaned-cohort union.
- Changed clean branch closeout to delete unfinished run integration branches only after successful evidence archival while retaining finalized successful integration branches.
- Fixed clean worker branches with agent-created commits being misclassified as already satisfied, which discarded verified ticket work before integration.
- Added exact worker-base, worktree, branch, and attempt-result provenance so retries and stale recovery fail closed instead of combining mismatched evidence.
- Changed multi-commit integration to build the complete candidate in an isolated worktree before atomically advancing the integration branch.
- Preserved exited-worker handoffs until recovery records a durable outcome, while retaining same-attempt quality, verification, and integration failures without reconstructing them.
- Streamed rerun queue snapshots through `jq` input instead of command arguments so large ticket descriptions cannot exceed Windows process argument limits during planning or verification.
- Removed `retry --reset`; retry now has one evidence-preserving recovery path, while destructive scratch and branch cleanup remains an explicit `clean --dangerous` operation.
- Changed retry and clean preparation to validate ticket plans before process shutdown, bind registered workers and direct adapter runners to process identities, verify registered and unregistered process termination before queue mutation, and transactionally restore only safely compensable ticket and ledger state after failure or interruption.
- Added `run --rerun [RUN_ID|latest] --dangerous` to restore an authoritative source cohort and replay it from its captured base, defaulting to the latest run, with the original execution contract, verified compensating rollback, and write-ahead recovery for interrupted restoration.
- Expanded immutable run cohorts with exact base commits and initial Goldfish-owned ticket state so destructive rerun fails closed instead of inferring queue history.
- Added natural-language source hints for `scan --from` and `spec --from`; non-path hints are resolved by a coding-agent task into existing local files or folders before the normal validated aggregation step.
- Changed `run` to block before ticket loading when project context or spec are missing, empty, or still the shipped example, with interactive setup prompts for current-state and future-state source material.
- Added an orchestrator brief agent task before worker launches so run-level context can be compressed into a validated, advisory handoff for the selected worker.
- Added a dedicated final reevaluation retry budget with three default attempts at 300s, 420s, and 600s.
- Changed exhausted final-review infrastructure failures to report `unconfirmed` instead of making the product goal look definitively failed.
- Improved run/check output for completed ticket lists, empty fields, PR readiness, and final-review recovery guidance.
- Changed run scratch cleanup so completed runs, fresh runs, and `clean` remove disposable `runs/<id>/tmp/` data and g8ldfish-owned worktrees while preserving small run evidence.
- Changed normal `retry` to preserve selected failed-run scratch for `check` and diagnosis; `clean --dangerous` remains the explicit cleanup path.
- Fixed fresh retry runs to start from the selected run's exact integrated commit, preserving completed ticket work while rerunning only unfinished tickets and recording retry lineage in run metadata.
- Added immutable per-run ticket cohorts so retry prepares and schedules only unfinished tickets from its source cycle, including when unrelated tickets are added later.
- Added fail-closed retry lineage checks for missing source commits, ambiguous target branches, and older runs superseded by newer integrated work.
- Added `g8ldfish resume [latest|RUN_ID]` as the explicit same-run continuation command, with `awaken` and `unpause` aliases.
- Changed `g8ldfish run` to always start a fresh run and point run-id positionals to `resume`; `retry` keeps fresh-run recovery behavior.
- Fixed runtime capability preflight so large ready-ticket queues do not exceed Windows/Git Bash argument limits.
- Improved adapter-operation request context and missing ticket-manager CLI errors so Atoshell operations can resolve normal PATH-installed commands from nested coding-agent environments and fail with an actionable setup message when the CLI is unavailable.
- Hardened Atoshell adapter-operation prompts so Windows/PowerShell command resolution must select one executable instead of invoking joined candidate paths.
- Added `VERBOSE_OUTPUT=false` as the default output mode, with TTY-only coding-agent activity indicators and color-safe fixed prefixes for interactive runs.
- Reduced interactive activity-indicator flicker by keeping wait messages stable and repainting only the fish animation frame.
- Reduced non-verbose retry/run prep chatter while making retry's fresh-run launch explicit in normal output.
- Fixed ticket-cache writes so adapter `get_ticket` failures cannot leave zero-byte run ticket files behind.
- Documented the run/check/retry/rerun/clean/cancel lifecycle and clarified command-specific `--dangerous` behavior for humans and agents.

## [0.9.0] - 2026-06-22

- Added `g8` as an installed CLI alias alongside `g8ldfish` and `gf`.
- Added npm-compatible package metadata and package-manager launchers for `g8ldfish`, `goldfish`, `gf`, and `g8`.
- Added GitHub release-triggered npm publishing through trusted publishing, gated by `v*` tags that match both `package.json` and `VERSION`.
- Added package smoke coverage for npm and Bun global installs across Linux, macOS, and Windows.
- Added fish and cyberpunk subcommand aliases for the main g8ldfish command surface.
- Changed `g8ldfish spec` from flat import-only `.g8ldfish/spec.md` updates to coding-agent aggregation into `.g8ldfish/spec/spec.md`, with migration from the legacy flat file.
- Added repeated `--from` support for `g8ldfish scan` and `g8ldfish spec`; both commands now accept files or folders and pass existing canonical output back into the aggregation task for rerunnable merges.
- Added `project-context/references.json` and `spec/references.json` so scan/spec can preserve summarized paths, URLs, images, diagrams, schemas, and other non-mergeable source material without inlining binary content into worker prompts.
- Added `WORKER_TIMEOUT_FAIL_BUFFER` so in-run retries after `agent_timed_out` increase the worker soft timeout without changing ticket size.
- Added `VERIFICATION_LEVEL=medium` plus `run --verify low|medium|heavy` so post-worker review and independent verification can be skipped, risk-triggered, or required for every non-Research success before integration.
- Documented the operator happy path around `g8ldfish run`, with setup/context commands separated from recovery and maintenance commands.
- Changed the generated `BASE_BRANCH` default to `dev`.
- Changed `.g8ldfish/config.env` and adapter override loading to parse inert key/value assignments instead of executing config files as shell scripts.
- Changed malformed values for documented config keys to fail fast instead of silently falling back to defaults.
- Changed adapter-operation and worker prompts to redact project adapter override values while still showing documented override keys.
- Changed `g8ldfish update` to stop executing remote installer scripts automatically when the install is not a git checkout.
- Changed package-installed `install` and `update` paths to print npm/Bun package-manager guidance instead of mutating package-managed files.
- Changed `install.sh` to reject stray flags/arguments and use the same sparse git install shape as adjacent tools.
- Changed the default CLI install checkout from `~/.g8ldfish` to `~/g8ldfish`.
- Hardened stale worker recovery so already-integrated success results can repair state, while pre-integration worker success must recover through completion-report integration before a ticket is marked done.
- Added structured visibility for unexpected stale-attempt recovery errors.
- `g8ldfish clean` preserves non-temp failed-run evidence even when disposable `run/tmp` is locked and must be retained outside the archive.
- Replaced `g8ldfish context` with `g8ldfish scan` for coding-agent project context generation/source distillation and `g8ldfish spec --from` for future-state spec aggregation.
- Moved worker-to-worker lessons and Research-ticket summaries under `.g8ldfish/internal/worker/`, while keeping project context, spec, and the run changelog visible at `.g8ldfish/`.
- Documented and enforced Bash 4.3+ as the shell baseline so stock macOS `/bin/bash` fails fast with modern Bash install guidance instead of failing mid-command.

## Pre-release Baseline Notes - 2026-04-29

### Overview

These notes describe the original standalone execution orchestrator baseline. g8ldfish executes already-defined tickets through adapter boundaries, launches short-lived coding-agent workers, records durable run state, and keeps planning or ticket generation outside core.

### Command Surface

- `g8ldfish init` creates project-local `.g8ldfish/` runtime state with a generated, documented config template.
- `g8ldfish scan` creates execution-facing project context from the repo or supplied source material; `g8ldfish spec --from` aggregates shared future-state spec material.
- `g8ldfish run` orchestrates ready tickets, manages run/worktree state, streams progress markers, and writes JSON summaries.
- `g8ldfish retry` prepares failed, blocked, stale, approval-pending, or timeout-affected work for another run.
- `g8ldfish clean` prepares broken or abandoned run state for a fresh explicit run without launching workers.
- `g8ldfish check` reports run status, issues, evidence paths, and recommended next steps.
- `g8ldfish cancel` stops live g8ldfish worker/adapter process trees recorded for the current project without mutating tickets or archiving runs.
- `g8ldfish install`, `g8ldfish update`, `g8ldfish uninstall`, and `g8ldfish version` manage the local tool install.

### Runtime Model

- g8ldfish runs workers on the same machine and OS as the target project.
- `.g8ldfish/config.env` stores project runtime config; defaults come from `funcs/config_vars.sh` and render through the same designed template used by `.g8ldfish.example/config.env`.
- `.g8ldfish/internal/orchestrator/runs/<id>/state.json` is the per-run coordinator ledger.
- `.g8ldfish/internal/orchestrator/runs/<id>/scratchpad/` is durable cross-worker memory.
- `.g8ldfish/internal/worker/temp/` stores worker changelog, lessons, event streams, and timeout metadata before g8ldfish merges or archives them; run-scoped disposable proof caches live under `.g8ldfish/internal/orchestrator/runs/<id>/tmp/`.
- Registered process state lets retry, rerun, clean, cancel, and check reason about live or stale work.

### Adapter Model

- Ticket manager adapters live under `adapters/ticket_managers/<adapter>/`.
- Coding agent adapters live under `adapters/coding_agents/<adapter>/`.
- g8ldfish core treats `ADAPTER`, `CODING_AGENT_DEFAULT`, and discipline-specific coding-agent routes as opaque folder names and resolves them through adapter selection helpers.
- Ticket data crossing into core must use g8ldfish's canonical ticket and comment schema.
- Atoshell is supported as a command-backed ticket manager adapter without a required g8ldfish-specific config template.
- Codex, Claude, Cursor, and a documented `custom` template are available coding-agent adapter folders.

### Prompt Backbone

- Durable prompt roles now live under `prompts/worker/`, `prompts/tasks/`, `prompts/check/`, `prompts/adapter/`, and `prompts/shared/`.
- `prompts/shared/PROGRESS_MARKERS.md` remains the shared progress-marker contract.
- Shell prompt builders append runtime context only: ticket data, project context, spec, research context, adapter notes, state files, scratchpad memory, and report destinations.
- Worker, synthesis, verification, final reevaluation, recovery, and adapter-operation prompts document purpose, success criteria, and failure signals.

### Example And Test Fixtures

- `.g8ldfish.example/` includes a full static example run instead of placeholder-only runtime folders.
- `tests/fixtures/sample_project/` provides a tiny offline project used by the example run.
- `tests/fixtures/g8ldfish_example/` mirrors the example ticket data for parity checks.
- Adapter-specific tests and fixtures stay under `tests/unit/adapters/<kind>/<adapter>/`.
- `tests/README.md` documents core suites, adapter suites, fixture rules, prompt verification, and OS-specific test notes.

### Documentation And License

- `AGENTS.md` documents g8ldfish's product model, hard boundaries, worker environment, adapter contract, canonical schema, and cross-platform test guidance.
- OS-specific testing guidance is organized under Windows, macOS, and Linux subsections.
- g8ldfish is licensed under the GNU General Public License, version 3.

### Compatibility Notes

- `g8ldfish`, `goldfish`, `gf`, and `g8` are the supported CLI names.
- Legacy project-path flags on `run` are not part of the v0.9 contract; run g8ldfish from the target project root or pass project paths only to commands that document them.
- g8ldfish does not create queues, decompose tickets, bridge across operating systems, or hardcode external planning-tool runtime state into core.
