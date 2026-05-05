# Goldfish

Goldfish is a parallel coding execution system. The supported CLI entrypoints are `goldfish` and the short alias `gf`; internal code uses plain `orchestrator` and `worker` naming for runtime state.

## Scope

Goldfish owns execution only:

- `init` creates `.goldfish/` runtime state for a project
- `scan` creates worker-facing project context from the repo or source material
- `spec` imports a future-state product/spec pointer into Goldfish
- `run` orchestrates ready tickets in parallel
- `retry` prepares a failed, blocked, or approval-held ticket for another pass
- `clean` prepares stale run state for a fresh run without launching workers
- `check` reports run status, ticket errors, evidence paths, and recommended next steps
- `cancel` stops live Goldfish work recorded for the current project
- `install`, `update`, `uninstall`, and `version` manage the tool itself

Planning and ticket creation stay outside Goldfish. Goldfish consumes already-defined tickets through an adapter skill and does not call another tool to generate or recover a queue.

Goldfish's shell baseline is `bash` 4.3 or newer, `git`, and `jq`. Project work still requires the external coding agent CLI configured in `.goldfish/config.env`.

On macOS, the system `/bin/bash` is usually too old. Install modern Bash first:

```bash
brew install bash jq git
curl -fsSL https://raw.githubusercontent.com/GeekKingCloud/goldfish/main/install.sh | "$(brew --prefix)/bin/bash"
```

Check the installed CLI version with `goldfish version`, `goldfish -v`, `gf version`, or `gf -v`.

On Windows, run the installer from Git Bash. It installs the `goldfish` and `gf`
shell launchers and also writes matching `.cmd` wrappers so PowerShell and
`cmd.exe` can invoke the same commands.

## Boundaries

- Goldfish core must not know or import runtime state from an external planning tool.
- Adapter knowledge is isolated under adapter namespaces. Core selects ticket manager adapters with `ADAPTER` and coding agent adapters with `CODING_AGENT_DEFAULT` plus optional discipline-specific coding-agent routes, then treats adapter values as opaque folder names.
- Adapters translate their native ticket data to Goldfish's canonical ticket and comment schema before data reaches core orchestration.
- Goldfish and its workers run on the same machine and OS as the project. Goldfish fails fast instead of relying on cross-OS bridge helpers.

## Architecture

- `goldfish.sh` is the primary CLI dispatcher.
- Each public command lives in its own script.
- Shared runtime and config helpers live in `funcs/`.
- Worker branches use `worker/<ticket-id>-<slug>`.
- Integrated ticket commits land on the durable `GOLDFISH_BRANCH` integration branch, which defaults to `goldfish`.

## CLI Contract

- `--quiet|-q` is a dispatcher-global flag.
- `--json|-j` is command-local and only belongs after structured-output commands such as `goldfish run --json` or `goldfish cancel -j`.
- Leading `goldfish --json run` and `goldfish -j run` are not supported.

## Runtime State

Each project gets a `.goldfish/` runtime home:

- `.goldfish/config.env` stores the main Goldfish project config
- `.goldfish/` stores user-facing project context, spec, and run changelog
- `.goldfish/internal/orchestrator/` stores orchestrator-only run ledgers, worktrees, and approval/runtime state
- `.goldfish/internal/worker/` stores worker memory, research summaries, and merge-pending worker notes
- `.goldfish/internal/adapters/` stores optional project-local adapter override files

Inside `.goldfish/`:

| File | Purpose |
|------|---------|
| `project-context/analysis.md` | Portable project-specific guidance injected into workers |
| `project-context/metadata.json` | Derived structured scan metadata used by worker prompts and scan consumers |
| `project_context.md` | Compatibility copy of `project-context/analysis.md` |
| `spec.md` | Shared product/spec context injected into workers |
| `changelog.md` | Shared summary of integrated worker changes |

Inside `.goldfish/internal/orchestrator/`:

| File | Purpose |
|------|---------|
| `runs/` | Run summaries, worker tickets, logs, adapter-operation files, and run-scoped `tmp/` worker cache |
| `scan_reports/` | Coding-agent generated project_context reports from `goldfish scan` |
| `scan_reviews/` | Coding-agent scan sufficiency reviews from `goldfish scan` updates |
| `worktrees/` | Integration and worker worktrees |
| `failed-runs/` | Retry/reset archives for failed, blocked, timed-out, interrupted, or reset source runs |
| `runtime/processes/` | Registry of live worker and adapter process trees so retry/reset and cancel can stop stale work before archiving or cleanup |
| `runtime/command-lock/` | Project command owner record used for command exclusivity and cancellation |
| `approval-pending.json` | Tickets waiting on a Goldfish approval follow-up |
| `failure-counts.json` | Retry counters for repeated failures |
| `runtime-capabilities.json` | Granted proof/runtime capabilities outside an active run |
| `policy-grants.json` | Persisted dangerous-mode grants outside an active run |

