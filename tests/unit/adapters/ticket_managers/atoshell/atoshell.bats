#!/usr/bin/env bats

setup() {
  export ORCHESTRATOR_REPO="${ORCHESTRATOR_REPO:-$(cd "$BATS_TEST_DIRNAME/../../../../.." && pwd -P)}"
  source "$ORCHESTRATOR_REPO/tests/helpers/setup.bash"
  source "$BATS_TEST_DIRNAME/helpers.bash"
  setup_test_repo
  setup_mock_atoshell_adapter_operation
  setup_mock_command_path
  write_mock_atoshell_cli
}

teardown() {
  teardown_test_repo
}

seed_canonical_atoshell_state() {
  mkdir -p "$PROJECT_ROOT/.atoshell"
  jq '{tickets: [.[0]]}' "$BATS_TEST_DIRNAME/canonical-tickets.json" > "$PROJECT_ROOT/.atoshell/queue.json"
  jq '{tickets: [.[1]]}' "$BATS_TEST_DIRNAME/canonical-tickets.json" > "$PROJECT_ROOT/.atoshell/backlog.json"
  jq '{tickets: [.[2]]}' "$BATS_TEST_DIRNAME/canonical-tickets.json" > "$PROJECT_ROOT/.atoshell/done.json"
}

run_adapter_operation() {
  local command="$1"
  run env \
    ORCHESTRATOR_REPO="$ORCHESTRATOR_REPO" \
    ORCHESTRATOR_DIR="$ORCHESTRATOR_REPO" \
    PROJECT_ROOT="$PROJECT_ROOT" \
    TEST_BIN_ROOT="$TEST_BIN_ROOT" \
    MOCK_ATOSHELL_FAIL_MUTATIONS="${MOCK_ATOSHELL_FAIL_MUTATIONS:-0}" \
    COMMAND="$command" \
    "$BASH" -c '
      export PATH="$TEST_BIN_ROOT:$PATH"
      source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
      _setup "$PROJECT_ROOT"
      _ensure_config
      _load_config
      eval "$COMMAND"
    '
}

clean_output() {
  printf "%s\n" "$output" | sed '/^jq: parse error:/d; /^\[g8ldfish\]/d'
}

@test "atoshell adapter: loads canonical tickets from queue, backlog, and done state" {
  seed_canonical_atoshell_state

  run_adapter_operation '_adapter_operation_load_all_tickets'
  [ "$status" -eq 0 ]
  [ "$(clean_output | jq "length")" -eq 3 ]
  [ "$(clean_output | jq -r '.[] | select(.id == "11") | .description')" = "Expose preview actions through the tray command path." ]
  [ "$(clean_output | jq -r '.[] | select(.id == "12") | .disciplines[0]')" = "Architecture" ]
  [ "$(clean_output | jq -r '.[] | select(.id == "12") | .dependencies[0]')" = "11" ]
  [ "$(clean_output | jq -r '.[] | select(.id == "13") | .comments[0].text')" = "Archived after manual verification." ]
}

@test "atoshell adapter: gets ticket details through show json semantics" {
  seed_canonical_atoshell_state

  run_adapter_operation '_adapter_operation_get_ticket "12"'
  [ "$status" -eq 0 ]
  [ "$(clean_output | jq -r '.id')" = "12" ]
  [ "$(clean_output | jq -r '.comments[0].text')" = "Architecture review requested." ]
  [ "$(clean_output | jq -r '.blocked')" = "false" ]
  [ "$(clean_output | jq -r '.blocked_by | length')" -eq 0 ]
  [ "$(clean_output | jq -r '.blocking | length')" -eq 0 ]
}

