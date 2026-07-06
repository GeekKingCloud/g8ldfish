#!/usr/bin/env bats

setup() {
  export ORCHESTRATOR_REPO="${ORCHESTRATOR_REPO:-$(cd "$BATS_TEST_DIRNAME/../.." && pwd -P)}"
  source "$ORCHESTRATOR_REPO/tests/helpers/setup.bash"
  setup_test_repo
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
printf 'retried %s\n' "$ORCHESTRATOR_TICKET_ID" > "retried-$ORCHESTRATOR_TICKET_ID.txt"
SCRIPT
}

teardown() {
  teardown_test_repo
}

write_failed_run_summary() {
  local run_id="$1" ticket_id="$2"
  mkdir -p "$ORCHESTRATOR_ROOT/runs/$run_id"
  jq -n \
    --arg run_id "$run_id" \
    --arg ticket_id "$ticket_id" \
    '{status:"partial_failure",run_id:$run_id,failed:[$ticket_id],blocked:[]}' \
    > "$ORCHESTRATOR_ROOT/runs/$run_id/summary.json"
}

@test "retry defaults to the latest run" {
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"old failure","description":"one","status":"Backlog","priority":"P1","size":"S"},
  {"id":2,"title":"latest failure","description":"two","status":"Backlog","priority":"P1","size":"S"},
  {"id":3,"title":"unrelated backlog","description":"three","status":"Backlog","priority":"P1","size":"S"}
]}
JSON
  write_failed_run_summary 001 1
  write_failed_run_summary 002 2

  run bash "$ORCHESTRATOR_REPO/retry.sh" --quiet --json
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | jq -r '.run_id')" = "003" ]
  [ "$(printf '%s' "$output" | jq -r '.processed | join(",")')" = "2" ]
  [ "$(adapter_ticket_field 1 status)" = "Backlog" ]
  [ "$(adapter_ticket_field 2 status)" = "Done" ]
  [ "$(adapter_ticket_field 3 status)" = "Backlog" ]
}

@test "retry launches run with the current Bash instead of PATH bash" {
  local real_bash
  real_bash="$(command -v bash)"
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"latest failure","description":"one","status":"Backlog","priority":"P1","size":"S"}
]}
JSON
  write_failed_run_summary 001 1
  setup_mock_command_path
  export REAL_BASH="$real_bash"
  export G8LDFISH_RUN_SCRIPT="$ORCHESTRATOR_REPO/run.sh"
  write_mock_command bash <<EOF
#!$real_bash
if [[ "\${1:-}" == "\$G8LDFISH_RUN_SCRIPT" ]]; then
  printf 'wrong bash selected\n' >&2
  exit 97
fi
exec "\$REAL_BASH" "\$@"
EOF

  run env PATH="$TEST_BIN_ROOT:$TEST_ORIGINAL_PATH" "$real_bash" "$ORCHESTRATOR_REPO/retry.sh" --quiet --json
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | jq -r '.run_id')" = "002" ]
  [[ "$output" != *"wrong bash selected"* ]]
}

@test "retry non-verbose output summarizes prep without per-ticket cleanup chatter" {
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"first retry","description":"one","status":"Backlog","priority":"P1","size":"S"},
  {"id":2,"title":"second retry","description":"two","status":"Backlog","priority":"P1","size":"S"}
]}
JSON
  write_failed_run_summary 001 1

  run bash "$ORCHESTRATOR_REPO/retry.sh" --backlog
  [ "$status" -eq 0 ]
  [[ "$output" == *"Preparing retry from run 001."* ]]
  [[ "$output" == *"Retry source run 001 checked 2 ticket(s): 2 moved to Ready, 0 already Ready, 0 failure counter(s) cleared, 0 approval hold(s) cleared, 0 size bump(s)."* ]]
  [[ "$output" == *"Cleanup checked process/artifact state: 0 registered process record(s), 0 unregistered runtime process(es), run artifact archive: skipped (0), reset branch cleanup: skipped (0)."* ]]
  [[ "$output" == *"Retry prepared 2 ticket(s) from run 001; launching fresh run 002."* ]]
  [[ "$output" == *"Starting orchestration (parallel=1, quality=balanced)."* ]]
  [[ "$output" == *"Loading 2 ticket detail(s) for this run."* ]]
  [[ "$output" != *"selected="* ]]
  [[ "$output" != *"Preparing ticket #1"* ]]
  [[ "$output" != *"Preparing ticket #2"* ]]
  [[ "$output" != *"Ticket #1 status set to Ready"* ]]
  [[ "$output" != *"Stopped 0 registered process record(s)."* ]]
  [[ "$output" != *"Archived 0 run artifact set(s)."* ]]
}

