# g8ldfish

g8ldfish is a parallel coding execution system. The supported CLI entrypoints are `g8ldfish`, the short alias `gf`, and the compact alias `g8`; `goldfish` remains as a compatibility alias. Internal code uses plain `orchestrator` and `worker` naming for runtime state.

## Scope Boundary

g8ldfish owns execution only:

- `init` (`spawn`, `boot`) creates `.g8ldfish/` runtime state for a project
- `scan` (`snoop`, `probe`) creates worker-facing project context from the repo or source material
- `spec` (`case`, `eval`) aggregates future-state product/spec material for workers
- `run` (`swim`, `execute`) starts a fresh orchestration pass over ready tickets
- `resume` (`awaken`, `unpause`) continues an existing run without retry prep
- `retry` (`loop`, `stim`) prepares a failed, blocked, or approval-held ticket for another pass in a fresh run
- `clean` (`scavenge`, `sweep`) closes out active run state, or preserves one selected run as a retry source while cleaning the rest
- `check` (`peek`, `ping`) reports run status, ticket errors, evidence paths, and recommended next steps
- `cancel` (`forget`, `terminate`) stops live g8ldfish work recorded for the current project
- `install`, `update` (`patch`), `uninstall` (`flush`, `purge`), and `version` manage the tool itself

Planning and ticket creation stay outside g8ldfish. g8ldfish consumes already-defined tickets through an adapter skill and does not call another tool to generate or recover a queue.

## Quick Start

```bash
# One-time package install.
bun install -g g8ldfish
# or: npm install -g g8ldfish

cd my-project
g8ldfish init
g8ldfish scan
g8ldfish spec --from ./IDEA.md
g8ldfish run
# After accepting a completed integration branch, or before a new cycle:
g8ldfish clean
```

Run `g8ldfish` with no arguments for an interactive menu:

```
+--------------------------------------------------+
|            g8ldfish — Menu                       |
+--------------------------------------------------+

  1) init        — Set up .g8ldfish/ runtime state for a project
  2) scan        — Create or distill worker-facing project context
  3) spec        — Aggregate future-state spec material
  4) run         — Orchestrate ready tickets with short-lived workers
  5) resume      — Resume an existing run without retry prep
  6) retry       — Prepare and rerun a failed run or selected tickets
  7) clean       — Close out eligible run state or retain retry sources
  8) check       — Report run status, issues, and next steps
  9) cancel      — Stop live g8ldfish work recorded for this project
  10) update     — Update a local g8ldfish install
  11) uninstall  — Remove a local g8ldfish install
  12) install    — Install g8ldfish locally
  13) version    — Print the g8ldfish version
```

After setup, run work with `g8ldfish run`, review the resulting integration
branch, and use `g8ldfish clean` when unfinished or abandoned run state can be
closed out. Use `g8ldfish clean --keep latest` when the newest active run should
remain intact; use an explicit unfinished run ID when preserving a viable
`retry` source matters, because `latest` may be finalized. Add `--completed`
only when finalized run evidence should also be archived. `resume`,
`retry`, `check`, and `cancel` are recovery and diagnostic paths. `scan` and
`spec` refresh project context and target-state material; they do not plan
tickets.

## Install

Install through an npm-compatible package manager when you want package-managed updates:

```bash
bun install -g g8ldfish
npm install -g g8ldfish
```

Package installs expose `g8ldfish`, `goldfish`, `gf`, and `g8` directly on `PATH`; run `g8ldfish init` or `gf init`, not `npm g8ldfish init`.

For one-off use without a global install:

```bash
bunx g8ldfish version
npx g8ldfish version
bunx -p g8ldfish gf version
npx -p g8ldfish gf version
```

For a git-backed local install on Linux or Git Bash:

```bash
curl -fsSL https://raw.githubusercontent.com/GeekKingCloud/g8ldfish/main/install.sh | bash
```

The shell baseline is Bash 4.3 or newer, `git`, and `jq`. Project work still requires the external coding agent CLI configured in `.g8ldfish/config.env`.

On macOS, the system `/bin/bash` is usually too old. Install modern Bash first:

```bash
brew install bash jq git
curl -fsSL https://raw.githubusercontent.com/GeekKingCloud/g8ldfish/main/install.sh | "$(brew --prefix)/bin/bash"
```

For package installs on macOS, put Homebrew Bash before `/bin` on `PATH` or set `G8LDFISH_BASH` to the modern Bash executable.

Check the installed CLI version with `g8ldfish version`, `g8ldfish -v`, `gf version`, `gf -v`, `g8 version`, `g8 -v`, `goldfish version`, or `goldfish -v`.

On Windows, run the installer from Git Bash. It installs the `g8ldfish`,
`goldfish`, `gf`, and `g8` shell launchers and also writes matching `.cmd`
wrappers so PowerShell and `cmd.exe` can invoke the same commands.
For package installs on Windows, install Git Bash or set `G8LDFISH_BASH` to a Bash executable.

---

## CLI Contract

- `--quiet|-q` is a dispatcher-global flag.
- `--json|-j` is command-local and only belongs after structured-output commands such as `g8ldfish run --json` or `g8ldfish cancel -j`.
- Leading `g8ldfish --json run` and `g8ldfish -j run` are not supported.
- Run `g8ldfish help`, `g8ldfish --help`, or `g8ldfish -h` for the command menu.
- Run `g8ldfish version`, `g8ldfish --version`, `g8ldfish -v`, `gf version`, `gf -v`, `g8 version`, `g8 -v`, `goldfish version`, or `goldfish -v` for the installed CLI version.
- Run `g8ldfish` with no arguments for the interactive menu.
- Normal output shows stage movement, ticket selection, warnings, errors, and summaries. Set `VERBOSE_OUTPUT=true` in `.g8ldfish/config.env` when debugging adapter calls, scheduler detail, or coordinator flow.
- Interactive terminals get lightweight wait indicators while coding-agent tasks are thinking. Colors are auto-detected, disabled for non-TTY output, and never used in JSON stdout.

---

## Commands

Normal output stays focused on step changes, ticket selection, ticket completion, warnings, errors, and final summaries. Set `VERBOSE_OUTPUT=true` in `.g8ldfish/config.env` when debugging adapter details, lifecycle internals, or high-volume orchestration logs. Interactive terminals show lightweight wait indicators while coding-agent tasks are thinking; colors are auto-detected and disabled for non-TTY output.

### `init`
Aliases: `spawn`, `boot`

