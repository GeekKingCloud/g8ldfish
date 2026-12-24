# g8ldfish Agent Context

This file preserves the project-specific agent contract that previously lived in the root AGENTS.md. The root AGENTS.md is now a compact index; load this file for product boundaries, workflow rules, command expectations, and project-specific operating constraints.

---

# g8ldfish Agent Contract

**For AI assistants:** See [docs/operandi/style.md](docs/operandi/style.md) for command patterns and project conventions.

This file is for coding agents working on g8ldfish itself.

## Discussion and verification boundary

- If the user asks to discuss feasibility, research behavior, or run local tests, do not make product code, docs, or test changes unless they explicitly ask for implementation.
- When verification uncovers an issue that looks worth fixing, report the finding, evidence, and proposed patch first, then wait for approval before editing.

## Product model

- Repo and product: `g8ldfish`
- Orchestrator CLI: `g8ldfish`
- Internal worker branch and scratch naming: `worker`
- g8ldfish executes already-defined tickets; planning and queue generation happen outside g8ldfish
- Ticket persistence lives behind adapter skills
- g8ldfish exchanges tickets through its canonical ticket and comment schema
- Operator happy path: after `init`, use repeatable fresh-run `--scan`/`--spec` inputs when context needs refresh, run `g8ldfish run`, read its summary, and review or merge the resulting integration branch. `clean` closes out unfinished or unknown run history before a later cycle; repeated `clean --keep latest|RUN_ID` selectors retain viable retry sources, while `--completed` explicitly includes finalized runs. `resume`, `check`, `cancel`, and `retry` remain situation-specific recovery or diagnostic commands.

## Hard boundaries

- Do not add direct knowledge of an external planning tool or its runtime files to g8ldfish core code, docs, tests, prompts, or runtime state.
- Do not add direct knowledge of adapter commands or state files to g8ldfish core. Adapter-specific execution belongs under the selected adapter folder and its guide.
- Do not define adapter-specific ticket schemas in g8ldfish core. Adapters translate into g8ldfish's canonical ticket shape before core orchestration consumes ticket data.
- Do not reintroduce cross-OS bridge behavior. g8ldfish and its workers must run on the same machine and OS as the project they operate on.
- Do not create coding-agent-owned scratch or capture folders inside g8ldfish runtime folders, adapter-owned state folders, generated runtime folders, or standalone worker repositories. Tool-owned runtime logs remain in their documented tool paths. g8ldfish-launched workers must use `ORCHESTRATOR_TEMP_ROOT` for disposable proof copies, tool homes, and capture artifacts. For ad hoc coding-agent work outside a g8ldfish worker, put disposable captures under the system temp directory and durable agent scratch under the user's agent scratch directory.

## CLI contract

- `g8ldfish init`
- `g8ldfish run [--scan SOURCE]... [--spec SOURCE]... [--backlog] [--rerun [ID|latest]] [--parallel N] [--tickets ids] [--verify low|medium|heavy] [--dangerous] [--json|-j] [--quiet|-q]`
- `g8ldfish resume [ID|latest] [--dangerous] [--json|-j] [--quiet|-q]`
- `g8ldfish retry [ID|latest] [--dangerous] [--json|-j] [--quiet|-q]`
- `g8ldfish awaken` and `g8ldfish unpause` are aliases for `g8ldfish resume`.
- `g8ldfish clean [--keep latest|RUN_ID...]... [--completed] [--dangerous] [--json|-j] [--quiet|-q]`
- `g8ldfish check [ID|latest] [--ticket ID] [--fix] [--json|-j] [--quiet|-q]`
- `g8ldfish cancel [--json|-j] [--quiet|-q]`
- `g8ldfish install`
- `g8ldfish update [--walk]`
- `g8ldfish uninstall`
- `g8ldfish version`

Use canonical command names in automation and agent instructions. The full
human-facing alias inventory lives in `README.md`.

Operator command groups:

| Group         | Commands                           | Required input                                                                                     | Main output                                                                     |
|---------------|------------------------------------|----------------------------------------------------------------------------------------------------|---------------------------------------------------------------------------------|
| Setup/context | `init`, `run --scan`, `run --spec` | Project path, adapter config, and optional source files/folders                                    | `.g8ldfish/` runtime state plus current-state and target-state context          |
| Happy path    | `run`                              | Ready tickets from the selected adapter                                                            | Integrated worker commits, run summary, PR-ready branch when all gates pass     |
| Resume        | `resume`                           | Existing run state                                                                                 | Continued scheduling inside the selected run id                                 |
| Diagnose/stop | `check`, `cancel`                  | Existing run artifacts or current project runtime state                                            | Human report/next steps, or stopped live g8ldfish processes                     |
| Retry         | `retry`                            | Failed, blocked, or approval-held source run                                                       | Preserved source evidence and a fresh run carrying integrated successes forward |
| Closeout      | `clean`                            | Eligible run state, optional retained run selectors, and explicit dangerous approval when required | Archived evidence and optionally preserved complete retry state                 |
| Tool install  | `install`, `update`, `uninstall`   | Local install target or existing checkout                                                          | Local command wrappers and updated/removed tool files                           |