Inside `.goldfish/internal/worker/`:

| File | Purpose |
|------|---------|
| `lessons_learned.md` | Reusable worker-to-worker notes injected into later worker prompts |
| `research/summary.md` | Shared execution-facing research summary written by Research tickets |
| `temp/` | Per-worker temporary changelog, lesson, and timeout-wrap-up files before Goldfish archives or merges them |

Workers write changelog and lessons entries to `.goldfish/internal/worker/temp/`. The orchestrator merges changelog entries into the visible `.goldfish/changelog.md` project run history and lessons into `.goldfish/internal/worker/lessons_learned.md`. Existing `.goldfish/project-context.md`, `.goldfish/lessons-learned.md`, `.goldfish/lessons_learned.md`, and `.goldfish/RESEARCH.md` files are imported into the new canonical paths during setup/update.

The checked-in `.goldfish.example/` folder includes a small static run under `internal/orchestrator/runs/001/` so the runtime layout can be inspected without launching a real coding agent.

## Commands

### `goldfish init`

Create `.goldfish/` runtime state for a project.

```bash
goldfish init
```

### `goldfish scan`

Create execution-facing project context from the current repository, or from supplied source material.

```bash
goldfish scan /abs/path/to/project
goldfish scan --from ./docs/worker-context.md /abs/path/to/project
goldfish scan --form ./docs/worker-context.md /abs/path/to/project
```

`project-context/analysis.md` should stay current-state and execution-facing: architecture, conventions, commands, constraints, repo maturity, and missing foundations. `project-context/metadata.json` is derived structured scan metadata. Plain `scan` validates the coding-agent response, writes report artifacts under `.goldfish/internal/orchestrator/scan_reports/<n>/`, updates `.goldfish/project-context/`, and mirrors `analysis.md` to `.goldfish/project_context.md` for compatibility. `--from` gives the coding agent a file or folder to read and distill into canonical project context; if that folder is a `project-context/` bundle, `analysis.md` is treated as canonical source material and `metadata.json` as supporting derived context. `--form` is accepted as a typo alias. After a scan, Goldfish asks the selected coding agent to review whether the context is enough for the current ticket queue; missing ticket access or review failure is reported without blocking the context update.

### `goldfish spec`

Import the future-state product/spec pointer consumed by workers.

```bash
goldfish spec --from ./IDEA.md /abs/path/to/project
goldfish spec --form ./IDEA.md /abs/path/to/project
```

`spec.md` should describe the product goal or feature target the run is trying to satisfy when the ticket queue does not already carry enough target-state detail. For v1.0.0, `spec` is intentionally import-only; Goldfish does not generate, assess, or interview against future-state specs yet.

### `goldfish run`

Run the orchestrator against ready tickets.

```bash
goldfish run
goldfish run --parallel 4
goldfish run --tickets 12,14
goldfish run latest
goldfish run 12
goldfish run --dangerous
```

Set `CODING_AGENT_DEFAULT` in `.goldfish/config.env` to the coding-agent adapter Goldfish should launch by default. To route a discipline to a different adapter or model, add exact normalized discipline keys such as `CODING_AGENT_FOR_FRONTEND=<adapter-folder>`, `CODING_AGENT_MODEL_FOR_FRONTEND=<model-name>`, `CODING_AGENT_FOR_RESEARCH=<adapter-folder>`, or `CODING_AGENT_MODEL_FOR_RESEARCH=<model-name>`; `Frontend` matches the frontend key, but `UI` does not. Set `CODING_AGENT_MODEL_DEFAULT` only when fresh default-adapter sessions should receive an explicit model flag; resumed sessions keep their original model. Set `GOLDFISH_TIMEZONE` to control Goldfish-created runtime timestamps; `UTC` is the default, `MEXICO` is supported as a fixed `-06:00` alias, and IANA names such as `America/Mexico_City` are accepted when the host can resolve them.

Goldfish exports ticket, prompt, run, worktree, and report file paths to each worker. Workers run on the same OS as the Goldfish process. When a ticket needs proof on another runtime, Goldfish records pending target proof instead of pretending that proof ran locally.

For human operators, `goldfish run` prints progress logs while the run is moving unless `--quiet` is set. These logs announce queue loading, stale-ticket recovery, batch starts, ticket assignment, worker launch, worker progress markers, verification, integration, retries, blocked tickets, and final summary status. With `--json`, the final summary stays on stdout and progress logs go to stderr.