Create `.g8ldfish/` runtime state for a project.

```bash
g8ldfish init
```

| Flag  | Aliases  | Values  | Description       |
|-------|----------|---------|-------------------|
|       |          |         | No command flags  |

---

### `scan [project-path]`
Aliases: `snoop`, `probe`

Create execution-facing project context from the current repository, or from supplied source material.

```bash
g8ldfish scan /abs/path/to/project
g8ldfish scan --from ./docs/worker-context.md /abs/path/to/project
g8ldfish scan --from "the architecture notes near this project" /abs/path/to/project
g8ldfish scan --from ./docs/context.md --from ./diagrams /abs/path/to/project
g8ldfish scan --form ./docs/worker-context.md /abs/path/to/project
```

| Argument          | Values             | Description                                    |
|-------------------|--------------------|------------------------------------------------|
| `[project-path]`  | path, default `.`  | Project whose `.g8ldfish/` context is updated  |

| Flag       | Aliases  | Values          | Description                                                 |
|------------|----------|-----------------|-------------------------------------------------------------|
| `--from`   |          | path or hint    | Current-state source material. Repeat for multiple sources  |
| `--form`   |          | path or hint    | Typo alias for `--from`                                     |
| `--json`   | `-j`     |                 | Emit the scan summary as JSON                               |
| `--quiet`  | `-q`     |                 | Suppress human-readable output                              |

`project-context/analysis.md` should stay current-state and execution-facing: architecture, conventions, commands, constraints, repo maturity, and missing foundations. `project-context/metadata.json` is derived structured scan metadata. Plain `scan` validates the coding-agent response, writes report artifacts under `.g8ldfish/internal/orchestrator/scan_reports/<n>/`, updates `.g8ldfish/project-context/`, and mirrors `analysis.md` to `.g8ldfish/project_context.md` for compatibility. `--from` can be an exact file/folder path or a natural-language hint that a coding agent resolves to existing local source material; repeat `--from` for multiple sources. Missing values that look like paths fail fast. Re-running `scan --from` later passes the existing canonical context back into the aggregation task so new material can be merged without dropping unrelated useful current-state context. Non-mergeable references such as diagrams, schemas, and linked source material are summarized in `project-context/references.json` and copied under `project-context/references/` when local. If a source folder is a `project-context/` bundle, `analysis.md` is treated as canonical source material and `metadata.json` as supporting derived context. `--form` is accepted as a typo alias. After a scan, g8ldfish asks the selected coding agent to review whether the context is enough for the current ticket queue; missing ticket access or review failure is reported without blocking the context update.

---

### `spec [project-path]`
Aliases: `case`, `eval`

Aggregate future-state product/spec material consumed by workers.

```bash
g8ldfish spec --from ./IDEA.md /abs/path/to/project
g8ldfish spec --from "the product brief and design notes" /abs/path/to/project
g8ldfish spec --from ./IDEA.md --from ./figma-notes /abs/path/to/project
g8ldfish spec --form ./IDEA.md /abs/path/to/project
```

| Argument          | Values             | Description                                 |
|-------------------|--------------------|---------------------------------------------|
| `[project-path]`  | path, default `.`  | Project whose `.g8ldfish/` spec is updated  |

| Flag       | Aliases  | Values          | Description                                                |
|------------|----------|-----------------|------------------------------------------------------------|
| `--from`   |          | path or hint    | Future-state source material. Repeat for multiple sources  |
| `--form`   |          | path or hint    | Typo alias for `--from`                                    |
| `--json`   | `-j`     |                 | Emit the spec summary as JSON                              |
| `--quiet`  | `-q`     |                 | Suppress human-readable output                             |

`spec/spec.md` should describe the product goal or feature target the run is trying to satisfy when the ticket queue does not already carry enough target-state detail. `--from` accepts an exact file/folder path or a natural-language hint that a coding agent resolves to existing local source material; repeat `--from` for multiple source locations. Re-running `spec --from` later passes the existing canonical spec back into the aggregation task so new designs, concept art, architecture diagrams, schemas, links, portable target JSON, or notes can be merged without dropping unrelated target-state context. Non-mergeable references are summarized in `spec/references.json` and copied under `spec/references/` when local.

---

### `run`
Aliases: `swim`, `execute`

Start a fresh orchestrator run against ready tickets.

```bash
g8ldfish run
g8ldfish run --parallel 4
g8ldfish run --tickets 12,14
g8ldfish run --restart 011 --dangerous
g8ldfish run --restart --dangerous
g8ldfish run --restart 011 --tickets 18,19 --dangerous
g8ldfish run --verify heavy
g8ldfish run --dangerous
```

| Flag           | Aliases  | Values                        | Description                                                        |
|----------------|----------|-------------------------------|--------------------------------------------------------------------|
| `--restart`    |          | optional run id or `latest`   | Restore a source cohort; defaults to the latest run                 |
| `--parallel`   |          | `1`-`5`                       | Maximum concurrent workers for this run; overrides `MAX_PARALLEL`   |
| `--tickets`    |          | comma-separated ticket ids    | Run only selected ticket ids after dependency validation           |
| `--verify`    |          | `low`, `medium`, `heavy`      | Override the verification level for this run                         |
| `--dangerous`  |          |                               | Launch workers with the coding-agent adapter's full-access policy  |
| `--json`       | `-j`     |                               | Emit the final run summary as JSON; progress logs move to stderr   |
| `--quiet`      | `-q`     |                               | Suppress human-readable output                                     |

Before loading tickets, `run` checks that current-state project context and the future-state spec are real project files rather than empty placeholders or the shipped example. Interactive runs ask for scan/spec source material when setup is missing; non-interactive runs stop with guidance so token-heavy worker execution does not reach the final review with no usable target context.

Set `CODING_AGENT_DEFAULT` in `.g8ldfish/config.env` to the coding-agent adapter g8ldfish should launch by default. To route a discipline to a different adapter or model, add exact normalized discipline keys such as `CODING_AGENT_FOR_FRONTEND=<adapter-folder>`, `CODING_AGENT_MODEL_FOR_FRONTEND=<model-name>`, `CODING_AGENT_FOR_RESEARCH=<adapter-folder>`, or `CODING_AGENT_MODEL_FOR_RESEARCH=<model-name>`; `Frontend` matches the frontend key, but `UI` does not. Set `CODING_AGENT_MODEL_DEFAULT` only when fresh default-adapter sessions should receive an explicit model flag; resumed sessions keep their original model. Set `ORCHESTRATOR_CODING_AGENT_DEFAULT` and `ORCHESTRATOR_CODING_AGENT_MODEL_DEFAULT` only when run-level g8ldfish tasks such as scan/spec aggregation, worker handoff briefs, batch assessment, reevaluation, or recovery should use a different adapter or model from ticket workers. `check` reports are deterministic and do not launch this adapter. Set `TIMEZONE` to control g8ldfish-created runtime timestamps; `UTC` is the default, `MEXICO` is supported as a fixed `-06:00` alias, and IANA names such as `America/Mexico_City` are accepted when the host can resolve them.