@test "atoshell adapter: reports the expected policy and worker context" {
  local state_root
  seed_canonical_atoshell_state

  run_adapter_operation '_adapter_operation_policy_json'
  [ "$status" -eq 0 ]
  [ "$(clean_output | jq -r '.complete_statuses[0]')" = "Done" ]
  [ "$(clean_output | jq -r '.integrated_success_status')" = "Done" ]
  state_root="$(clean_output | jq -r '.env.ATOSHELL_STATE_ROOT' | tr '\\' '/')"
  [[ "$state_root" == */project/.atoshell ]]

  run_adapter_operation '_adapter_operation_worker_context_json'
  [ "$status" -eq 0 ]
  state_root="$(clean_output | jq -r '.env.ATOSHELL_STATE_ROOT' | tr '\\' '/')"
  [[ "$state_root" == */project/.atoshell ]]
  [[ "$output" == *"local atoshell CLI"* ]]
}

@test "atoshell adapter: preserves canonical schema when g8ldfish mutates ticket state" {
  seed_canonical_atoshell_state

  run_adapter_operation '_adapter_operation_set_ticket_status "12" "Ready"; _adapter_operation_set_ticket_size "12" "XL"; _adapter_operation_post_ticket_comment "12" "Adapter suite note."; _adapter_operation_load_all_tickets'
  [ "$status" -eq 0 ]
  [ "$(jq -sr '[.[] | .tickets[]? | select((.id | tostring) == "12")][0].status' "$PROJECT_ROOT/.atoshell/queue.json" "$PROJECT_ROOT/.atoshell/backlog.json" "$PROJECT_ROOT/.atoshell/done.json")" = "Ready" ]
  [ "$(jq -sr '[.[] | .tickets[]? | select((.id | tostring) == "12")][0].size' "$PROJECT_ROOT/.atoshell/queue.json" "$PROJECT_ROOT/.atoshell/backlog.json" "$PROJECT_ROOT/.atoshell/done.json")" = "XL" ]
  [ "$(jq -sr '[.[] | .tickets[]? | select((.id | tostring) == "12")][0].comments[-1].text' "$PROJECT_ROOT/.atoshell/queue.json" "$PROJECT_ROOT/.atoshell/backlog.json" "$PROJECT_ROOT/.atoshell/done.json")" = "Adapter suite note." ]
  [ "$(jq -sr '[.[] | .tickets[]? | select((.id | tostring) == "12")][0] | has("body")' "$PROJECT_ROOT/.atoshell/queue.json" "$PROJECT_ROOT/.atoshell/backlog.json" "$PROJECT_ROOT/.atoshell/done.json")" = "false" ]
  [ "$(jq -sr '[.[] | .tickets[]? | select((.id | tostring) == "12")][0] | has("discipline")' "$PROJECT_ROOT/.atoshell/queue.json" "$PROJECT_ROOT/.atoshell/backlog.json" "$PROJECT_ROOT/.atoshell/done.json")" = "false" ]
  [ "$(jq -sr '[.[] | .tickets[]? | select((.id | tostring) == "12")][0] | has("depends_on")' "$PROJECT_ROOT/.atoshell/queue.json" "$PROJECT_ROOT/.atoshell/backlog.json" "$PROJECT_ROOT/.atoshell/done.json")" = "false" ]
  [ "$(clean_output | jq -r '.[] | select(.id == "12") | .comments[-1].text')" = "Adapter suite note." ]
}

@test "atoshell adapter: worker actor payload is reflected in mutation authorship" {
  seed_canonical_atoshell_state

  run_adapter_operation '_adapter_operation_set_ticket_status "12" "Ready" "2"; _adapter_operation_post_ticket_comment "12" "Worker actor note." "2"'
  [ "$status" -eq 0 ]
  [ "$(jq -sr '[.[] | .tickets[]? | select((.id | tostring) == "12")][0].updated_by' "$PROJECT_ROOT/.atoshell/queue.json" "$PROJECT_ROOT/.atoshell/backlog.json" "$PROJECT_ROOT/.atoshell/done.json")" = "agent-2" ]
  [ "$(jq -sr '[.[] | .tickets[]? | select((.id | tostring) == "12")][0].comments[-1].author' "$PROJECT_ROOT/.atoshell/queue.json" "$PROJECT_ROOT/.atoshell/backlog.json" "$PROJECT_ROOT/.atoshell/done.json")" = "agent-2" ]
}

