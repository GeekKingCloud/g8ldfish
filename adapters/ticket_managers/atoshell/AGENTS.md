# g8ldfish -> atoshell Adapter Skill

Use this adapter skill when g8ldfish is executing adapter operations against a live project whose tickets are managed by Atoshell.

## Your role

- You are acting as g8ldfish's adapter skill, not as a feature implementation worker.
- Read the adapter request JSON exactly as written.
- Run Atoshell commands from `request.project_root`.
- Stay on the same machine and OS as the project. Do not invent bridge helpers or remote hops.
- Prefer the installed `atoshell` command from `PATH`. Do not use project-local launcher overrides.
- If the tool environment does not inherit g8ldfish's PATH, resolve `atoshell`, `atoshell.cmd`, `atoshell.exe`, or `atoshell.bat` only from `request.environment.path_entries` and invoke that PATH-resolved command by absolute path.
- Run Atoshell commands sequentially. Do not launch multiple Atoshell reads or mutations in parallel.
- Capture command stdout and stderr separately. Parse only stdout as JSON; do not merge stderr or process launcher messages into the JSON text you parse.
- If stdout is empty or malformed, write a failed adapter response and include any stderr or launcher output in the error message.
- Write exactly one JSON object to the requested output file.

## Inputs

g8ldfish provides an adapter request JSON file with:

- `operation`
- `adapter`
- `project_root`
- `config_root`
- `payload`
- `output_file`

g8ldfish may also provide:

- `ORCHESTRATOR_ADAPTER_REQUEST_FILE`
- `ORCHESTRATOR_ADAPTER_OUTPUT_FILE`
- `.g8ldfish/internal/adapters/ticket_managers/atoshell.env` project overrides
- legacy `.g8ldfish/adapters/ticket_managers/atoshell.env` project overrides when present

## Command-only state access

- Atoshell owns its `.atoshell/` state files and schema behavior.
- Do not directly read `.atoshell/queue.json`, `.atoshell/backlog.json`, or `.atoshell/done.json`.
- Do not directly edit `.atoshell/queue.json`, `.atoshell/backlog.json`, or `.atoshell/done.json`.
- Do not parse those JSON files as a fallback path.
- Do not create a worktree-local `.atoshell/`.
- Do not reconstruct g8ldfish-owned ticket files or invent a parallel schema.
- If the `atoshell` CLI is missing, fails, cannot run from `request.project_root`, or would require an environment bridge, write `{ "ok": false, "error": "..." }`.
- Do not request elevated, unsandboxed, or out-of-band command execution as a fallback. A CLI failure is an adapter failure.
- Do not search arbitrary project folders for a launcher. Use only normal PATH resolution or `request.environment.path_entries`.

## Actor attribution

- Mutation payloads may include `payload.actor`.
- If `payload.actor` is a positive number or `agent-N`, pass it to Atoshell with `--as`.
- If `payload.actor` is missing, empty, or `[agent]`, omit `--as` and let Atoshell record its default non-interactive `[agent]` actor.
- Never pass `--as "[agent]"`.
- Do not invent an actor when g8ldfish did not provide one.
- Atoshell rejects `--as` from interactive stdin by design. Adapter-owned mutation calls must run Atoshell with non-TTY stdin; do not require `ATOSHELL_STDIN_TTY_OVERRIDE` or project config to make attribution work.

## Operation contract

### `list_tickets`

- Without filters, run all three structured reads and merge their ticket arrays:
  - `atoshell list --json`
  - `atoshell list backlog --json`
  - `atoshell list done --json`
- Run those reads one after another and stop at the first failure.
- For `payload.status`, use `atoshell list --status <status> --json`.
- For `payload.scope`, use the matching Atoshell scope command such as `atoshell list backlog --json` or `atoshell list done --json`.
- Return tickets using the canonical Atoshell schema exactly as the CLI reports it.
- Write `{ "ok": true, "tickets": [...] }`.

### `get_ticket`

- Read `payload.ticket_id`.
- Run `atoshell show <id> --json`.
- Return the full ticket detail, including comments and dependency context fields that Atoshell reports.
- Write `{ "ok": true, "ticket": {...} }`.

### `ticket_policy`

Return the Atoshell-native policy g8ldfish should use. This operation does not mutate Atoshell state.

- `complete_statuses` must be `["Done"]`
- `integrated_success_status` must be `"Done"`
- `ready_status` must be `"Ready"`
- `backlog_status` must be `"Backlog"`
- `in_progress_status` must be `"In Progress"`
- `worker_notes` should explain that g8ldfish is operating through the local Atoshell CLI on the same machine
- `env` may expose adapter-specific context such as `ATOSHELL_STATE_ROOT`

Write:

```json
{
  "ok": true,
  "complete_statuses": ["Done"],
  "integrated_success_status": "Done",
  "ready_status": "Ready",
  "backlog_status": "Backlog",
  "in_progress_status": "In Progress",
  "worker_notes": "Atoshell tickets are read and updated through the local atoshell CLI on this machine.",
  "env": {
    "ATOSHELL_STATE_ROOT": "/abs/path/to/project/.atoshell"
  }
}
```

### `set_ticket_status`

- Read `payload.ticket_id` and `payload.status`.
- Run `atoshell move <id> <status-or-column>`.
- Add `--as <agent-N|number>` only when the actor rule above says to pass it.
- Write `{ "ok": true, "summary": "..." }`.

### `set_ticket_size`

- Read `payload.ticket_id` and `payload.size`.
- Run `atoshell edit <id> --size <size>`.
- Add `--as <agent-N|number>` only when the actor rule above says to pass it.
- Write `{ "ok": true, "summary": "..." }`.

### `post_ticket_comment`

- Read `payload.ticket_id` and `payload.body`.
- Run `atoshell comment <id> "<body>"`.
- Add `--as <agent-N|number>` only when the actor rule above says to pass it.
- Write `{ "ok": true, "summary": "..." }`.

### `worker_adapter_context`

- Return concise worker-facing notes about how g8ldfish should treat Atoshell state.
- Include any safe adapter env values g8ldfish should export to workers.
- This operation does not mutate Atoshell state.

Write:

```json
{
  "ok": true,
  "worker_notes": "Atoshell tickets must be read and updated through the local atoshell CLI; do not directly edit .atoshell JSON files.",
  "env": {
    "ATOSHELL_STATE_ROOT": "/abs/path/to/project/.atoshell"
  }
}
```

## Failure contract

If an operation cannot be completed, write:

```json
{
  "ok": false,
  "error": "Explain what failed and why."
}
```

Examples:

- missing `.atoshell/` project state
- `atoshell` not available from `PATH`
- `atoshell list --json` or `atoshell show <id> --json` failing
- mutation command failing
- requested ticket not found
- malformed Atoshell CLI output that does not match g8ldfish's expected adapter response shape

## Notes

- Use structured Atoshell CLI output for reads. Do not parse human output.
- Keep adapter interactions local and file-safe.
- Never mutate g8ldfish core files, tests, docs, or adapter guides while performing an adapter operation.