Final reevaluation has its own retry budget because it is the last PR trust gate. `REEVALUATION_MAX_ATTEMPTS=3`, `REEVALUATION_TIMEOUT_ATTEMPT_1=300`, `REEVALUATION_TIMEOUT_ATTEMPT_2=420`, and `REEVALUATION_TIMEOUT_ATTEMPT_3=600` are the defaults. The selected coding-agent adapter must attest enforced read-only containment for this phase; Goldfish stops before review when the adapter cannot do so. g8ldfish retries final-review infrastructure failures such as timeout, missing JSON, or invalid JSON; it does not retry valid product verdicts such as `partially_accomplished` or `not_accomplished`.

The built-in Codex final-review containment requires a Codex CLI whose `codex exec` supports `--sandbox read-only`, `--ephemeral`, `--ignore-user-config`, and `--ignore-rules`. Goldfish runs that command with a fresh auth-only temporary `CODEX_HOME`, so ambient user config, user MCP servers, hooks, installed plugins, and project trust state are not loaded; the standalone review clone therefore remains untrusted and its project `.codex` config, hooks, and rules are ignored. Authentication must work from `CODEX_API_KEY` or a regular non-linked `CODEX_HOME/auth.json`; provider settings or authentication that depend on other user-home files are incompatible with this containment mode. The adapter attests the effective argv and isolated-home policy before launch and fails closed when those requirements are unavailable or drift.

g8ldfish does not install or inject coding-agent skills. Each selected coding-agent adapter runs through that agent's own CLI and normal working environment, so workers can use skills available to that local agent setup. Skills do not cross agent brands; project-local skills must be present where the selected agent normally discovers them, including inside the worker worktree when the agent expects project-scoped skill files.

g8ldfish exports ticket, prompt, run, worktree, and report file paths to each worker. Workers run on the same OS as the g8ldfish process. Before workers start, `run` performs a local runtime capability preflight against the selected ready tickets and current spec. Missing required build/runtime tools such as Unreal, Godot, Unity, Android SDK, Docker, Node/npm, or Python block only the tickets that require them when ticket ownership is known; unrelated ready work can continue. If ownership cannot be determined safely, the preflight fails closed for the selected queue. Missing target proof runtimes are recorded as pending target proof when implementation can still proceed honestly.

For human operators, `g8ldfish run` prints progress logs while the run is moving unless `--quiet` is set. These logs announce queue loading, stale-ticket recovery, batch starts, ticket assignment, worker launch, worker progress markers, quality review, verification, integration, retries, blocked tickets, and final summary status. With `--json`, the final summary stays on stdout and progress logs go to stderr.

`VERIFICATION_LEVEL` controls the post-worker verification gates before integration. The default `medium` level makes one result-aware risk decision that either requires both quality review and independent verification or skips both. The decision records the assigned-base-to-candidate revision range and checks changed paths across the complete candidate delta, including multi-commit workers. `low` skips those extra gates, and `heavy` requires both for every non-Research worker success. Use `g8ldfish run --verify low|medium|heavy` to override the project config for one run. Quality review checks security, correctness, evidence, tests, integration, cleanup, docs, and maintainability risk. Independent verification inspects the exact candidate SHA in a fresh immutable worktree and returns bounded structured checks and findings; Goldfish exports a run-scoped `ORCHESTRATOR_TEMP_ROOT` outside that worktree for caches, generated evidence, and disposable candidate copies. Invalid output, a mismatched SHA, worktree mutation, or a non-passing verdict fails closed. When `VERIFY_CMD` is configured, Goldfish runs it in a second fresh worktree at the same SHA, then runs it again after integration. A valid blocked verdict remains a proof blocker rather than being flattened into an implementation failure.

The prompts use familiar development responsibilities: the run-level handoff is the Technical Product Owner and Chief Architect, each ticket worker is a discipline-routed Development Specialist, quality review is the QA Lead, and the fresh verifier is the Verification Engineer. These are responsibility boundaries inside the existing orchestration turns, not a skill dependency, permanent team, role registry, or requirement to use different coding-agent products or models.

Ticket-manager-specific project overrides live in `.g8ldfish/internal/adapters/ticket_managers/<adapter>.env`. Coding-agent-specific project overrides live in `.g8ldfish/internal/adapters/coding_agents/<adapter>.env`. g8ldfish parses these files as inert `KEY=value` data and only loads documented keys from the selected adapter's template.

Workers must write a structured completion report to `ORCHESTRATOR_COMPLETION_REPORT_FILE`. For proof-sensitive tickets, g8ldfish treats worker success as phased work: implementation, local verification, target-runtime proof, and cleanup.

`g8ldfish run` always creates the next fresh run id. Use `g8ldfish resume [latest|RUN_ID]` to continue an existing run; run ids are not accepted as positional `run` arguments. `MAX_PARALLEL` in `.g8ldfish/config.env` sets the default concurrency, and `--parallel` overrides it for one command. Parallel values accept `1` through `5`; when greater than `1`, g8ldfish asks the coding agent to assign conflict lanes so independent tickets can share a batch while likely-overlapping work is serialized.

Use `g8ldfish run --restart [RUN_ID|latest] --dangerous` when the complete source attempt should be discarded. Omitting the selector defaults to `latest`. Restart restores every ticket in that run's authoritative cohort to its captured status and Goldfish-owned failure/approval state, creates the next run from the source run's captured base commit, and leaves ticket content, size, priority, dependencies, and comments untouched. When `--tickets` is also present, the full source cohort is still restored but only the selected tickets enter the new run cohort. Selected dependencies are validated against the projected restored queue before any mutation, so a selected ticket whose reset dependency is not also selected fails safely.