Ticket-manager-specific project overrides live in `.goldfish/internal/adapters/ticket_managers/<adapter>.env`. Coding-agent-specific project overrides live in `.goldfish/internal/adapters/coding_agents/<adapter>.env`. Goldfish still reads legacy `.goldfish/adapters/...` override files when present. Goldfish parses these files as inert `KEY=value` data and only loads documented keys from the selected adapter's template.

Workers must write a structured completion report to `ORCHESTRATOR_COMPLETION_REPORT_FILE`. For proof-sensitive tickets, Goldfish treats worker success as phased work: implementation, local verification, target-runtime proof, and cleanup.

Without a run id, Goldfish creates the next fresh run id. Passing `latest` or a numeric run id as the bare positional argument resumes that existing run; unknown positionals fail instead of being treated as project paths. `--parallel` accepts values from `1` through `5`; when greater than `1`, Goldfish asks the coding agent to assign conflict lanes so independent tickets can share a batch while likely-overlapping work is serialized.

Goldfish keeps one durable integration branch, configured by `GOLDFISH_BRANCH` and defaulting to `goldfish`. Worker branches and worktrees are temporary; each successfully integrated ticket still lands as its own `worker: #<id> <title>` commit on the Goldfish branch.

When `--tickets` selects a ticket whose dependencies are neither complete nor included in the selected set, Goldfish fails before creating run state and lists the blocked selected ticket plus the missing dependency ids.

Before scheduling the next batch, `goldfish run` asks the selected adapter to recover stale `In Progress` tickets when that adapter supports such recovery. If a stale registered worker already wrote an already-integrated success result, Goldfish repairs run state and moves the ticket to the adapter's integrated success status. If the worker only reached pre-integration success, Goldfish does not promote it to done from the result shape alone; recovery must re-enter the completion-report path, integrate the worker commit, and pass integration verification first.

### `goldfish retry`

Prepare the latest failed, blocked, in-progress, or approval-pending run for another attempt by moving stale tickets back to `Ready`, archiving selected run/worktree artifacts, deleting unused temporary worker branches while preserving `GOLDFISH_BRANCH`, clearing failure counters and approval holds, and then launching a fresh `goldfish run`.

With no run id, `goldfish retry` prepares retryable tickets from the latest run summary, run state, adapter status, and approval ledger, then starts a new run. A positional number selects a run id, so ticket targeting requires `--tickets`.

By default, `goldfish retry` also moves failed `Backlog` tickets back to `Ready`. Use `--leave` to leave all backlog tickets alone, or `--backlog` to move every current `Backlog` ticket to `Ready`. In-run retries after `agent_timed_out` keep the ticket size but add `WORKER_TIMEOUT_FAIL_BUFFER` seconds for each prior `agent_timed_out` failure in the current run. Use `--scale` for a separate cross-run size-tier bump of timeout-failed retry tickets; if any selected timeout-failed ticket is already `XL`, Goldfish fails before mutation. Before archiving selected run state to `failed-runs/`, retry recovers any completed stale worker attempts and stops any registered live worker or adapter process trees for those runs. Recovered tickets are removed from the retry set. Use `--reset --dangerous` to stop registered live work, archive all previous run folders/worktrees, remove unused temporary worker branches while preserving `GOLDFISH_BRANCH`, and launch the next fresh run after the highest active or archived run id; on an interactive terminal, `--reset` prompts before proceeding.

```bash
goldfish retry
goldfish retry latest
goldfish retry 12 --tickets 30
goldfish retry --leave
goldfish retry --backlog --scale
goldfish retry --reset --dangerous
goldfish retry --tickets 30 --parallel 2 --json
```

### `goldfish clean`

Prepare a project for a fresh run without launching workers. Use this when old run state is broken or abandoned and you want Goldfish-owned runtime artifacts archived before an explicit `goldfish run`.

With `--backlog`, every current `Backlog` ticket is moved to `Ready`. With `--scale`, tickets whose active run results timed out are bumped one size tier. `clean` also performs the safe startup cleanup that `run` normally does, recovers completed stale worker attempts before writing synthetic missing-result failures, clears retry failure/approval holds for prepared tickets, archives active run/worktree folders, and removes unused temporary worker branches while preserving `GOLDFISH_BRANCH`. If a locked disposable `run/tmp` cannot be moved, clean can still preserve non-temp evidence in `failed-runs/` and leave only that tmp directory behind with an archive warning. `clean` always exits after prep; it does not start workers.

```bash
goldfish clean --dangerous
goldfish clean --backlog --scale --dangerous
goldfish run --dangerous
```

### `goldfish check`

Ask the selected coding agent to diagnose the latest run status without mutating tickets, branches, worktrees, or run ledgers.