Install behavior:

- `install.sh` installs g8ldfish from its canonical repository into `~/g8ldfish` by default.
- The installed command names are `g8ldfish`, the compatibility alias `goldfish`, the short alias `gf`, and the compact alias `g8`; do not add other alternate branded command names.
- On Windows/Git Bash, the installer also writes `.cmd` wrappers beside those shell launchers so PowerShell and `cmd.exe` resolve the installed commands.
- g8ldfish requires Bash 4.3 or newer. On macOS, do not rely on the stock `/bin/bash`; install modern Bash with Homebrew and put it before `/bin` in `PATH`.
- Package-manager installs are distributed through the npm-compatible `package.json` `bin` entries for `g8ldfish`, `goldfish`, `gf`, and `g8`.
- Package-installed `install` / `update` paths must print Bun/npm package-manager guidance instead of mutating package-manager-owned files.
- Package launchers use Bash through `PATH`, Windows Git Bash auto-detection, or `G8LDFISH_BASH`; do not add project-local path overrides for package tests.
- Do not add repo-source overrides or project-local paths for testing local checkouts.

Run lifecycle defaults:

- `g8ldfish run` creates the next fresh run id.
- Repeatable fresh-run `--scan` and `--spec` inputs always refresh canonical context before ticket loading, even when existing context is ready. Interactive runs ask only for missing, stale, or questionable context; non-interactive runs require valid context or supplied inputs.
- `g8ldfish run --backlog` is an explicit broad opt-in that uses adapter policy/status operations to promote every current Backlog ticket to Ready before cohort selection. Retry never broadens beyond its source cohort.
- `g8ldfish resume`, `g8ldfish resume latest`, and `g8ldfish resume <id>` resume an existing run; unknown bare positionals on `run` fail with guidance to use `resume`.
- `VERIFICATION_LEVEL` defaults to `medium`; `low` skips extra post-worker review, `medium` uses one result-aware risk decision to require both quality review and independent verification for higher-risk non-Research successes, and `heavy` requires both gates for every non-Research success before integration.
- A run is finalized only after the backlog is complete.
- The integration branch is run-scoped. `G8LDFISH_BRANCH` is a slash-free branch prefix containing only letters, numbers, dots, underscores, or hyphens. It defaults to `g8ldfish` and produces branches such as `g8ldfish_001` and `g8ldfish_002` as durable PR source branches for integrated ticket commits.
- Successful runs remove their own run-scoped `tmp/` tree and remaining g8ldfish-owned worktrees after `summary.json` is written.
- `run.sh` relaunches from a private mode-restricted script snapshot before loading orchestration modules. Long-lived runs must not continue parsing a mutable installed `run.sh`; always remove the private snapshot after the child exits.
- Failed, blocked, and incomplete runs preserve durable evidence. A worker checkout survives only when the recorded next action must continue that exact candidate, wait for approval, or wait for a capability; terminal and fresh-retry paths remove implementation, verifier, and shell-proof repositories after their evidence is durable.
- A fresh `g8ldfish run` without a run id removes scratch from previous runs before creating the next run; small evidence such as summaries, logs, results, notes, prompts, and check reports remains in place.
- Each run records its accepted Ready-ticket cohort in `ticket-cohort.json`. `g8ldfish retry` prepares only unfinished tickets from that source cohort, moves failed source-run Backlog tickets back to Ready, preserves selected run scratch for diagnosis, and then launches a fresh run from the selected run's exact integrated commit.
- Retry validates its read-only ticket plan, then stops and identity-verifies source-run workers, direct adapter runners, and project-scoped runtime processes before stale recovery or ticket mutation. Ticket status, size, failure counters, and approval holds are prepared under a recoverable transaction; rollback compensates only applied or in-flight work, refuses changes that already conflict with the recorded post-mutation state, reverifies the result, and blocks later commands when exact restoration cannot be verified. The current adapter mutation contract is compensating, not an atomic compare-and-set; adapters without conditional mutations cannot guarantee preservation of an external update that races the rollback write.
- `g8ldfish run --rerun [<id>|latest] --dangerous` restores and executes the selected source run's complete authoritative cohort, discards that run's implementation by branching from its captured base commit, and launches a new run id. A bare `--rerun` defaults to `latest`. Semantic run overrides are forbidden because rerun replays the original execution contract.
- Destructive rerun requires a valid, non-empty immutable `ticket-cohort.json` with an exact base commit. Missing, inferred, or malformed source cohorts fail before ticket mutation. Newer overlapping run evidence and malformed newer cohort snapshots also block rerun so older state cannot overwrite later execution.
- Rerun validates static eligibility before stale-attempt recovery, then validates the projected restored queue and selected dependency closure before planned mutation. Adapter restoration and compensating rollback are both verified, with `rerun.json` preserving partial-failure evidence when exact restoration cannot be confirmed.
- Rerun writes in-flight/applied ticket ids and staged source-process quarantine to `rerun.json` before advancing the restoration transaction. Signals attempt immediate rollback; later `run`, `retry`, and approved `clean` commands recover any nonterminal transaction before new work and fail closed on unverifiable rollback. `clean --dangerous` explicitly marks reviewed `partial_failure` evidence abandoned before archival so the archived artifact cannot keep gating execution.
- Rerun does not become terminal until the target `ticket-cohort.json` and `run.json` durably record its source, restored full cohort, and execution settings. Resume continues that exact recorded cohort.
- Normal `retry` launches the next fresh run id and integration branch; it does not keep mutating the selected source run id, but it must carry that run's committed integration state forward.
- Fresh-run implementation, research-synthesis, and verification agents receive standalone repositories fetched at the exact authorized base or candidate commit. Those repositories must have no remote, fetch provenance, alternates, linked common Git directory, prior run refs, or unrelated unreachable objects. Retry authorizes the selected source run's integrated commit as code state, not its historical branch namespace.
- Worker prompts may include scratchpad evidence only for the assigned ticket and its declared dependencies. Project-wide worker changelog and lesson records remain coordinator-owned and must not be injected into implementation prompts or exported as worker-readable continuity paths.
- If implementation and integration verification pass but the adapter cannot record the ticket's complete status, preserve the integrated commit as pending adapter synchronization. `resume` must prove that commit remains on the run integration branch, retry the adapter mutation, and complete the ticket without launching the implementation worker again.
- A retry source that failed before creating an integration branch and has no integrated work may use the resolved base commit. Missing integration branches for runs that record integrated work must fail before ticket mutation.
- `g8ldfish retry <id>` selects a source run id and always prepares every unfinished ticket in that run's immutable cohort. Recorded failures are ordered first when dependencies permit; completed work remains in the inherited integration commit.
- Retrying an older run must fail before queue mutation when any newer active or archived run records integrated work. This keeps the integration branch aligned with globally completed adapter tickets.
- `g8ldfish clean --dangerous` closes out unfinished and unknown runs by default. `--completed` also archives finalized run evidence, but successful integration branches remain protected. Clean stops selected worker/adapter process trees, archives non-temp evidence, removes run tmp/worktrees and proven run-owned worker branches, deletes unfinished integration branches only after successful archival, and exits without launching workers.
- `g8ldfish clean --keep latest|RUN_ID... --dangerous` accepts repeated occurrences plus comma-separated and space-separated selectors through the next flag. Numeric selectors are normalized, `latest` resolves across all active runs in the single snapshot captured under the project command lock, and duplicates collapse. Explicitly keeping a finalized run is harmless without `--completed`; it remains outside clean eligibility. Each protected run's artifacts, processes, scratch, worktrees, branches, and recorded cohort artifact remain unchanged, but clean does not parse ticket cohorts or require them to be valid.
- Interactive clean prompts once for each eligible run not named by `--keep`; declining protects that run. Non-interactive clean requires `--dangerous`.
- Clean manages run history and artifacts, not ticket preparation: it does not expose backlog promotion or timeout scaling and does not reset ordinary ticket status, size, failure, or approval state. Retry owns source-cohort ticket preparation and carries timeout evidence forward without changing ticket size.
- Use `check` before `clean` when failed-run tmp/worktrees may explain the failure; cleanup intentionally removes that diagnostic scratch.
- Use `cancel` only to stop live processes. It does not archive runs, reset queues, or remove scratch.
- `--dangerous` is per invocation and has command-specific effects: `run` and worker-launching retry paths pass dangerous/full-access policy to the coding-agent adapter, `run --rerun` also confirms full-cohort restoration, and `clean` uses it as the non-interactive approval for destructive cleanup. It does not persist as config, and cleanup must remain scoped to g8ldfish-owned runtime paths, g8ldfish-owned worktrees, and temporary worker branches protected by the normal branch safety checks.
- Before run, retry, or clean treats a stale registered worker as failed, g8ldfish checks existing success results and complete worker completion reports. Already-integrated success results can repair run state and adapter status. Pre-integration success results are never promoted to Done by result shape alone; they must recover through a complete completion report, worker commit integration, and successful integration verification.
- If clean cannot remove disposable `run/tmp` while archiving a failed run, it may keep only that `tmp` directory in place after preserving non-temp evidence in `failed-runs/`; non-temp run residue still makes archive cleanup fail.
- In-run retries after `agent_timed_out` keep the ticket size but add `WORKER_TIMEOUT_FAIL_BUFFER` seconds for each prior `agent_timed_out` failure in the current run. This does not affect `VERIFY_CMD_TIMEOUT`, `SYNTHESIS_TIMEOUT`, `QUALITY_REVIEW_TIMEOUT`, `ADAPTER_TIMEOUT`, final reevaluation budgets, or `WORKER_WRAPUP_TIMEOUT`.
- Post-worker quality review uses `QUALITY_REVIEW_TIMEOUT`, defaulting to 600 seconds. A schema-valid, candidate-bound verdict written before timeout cleanup completes may be harvested; ordinary nonzero exits and malformed reports still fail closed.
- Final reevaluation is the last PR trust gate. It uses `REEVALUATION_MAX_ATTEMPTS` and `REEVALUATION_TIMEOUT_ATTEMPT_1` / `REEVALUATION_TIMEOUT_ATTEMPT_2` / `REEVALUATION_TIMEOUT_ATTEMPT_3`, defaulting to three attempts with 300s, 420s, and 600s budgets. Infrastructure failures such as timeout, missing JSON, invalid JSON, or an unstable pre-launch snapshot may retry; valid `partially_accomplished` and `not_accomplished` verdicts are product outcomes and are not retried. Pre-launch snapshot failures must identify the surface that could not be sealed and must not claim that containment succeeded. The project-file fingerprint excludes `.git` and `.g8ldfish`; repository refs/config/worktree topology, exact integration state, canonical inputs, review packet, and standalone checkout are fingerprinted independently so volatile historical runtime scratch cannot block review. Every new or recovered review allocates the next unused attempt identifier and preserves all prior reports, logs, packets, and checkouts rather than reusing or deleting ambiguous evidence.
- If final reevaluation exhausts its attempts without a valid verdict, the run is implementation-complete but final review is `unconfirmed`, PR readiness is false, and recovery guidance must include an operator-readable error, recommended fix, and agent fix prompt.
- `g8ldfish cancel` is project-scoped, bypasses the normal project command lock, stops g8ldfish runtime registry pids, command-lock owner pids, and unregistered runtime processes whose command lines are scoped to the current project’s g8ldfish runtime paths. It does not mutate ticket queues or archive runs.
- Process registry and command-lock records bind their PID to a launch identity. Cleanup and cancellation must revalidate that identity before signaling; PID reuse removes only the stale record, while missing or unverifiable identity fails closed.