Restart is deliberately fail-closed. It requires the non-empty immutable cohort and base metadata written when the source run started, rejects newer overlapping run evidence and malformed newer cohort snapshots, verifies adapter state after restoration and rollback, and records transaction evidence in the new run's `restart.json` if a mutation fails. Runs without an authoritative source snapshot cannot be restarted destructively; review the remaining evidence, use `g8ldfish clean --dangerous` only when abandoning it is intentional, then start a fresh run instead of treating inferred history as exact.

`restart.json` is also the write-ahead recovery record. Goldfish persists the in-flight ticket, every applied restoration, and staged source-process quarantine before continuing; `INT`/`TERM` attempts immediate rollback, and the next `run`, `retry`, or approved `clean` repairs any interrupted restart before starting new work. A rollback that cannot be verified remains `partial_failure` and blocks execution. After manual review, `g8ldfish clean --dangerous` marks that transaction abandoned before archiving its evidence so later runs are not permanently gated.

The selected execution scope is written to `run.json` before restart becomes terminal. If execution is interrupted before `ticket-cohort.json` exists, `g8ldfish resume RUN_ID` restores that exact selection instead of expanding to every Ready ticket.

g8ldfish creates a durable integration branch for each run. `G8LDFISH_BRANCH` is the branch prefix and defaults to `g8ldfish`, so run `001` rolls up to `g8ldfish_001` and run `002` rolls up to `g8ldfish_002`. A normal fresh run starts from `BASE_BRANCH` or `BASE_REMOTE/BASE_BRANCH`; a retry starts from the selected source run's exact integration commit so already-completed ticket work carries into the new run. Each run records the Ready tickets it accepted in `ticket-cohort.json`. Retry uses that source cohort as its queue boundary, so tickets added before a later planning/execution cycle are not reset or scheduled accidentally. If the source run failed before creating an integration branch and has no integrated work, retry uses the resolved base commit instead. Worker branches and worktrees are temporary; each successfully integrated ticket still lands as its own `worker: #<id> <title>` commit on that run's integration branch.

A completed run removes its disposable `runs/<id>/tmp/` tree and g8ldfish-owned worktrees after `summary.json` is written. A failed, blocked, or incomplete run keeps those artifacts so `check` can diagnose them and `retry` can preserve the failed run while launching new work. Starting a fresh `g8ldfish run` without a run id means starting over; before creating the next run, g8ldfish removes scratch from previous runs while keeping small evidence such as summaries, logs, results, notes, prompts, and check reports.

When `--tickets` selects a ticket whose dependencies are neither complete nor included in the selected set, g8ldfish fails before creating run state and lists the blocked selected ticket plus the missing dependency ids.

Before scheduling the next batch, `g8ldfish run` asks the selected adapter to recover stale `In Progress` tickets when that adapter supports such recovery. If a stale registered worker already wrote an already-integrated success result, g8ldfish repairs run state and moves the ticket to the adapter's integrated success status. If the worker only reached pre-integration success, g8ldfish does not promote it to done from the result shape alone; recovery must re-enter the completion-report path, integrate the worker commit, and pass integration verification first.

**Use cases:**

| Goal                             | Command                          |
|----------------------------------|----------------------------------|
| Start the normal execution path  | `g8ldfish run`                   |
| Discard and rerun the latest complete source cohort | `g8ldfish run --restart --dangerous` |
| Restore a cohort but execute a subset | `g8ldfish run --restart 011 --tickets 18,19 --dangerous` |
| Run one or more known tickets    | `g8ldfish run --tickets 12,14`   |
| Increase worker concurrency      | `g8ldfish run --parallel 4`      |
| Require heavier verification     | `g8ldfish run --verify heavy`   |

---

### `resume [ID|latest]`
Aliases: `awaken`, `unpause`

Resume the latest or selected existing run without retry prep, cleanup, ticket reset, or fresh run-id creation.

```bash
g8ldfish resume
g8ldfish resume latest
g8ldfish resume 12
g8ldfish resume 12 --parallel 2 --verify heavy
g8ldfish awaken
g8ldfish unpause
```

| Argument        | Values                   | Description                                   |
|-----------------|--------------------------|-----------------------------------------------|
| `[ID\|latest]`  | run id, `latest`, empty  | Existing run to resume; empty means `latest`  |

| Flag           | Aliases  | Values                        | Description                                             |
|----------------|----------|-------------------------------|---------------------------------------------------------|
| `--parallel`   |          | `1`-`5`                       | Maximum concurrent workers if scheduling continues; overrides `MAX_PARALLEL` |
| `--tickets`    |          | comma-separated ticket ids    | Limit resumed scheduling to selected ticket ids         |
| `--verify`    |          | `low`, `medium`, `heavy`      | Override the verification level for resumed scheduling     |
| `--dangerous`  |          |                               | Launch new worker attempts with the full-access policy  |
| `--json`       | `-j`     |                               | Emit the final run summary as JSON                      |
| `--quiet`      | `-q`     |                               | Suppress human-readable output                          |

With no run id, `g8ldfish resume` resumes the latest existing run. Use this when a run was interrupted or paused but its current run state is still the correct source of truth. Use `retry` instead when you want g8ldfish to prepare failed or blocked tickets and launch a new run id.

**Use cases:**

| Goal                                | Command                             |
|-------------------------------------|-------------------------------------|
| Continue the latest existing run    | `g8ldfish resume`                   |
| Continue a specific run             | `g8ldfish resume 012`               |
| Resume with heavier verification    | `g8ldfish resume --verify heavy`   |

---

### `retry [ID|latest]`
Aliases: `loop`, `stim`

Prepare the latest failed, blocked, in-progress, or approval-pending run for another attempt by moving stale tickets back to `Ready`, preserving selected run evidence and scratch for diagnosis, clearing failure counters and approval holds, and then launching a fresh run id from the selected run's integrated commit.

With no run id, `g8ldfish retry` prepares retryable tickets from the latest run summary, run state, adapter status, approval ledger, and recorded ticket cohort, then starts a new run. The fresh run is explicitly scoped to unfinished tickets from that source cohort while inheriting its completed code. A positional number selects a run id, so ticket targeting requires `--tickets`. When a selected older run has newer runs that already integrated completed work, retry fails before queue mutation and asks for the newest applicable run; otherwise Git could omit code that the ticket manager already considers complete.