```bash
goldfish check
goldfish check latest
goldfish check 12
goldfish check 12 --ticket 14
goldfish check 12 --fix
goldfish check 12 --ticket 14 --fix
goldfish check --json
```

The command asks the selected coding agent to turn the run artifacts into a human-readable report under `.goldfish/internal/orchestrator/runs/<id>/check_reports/<report-number>/report.md`. It also includes processed, failed, blocked, and approval-pending ticket ids, issue summaries with log and completion-report paths, and concrete next-step commands such as `goldfish retry 009 --tickets 14 --scale`.

`--ticket` scopes the deterministic check JSON and coding-agent report to one ticket. It can diagnose a ticket from `state.json`, `results/<ticket>.json`, ticket artifacts, completion reports, and attempt logs even before the run has written a final summary.

`--fix` reuses the latest existing check report for that run when one exists, then gives the coding agent permission to attempt the safest concrete repair it believes is solvable. The agent writes its fix summary to the same report folder as `fix.md`.

### Deferred: `goldfish review`

`goldfish review` is unfinished for v1.0.0 and is not exposed by the dispatcher. A complete version needs source-control provider adapters and project config so Goldfish can read PR review threads, requested-change state, and unresolved comments before launching a worker.

The intended future shape is `goldfish review --pr 18`, but it should not ship until provider access, authentication, adapter contracts, and tests exist.

### `goldfish cancel`

Stop live Goldfish work recorded for the current project and clean stale runtime records.

```bash
goldfish cancel
goldfish cancel --json
goldfish cancel -j
```

`cancel` reads `.goldfish/internal/orchestrator/runtime/processes/*.json` and `.goldfish/internal/orchestrator/runtime/command-lock/info.json`, sends TERM, waits briefly, then sends KILL to survivors. It also stops unregistered runtime processes only when their command line is scoped to this project’s `.goldfish/internal/orchestrator/runs`, `worktrees`, or `runtime` paths. It does not mutate tickets or archive run state.

### `goldfish version`

Print the Goldfish CLI version from the checked-in `VERSION` file.

```bash
goldfish version
goldfish --version
goldfish -v
```

## Adapter Skill Contract

Goldfish executes ticket manager work through agent-first adapter operations. Goldfish writes a request JSON, selects `adapters/ticket_managers/<adapter>/AGENTS.md` from `ADAPTER`, then asks the selected coding agent adapter to perform the operation from that guide.

For every adapter operation, Goldfish writes a request JSON object with:

- `operation`
- `adapter`
- `project_root`
- `config_root`
- `payload`
- `output_file`

The adapter skill must write exactly one JSON object to `output_file`.

Supported operations:

- `list_tickets`
- `get_ticket`
- `ticket_policy`
- `set_ticket_status`
- `set_ticket_size`
- `post_ticket_comment`
- `worker_adapter_context`

Required response shapes:

- `list_tickets`: `{ "ok": true, "tickets": [...] }`
- `get_ticket`: `{ "ok": true, "ticket": { ... } }`
- `ticket_policy`: `{ "ok": true, "complete_statuses": [...], "integrated_success_status": "...", "ready_status": "...", "backlog_status": "...", "in_progress_status": "...", "worker_notes": "...", "env": { ... } }`
- `worker_adapter_context`: `{ "ok": true, "worker_notes": "...", "env": { ... } }`
- mutation operations: `{ "ok": true, "summary": "..." }`

On failure, the adapter skill must write `{ "ok": false, "error": "..." }`.

### Canonical Ticket Schema

Tickets exchanged with Goldfish use the canonical ticket schema:

```json
{
  "id": "12",
  "title": "Implement worker summary output",
  "description": "## Context\n...",
  "status": "Ready",
  "type": "Task",
  "priority": "P1",
  "size": "M",
  "disciplines": ["Backend"],
  "accountable": [],
  "dependencies": ["10"],
  "comments": [
    {
      "author": "[agent]",
      "text": "Queued for implementation.",
      "created_at": "2026-04-20T00:00:00Z"
    }
  ],
  "created_by": "[agent]",
  "created_at": "2026-04-20T00:00:00Z",
  "updated_by": "[agent]",
  "updated_at": "2026-04-20T00:00:00Z"
}
```

## Adapters

Ticket manager adapters are discovered from `adapters/ticket_managers/<adapter>/AGENTS.md`. Coding agent adapters are discovered from `adapters/coding_agents/<adapter>/adapter.sh`. Adapter-specific behavior and state details live inside the selected adapter folder.

## Testing

```bash
bats tests/unit
```

The suite uses offline fixtures and shell stubs. It does not require real coding-agent or external service calls. See `tests/README.md` for focused suites, adapter fixture rules, and OS-specific test notes.