## Worker environment

g8ldfish uses development-specific responsibilities without requiring a role registry or a particular coding-agent product:

- The run-level orchestrator brief acts as Technical Product Owner and Chief Architect. It translates existing product and architecture context into binding requirements, explicit assumptions, constraints, resolved authoritative owner decisions, unresolved owner questions that require escalation, and the appropriate development specialty. It must not invent requirements or reprioritize the ticket.
- The ticket worker acts as the assigned Development Specialist, such as a frontend, backend, platform, design-system, database, or test engineer. Ticket disciplines guide the specialty; they do not grant product or architecture authority.
- Post-worker quality review acts as the QA Lead. It reports a bounded set of material, evidence-backed findings with closure conditions. Core derives the pass/block result from the configured verification level and the actual findings rather than trusting a contradictory self-reported verdict.
- Independent verification acts as the Verification Engineer. It receives the exact candidate SHA in a standalone inspection repository, must not repair the candidate or create any repository-local state, and must return a bounded structured verdict with checks and findings. When `VERIFY_CMD` is configured, Goldfish runs it in a second standalone repository at the same SHA so agent-created ignored artifacts cannot contaminate shell-owned proof. A malformed verdict, SHA mismatch, mutation, failed check, or blocking finding fails closed.

These are authority and review boundaries, not extra permanent agents. Existing adapter/model routing remains independent of the role assigned to a turn.