@test "retry surfaces adapter list failures without jq follow-on errors" {
  write_failed_run_summary 001 1
  export ORCHESTRATOR_TEST_RUN_ADAPTER_BODY=1
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
if [[ "${ORCHESTRATOR_EXECUTION_PHASE:-}" == "adapter" ]]; then
  operation="$(jq -r '.operation' "$ORCHESTRATOR_ADAPTER_REQUEST_FILE")"
  if [[ "$operation" == "list_tickets" ]]; then
    printf '{"ok":false,"error":"adapter list unavailable"}\n' > "$ORCHESTRATOR_ADAPTER_OUTPUT_FILE"
  else
    printf '{"ok":true,"complete_statuses":["Done"],"integrated_success_status":"Done","ready_status":"Ready","backlog_status":"Backlog","in_progress_status":"In Progress","worker_notes":"","env":{}}\n' > "$ORCHESTRATOR_ADAPTER_OUTPUT_FILE"
  fi
  exit 0
fi
SCRIPT

  run bash "$ORCHESTRATOR_REPO/retry.sh" --quiet --json
  [ "$status" -eq 1 ]
  [[ "$output" == *"adapter list unavailable"* ]]
  [[ "$output" != *"jq: invalid JSON text passed to --argjson"* ]]
}

@test "retry passes quality profile through to launched run" {
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"latest failure","description":"one","status":"Backlog","priority":"P1","size":"S","disciplines":["Core"]}
]}
JSON
  write_failed_run_summary 001 1

  run bash "$ORCHESTRATOR_REPO/retry.sh" --quality strict --quiet --json
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | jq -r '.quality_profile')" = "strict" ]
  [ "$(jq -r '.quality_profile' "$ORCHESTRATOR_ROOT/runs/002/results/1.json")" = "strict" ]
  [ "$(jq -r '.tickets["1"].verification.quality.status' "$ORCHESTRATOR_ROOT/runs/002/state.json")" = "passed" ]
}

@test "retry preserves selected run scratch while launching a fresh run" {
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"preserve scratch","description":"one","status":"Backlog","priority":"P1","size":"S"}
]}
JSON
  write_failed_run_summary 001 1
  mkdir -p "$ORCHESTRATOR_ROOT/runs/001/tmp/diagnostics" "$ORCHESTRATOR_ROOT/worktrees/001"
  printf 'temp\n' > "$ORCHESTRATOR_ROOT/runs/001/tmp/diagnostics/temp.txt"
  git -C "$PROJECT_ROOT" worktree add -b g8ldfish "$ORCHESTRATOR_ROOT/worktrees/001/integration" main > /dev/null
  git -C "$PROJECT_ROOT" worktree add -b worker/1-preserve-scratch "$ORCHESTRATOR_ROOT/worktrees/001/1-preserve-scratch" main > /dev/null
  printf 'worker evidence\n' > "$ORCHESTRATOR_ROOT/worktrees/001/1-preserve-scratch/evidence.txt"

  run bash "$ORCHESTRATOR_REPO/retry.sh" --quiet --json
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | jq -r '.processed | join(",")')" = "1" ]
  [ -d "$ORCHESTRATOR_ROOT/runs/001/tmp/diagnostics" ]
  [ -f "$ORCHESTRATOR_ROOT/runs/001/tmp/diagnostics/temp.txt" ]
  [ -d "$ORCHESTRATOR_ROOT/worktrees/001/integration" ]
  [ -d "$ORCHESTRATOR_ROOT/worktrees/001/1-preserve-scratch" ]
  [ -f "$ORCHESTRATOR_ROOT/worktrees/001/1-preserve-scratch/evidence.txt" ]
  [ -z "$(find "$ORCHESTRATOR_ROOT/failed-runs" -path '*/run/summary.json' -type f -print -quit 2>/dev/null)" ]
}