@test "atoshell adapter: guide requires concrete CLI commands for each operation" {
  local guide="$ORCHESTRATOR_REPO/adapters/ticket_managers/atoshell/AGENTS.md"

  run grep -F 'atoshell list --json' "$guide"
  [ "$status" -eq 0 ]
  run grep -F "Before each Atoshell command, make the shell's current directory \`request.project_root\`; do not rely on the coding agent's default working directory." "$guide"
  [ "$status" -eq 0 ]
  run grep -F 'atoshell list backlog --json' "$guide"
  [ "$status" -eq 0 ]
  run grep -F 'atoshell list done --json' "$guide"
  [ "$status" -eq 0 ]
  run grep -F 'Run Atoshell commands sequentially. Do not launch multiple Atoshell reads or mutations in parallel.' "$guide"
  [ "$status" -eq 0 ]
  run grep -F 'resolve `atoshell`, `atoshell.cmd`, `atoshell.exe`, or `atoshell.bat` only from `request.environment.path_entries`' "$guide"
  [ "$status" -eq 0 ]
  run grep -F 'Check only those exact executable names in the literal `request.environment.path_entries`. Do not modify PATH, create launchers, search the project, install tools, or retry with alternate launcher strategies.' "$guide"
  [ "$status" -eq 0 ]
  run grep -F 'Resolution must select exactly one executable. Never join multiple candidate paths into one string, array expansion, or command name.' "$guide"
  [ "$status" -eq 0 ]
  run grep -F 'On Windows/PowerShell, prefer the first existing command in `request.environment.path_entries` order using this name priority for each directory: `atoshell.cmd`, `atoshell.exe`, `atoshell.bat`, then `atoshell`.' "$guide"
  [ "$status" -eq 0 ]
  run grep -F 'If `Get-Command atoshell` returns more than one result, use only the first result' "$guide"
  [ "$status" -eq 0 ]
  run grep -F 'If no single executable path or command name can be selected, write `{ "ok": false, "error": "..." }` instead of attempting a best-effort launcher.' "$guide"
  [ "$status" -eq 0 ]
  run grep -F 'Run those reads one after another and stop at the first failure.' "$guide"
  [ "$status" -eq 0 ]
  run grep -F 'Treat every Atoshell adapter operation as a thin CLI call plus response shaping task.' "$guide"
  [ "$status" -eq 0 ]
  run grep -F 'Do not generate helper scripts, wrapper programs, or reusable adapter code for normal Atoshell operations.' "$guide"
  [ "$status" -eq 0 ]
  run grep -F 'Do not define shell functions, classes, `ProcessStartInfo` wrappers, temp-file stderr collectors, or custom launcher abstractions for normal Atoshell operations.' "$guide"
  [ "$status" -eq 0 ]
  run grep -F 'Treat `[]` from any Atoshell `--json` read as a valid empty ticket array.' "$guide"
  [ "$status" -eq 0 ]
  run grep -F 'After the output file is written, stop. Do not perform extra parse checks, validation passes, or self-review turns.' "$guide"
  [ "$status" -eq 0 ]
  run grep -F 'If you use PowerShell to shape JSON, use `ConvertFrom-Json -NoEnumerate` for Atoshell ticket arrays so single-item arrays remain arrays.' "$guide"
  [ "$status" -eq 0 ]
  run grep -F 'Do not wrap these commands in a generated script. Invoke the CLI directly from `request.project_root`, parse stdout, merge the arrays, write the response file, and stop.' "$guide"
  [ "$status" -eq 0 ]
  run grep -F 'Prefer direct shell invocations such as `atoshell list --json`; do not launch Atoshell through `ProcessStartInfo`, generated functions, or a hand-rolled process runner for this operation.' "$guide"
  [ "$status" -eq 0 ]
  run grep -F 'A direct shell invocation still must run after changing directory to `request.project_root`.' "$guide"
  [ "$status" -eq 0 ]
  run grep -F "Atoshell JSON is expected to already satisfy g8ldfish's canonical ticket schema. Do not inspect source files, docs, or tickets to synthesize missing fields." "$guide"
  [ "$status" -eq 0 ]
  run grep -F 'If required canonical fields are missing, write `{ "ok": false, "error": "..." }`.' "$guide"
  [ "$status" -eq 0 ]
  run grep -F 'The `tickets` response must be one flat array of ticket objects, not an array containing queue/backlog/done arrays.' "$guide"
  [ "$status" -eq 0 ]
  run grep -F 'When merging queue, backlog, and done results, concatenate the ticket objects into a single list. Do not write `[queue, backlog, done]`, `@($queue, $backlog, $done)`, or any other nested array shape.' "$guide"
  [ "$status" -eq 0 ]
  run grep -F 'Capture command stdout and stderr separately. Parse only stdout as JSON; do not merge stderr or process launcher messages into the JSON text you parse.' "$guide"
  [ "$status" -eq 0 ]
  run grep -F 'If stdout is empty or malformed, write a failed adapter response and include any stderr or launcher output in the error message.' "$guide"
  [ "$status" -eq 0 ]
  run grep -F 'atoshell list --status <status> --json' "$guide"
  [ "$status" -eq 0 ]
  run grep -F 'atoshell show <id> --json' "$guide"
  [ "$status" -eq 0 ]
  run grep -F 'atoshell move <id> <status-or-column>' "$guide"
  [ "$status" -eq 0 ]
  run grep -F 'atoshell edit <id> --size <size>' "$guide"
  [ "$status" -eq 0 ]
  run grep -F 'atoshell comment <id> "<body>"' "$guide"
  [ "$status" -eq 0 ]
}