By default, `g8ldfish retry` also moves failed `Backlog` tickets from the source run back to `Ready`. Use `--leave` to leave source-run backlog tickets alone, or `--backlog` to move every `Backlog` ticket in the recorded source cohort to `Ready`. Tickets outside that cohort are not mutated or scheduled. In-run retries after `agent_timed_out` keep the ticket size but add `WORKER_TIMEOUT_FAIL_BUFFER` seconds for each prior `agent_timed_out` failure in the current run. Use `--scale` for a separate cross-run size-tier bump of timeout-failed retry tickets; if any selected timeout-failed ticket is already `XL`, g8ldfish fails before mutation. Retry validates that ticket plan before stopping anything, then identity-verifies and stops source-run workers, direct adapter runners, and project-scoped runtime processes before stale recovery or queue mutation. Ticket status, size, failure counters, and approval holds are prepared under a recoverable transaction. Rollback compensates only applied or in-flight work, preserves unrelated state, refuses already-visible conflicts, reverifies the result, and leaves durable `partial_failure` evidence when exact restoration is unsafe. Adapter mutations are not atomic compare-and-set operations, so an external update racing the rollback write cannot be guaranteed safe. Recovered tickets are removed from the retry set. Retry preserves source-run evidence and scratch; use `g8ldfish clean --dangerous` separately only when that diagnostic state is intentionally being abandoned.

```bash
g8ldfish retry
g8ldfish retry latest
g8ldfish retry 12 --tickets 30
g8ldfish retry --leave
g8ldfish retry --backlog --scale
g8ldfish retry --verify heavy
g8ldfish retry --tickets 30 --parallel 2 --json
```

| Argument        | Values                   | Description                                      |
|-----------------|--------------------------|--------------------------------------------------|
| `[ID\|latest]`  | run id, `latest`, empty  | Source run for retry prep; empty means `latest`  |

| Flag           | Aliases  | Values                        | Description                                                                    |
|----------------|----------|-------------------------------|--------------------------------------------------------------------------------|
| `--tickets`    |          | comma-separated ticket ids    | Choose retryable ticket ids; positional numbers still select run ids           |
| `--backlog`    |          |                               | Move every source-cohort Backlog ticket to Ready before the fresh run          |
| `--leave`      |          |                               | Leave Backlog tickets alone; cannot be combined with `--tickets`               |
| `--scale`      |          |                               | Increase timeout-failed retry tickets by one size tier                         |
| `--parallel`   |          | `1`-`5`                       | Maximum concurrent workers for the launched run; overrides `MAX_PARALLEL`       |
| `--verify`    |          | `low`, `medium`, `heavy`      | Verification level for the launched run                                      |
| `--dangerous`  |          |                               | Grant the launched workers full-access policy for this invocation               |
| `--json`       | `-j`     |                               | Emit the retry summary as JSON                                                 |
| `--quiet`      | `-q`     |                               | Suppress human-readable output                                                 |

**Use cases:**

| Goal                                            | Command                               |
|-------------------------------------------------|---------------------------------------|
| Retry the latest failed or blocked run          | `g8ldfish retry`                      |
| Retry one ticket from a selected run            | `g8ldfish retry 012 --tickets 30`     |
| Move source-run backlog tickets back to ready   | `g8ldfish retry --backlog`            |
| Preserve backlog state while retrying failures  | `g8ldfish retry --leave`              |

---

### `clean`
Aliases: `scavenge`, `sweep`

Close out eligible run state without launching workers. By default, only unfinished and unknown runs are eligible; `--completed` also includes finalized runs. Use repeated `--keep latest|RUN_ID...` occurrences with comma-separated or space-separated selectors to explicitly preserve one or more active runs. Unfinished retained runs remain complete `retry` sources; explicitly keeping a finalized run is harmless without `--completed`.

Protected run directories, temporary data, process records, worktrees, worker branches, integration branches, failure counters, approval holds, and ticket cohorts are not changed. Numeric selectors are normalized, duplicates collapse, and every `latest` selector resolves across all active runs from the same snapshot captured under the project command lock. Stale command-lock metadata may be removed before that snapshot so the command can acquire its lock; after lock acquisition, selectors, cleaned/protected cohorts, ticket targets, and scale targets are validated read-only before process records, recovery transactions, archives, tickets, or Git state can change. This protection remains in force with `--backlog` and `--scale`; protected registered, unregistered, or unscoped live processes block clean. Unfinished integration branches are deleted only after successful evidence archival and verified ownership. Successful integration branches remain available even when `--completed` archives their finalized run state.

With `--backlog`, every current `Backlog` ticket outside protected cohorts is moved to `Ready`. With `--scale`, timeout-failed tickets outside those cohorts are bumped one size tier. Summary failed/blocked ids and failure-ledger ids are constrained to the authoritative union of cleaned cohorts. In an interactive terminal, clean prompts once per eligible run not explicitly kept and a decline protects that run; non-interactive use requires `--dangerous`. Clean recovers completed stale worker attempts, clears applicable failure and approval holds, archives non-temp run evidence, removes run-scoped `tmp/` trees and worktrees, and removes proven run-owned branches. If locked disposable `run/tmp` data cannot be removed, clean can preserve non-temp evidence in `failed-runs/` and leave only that tmp directory behind with an archive warning. Clean always exits after closeout; it does not start workers.

JSON output reports `protected_run_ids`, `explicit_kept_run_ids`, `declined_run_ids`, and `automatically_excluded_run_ids` separately. `kept_run_ids` and `kept_ticket_ids` refer only to explicit `--keep` selections; protected ids include every run or ticket excluded from mutation for any reason.

```bash
g8ldfish clean --dangerous
g8ldfish clean --keep latest --dangerous
g8ldfish clean --keep 016,017 --keep 020 021 --dangerous
g8ldfish clean --completed --dangerous
g8ldfish clean --backlog --scale --dangerous
```

| Flag           | Aliases  | Values             | Description                                                                 |
|----------------|----------|--------------------|-----------------------------------------------------------------------------|
| `--keep`       |          | `latest`, run ids  | Explicitly preserve active runs; repeat or separate with commas or spaces   |
| `--completed`  |          |                    | Include finalized runs while preserving successful integration branches     |
| `--backlog`    |          |                    | Move every current Backlog ticket outside protected cohorts to Ready        |
| `--scale`      |          |                    | Increase timeout-failed tickets outside protected cohorts by one size tier  |
| `--dangerous`  |          |                    | Approve destructive cleanup in non-interactive mode                         |
| `--json`       | `-j`     |                    | Emit the clean summary as JSON                                              |
| `--quiet`      | `-q`     |                    | Suppress human-readable output                                              |

**Use cases:**