Every g8ldfish-launched coding agent prompt must tell the agent to read every project-owned `AGENTS.md` file before changing files, running verification, or making workflow decisions. For implementation and verification agents, both `ORCHESTRATOR_WORKTREE` and `ORCHESTRATOR_PROJECT_ROOT` identify the active standalone repository; they must not point back to the authoritative project checkout. Prompts must include root and nested `AGENTS.md` files, require re-checking for nested files under paths the agent will inspect or edit, and require following pointer files or shared instruction entry points referenced by those files.

When g8ldfish dispatches a worker, it exports:

- `ORCHESTRATOR_PROJECT_ROOT`
- `ORCHESTRATOR_RUN_ID`
- `ORCHESTRATOR_WORKTREE`
- `ORCHESTRATOR_TICKET_JSON`
- `ORCHESTRATOR_TICKET_ID`
- `ORCHESTRATOR_TICKET_TITLE`
- `ORCHESTRATOR_PROMPT_FILE`
- `ORCHESTRATOR_AGENT_ID`
- `ORCHESTRATOR_CODING_AGENT`
- `ORCHESTRATOR_CODING_AGENT_MODEL`
- `ORCHESTRATOR_AGENT_CHANGELOG_FILE`
- `ORCHESTRATOR_AGENT_LESSONS_FILE`
- `ORCHESTRATOR_COMPLETION_REPORT_FILE`
- `ORCHESTRATOR_SPEC_FILE`
- `ORCHESTRATOR_RESEARCH_CONTEXT_FILE` for Research tickets only
- `ORCHESTRATOR_TICKET_SCRATCHPAD_DIR`
- `ORCHESTRATOR_EXECUTION_PHASE`
- `ORCHESTRATOR_ATTEMPT`
- `ORCHESTRATOR_RETRY_MODE`
- `ORCHESTRATOR_TIMEOUT`
- `ORCHESTRATOR_REQUESTS_DIR`
- `ORCHESTRATOR_TEMP_ROOT`
- `ORCHESTRATOR_RUNTIME_LOCK_DIR`

