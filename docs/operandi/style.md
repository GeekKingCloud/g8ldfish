# g8ldfish Style Guide

This file preserves the project style guide that previously lived in the root STYLE.md. The root STYLE.md has been retired; agents and contributors should load this file through AGENTS.md or docs/operandi/README.md.

---

# g8ldfish Development Style Guide

This guide is for contributors working on g8ldfish itself. `README.md` is the user contract. `AGENTS.md` is the agent-facing contract.

## Architecture

- `g8ldfish.sh` is the primary CLI dispatcher.
- Each user-facing command lives in its own `*.sh` script; `scan.sh` and `spec.sh` are internal context pipeline units invoked by fresh `run` preflight.
- Shared bootstrap helpers live in `funcs/helpers.sh`.
- Config loading lives in `funcs/config.sh`.
- Adapter selection and folder-name path resolution live in `funcs/config.sh`.
- Adapter-operation request assembly, optional adapter-owned operation dispatch, coding-agent fallback prompts, and validation live in `funcs/adapter_operations.sh`.
- Direct adapter-operation runners must use the shared registered-process lifecycle so cancellation and recovery can identity-verify and stop interrupted mutations.
- Ticket and ordering helpers live in `funcs/tickets.sh`.
- Worker prompts, contracts, and launch flow live in `funcs/agent/*.sh`.
- Non-ticket coding-agent judgment tasks live in `funcs/agent/tasks.sh` and must keep shell-side schema validation and conservative fallbacks.
- `run --scan` and `run --spec` source aggregation are coding-agent tasks. Shell code owns path validation, canonical writes, and reference copying; the agent owns aggregation and summaries.
- Worktree and branch operations live in `funcs/git.sh`.
- Implementation, research-synthesis, independent-verification, and shell-proof checkouts must be standalone temporary repositories at one authorized commit, not linked worktrees that share the project repository's refs and object database. Import a successful worker commit explicitly before integration.
- Scheduling and orchestration state live in `funcs/orchestration/*.sh`.
- Shared cleanup and retry-prep behavior lives in `funcs/run_cleanup.sh`; retry should delegate non-destructive queue/process prep there instead of duplicating it.
- Recovery flows live in `funcs/recovery.sh`.

## Source of truth

- The shipped CLI in `g8ldfish.sh` is the public contract.
- Keep command names, aliases, options, and examples in sync across:
  - `g8ldfish.sh`
  - `bin/g8ldfish.js`
  - `bin/g8ldfish`
  - `bin/goldfish`
  - `bin/gf`
  - `bin/g8`
  - `package.json`
  - `funcs/help/*.txt`
  - `README.md`
  - `AGENTS.md`
  - `tests/README.md`
- Do not document removed features as if they still exist.
- Keep `.g8ldfish/project-context/analysis.md`, `.g8ldfish/project-context/references.json`, `.g8ldfish/spec/spec.md`, and `.g8ldfish/spec/references.json` as the documented context layout.

## Isolation rules

- g8ldfish core must not reference sibling tool runtime files or project-specific state directories.
- g8ldfish core must not hardcode adapter-specific ticket or coding-agent logic. Adapter knowledge belongs under the appropriate adapter namespace.
- g8ldfish core consumes the canonical ticket and comment schema. Do not invent adapter-specific schemas in core code.
- Do not reintroduce cross-OS or cross-host bridge helpers. g8ldfish and the project it operates on must live on the same machine and OS.
- Use `orchestrator` and `worker` in core g8ldfish code.
- Core g8ldfish shell code requires Bash 4.3 or newer and must stay portable across normal modern Bash environments. Do not introduce `timeout`, `gtimeout`, `setsid`, `find -printf`, or Python bootstrap assumptions when a Bash-native implementation will do.
- Do not hardcode absolute machine paths, usernames, WSL bridge paths, or repo-external temp locations into runtime code or permanent tests.
- Do not pass the authoritative project checkout to implementation or verification agents as their project root. Keep prior-run refs, unrelated ticket scratchpads, and coordinator-owned continuity notes out of worker prompts and environment variables.
- Keep bootstrap and update flows lightweight. Do not make normal orchestration commands depend on extra tooling implicitly.

## Shell conventions

