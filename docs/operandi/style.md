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
  - command file headers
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
4. Use banner comments for major sections.
5. Keep file headers in this order: title line, `Usage:`, optional `Aliases:`, then examples/options blocks when needed.

### Layout and alignment

- Treat aligned text as part of the house style, not incidental formatting.
- Treat any visually aligned block as adjacent vertical lists, not one padded left blob.
- In shell `case` arms, help listings, command menus, comment headers, flag groups, and other columnar blocks, start the next column exactly 2 spaces after the longest item in the previous column.
- In `|`-separated command or alias blocks, each alias position is its own vertical column. The `— description` column is just the final column in that sequence.
- In one contiguous block, shorter rows must preserve the width of later empty columns so the final description column still aligns with rows that have more aliases.
- After the last real item on a row, do not render placeholder `|` separators for those empty trailing columns; pad with spaces only until the description column.
- Preserve that same 2-space rule when adding aliases, flags, descriptions, or assignment columns later.
- In `case` arms that assign `CMD=...`, align the assignment column 2 spaces after the longest matcher pattern in that contiguous block.
- In flag-parsing `case "$1"` blocks, a tiny `--help|-h` arm may stay one line, but other flag arms should prefer multi-line bodies for readability when they set state or shift arguments.
- Human-facing command lists use aligned columns plus an em dash before the description.
- Use the `# ── Section ─────` banner form for shell section dividers in tracked scripts and tests. Do not mix it with older `# -- Section ---` dividers inside the same project.
- Runtime framing should prefer ASCII boxes and aligned field rows that match the actual CLI output.

### Applying the alignment rules

Alignment drifts when it is edited row-by-row and checked by eye. Apply the rules above as a measured, whole-block, whole-surface operation:

1. **Inventory every columnar surface before editing any of them.** For the command family that means the interactive menu `printf` block, the help `printf` block, the dispatcher header comment block, the `case` dispatch arms, and the matching tables and examples in `README.md`, `AGENTS.md`, and `tests/README.md`. They are one shared surface; a row changed in one place must be re-checked in all of them.
2. **Unify wording before aligning.** A command's description must be word-for-word identical across the menu, help output, header comment, and README. Pick the most accurate wording once, propagate it everywhere, then align. Aligning strings that are about to change is wasted work.
3. **Parse each contiguous block as a grid, not as padded strings.** Split every row into its cells — in the menu, `N) name` is one cell; in help and header listings, the canonical name and each alias position are separate cells; the `— description` is always the final cell. Blocks are scoped: a new block (menu vs help vs header) gets its own measured widths.
4. **Compute column widths — never eyeball them.** A column starts exactly 2 spaces after the widest cell in the previous column across *all* rows of the block. Include the awkward rows when measuring: double-digit menu numbers, alias cells that are flags, and rows with no aliases at all. When any cell changes width, recompute and rewrite the entire block — one longer item reflows every row.
5. **Verify by counting characters, not by looking.** Confirm with byte-exact checks: `grep -F` for the exact expected row, or a diff of the full block against the intended layout. Terminal rendering can look aligned while being off by one, especially around `—` and `|`.
6. **Compare the shipped CLI to the docs byte-for-byte.** Run `bash g8ldfish.sh help` and the menu, and diff the output against the `README.md` examples. Doc examples are exact transcripts of runtime output, not approximations.
7. **Pin the drift-prone rows in tests.** Keep Bats assertions on the rows that historically fall off the grid: the widest row, rows with no aliases, rows whose alias is a flag, the first double-digit menu row, and the menu title banner. Extend these pins when adding commands or aliases.

In Markdown tables, additionally escape any literal `|` inside a cell as `\|` so the cell does not split when rendered, and pad every cell so the pipes form straight vertical lines in the source.

### Module headers

- Shared `funcs/*.sh` and `funcs/**/*.sh` files should start with a one-line purpose comment after the shebang.
- Aggregator modules that source submodules should use a banner comment before the sourced block.
- Banner comments attach directly to the section they introduce: do not leave a blank line after the `# ── ...` banner, or after the short explanatory comment block immediately below it.
- Root command lifecycle banners use sentence case for repeated sections such as `Setup`, `Parse flags`, and `Setup project state`.
- Comments should explain invariants, contracts, or tricky flow. Avoid diary-style cleanup notes and temporary transition narration.

### Variable naming

- Constants may use uppercase names. Runtime control flags parsed from CLI options should use local `snake_case` variables where possible.
- If script-level plumbing must be exported between g8ldfish modules, set it explicitly from parsed CLI state in the same command path, and name it so it cannot be mistaken for a supported config key or ambient global knob.
- Do not let pre-existing environment variables change command behavior unless they are documented public config or standard OS runtime inputs.

Example — simple two-column list:

```text
#   init       — Set up .g8ldfish/ runtime state for a project
#   run        — Orchestrate ready tickets with short-lived workers
#   uninstall  — Remove a local g8ldfish install
```

Example — multi-column alias list:

```text
#   install                             — Install g8ldfish locally
#   init       | spawn     | boot       — Set up .g8ldfish runtime state for a project
#   run        | swim      | execute    — Orchestrate ready tickets with short-lived workers
#   uninstall  | flush     | purge      — Remove a local g8ldfish install
```

Example — aligned `case` block:

```bash
case "$choice" in
  1|init|spawn|boot)         CMD="init"       ;;
  4|run|swim|execute)        CMD="run"        ;;
  10|uninstall|flush|purge)  CMD="uninstall"  ;;
esac
```

Example — readable flag parser:

```bash
while [[ $# -gt 0 ]]; do
  case "$1" in
    --help|-h) _show_help "${BASH_SOURCE[0]}"; exit 0 ;;
    --parallel)
      max_parallel="$2"
      shift 2 ;;
    --json)
      ORCHESTRATOR_JSON=true
      export ORCHESTRATOR_JSON
      shift ;;
  esac
done
```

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