`ORCHESTRATOR_TEMP_ROOT` is the authoritative disposable temp/proof root for a worker. Short-path proof copies, generated caches, Gradle or Android homes, screenshots, logs, and other throwaway verification artifacts must stay under that path, inside the target project. Do not create filesystem-root scratch paths such as `C:\ss...`, `/ss...`, or drive-root tool homes.

With `--parallel > 1`, g8ldfish asks a coding agent to assess dependency-ready tickets for likely conflict lanes before scheduling the batch. Broad disciplines such as frontend do not serialize by themselves; shared lanes such as navigation, shared state, or runtime/device proof do.

g8ldfish schedules at most one target-runtime/proof ticket per batch. Workers that start runtime servers, device commands, browser sessions, or similar target-runtime proof resources must keep them scoped to their ticket and clean them up before exit.

If implementation and local/integration verification pass but the required target runtime is unavailable, g8ldfish may integrate the ticket commit and move the ticket to the integrated success status while recording pending target proof in the run summary. Such runs are not PR-ready until that proof is resolved.

Adapter-operation turns also export:

- `ORCHESTRATOR_ADAPTER`
- `ORCHESTRATOR_ADAPTER_GUIDE_FILE`
- `ORCHESTRATOR_ADAPTER_CONFIG_TEMPLATE`
- `ORCHESTRATOR_ADAPTER_RUNTIME_CONFIG_FILE`
- `ORCHESTRATOR_ADAPTER_REQUEST_FILE`
- `ORCHESTRATOR_ADAPTER_OUTPUT_FILE`

## Progress markers

Workers should emit structured progress markers to stdout using this exact prefix:

- `[[orchestrator-progress]] {"type":"step","phase":"implement","status":"running","summary":"..."}`

Required JSON keys:

- `type`
- `phase`
- `status`
- `summary`

Optional JSON keys:

- `files`
- `blocker`
- `next_step`
- `evidence`

Emit markers at task start, step changes, blockers, before verification, before exit, and during timeout wrap-up.

g8ldfish streams those markers back to the human operator as progress logs while preserving the full worker output in the run log file. Core orchestration should also log major lifecycle movement unless `--quiet` is set: queue load, stale-ticket recovery, batch start/finish, ticket selection, worker start/finish, verification, integration, retry, blocked/approval states, and final summary. Gate high-volume coordinator details behind `VERBOSE_OUTPUT=true` instead of printing them during normal runs. In `--json` mode, machine-readable JSON stays on stdout and human progress logs go to stderr.

Failed-run summaries must be usable by non-technical operators. Normal output shows root failures as `What happened`, `What Goldfish tried`, `What remains`, `Recommended fix`, `Reusable agent prompt`, and `Next command`, collapses dependency-only blockers into one waiting count, and uses plain-language run/review statuses. Machine reason codes, log paths, completion-report paths, and per-dependent-ticket repetition belong in JSON or `VERBOSE_OUTPUT=true` output.

`check` owns deterministic diagnosis and reporting; it must not launch a coding agent merely to rewrite run evidence as prose. Normalize issue JSON with non-empty `what_happened`, `what_tried`, `what_remains`, `recommended_fix`, `agent_fix_prompt`, and executable, non-circular `next_command` fields. Allocate report directories atomically with bounded collision retries. `check --fix` must diagnose and report before locking, acquire the project command lock immediately before mutation, rebuild one authoritative eligibility result under the lock, and dispatch only that result. It may rerun the final-review path only while the recorded integration branch and exact integrated head remain valid in a clean canonical run-owned integration worktree derived from Git metadata; never trust serialized worktree or PR paths, cross symbolic links, remove ambiguous assignments, or operate while the integration branch is checked out in the main project worktree. Reject and clean agent-created final-review mutations without touching pre-existing worktree changes. Persist the exact reviewed commit across canonical final-review JSON, state, summary, and PR artifacts, write ready state last, and fail readiness consumption closed if those artifacts disagree or the branch moves. Release the lock before generating the fresh deterministic post-fix report. Classify every other case as `not_auto_fixable` and preserve structured eligibility, lock, action, error, report, and before/after evidence in JSON.

Final review must inspect a standalone detached clone at the exact trusted integration commit. The selected coding-agent adapter must attest an enforced read-only containment mode; adapters that cannot make that claim fail closed before launch. The built-in Codex adapter derives that attestation from its effective `codex exec` argv, requires `--sandbox read-only`, `--ephemeral`, `--ignore-user-config`, and `--ignore-rules`, and launches with an auth-only temporary `CODEX_HOME` so ambient user/project MCP, hooks, plugins, config, rules, and project trust state cannot enter the review. Codex authentication that needs user-home files other than a regular non-linked `auth.json` is incompatible unless `CODEX_API_KEY` is supplied. Seal the prompt and copied input packet before launch, revalidate clone Git topology and every tracked checkout path, byte, and mode afterward, and reject reviewer changes to the checkout, packet, authoritative project tree, or coordinator runtime. Test fixtures may attest their controlled harness explicitly. The fingerprint checks are defense in depth, not a substitute for adapter containment. Persist ready summary and state before deleting finalized worktrees, then verify that the durable integration branch still points at the reviewed commit.