@test "retry reports source cleanup failure after publishing fallback archive" {
  local source_path dest_path archive_json
  source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
  source_path="$ORCHESTRATOR_ROOT/runs/999"
  dest_path="$ORCHESTRATOR_ROOT/failed-runs/999/run"
  mkdir -p "$source_path"
  printf 'summary\n' > "$source_path/summary.json"
  setup_mock_command_path
  export RETRY_TEST_REAL_MV
  RETRY_TEST_REAL_MV="$(command -v mv)"
  export RETRY_TEST_SOURCE="$source_path"
  write_mock_command mv <<'SCRIPT'
#!/usr/bin/env bash
case "${1:-}" in
  "$RETRY_TEST_SOURCE")
    printf 'mv: cannot move %s: Permission denied\n' "$1" >&2
    exit 1
    ;;
esac
exec "$RETRY_TEST_REAL_MV" "$@"
SCRIPT
  write_mock_command pwsh <<'SCRIPT'
#!/usr/bin/env bash
printf '0\n'
SCRIPT
  _clean_remove_archive_source() {
    printf 'rm: cannot remove %s: Permission denied\n' "$1" > "$2"
    return 1
  }

  archive_json="$(_clean_archive_path_json "$source_path" "$dest_path" "run")"

  [ "$(printf '%s\n' "$archive_json" | jq -r '.ok')" = "false" ]
  [ "$(printf '%s\n' "$archive_json" | jq -r '.action')" = "source_remove_failed" ]
  [ -d "$source_path" ]
  [ -f "$dest_path/summary.json" ]
  [ -z "$(find "$ORCHESTRATOR_ROOT/failed-runs/999" -maxdepth 1 -name 'run.copying.*' -print -quit 2>/dev/null)" ]
}

@test "retry positional number selects a run id, not a ticket id" {
  write_backlog <<'JSON'
{"tickets":[
  {"id":5,"title":"wrong run ticket","description":"one","status":"Backlog","priority":"P1","size":"S"},
  {"id":7,"title":"selected run ticket","description":"two","status":"Backlog","priority":"P1","size":"S"}
]}
JSON
  write_failed_run_summary 005 5
  write_failed_run_summary 012 7

  run bash "$ORCHESTRATOR_REPO/retry.sh" 12 --quiet --json
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | jq -r '.processed | join(",")')" = "7" ]
  [ "$(adapter_ticket_field 5 status)" = "Backlog" ]
  [ "$(adapter_ticket_field 7 status)" = "Done" ]
}

@test "retry tickets flag limits the launched run to selected tickets" {
  write_backlog <<'JSON'
{"tickets":[
  {"id":5,"title":"retry me","description":"one","status":"Backlog","priority":"P1","size":"S"},
  {"id":7,"title":"retry me too","description":"two","status":"Backlog","priority":"P1","size":"S"},
  {"id":9,"title":"prepare but do not run","description":"three","status":"Backlog","priority":"P1","size":"S"}
]}
JSON
  mkdir -p "$ORCHESTRATOR_ROOT/runs/001"
  cat > "$ORCHESTRATOR_ROOT/runs/001/summary.json" <<'JSON'
{
  "status": "partial_failure",
  "run_id": "001",
  "failed": ["5", "7", "9"],
  "blocked": []
}
JSON

  run bash "$ORCHESTRATOR_REPO/retry.sh" --tickets 5,7 --quiet --json
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | jq -r '.processed | join(",")')" = "5,7" ]
  [ "$(adapter_ticket_field 5 status)" = "Done" ]
  [ "$(adapter_ticket_field 7 status)" = "Done" ]
  [ "$(adapter_ticket_field 9 status)" = "Ready" ]
}

@test "retry leave leaves failed backlog tickets alone" {
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"leave failed backlog","description":"one","status":"Backlog","priority":"P1","size":"S"}
]}
JSON
  write_failed_run_summary 001 1

  run bash "$ORCHESTRATOR_REPO/retry.sh" --leave --quiet --json
  [ "$status" -eq 0 ]
  [ "$(adapter_ticket_field 1 status)" = "Backlog" ]
}