### Script shape

1. Start scripts with `set -euo pipefail`.
2. Source `funcs/helpers.sh` for project-aware commands.
3. Keep scripts thin and behavior-oriented.
4. Keep a short file-purpose header. Comment non-obvious constraints (ownership, ordering, portability, safety), not the steps the code already names. Keep tool directives and user-facing generated config guidance.
5. Put command help in `funcs/help/<command>.txt`. Match the CLI, aliases and README. Check both help flags from the checkout and package.

### Layout

Use aligned columns with two spaces after the widest cell. Align each alias column separately; pad absent aliases without trailing pipes. Keep menu and help descriptions consistent and use an em dash before descriptions. Prefer multiline flag arms for state changes. Escape literal pipes in Markdown tables. Check the rendered output and run the dispatch and style tests.

### Variable naming

- Constants may use uppercase names. Runtime control flags parsed from CLI options should use local `snake_case` variables where possible.
- If script-level plumbing must be exported between g8ldfish modules, set it explicitly from parsed CLI state in the same command path, and name it so it cannot be mistaken for a supported config key or ambient global knob.
- Do not let pre-existing environment variables change command behavior unless they are documented public config or standard OS runtime inputs.

### Output and errors

- Prefer `_out` and `_outf` for human output so quiet mode works everywhere.
- Keep machine-readable output behind `--json`.
- Use `_log` or `_run_log` for progress logs that may happen inside output-producing helpers; those logs go to stderr and do not contaminate command substitutions or JSON stdout.
- Long-running orchestration should log start/finish movement for queues, batches, tickets, workers, verification, integration, retries, and blocked states unless `--quiet` is set.
- Normal failure output is an operator handoff, not a dump of internal enums. Use plain-language status labels and present `What happened`, `What Goldfish tried`, `What remains`, `Recommended fix`, `Reusable agent prompt`, and `Next command` in that order. Keep canonical reason codes and artifact paths in JSON or verbose output.
- Use `_error` for fatal script errors.
- Keep menu/help wording visually consistent with the real CLI output.
- When `jq -r` output is fed into shell variables, loops, prompts, or comparisons, use shared text-normalization helpers instead of assuming LF-only output.

## Testing

- Use Bats.
- Add regression tests for each public flag and orchestration rule.
- Package metadata, npm/Bun launchers, and package tarball contents belong in `tests/unit/package.bats`.
- Prefer offline fixtures and stub worker commands.
- Keep test setup in `tests/helpers/setup.bash`.
- Keep prompt and adapter fixtures where their scope lives. Runtime prompt assets used by g8ldfish belong in `prompts/`; prompts created only for tests belong under `tests/`.
- If every coding-agent adapter test uses the same test prompt, keep one shared fixture under `tests/unit/adapters/coding_agents/`. If a prompt is specific to one adapter, keep it in that adapter's own test folder.
- Adapter-specific executable test doubles belong in the specific adapter test folder they support. Extensionless files are acceptable when the fixture intentionally mimics an installed command name.
- Permanent tests should reflect the current product contract; remove temporary debugging tests and traces once the underlying change is verified.
- When testing missing-dependency or fallback branches, isolate only the dependency under test. Do not accidentally remove `bash` or other approved baseline tools while constructing the test environment.
- Prefer helper/env overrides and stub commands over platform-specific test helpers.

## Current direction

- g8ldfish is the execution layer.
- Planning and queue generation happen outside g8ldfish.
- Ticket persistence belongs behind adapter skills.
- Queue and backlog behavior should align with the canonical ticket schema.
- Avoid rebuilding the old monolith or reintroducing cross-tool coupling through convenience shortcuts.

## Documentation

- `README.md` is for users of the shipped CLI.
- `AGENTS.md` is for agents operating g8ldfish through the shipped CLI and adapter contract.
- `docs/operandi/style.md` is for contributors to the repo.
- `CHANGELOG.md` records user-visible behavior changes, installer/update expectations, and portability-impacting changes.
- Keep command examples, menu renderings, and summary output visually consistent with the real CLI.
- Keep full command-alias inventories in `README.md`, not `AGENTS.md`. Agent-facing docs should prefer canonical commands unless an alias is directly required for an automation contract.