Diagnosed `acceptance_incomplete` and `product_behavior_failed` results are repair inputs, not immediate operator handoffs. Feed the validated `recommended_fix`, `agent_fix_prompt`, unmet acceptance, and unmet proof into the next worker. Continue the preserved candidate once, then prefer a fresh candidate from the current integration state. Every path remains bounded by `MAX_FAILURES`; exhaustion must produce `repair_then_retry` guidance and the exact source-run retry command rather than broad backlog mutation.

Worker capability requests are untrusted input. Accept only documented request type/subtype combinations, fail malformed requests through the bounded ticket policy, and stop repeated granted requests at `MAX_FAILURES`. Runtime preflight blockers should apply only to capability-owning ticket ids when ownership evidence exists; fail closed for the selected queue when ownership is unknown.

Valid worker capability request combinations are `permission/command_escalation`, `bootstrap/git_safe_directory`, `bootstrap/temp_root`, `bootstrap/project_runtime`, and `runtime/target_runtime_access`. Do not accept a valid type paired with an unrelated valid subtype.
Workers may submit exactly one capability request file per ticket attempt. Goldfish bounds both consecutive identical grants and total grants for the ticket by `MAX_FAILURES`, so changing request details cannot create an unbounded loop.

## Completion report

Workers must write a structured JSON completion report to `ORCHESTRATOR_COMPLETION_REPORT_FILE`:

```json
{
  "verdict": "complete|blocked|incomplete",
  "acceptance": [
    {"criterion": "...", "status": "passed|failed|not_run", "evidence": "..."}
  ],
  "proof": [
    {"requirement": "...", "status": "passed|failed|not_run", "evidence": "..."}
  ],
  "remaining_gaps": ["..."],
  "requires_manual_follow_up": false,
  "phases": {
    "implementation": "complete|incomplete",
    "local_verification": "passed|failed|not_run",
    "proof": "passed|blocked|failed|not_run",
    "cleanup": "complete|incomplete|not_run"
  },
  "block_classification": "host_mismatch|proof_harness_failure|proof_inconclusive|product_behavior_failed|external_blocker|permission_required|bootstrap_required|runtime_required|unknown"
}
```

Use `blocked` when the implementation is done but target-runtime proof is still blocked or inconclusive. Do not claim `complete` when the work only reaches a prototype seam, stub, replay path, or manual follow-up state.

## Adapter skill contract

g8ldfish core talks to ticket systems through adapter operations, not hardcoded hooks. g8ldfish writes a request JSON for every ticket-manager operation, then either runs an optional adapter-owned `operations.sh` from the selected ticket-manager adapter folder or, only under an explicitly authorized dangerous worker policy, asks the selected coding-agent adapter to perform the operation through the selected ticket-manager adapter guide. Core validates the same response contract in both paths.

When a coding agent starts or resumes a long-lived g8ldfish run, launch it as a real background/non-interactive process with stdout/stderr captured to log files, then observe `.g8ldfish/internal/orchestrator/runtime/processes/` and run logs. Do not keep a production run attached to the agent's foreground terminal just to monitor it. If an adapter command needs non-interactive stdin, fix that in g8ldfish's adapter guide or operation prompt; do not add project-local config or hidden env overrides.

Each adapter operation receives a request JSON object with:

- `operation`
- `adapter`
- `project_root`
- `config_root`
- `payload`
- `output_file`

g8ldfish currently issues these primitive operations:

- `list_tickets`
- `get_ticket`
- `ticket_policy`
- `set_ticket_status`
- `set_ticket_size`
- `post_ticket_comment`
- `worker_adapter_context`

Adapter skills must write exactly one JSON object to the requested output file:

- `list_tickets`: `{ "ok": true, "tickets": [...] }`
- `get_ticket`: `{ "ok": true, "ticket": { ... } }`
- `ticket_policy`: `{ "ok": true, "complete_statuses": [...], "integrated_success_status": "...", "ready_status": "...", "backlog_status": "...", "in_progress_status": "...", "worker_notes": "...", "env": { ... } }`
- `worker_adapter_context`: `{ "ok": true, "worker_notes": "...", "env": { ... } }`
- mutation operations: `{ "ok": true, "summary": "..." }`
- on failure: `{ "ok": false, "error": "..." }`

Adapter-provided `env` entries are optional worker hints. g8ldfish only exports syntactically valid, single-line keys that use the selected adapter's uppercase prefix, such as `EXAMPLEADAPTER_STATE_ROOT` for an `exampleadapter` adapter. Core runtime, shell, Git, temp, path, and coding-agent variables are always filtered out.

## Canonical ticket schema

Tickets exchanged with g8ldfish must use the canonical ticket schema:

- required: `id`, `title`, `description`, `status`, `type`, `priority`, `size`
- required collections: `disciplines`, `accountable`, `dependencies`, `comments`
- comment objects: `author`, `text`, `created_at`
- provenance fields when known: `created_by`, `created_at`, `updated_by`, `updated_at`

## Context files

- `project-context/analysis.md` is the portable execution context consumed by workers.
- `project-context/metadata.json` is derived structured scan metadata used as supporting worker context.
- `project-context/references.json` summarizes current-state source references preserved from scan aggregation; local references are copied under `project-context/references/`.
- `project_context.md` is a compatibility copy of `project-context/analysis.md`.
- `spec/spec.md` is the shared future-state product/spec file consumed by workers alongside project context.
- `spec/references.json` summarizes future-state design, architecture, schema, link, and proof references preserved from spec aggregation; local references are copied under `spec/references/`.
- `changelog.md` is the visible g8ldfish-run project change history compiled from completed worker tickets.
- `.g8ldfish/internal/worker/lessons_learned.md` is coordinator history, not worker input. Workers get only their own scratch notes and authorized dependency notes, plus worker-facing tracker notes. Keep tracker guides and config in adapter operations.
- `.g8ldfish/internal/worker/research/summary.md` is the shared execution-facing research summary written by Research tickets.
- `.g8ldfish/internal/adapters/ticket_managers/<adapter>.env` stores project-local ticket manager adapter overrides.
- `.g8ldfish/internal/adapters/coding_agents/<adapter>.env` stores project-local coding agent adapter overrides.
- `CODING_AGENT_DEFAULT` selects the default coding-agent adapter folder. `CODING_AGENT_FOR_<DISCIPLINE>` can route exact normalized ticket discipline words to another coding-agent adapter, and `CODING_AGENT_MODEL_DEFAULT` / `CODING_AGENT_MODEL_FOR_<DISCIPLINE>` can pass adapter-specific model names to fresh sessions when set. `ORCHESTRATOR_CODING_AGENT_DEFAULT` and `ORCHESTRATOR_CODING_AGENT_MODEL_DEFAULT` optionally route run-level g8ldfish agent tasks such as scan/spec aggregation, worker handoff briefs, batch assessment, reevaluation, and recovery. Check reports are deterministic and never use this routing. Resumed coding-agent sessions keep their original model. g8ldfish does not infer synonyms.
- g8ldfish does not provide its own cross-agent skill registry, installer, or skill injection layer. Selected coding-agent adapters use the native skill discovery of their underlying agent, and skills do not cross agent brands. Project-local skills must be tracked in the authorized commit when the selected agent expects project-scoped skill files inside its standalone repository.
- g8ldfish parses project config and adapter override files as inert `KEY=value` data and rejects unsupported keys. Do not depend on shell execution, command substitution, or undocumented override keys in those files.
- `.g8ldfish/internal/orchestrator/runs/<id>/state.json` is the canonical per-run coordinator ledger.
- `.g8ldfish/internal/orchestrator/runs/<id>/scratchpad/` is durable cross-worker memory.
- `.g8ldfish/internal/orchestrator/scan_reports/<id>/` stores coding-agent generated project-context reports from internal `run --scan` aggregation.
- `.g8ldfish/internal/orchestrator/scan_reviews/<id>/` stores coding-agent scan sufficiency reviews from internal `run --scan` aggregation.

Repeatable `g8ldfish run --scan SOURCE` and `--spec SOURCE` flags accept files, folders, or natural-language hints that a coding-agent resolver maps to existing local files/folders. Missing values that look like paths fail fast instead of being treated as hints. The resolver may use generic visible project artifacts as candidates, but it must not hardcode sibling planning tools, ticket managers, or hidden runtime folders as special cases. Internal `scan.sh` and `spec.sh` pipeline units pass existing canonical output into aggregation so useful unrelated context is merged rather than replaced. Scan context remains current-state and execution-facing; spec context remains future-state product/design/architecture/proof context. Public `scan`, `spec`, `snoop`, `probe`, `case`, and `eval` commands do not exist.

## Testing Across Operating Systems

g8ldfish is OS-agnostic shell tooling. Prefer the same behavioral test order on every host, then use the OS-specific notes below when the local shell harness has known failure modes.

Local verification must stay proportional to the change:

- Run static checks plus the smallest test file or exact `--filter` that directly covers the behavior changed.
- Do not run unrelated test files or the full local suite by default. GitHub Actions owns full-suite coverage.
- Broaden local coverage only when a focused failure indicates wider impact, shared test infrastructure changed, or a release check was explicitly requested.
- Never ignore a focused failure. Fix it and rerun the same focused check before committing.

For adapter changes, target only the selected adapter directory or affected contract test:

```bash
bats tests/unit/adapters/ticket_managers/<adapter>
bats tests/unit/adapters/coding_agents/<adapter>
```

For prompt-library or worker-prompt refactors, do not start with a huge combined suite. These tests can be integration-style shell tests and may take several minutes.