@test "atoshell adapter: guide forbids direct JSON state access" {
  local guide="$ORCHESTRATOR_REPO/adapters/ticket_managers/atoshell/AGENTS.md"

  run grep -F 'Do not directly read `.atoshell/queue.json`, `.atoshell/backlog.json`, or `.atoshell/done.json`.' "$guide"
  [ "$status" -eq 0 ]
  run grep -F 'Do not directly edit `.atoshell/queue.json`, `.atoshell/backlog.json`, or `.atoshell/done.json`.' "$guide"
  [ "$status" -eq 0 ]
  run grep -F 'Do not parse those JSON files as a fallback path.' "$guide"
  [ "$status" -eq 0 ]
  run grep -F 'Do not request elevated, unsandboxed, or out-of-band command execution as a fallback. A CLI failure is an adapter failure.' "$guide"
  [ "$status" -eq 0 ]
  run grep -F 'Do not search arbitrary project folders for a launcher. Use only normal PATH resolution or `request.environment.path_entries`.' "$guide"
  [ "$status" -eq 0 ]
  run grep -F 'Direct canonical file reads are allowed' "$guide"
  [ "$status" -ne 0 ]
  run grep -F 'Direct canonical file writes are forbidden' "$guide"
  [ "$status" -ne 0 ]
}