@test "retry rejects tickets with leave because the tickets could not be worked on" {
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"explicit leave","description":"one","status":"Backlog","priority":"P1","size":"S"}
]}
JSON
  write_failed_run_summary 001 1

  run bash "$ORCHESTRATOR_REPO/retry.sh" --tickets 1 --leave --quiet --json
  [ "$status" -eq 1 ]
  [[ "$output" == *"Cannot use --leave with --tickets"* ]]
  [ "$(adapter_ticket_field 1 status)" = "Backlog" ]
}

@test "retry rejects conflicting backlog modes" {
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"conflicting modes","description":"one","status":"Backlog","priority":"P1","size":"S"}
]}
JSON
  write_failed_run_summary 001 1

  run bash "$ORCHESTRATOR_REPO/retry.sh" --backlog --leave --quiet --json
  [ "$status" -eq 1 ]
  [[ "$output" == *"Cannot combine --backlog and --leave."* ]]
  [ "$(adapter_ticket_field 1 status)" = "Backlog" ]
}

@test "retry backlog moves all backlog tickets" {
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"failed backlog","description":"one","status":"Backlog","priority":"P1","size":"S"},
  {"id":2,"title":"planned backlog","description":"two","status":"Backlog","priority":"P1","size":"S"}
]}
JSON
  write_failed_run_summary 001 1

  run bash "$ORCHESTRATOR_REPO/retry.sh" --backlog --quiet --json
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | jq -r '.processed | sort | join(",")')" = "1,2" ]
  [ "$(adapter_ticket_field 1 status)" = "Done" ]
  [ "$(adapter_ticket_field 2 status)" = "Done" ]
}

@test "retry rejects removed flags" {
  for flag in --run --move-ready --bump-size --size --yes --no-run --maxparallel; do
    run bash "$ORCHESTRATOR_REPO/retry.sh" "$flag"
    [ "$status" -eq 1 ]
    [[ "$output" == *"Unknown option for retry: $flag"* ]]
  done
}

@test "retry scale bumps timeout failures by one size tier" {
  cat >> "$CONFIG_FILE" <<'EOF'
WORKER_TIMEOUT_FAIL_BUFFER=9
EOF
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"timed out work","description":"one","status":"Backlog","priority":"P1","size":"S"}
]}
JSON
  write_failed_run_summary 001 1
  mkdir -p "$ORCHESTRATOR_ROOT/runs/001/results"
  cat > "$ORCHESTRATOR_ROOT/runs/001/results/1.json" <<'JSON'
{"ticket_id":"1","reason":"agent_timed_out"}
JSON

  run bash "$ORCHESTRATOR_REPO/retry.sh" --scale --quiet --json
  [ "$status" -eq 0 ]
  [ "$(adapter_ticket_field 1 status)" = "Done" ]
  [ "$(adapter_ticket_field 1 size)" = "M" ]
  [ "$(grep '^WORKER_TIMEOUT_FAIL_BUFFER=' "$CONFIG_FILE" | tail -n 1)" = "WORKER_TIMEOUT_FAIL_BUFFER=9" ]
}

@test "retry scale repairs stale running timeout without a result file" {
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"stale timeout","description":"one","status":"Ready","priority":"P1","size":"S"}
]}
JSON
  mkdir -p "$ORCHESTRATOR_ROOT/runs/001/logs" "$ORCHESTRATOR_ROOT/runs/001/tickets"
  cat > "$ORCHESTRATOR_ROOT/runs/001/state.json" <<'JSON'
{
  "run_id": "001",
  "tickets": {
    "1": {
      "id": "1",
      "title": "stale timeout",
      "phase": "implement",
      "attempt": 1,
      "next_action": "running"
    }
  }
}
JSON
  cat > "$ORCHESTRATOR_ROOT/runs/001/tickets/1.json" <<'JSON'
{"id":1,"title":"stale timeout","description":"one","status":"Ready","priority":"P1","size":"S"}
JSON
  printf '[orchestrator] Worker ticket 1 hit its 1200s soft timeout. Entering a 120s wrap-up window.\n' > "$ORCHESTRATOR_ROOT/runs/001/logs/1.attempt-1.log"

  run bash "$ORCHESTRATOR_REPO/retry.sh" --scale --quiet --json
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | jq -r '.processed | join(",")')" = "1" ]
  [ "$(adapter_ticket_field 1 status)" = "Done" ]
  [ "$(adapter_ticket_field 1 size)" = "M" ]

  repaired_result="$ORCHESTRATOR_ROOT/runs/001/results/1.json"
  [ -n "$repaired_result" ]
  [ -f "$repaired_result" ]
  [ "$(jq -r '.reason' "$repaired_result")" = "agent_timed_out" ]
  [ "$(jq -r '.evidence.synthetic_result' "$repaired_result")" = "true" ]
}