Prefer this order:

- `bats tests/unit/prompts.bats`
- `bats tests/unit/agent_prompts.bats`
- `bats tests/unit/adapter_operations.bats`
- then only the exact `tests/unit/run.bats` cases that exercise prompt wiring

For `run.bats`, prefer one exact `--filter` at a time instead of one big prompt-related regex batch. Good prompt-wiring cases include:

- shared spec context in worker prompts
- recent ticket comments in the worker prompt
- research context flowing into later workers
- selected adapter worker context in the prompt
- synthesis + scratchpad context flowing into downstream workers

If a prompt-oriented Bats case looks hung, isolate it before assuming product code is broken:

1. Run the smallest relevant `.bats` file first.
2. Drop to one exact `--filter` if the file is still expensive.
3. If needed, reproduce the builder/CLI path directly with explicit shell commands and repo test helpers so you can inspect the generated prompt artifact without waiting on the whole suite.

When a test expectation looks wrong, check `tests/helpers/setup.bash` and the fixture config before debugging g8ldfish core. Adapter-operation contract tests should expect the selected fixture adapter, not an unrelated default.

### Windows

On Windows, run Bats suites from the repo root with `bats.cmd` so the Bash-based test harness goes through the local Git Bash / MSYS install instead of relying on shell discovery.

If `bash.exe`, `bats.cmd`, or an installed `.cmd` launcher fails before the suite or command starts with Git Bash / MSYS errors such as `Win32 error 5`, `CreateFileMapping`, or `couldn't create signal pipe`, treat that as a sandbox/process-isolation issue rather than a g8ldfish, adapter, or repo test failure. Confirm with the smallest raw Git Bash smoke check:

```powershell
& 'C:\Program Files\Git\bin\bash.exe' -lc "echo bash-ok"
```

If that smoke check fails in the sandbox but succeeds outside it, rerun the same g8ldfish/Bats command outside the sandbox or approve an escalated run. Do not add adapter-specific routing, project-local paths, alternate launchers, or code workarounds for this symptom.

When running a coding agent on Windows, prefer starting `g8ldfish`, `bats.cmd`, and other Git Bash-backed tool commands outside the sandbox from the start. Sandboxed Git Bash / MSYS runs can fail before startup or leave stray `bash.exe` processes behind after timeouts, which can make later retries misleading.

Do not start verification with giant combined Bats suites on Windows. They often exceed tool timeouts and waste time without producing a useful failing assertion. Prefer the smallest relevant `tests/unit/<file>.bats`, then one exact `--filter` if needed, and use direct Git Bash CLI smoke checks for the command paths you changed. If a broad suite times out, stop it, check for leftover `bash.exe` processes, and switch to focused verification instead of retrying the same large command.

If PowerShell `bash ...` invocations fail with WSL-style startup errors such as `Access is denied`, do not assume the repo script is broken. On Windows, `bash` may resolve to WSL instead of Git Bash. For direct script verification, prefer the explicit Git Bash path:

```powershell
& 'C:\Program Files\Git\bin\bash.exe' -lc "cd '/c/.../g8ldfish' && ./g8ldfish.sh help"
```

If `bats.cmd --version` succeeds but an actual suite or even a single filtered test hangs without producing test output, treat that as a harness/runtime issue first, not an automatic product failure. Before spending time debugging the tests, fall back to direct Git Bash verification for the exact CLI paths you changed.

Useful direct checks for CLI work:

```powershell
& 'C:\Program Files\Git\bin\bash.exe' -lc "cd '/c/.../g8ldfish' && ./g8ldfish.sh help"
& 'C:\Program Files\Git\bin\bash.exe' -lc "cd '/c/.../g8ldfish' && ./g8ldfish.sh not-a-command"
& 'C:\Program Files\Git\bin\bash.exe' -lc "cd '/c/.../g8ldfish' && ./g8ldfish.sh </dev/null"
& 'C:\Program Files\Git\bin\bash.exe' -lc "cd '/c/.../g8ldfish' && ./init.sh --help"
```

For non-interactive menu/error-path verification, use `</dev/null` with the Git Bash command so g8ldfish takes the non-TTY path deterministically.

Example:

```bat
bats.cmd --print-output-on-failure tests/unit
```

On Windows, use a generous timeout for prompt-related files. `agent_prompts.bats` and `adapter_operations.bats` can each take multiple minutes, and a grouped `run.bats` prompt batch can still exceed a 15-minute timeout even when nothing is wrong.

### macOS

Use the system shell only if it provides the required Bash behavior for the test path. If the system Bash is too old for a case, install a modern Bash and run Bats through that shell. Keep macOS-specific findings in this section once they are verified.

### Linux

Use the normal `bats` entry points from the repo root. Keep Linux-specific package, shell, or process-management findings in this section once they are verified.

## Current non-goals

Do not reintroduce these as first-class features without an intentional product decision:

- planning or ticket decomposition inside g8ldfish
- automatic queue generation through another tool
- cross-host or cross-OS execution bridges
- adapter-specific ticket system orchestration in core