@test "atoshell adapter: generated prompt includes command-only guide contract" {
  run_adapter_operation '
    request_file="$TEST_ROOT/request.json"
    output_file="$TEST_ROOT/output.json"
    prompt_file="$TEST_ROOT/prompt.md"
    _adapter_operation_write_operation_request_file "list_tickets" "{}" "$output_file" "$request_file"
    _adapter_operation_write_operation_prompt_file "$request_file" "$output_file" "$prompt_file"
    cat "$prompt_file"
  '
  [ "$status" -eq 0 ]
  [[ "$output" == *"## Adapter Guide"* ]]
  [[ "$output" == *"Treat this prompt, the operation request, and the embedded selected adapter guide as the complete instruction set for this adapter operation."* ]]
  [[ "$output" == *"This is a bounded adapter command task, not an implementation or diagnosis task."* ]]
  [[ "$output" == *"Execute only the minimum documented adapter command or commands needed for the requested operation."* ]]
  [[ "$output" == *"Do not create helper scripts, wrapper programs, project files, or reusable tooling unless the adapter command cannot otherwise be launched."* ]]
  [[ "$output" == *"Treat every Atoshell adapter operation as a thin CLI call plus response shaping task."* ]]
  [[ "$output" == *"Before each Atoshell command, make the shell's current directory \`request.project_root\`"* ]]
  [[ "$output" == *"Do not define shell functions, classes, \`ProcessStartInfo\` wrappers, temp-file stderr collectors, or custom launcher abstractions for normal Atoshell operations."* ]]
  [[ "$output" == *"Treat \`[]\` from any Atoshell \`--json\` read as a valid empty ticket array."* ]]
  [[ "$output" == *"ConvertFrom-Json -NoEnumerate"* ]]
  [[ "$output" == *"Do not modify PATH, create launchers, search the project, install tools, or retry with alternate launcher strategies."* ]]
  [[ "$output" == *"Resolution must select exactly one executable. Never join multiple candidate paths into one string, array expansion, or command name."* ]]
  [[ "$output" == *"On Windows/PowerShell, prefer the first existing command in \`request.environment.path_entries\` order using this name priority for each directory: \`atoshell.cmd\`, \`atoshell.exe\`, \`atoshell.bat\`, then \`atoshell\`."* ]]
  [[ "$output" == *"If \`Get-Command atoshell\` returns more than one result, use only the first result"* ]]
  [[ "$output" == *"Atoshell JSON is expected to already satisfy g8ldfish's canonical ticket schema."* ]]
  [[ "$output" == *"The \`tickets\` response must be one flat array of ticket objects"* ]]
  [[ "$output" == *"Do not write \`[queue, backlog, done]\`, \`@(\$queue, \$backlog, \$done)\`, or any other nested array shape."* ]]
  [[ "$output" == *"Do not read memory files, AGENTS.md, STYLE.md, README.md, project source files, or unrelated repository files unless the selected adapter guide explicitly requires it for this operation."* ]]
  [[ "$output" == *"request.environment.path_entries"* ]]
  [[ "$output" == *"Do not directly read \`.atoshell/queue.json\`, \`.atoshell/backlog.json\`, or \`.atoshell/done.json\`."* ]]
  [[ "$output" == *"Capture command stdout and stderr separately. Parse only stdout as JSON; do not merge stderr or process launcher messages into the JSON text you parse."* ]]
  [[ "$output" == *"Do not ask for elevated, unsandboxed, network, or out-of-band command execution."* ]]
  [[ "$output" == *"atoshell list --json"* ]]
  [[ "$output" == *"atoshell move <id> <status-or-column>"* ]]
  [[ "$output" != *"Direct canonical file reads are allowed"* ]]
}

@test "atoshell adapter: guide maps concrete actor to --as and omits generic sentinel" {
  run grep -F 'If `payload.actor` is a positive number or `agent-N`, pass it to Atoshell with `--as`.' "$ORCHESTRATOR_REPO/adapters/ticket_managers/atoshell/AGENTS.md"
  [ "$status" -eq 0 ]

  run grep -F 'If `payload.actor` is missing, empty, or `[agent]`, omit `--as` and let Atoshell record its default non-interactive `[agent]` actor.' "$ORCHESTRATOR_REPO/adapters/ticket_managers/atoshell/AGENTS.md"
  [ "$status" -eq 0 ]

  run grep -F 'Never pass `--as "[agent]"`.' "$ORCHESTRATOR_REPO/adapters/ticket_managers/atoshell/AGENTS.md"
  [ "$status" -eq 0 ]
}

@test "atoshell adapter: comment mutation uses configured Mexico timestamp shape" {
  seed_canonical_atoshell_state
  cat > "$PROJECT_ROOT/.atoshell/config.env" <<'EOF'
ATOSHELL_TIMEZONE="MEXICO"
EOF

  run_adapter_operation '_adapter_operation_post_ticket_comment "12" "Mexico timestamp note."'
  [ "$status" -eq 0 ]
  [ "$(jq -r '.tickets[0].comments[-1].text' "$PROJECT_ROOT/.atoshell/backlog.json")" = "Mexico timestamp note." ]
  [[ "$(jq -r '.tickets[0].comments[-1].created_at' "$PROJECT_ROOT/.atoshell/backlog.json")" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}-06:00$ ]]
  [[ "$(jq -r '.tickets[0].updated_at' "$PROJECT_ROOT/.atoshell/backlog.json")" =~ -06:00$ ]]
}

