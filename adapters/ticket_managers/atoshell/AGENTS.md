# g8ldfish -> atoshell Adapter Skill

Use this adapter skill when g8ldfish is executing adapter operations against a live project whose tickets are managed by Atoshell.

## Your role

- You are acting as g8ldfish's adapter skill, not as a feature implementation worker.
- Read the adapter request JSON exactly as written.
- Run Atoshell commands from `request.project_root`.
- Before each Atoshell command, make the shell's current directory `request.project_root`; do not rely on the coding agent's default working directory.
- Stay on the same machine and OS as the project. Do not invent bridge helpers or remote hops.
- Prefer the installed `atoshell` command from `PATH`. Do not use project-local launcher overrides.
- If the tool environment does not inherit g8ldfish's PATH, resolve `atoshell`, `atoshell.cmd`, `atoshell.exe`, or `atoshell.bat` only from `request.environment.path_entries` and invoke that PATH-resolved command by absolute path.
- Check only those exact executable names in the literal `request.environment.path_entries`. Do not modify PATH, create launchers, search the project, install tools, or retry with alternate launcher strategies.
- Resolution must select exactly one executable. Never join multiple candidate paths into one string, array expansion, or command name.
- On Windows/PowerShell, prefer the first existing command in `request.environment.path_entries` order using this name priority for each directory: `atoshell.cmd`, `atoshell.exe`, `atoshell.bat`, then `atoshell`.
- On POSIX shells, prefer the first executable command in `request.environment.path_entries` order using this name priority for each directory: `atoshell`, `atoshell.cmd`, `atoshell.exe`, then `atoshell.bat`.
- If `Get-Command atoshell` returns more than one result, use only the first result's `.Source`. Do not invoke the whole result array.
- If no single executable path or command name can be selected, write `{ "ok": false, "error": "..." }` instead of attempting a best-effort launcher.
- Run Atoshell commands sequentially. Do not launch multiple Atoshell reads or mutations in parallel.
- Capture command stdout as the JSON payload. Do not merge stderr or process launcher messages into JSON you parse.
- Do not use file-descriptor juggling, custom stream swapping, or shell-specific redirection tricks such as `1>&3`, `3>&1`, or process substitution.
- Do not launch `pwsh`, `powershell`, `bash`, or another shell just to run an Atoshell command. Use the command execution surface to run the selected Atoshell executable directly with arguments from `request.project_root`.
- Do not create stderr temp files or generated stream-capture scripts for normal Atoshell operations.
- If stdout is empty or malformed, write a failed adapter response and include any safely available stderr or launcher output in the error message.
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

### Fast path rules

- Treat every Atoshell adapter operation as a thin CLI call plus response shaping task.
- Do not generate helper scripts, wrapper programs, or reusable adapter code for normal Atoshell operations.
- Do not define shell functions, classes, `ProcessStartInfo` wrappers, temp-file stderr collectors, or custom launcher abstractions for normal Atoshell operations.
- Do not run exploratory commands when the documented command for the requested operation is already listed below.
- Treat `[]` from any Atoshell `--json` read as a valid empty ticket array.
- If a launch, quoting, or JSON parsing issue happens, make at most one narrow correction. If the corrected command still fails, write `{ "ok": false, "error": "..." }`.
- After the output file is written, stop. Do not perform extra parse checks, validation passes, or self-review turns.
- If you use PowerShell to shape JSON, use `ConvertFrom-Json -NoEnumerate` for Atoshell ticket arrays so single-item arrays remain arrays.
- In PowerShell, append parsed ticket arrays by enumerating their objects into one result list. Do not assign or append the queue/backlog/done arrays as three elements of the final `tickets` property.
- In PowerShell, invoke Atoshell with a simple call such as `$jsonText = (& $cmd show $ticketId --json | Out-String).Trim()`. Do not use `1>&3`, `3>&1`, generated stream-capture functions, or multiline process wrappers.
- Prefer no PowerShell wrapper at all for reads: run commands like `atoshell show <id> --json` or `atoshell list --json` directly, then parse the command stdout you receive.

### `list_tickets`

- Without filters, run all three structured reads and merge their ticket arrays:
  - `atoshell list --json`
  - `atoshell list backlog --json`
  - `atoshell list done --json`
- Run those reads one after another and stop at the first failure.
- Do not wrap these commands in a generated script. Invoke the CLI directly from `request.project_root`, parse stdout, merge the arrays, write the response file, and stop.
- Prefer direct shell invocations such as `atoshell list --json`; do not launch Atoshell through `ProcessStartInfo`, generated functions, or a hand-rolled process runner for this operation.
- A direct shell invocation still must run after changing directory to `request.project_root`.
- For `payload.status`, use `atoshell list --status <status> --json`.
- For `payload.scope`, use the matching Atoshell scope command such as `atoshell list backlog --json` or `atoshell list done --json`.
- Atoshell JSON is expected to already satisfy g8ldfish's canonical ticket schema. Do not inspect source files, docs, or tickets to synthesize missing fields.
- Return tickets using the Atoshell CLI schema exactly as the CLI reports it. If required canonical fields are missing, write `{ "ok": false, "error": "..." }`.
- The `tickets` response must be one flat array of ticket objects, not an array containing queue/backlog/done arrays.
- When merging queue, backlog, and done results, concatenate the ticket objects into a single list. Do not write `[queue, backlog, done]`, `@($queue, $backlog, $done)`, or any other nested array shape.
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