| Goal                                            | Command                                           |
|-------------------------------------------------|---------------------------------------------------|
| Archive and remove abandoned scratch            | `g8ldfish clean --dangerous`                      |
| Clean older runs but retain the newest active run | `g8ldfish clean --keep latest --dangerous`       |
| Retain a specific active run for later retry     | `g8ldfish clean --keep 016 --dangerous`           |
| Prepare all backlog tickets for a later run     | `g8ldfish clean --backlog --dangerous`            |
| Bump timeout-failed work before a later run     | `g8ldfish clean --scale --dangerous`              |
| Prepare then explicitly start worker execution  | `g8ldfish clean --dangerous` then `g8ldfish run`  |

---

### `check [ID|latest]`
Aliases: `peek`, `ping`

Build a deterministic diagnosis of the latest run. Reporting does not launch a coding agent, so diagnosis and next commands remain available without model access.

```bash
g8ldfish check
g8ldfish check latest
g8ldfish check 12
g8ldfish check 12 --ticket 14
g8ldfish check 12 --fix
g8ldfish check 12 --ticket 14 --fix
g8ldfish check --json
```

| Argument        | Values                   | Description                                    |
|-----------------|--------------------------|------------------------------------------------|
| `[ID\|latest]`  | run id, `latest`, empty  | Run to inspect; empty means latest active run  |

| Flag        | Aliases  | Values     | Description                                              |
|-------------|----------|------------|----------------------------------------------------------|
| `--ticket`  |          | ticket id  | Diagnose one ticket within the selected run              |
| `--fix`     |          |            | Run an explicitly eligible bounded recovery under lock   |
| `--json`    | `-j`     |            | Emit the check summary as JSON                           |
| `--quiet`   | `-q`     |            | Suppress human-readable output                           |

The deterministic diagnosis normalizes every issue with `what_happened`, `what_tried`, `what_remains`, `recommended_fix`, `agent_fix_prompt`, and an executable, non-circular `next_command`. Normal output explains each root problem and collapses dependency-only blockers into one waiting count and one `resume` command. Reports are rendered from fresh artifacts under an atomically allocated `.g8ldfish/internal/orchestrator/runs/<id>/check_reports/<report-number>/report.md`; `check` does not send runtime evidence or adapter errors to a coding agent. Allocation retries are bounded, and every report records the canonical identity of its deterministic input and current non-report run artifacts. `--json` and `VERBOSE_OUTPUT=true` retain fix errors, machine reason codes, evidence paths, and detailed structural ticket artifacts while raw adapter errors stay in their owned runtime files. `--quiet` suppresses human progress output.

During a run, diagnosed acceptance failures and real product-behavior failures do not stop at the first bad candidate. Goldfish first retries the preserved candidate with the assessor's repair instruction, then may start a clean candidate from the current integration state. These attempts share the configured `MAX_FAILURES` bound. If that bound is exhausted, normal output states what failed, what Goldfish tried, what remains, the recommended repair, a reusable prompt for another coding agent, and the exact ticket-scoped retry command. Unrelated backlog tickets are not included in that command.

Worker capability requests use fixed pairs: `permission/command_escalation`, `bootstrap/git_safe_directory`, `bootstrap/temp_root`, `bootstrap/project_runtime`, or `runtime/target_runtime_access`. Goldfish rejects mismatched or unknown pairs instead of guessing the worker's intent.
Each ticket attempt may write one request file. Both repeated identical grants and total capability grants are capped by `MAX_FAILURES`.

`--ticket` scopes the deterministic check JSON and report to one ticket. It can diagnose a ticket from `state.json`, `results/<ticket>.json`, ticket artifacts, completion reports, and attempt logs even before the run has written a final summary.

`--fix` completes deterministic diagnosis and report generation without the project command lock, then acquires the lock immediately before mutation, rebuilds diagnosis and eligibility under the lock, and dispatches only that single eligibility result. Currently the only automatic action is rerunning the existing final-review path for a completed run whose established integration branch and exact integrated head remain valid. Recovery ignores serialized `integration_dir` and PR paths: it derives the canonical run-owned worktree and artifacts, validates the branch, head, linked-worktree `.git` assignment, common Git directory, clean status, and link-free containment, and refuses main-checkout, noncanonical, dirty, stale, or ambiguous assignments without deleting operator work. A final-review agent result is rejected if it mutates the worktree. The exact reviewed commit is persisted in canonical final-review JSON, summary, PR, and finally state artifacts; `check` revokes stale readiness if those artifacts disagree or the branch moves. The lock is released before a fresh deterministic post-fix report is written. Ticket/product repairs, moved or wrongly checked-out branches, approvals, and external runtime needs are `not_auto_fixable`; check returns their reusable prompt and exact command without launching a mutating repair agent. JSON records pre/post report evidence, eligibility, lock evidence, action status, and deterministic before/after state.

**Use cases:**

| Goal                      | Command                           |
|---------------------------|-----------------------------------|
| Inspect the latest run    | `g8ldfish check`                  |
| Inspect a specific run    | `g8ldfish check 012`              |
| Inspect one ticket        | `g8ldfish check 012 --ticket 14`  |
| Ask for a bounded repair  | `g8ldfish check 012 --fix`        |

---

### `cancel`
Aliases: `forget`, `terminate`

Stop live g8ldfish work recorded for the current project and clean stale runtime records.

```bash
g8ldfish cancel
g8ldfish cancel --json
g8ldfish cancel -j
```

| Flag       | Aliases  | Values  | Description                               |
|------------|----------|---------|-------------------------------------------|
| `--json`   | `-j`     |         | Emit one machine-readable summary object  |
| `--quiet`  | `-q`     |         | Suppress human-readable output            |

`cancel` reads `.g8ldfish/internal/orchestrator/runtime/processes/*.json` and `.g8ldfish/internal/orchestrator/runtime/command-lock/info.json`, sends TERM, waits briefly, then sends KILL to survivors. It also stops unregistered runtime processes only when their command line is scoped to this project’s `.g8ldfish/internal/orchestrator/runs`, `worktrees`, or `runtime` paths. It does not mutate tickets or archive run state.

---

### `install`

Install g8ldfish locally. `install` has no subcommand aliases.

```bash
g8ldfish install
```

| Flag  | Aliases  | Values  | Description       |
|-------|----------|---------|-------------------|
|       |          |         | No command flags  |

---

### `update`
Aliases: `patch`

Update a local g8ldfish install. Package-manager installs print npm/Bun update guidance and only sync project files.

```bash
g8ldfish update
g8ldfish update --walk
npm update -g g8ldfish
bun update -g g8ldfish
```