@test "retry scale fails loudly when a timeout failure is already XL" {
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"too large timeout","description":"one","status":"Backlog","priority":"P1","size":"XL"}
]}
JSON
  write_failed_run_summary 001 1
  mkdir -p "$ORCHESTRATOR_ROOT/runs/001/results"
  cat > "$ORCHESTRATOR_ROOT/runs/001/results/1.json" <<'JSON'
{"ticket_id":"1","reason":"agent_timed_out"}
JSON

  run bash "$ORCHESTRATOR_REPO/retry.sh" --scale --quiet --json
  [ "$status" -eq 1 ]
  [[ "$output" == *"Cannot scale timeout-failed tickets beyond XL: 1"* ]]
  [ -d "$ORCHESTRATOR_ROOT/runs/001" ]
  [ "$(adapter_ticket_field 1 status)" = "Backlog" ]
  [ "$(adapter_ticket_field 1 size)" = "XL" ]
}

@test "retry reset requires dangerous outside an interactive terminal" {
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"reset retry","description":"one","status":"In Progress","priority":"P1","size":"S"}
]}
JSON
  write_failed_run_summary 001 1

  run bash "$ORCHESTRATOR_REPO/retry.sh" --reset --quiet --json
  [ "$status" -eq 1 ]
  [[ "$output" == *"retry --reset requires --dangerous in non-interactive mode."* ]]

  run bash "$ORCHESTRATOR_REPO/retry.sh" --reset --dangerous --quiet --json
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | jq -r '.run_id')" = "002" ]
  [ -d "$ORCHESTRATOR_ROOT/failed-runs" ]
  [ "$(printf '%s' "$output" | jq -r '.processed | join(",")')" = "1" ]
  [ "$(adapter_ticket_field 1 status)" = "Done" ]
}

@test "retry reset includes failed backlog tickets across reset runs by default" {
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"old failed backlog","description":"one","status":"Backlog","priority":"P1","size":"S"},
  {"id":2,"title":"latest failed backlog","description":"two","status":"Backlog","priority":"P1","size":"S"},
  {"id":3,"title":"unrelated backlog","description":"three","status":"Backlog","priority":"P1","size":"S"}
]}
JSON
  write_failed_run_summary 001 1
  write_failed_run_summary 002 2

  run bash "$ORCHESTRATOR_REPO/retry.sh" --reset --dangerous --quiet --json
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | jq -r '.processed | sort | join(",")')" = "1,2" ]
  [ "$(adapter_ticket_field 1 status)" = "Done" ]
  [ "$(adapter_ticket_field 2 status)" = "Done" ]
  [ "$(adapter_ticket_field 3 status)" = "Backlog" ]
}

@test "retry reset leave does not move failed backlog tickets" {
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"old failed backlog","description":"one","status":"Backlog","priority":"P1","size":"S"},
  {"id":2,"title":"latest failed backlog","description":"two","status":"Backlog","priority":"P1","size":"S"}
]}
JSON
  write_failed_run_summary 001 1
  write_failed_run_summary 002 2

  run bash "$ORCHESTRATOR_REPO/retry.sh" --reset --dangerous --leave --quiet --json
  [ "$status" -eq 0 ]
  [ "$(adapter_ticket_field 1 status)" = "Backlog" ]
  [ "$(adapter_ticket_field 2 status)" = "Backlog" ]
}