@test "atoshell adapter: failed mutation reports adapter failure without editing state" {
  seed_canonical_atoshell_state
  local before
  before="$(cat "$PROJECT_ROOT/.atoshell/backlog.json")"

  export MOCK_ATOSHELL_FAIL_MUTATIONS=1
  run_adapter_operation '_adapter_operation_post_ticket_comment "12" "Should not be written."'
  [ "$status" -ne 0 ]
  [[ "$output" == *"Adapter operation 'post_ticket_comment' failed for adapter 'atoshell'; the adapter could not complete the mutation."* ]]
  [ "$(cat "$PROJECT_ROOT/.atoshell/backlog.json")" = "$before" ]
  unset MOCK_ATOSHELL_FAIL_MUTATIONS
}

@test "atoshell adapter: requeues stale in-progress tickets without breaking canonical fields" {
  mkdir -p "$PROJECT_ROOT/.atoshell"
  cat > "$PROJECT_ROOT/.atoshell/queue.json" <<'JSON'
{"tickets":[
  {
    "id": 21,
    "title": "Recover proof run",
    "description": "Retry the stalled proof flow.",
    "status": "In Progress",
    "priority": "P1",
    "size": "S",
    "type": "Task",
    "disciplines": ["Core"],
    "accountable": [],
    "dependencies": [],
    "comments": [],
    "created_by": "[agent]",
    "created_at": "2026-04-20T00:00:00Z"
  }
]}
JSON
  printf '{"tickets":[]}\n' > "$PROJECT_ROOT/.atoshell/backlog.json"
  printf '{"tickets":[]}\n' > "$PROJECT_ROOT/.atoshell/done.json"

  run_adapter_operation 'RUN_ID=777; _adapter_operation_recover_stale_in_progress_tickets'
  [ "$status" -eq 0 ]
  [ "$(clean_output | tail -n 1)" -eq 1 ]
  [ "$(jq -r '.tickets[0].status' "$PROJECT_ROOT/.atoshell/queue.json")" = "Ready" ]
  [ "$(jq -r '.tickets[0] | has("body")' "$PROJECT_ROOT/.atoshell/queue.json")" = "false" ]
  [ "$(jq -r '.tickets[0].comments[-1].text' "$PROJECT_ROOT/.atoshell/queue.json")" = "Recovered from stale In Progress state before orchestrator run 777." ]
  run grep -F 'list --status In Progress --json' "$PROJECT_ROOT/atoshell-calls.log"
  [ "$status" -eq 0 ]
  run grep -F 'move 21 Ready' "$PROJECT_ROOT/atoshell-calls.log"
  [ "$status" -eq 0 ]
  run grep -F 'comment 21 Recovered from stale In Progress state before orchestrator run 777.' "$PROJECT_ROOT/atoshell-calls.log"
  [ "$status" -eq 0 ]
}

@test "atoshell adapter: rejects malformed legacy ticket fields" {
  mkdir -p "$PROJECT_ROOT/.atoshell"
  cat > "$PROJECT_ROOT/.atoshell/queue.json" <<'JSON'
{"tickets":[
  {
    "id": "99",
    "title": "Broken legacy state",
    "body": "This should fail fast.",
    "status": "Ready",
    "priority": "P1",
    "size": "S",
    "depends_on": [],
    "comments": [{"body": "legacy comment"}]
  }
]}
JSON
  printf '{"tickets":[]}\n' > "$PROJECT_ROOT/.atoshell/backlog.json"
  printf '{"tickets":[]}\n' > "$PROJECT_ROOT/.atoshell/done.json"

  run_adapter_operation '_adapter_operation_load_all_tickets'
  [ "$status" -ne 0 ]
  [[ "$output" == *"did not produce the canonical ticket schema"* ]]
}