| Flag      | Aliases  | Values  | Description                                                          |
|-----------|----------|---------|----------------------------------------------------------------------|
| `--walk`  |          |         | Search parent directories for a project `.g8ldfish/` folder to sync  |

---

### `help`
Aliases: `--help`, `-h`

Print the command menu and global flag summary.

```bash
g8ldfish help
g8ldfish --help
g8ldfish -h
```

| Flag  | Aliases  | Values  | Description       |
|-------|----------|---------|-------------------|
|       |          |         | No command flags  |

---

### `version`
Aliases: `--version`, `-v`

Print the g8ldfish CLI version from the checked-in `VERSION` file.

```bash
g8ldfish version
g8ldfish --version
g8ldfish -v
```

| Flag  | Aliases  | Values  | Description       |
|-------|----------|---------|-------------------|
|       |          |         | No command flags  |

---

### `uninstall`
Aliases: `flush`, `purge`

Remove a local g8ldfish install.

```bash
g8ldfish uninstall
```

| Flag  | Aliases  | Values  | Description       |
|-------|----------|---------|-------------------|
|       |          |         | No command flags  |

---

## Execution Model

The normal operator path is intentionally small: initialize/configure the project once, keep project context and the spec current when needed, then run `g8ldfish run`. A healthy project should not require the operator to understand every recovery command before useful work starts.

| Situation                             | Command                               | Required input                                                | Main output                                                                   |
|---------------------------------------|---------------------------------------|---------------------------------------------------------------|-------------------------------------------------------------------------------|
| First setup                           | `g8ldfish init`                       | Project path plus adapter choices in `.g8ldfish/config.env`   | `.g8ldfish/` runtime state and documented config                              |
| Add or refresh current-state context  | `g8ldfish scan [--from PATH_OR_HINT]` | Repository, source hints, or explicit source files/folders     | `.g8ldfish/project-context/analysis.md` and scan review artifacts             |
| Add or refresh target-state spec      | `g8ldfish spec --from PATH_OR_HINT`   | Product, design, architecture, proof hints, or source files    | `.g8ldfish/spec/spec.md` and preserved references                             |
| Happy path execution                  | `g8ldfish run`                        | Ready tickets from the selected adapter                       | Integrated worker commits, run state, progress logs, and `summary.json`       |
| Restart a complete source attempt     | `g8ldfish run --restart [RUN] --dangerous` | Authoritative source cohort and captured base commit      | Fully restored source cohort plus a new run from the original base            |
| Resume an existing run                | `g8ldfish resume [RUN]`               | Existing run artifacts                                        | The selected run id continues from recorded state                             |
| Understand a problem                  | `g8ldfish check [RUN] [--ticket ID]`  | Existing run artifacts                                        | Human-readable report, issue details, evidence paths, and next-step commands  |
| Stop live work                        | `g8ldfish cancel`                     | Current project                                               | Stops registered live g8ldfish processes without changing ticket queues       |
| Try failed work again                 | `g8ldfish retry [RUN]`                | Failed, blocked, in-progress, or approval-pending run state   | Preserved failed-run evidence and a fresh run based on its integrated commit  |
| Close out or selectively retain state | `g8ldfish clean [--keep RUN...] [--completed] --dangerous` | Explicit danger acknowledgement and optional eligible run selectors | Archived evidence, removed scratch, and optionally preserved retry state |

Use `run` when you want a new attempt from `BASE_BRANCH` and the current Ready queue. Add `--restart [RUN]` when the selected run's complete cohort and implementation should return to their captured starting state; omit `RUN` to select `latest`. Use `resume` when you want the same run id to continue from its existing run state. Use `check` before cleanup when a failed or incomplete run may still contain useful evidence. Use `retry` when a new run should retain the selected run's integrated successes while retrying unfinished work. Use an explicit unfinished run ID with `clean --keep` when preserving retry viability matters; `latest` means the newest active run and may already be finalized.

| Intent                                            | Command                               | Scratch behavior                                                                                           | Ticket/queue behavior                                                                                   | Starts workers  |
|---------------------------------------------------|---------------------------------------|------------------------------------------------------------------------------------------------------------|---------------------------------------------------------------------------------------------------------|-----------------|
| Start current Ready work from scratch             | `g8ldfish run`                        | Removes previous run tmp/worktree scratch before creating the next fresh run id                            | Uses current Ready tickets                                                                              | Yes             |
| Discard and restart an authoritative source run   | `g8ldfish run --restart [RUN] --dangerous` | Starts the next run from the source's captured base and records restoration evidence                  | Defaults to `latest`; restores the full source cohort; `--tickets` independently limits new execution    | Yes             |
| Continue the same run id                          | `g8ldfish resume [RUN]`               | Keeps selected run scratch/worktrees and continues from recorded state                                     | Uses the selected run state and current adapter queue                                                   | Yes             |
| Inspect a failed or incomplete run                | `g8ldfish check [RUN]`                | Preserves run tmp/worktree scratch for diagnosis                                                           | Does not mutate tickets                                                                                 | No              |
| Retry failed work with preserved diagnosis state  | `g8ldfish retry [RUN]`                | Preserves source scratch and starts a fresh run id from the source integration commit                      | Moves retryable failed, blocked, in-progress, approval-held, and default Backlog tickets back to Ready  | Yes             |
| Close out unfinished and unknown run state        | `g8ldfish clean --dangerous`          | Archives non-temp evidence and removes run tmp, worktrees, and eligible run-owned branches                  | Prepares applicable failed/stale ticket state, with optional backlog/scale flags                        | No              |
| Clean other state but retain retry sources        | `g8ldfish clean --keep RUN... --dangerous` | Leaves selected runs, process records, scratch, worktrees, and branches intact                           | Protects the selected runs' unioned ticket cohorts from all clean mutations                             | No              |
| Stop live work without changing queues            | `g8ldfish cancel`                     | Does not archive runs, reset tickets, or clean scratch                                                     | Does not mutate tickets                                                                                 | No              |

Run ids are immutable evidence folders. A normal `retry` does not continue inside the same run id; it prepares unfinished tickets from the selected run's recorded cohort, preserves that run's evidence and scratch, then launches the next fresh run id from the selected integration commit. Completed source-run tickets stay complete because their code is already in that commit. Tickets from earlier or later queue cycles remain outside the retry scope. `clean --dangerous` and a fresh `run` abandon the old run baseline.

`--dangerous` is a per-command operator grant, not one single behavior and not a persisted config setting. On `run` and worker-launching retry paths, it allows the selected coding-agent adapter to run with its dangerous or full-access policy for that invocation. On `clean`, it also confirms destructive cleanup without an interactive prompt. Cleanup remains scoped to g8ldfish-owned runtime paths, g8ldfish-owned worktrees, and temporary worker branches protected by the normal branch safety checks; it is not blanket permission to delete arbitrary project state. Interactive shells may prompt for clean when `--dangerous` is omitted; automation should pass the flag only when that cleanup is intended.

## Project State

Each project gets a `.g8ldfish/` runtime home:

- `.g8ldfish/config.env` stores the main g8ldfish project config
- `.g8ldfish/` stores user-facing project context, spec, and run changelog
- `.g8ldfish/internal/orchestrator/` stores orchestrator-only run ledgers, worktrees, and approval/runtime state
- `.g8ldfish/internal/worker/` stores worker memory, research summaries, and merge-pending worker notes
- `.g8ldfish/internal/adapters/` stores optional project-local adapter override files

Inside `.g8ldfish/`:

| File                               | Purpose                                                                     |
|------------------------------------|-----------------------------------------------------------------------------|
| `project-context/analysis.md`      | Portable project-specific guidance injected into workers                    |
| `project-context/metadata.json`    | Derived structured scan metadata used by worker prompts and scan consumers  |
| `project-context/references.json`  | Summaries and copied paths for preserved current-state references           |
| `project_context.md`               | Compatibility copy of `project-context/analysis.md`                         |
| `spec/spec.md`                     | Shared future-state product/spec context injected into workers              |
| `spec/references.json`             | Summaries and copied paths for preserved future-state references            |
| `changelog.md`                     | Shared summary of integrated worker changes                                 |

Inside `.g8ldfish/internal/orchestrator/`:

| File                         | Purpose                                                                                                                           |
|------------------------------|-----------------------------------------------------------------------------------------------------------------------------------|
| `runs/`                      | Run summaries, worker tickets, logs, adapter-operation files, and run-scoped `tmp/` worker cache while a run is active or failed  |
| `scan_reports/`              | Coding-agent generated project_context reports from `g8ldfish scan`                                                               |
| `scan_reviews/`              | Coding-agent scan sufficiency reviews from `g8ldfish scan` updates                                                                |
| `worktrees/`                 | Integration and worker worktrees while a run is active, failed, or retry-diagnostic evidence is still preserved                   |
| `failed-runs/`               | Clean archives for non-temp run evidence from failed, blocked, timed-out, interrupted, or intentionally abandoned runs           |
| `runtime/processes/`         | Registry of live worker and adapter process trees so retry, clean, and cancel can stop stale work before new execution or cleanup |
| `runtime/command-lock/`      | Project command owner record used for command exclusivity and cancellation                                                        |
| `approval-pending.json`      | Tickets waiting on a g8ldfish approval follow-up                                                                                  |
| `failure-counts.json`        | Retry counters for repeated failures                                                                                              |
| `runtime-capabilities.json`  | Latest runtime capability preflight matrix plus any granted proof/runtime capabilities outside an active run                      |
| `policy-grants.json`         | Persisted dangerous-mode grants outside an active run                                                                             |

Inside `.g8ldfish/internal/worker/`:

| File                   | Purpose                                                                                                    |
|------------------------|------------------------------------------------------------------------------------------------------------|
| `lessons_learned.md`   | Reusable worker-to-worker notes injected into later worker prompts                                         |
| `research/summary.md`  | Shared execution-facing research summary written by Research tickets                                       |
| `temp/`                | Per-worker temporary changelog, lesson, and timeout-wrap-up files before g8ldfish archives or merges them  |

Workers write changelog and lessons entries to `.g8ldfish/internal/worker/temp/`. The orchestrator merges changelog entries into the visible `.g8ldfish/changelog.md` project run history and lessons into `.g8ldfish/internal/worker/lessons_learned.md`.

The checked-in `.g8ldfish.example/` folder includes a small static run under `internal/orchestrator/runs/001/` so the runtime layout can be inspected without launching a real coding agent.

## Config

`.g8ldfish/config.env` is the main project configuration file. It selects the ticket-manager adapter with `ADAPTER`, the default coding-agent adapter with `CODING_AGENT_DEFAULT`, optional discipline-specific coding-agent routes, the run integration branch prefix with `G8LDFISH_BRANCH`, and runtime defaults such as timeouts, verification level, timezone, and verbose output. g8ldfish rejects unsupported config keys instead of silently ignoring them.

Ticket-manager-specific project overrides live in `.g8ldfish/internal/adapters/ticket_managers/<adapter>.env`. Coding-agent-specific project overrides live in `.g8ldfish/internal/adapters/coding_agents/<adapter>.env`. g8ldfish parses these files as inert `KEY=value` data and only loads documented keys from the selected adapter's template.

## Adapter Skill Contract

g8ldfish executes ticket manager work through adapter operations. For each operation, g8ldfish writes a request JSON and then either runs an optional adapter-owned `operations.sh` from `adapters/ticket_managers/<adapter>/` or asks the selected coding-agent adapter to perform the operation from `adapters/ticket_managers/<adapter>/AGENTS.md`. Adapter-specific commands and state details stay inside the selected adapter folder; g8ldfish core validates the same response contract in both paths.

For every adapter operation, g8ldfish writes a request JSON object with:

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

Adapter `env` values are optional worker hints. g8ldfish only exports single-line variables that use the selected adapter's uppercase prefix, such as `EXAMPLEADAPTER_STATE_ROOT` for `exampleadapter`; core runtime, shell, Git, temp, path, and coding-agent variables are filtered out.

### Canonical Ticket Schema

Tickets exchanged with g8ldfish use the canonical ticket schema:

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

Ticket manager adapters are discovered from `adapters/ticket_managers/<adapter>/AGENTS.md`, with optional deterministic operation runners at `adapters/ticket_managers/<adapter>/operations.sh`. Coding agent adapters are discovered from `adapters/coding_agents/<adapter>/adapter.sh`. Adapter-specific behavior and state details live inside the selected adapter folder.

## Testing

```bash
bats tests/unit
```

The suite uses offline fixtures and shell stubs. It does not require real coding-agent or external service calls. See `tests/README.md` for focused suites, adapter fixture rules, and OS-specific test notes.

## License

g8ldfish is licensed under the GNU General Public License, version 3. See [LICENSE](LICENSE).
