#!/usr/bin/env bats

setup() {
  export ORCHESTRATOR_REPO="${ORCHESTRATOR_REPO:-$(cd "$BATS_TEST_DIRNAME/../.." && pwd -P)}"
  source "$ORCHESTRATOR_REPO/tests/helpers/setup.bash"
  setup_test_repo
}

teardown() {
  teardown_test_repo
}

write_timeout_run() {
  local run_id="$1" ticket_id="$2"
  mkdir -p "$ORCHESTRATOR_ROOT/runs/$run_id/results" "$ORCHESTRATOR_ROOT/runs/$run_id/tickets"
  jq -n \
    --arg run_id "$run_id" \
    --arg ticket_id "$ticket_id" \
    '{status:"partial_failure",run_id:$run_id,failed:[$ticket_id],blocked:[]}' \
    > "$ORCHESTRATOR_ROOT/runs/$run_id/summary.json"
  jq -n \
    --arg id "$ticket_id" \
    '{id:$id,title:"timed out work",status:"failed",reason:"agent_timed_out",recommended_next_step:"retry_continue"}' \
    > "$ORCHESTRATOR_ROOT/runs/$run_id/results/${ticket_id}.json"
  jq -n \
    --arg id "$ticket_id" \
    '{id:$id,title:"timed out work"}' \
    > "$ORCHESTRATOR_ROOT/runs/$run_id/tickets/${ticket_id}.json"
}

@test "clean requires dangerous outside an interactive terminal" {
  run bash "$ORCHESTRATOR_REPO/clean.sh" --quiet --json

  [ "$status" -eq 1 ]
  [[ "$output" == *"clean requires --dangerous in non-interactive mode."* ]]
}

@test "clean backlog scale prepares tickets and does not launch a run" {
  local archived_run_dir
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"timed out work","description":"one","status":"Backlog","priority":"P1","size":"S"},
  {"id":2,"title":"plain backlog","description":"two","status":"Backlog","priority":"P1","size":"M"}
]}
JSON
  write_timeout_run 001 1
  mkdir -p "$ORCHESTRATOR_ROOT/runs/001/tmp/cache" "$ORCHESTRATOR_ROOT/worktrees/001"
  printf 'cache\n' > "$ORCHESTRATOR_ROOT/runs/001/tmp/cache/data.txt"
  git -C "$PROJECT_ROOT" worktree add -b worker/1-timed-out-work "$ORCHESTRATOR_ROOT/worktrees/001/1-timed-out-work" main > /dev/null

  run bash "$ORCHESTRATOR_REPO/clean.sh" --backlog --scale --dangerous --quiet --json

  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | jq -r '.ok')" = "true" ]
  [ "$(printf '%s\n' "$output" | jq -r '.tickets | map(.id) | sort | join(",")')" = "1,2" ]
  [ "$(adapter_ticket_field 1 status)" = "Ready" ]
  [ "$(adapter_ticket_field 1 size)" = "M" ]
  [ "$(adapter_ticket_field 2 status)" = "Ready" ]
  [ "$(adapter_ticket_field 2 size)" = "M" ]
  [ ! -d "$ORCHESTRATOR_ROOT/runs/001" ]
  [ ! -d "$ORCHESTRATOR_ROOT/worktrees/001" ]
  [ -d "$ORCHESTRATOR_ROOT/failed-runs" ]
  archived_run_dir="$(find "$ORCHESTRATOR_ROOT/failed-runs" -path '*/run' -type d | head -n 1)"
  [ -n "$archived_run_dir" ]
  [ -f "$archived_run_dir/tmp.omitted.txt" ]
  [ ! -e "$archived_run_dir/tmp" ]
  [ -z "$(find "$ORCHESTRATOR_ROOT/runs" -mindepth 1 -maxdepth 1 -type d -print -quit 2>/dev/null)" ]
}

@test "clean prepares backlog tickets before reporting archive failure" {
  source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
  _load_config
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"timed out work","description":"one","status":"Backlog","priority":"P1","size":"S"},
  {"id":2,"title":"plain backlog","description":"two","status":"Backlog","priority":"P1","size":"M"}
]}
JSON
  write_timeout_run 001 1

  _clean_archive_run_artifacts() {
    jq -n '[{
      ok:false,
      run_id:"001",
      archive_dir:"/archive",
      artifacts:[{
        ok:false,
        artifact:"run",
        source:"/source",
        error:"locked"
      }]
    }]'
  }

  run _clean_prepare_all_runs_json all false

  [ "$status" -eq 1 ]
  [[ "$output" == *"Clean could not fully archive selected run artifacts."* ]]
  [ "$(adapter_ticket_field 1 status)" = "Ready" ]
  [ "$(adapter_ticket_field 2 status)" = "Ready" ]
}

@test "archive copy fallback omits run tmp artifacts" {
  local source_path dest_path archive_json
  source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
  source_path="$ORCHESTRATOR_ROOT/runs/source-run"
  dest_path="$ORCHESTRATOR_ROOT/failed-runs/source-run/run"
  mkdir -p "$source_path/logs" "$source_path/tmp/heavy-cache"
  mkdir -p "$(dirname "$dest_path")"
  printf 'summary\n' > "$source_path/summary.json"
  printf 'log\n' > "$source_path/logs/1.log"
  printf 'cache\n' > "$source_path/tmp/heavy-cache/cache.bin"
  export CLEAN_TEST_REAL_MV
  CLEAN_TEST_REAL_MV="$(command -v mv)"
  setup_mock_command_path
  export CLEAN_TEST_SOURCE="$source_path"
  write_mock_command mv <<'SCRIPT'
#!/usr/bin/env bash
case "${1:-}" in
  "$CLEAN_TEST_SOURCE")
    printf 'mv: cannot move %s: Permission denied\n' "$1" >&2
    exit 1
    ;;
esac
exec "$CLEAN_TEST_REAL_MV" "$@"
SCRIPT
  write_mock_command pwsh <<'SCRIPT'
#!/usr/bin/env bash
printf '0\n'
SCRIPT

  archive_json="$(_clean_archive_path_json "$source_path" "$dest_path" "run")"
  PATH="$TEST_ORIGINAL_PATH"

  [ "$(printf '%s\n' "$archive_json" | jq -r '.ok')" = "true" ]
  [ "$(printf '%s\n' "$archive_json" | jq -r '.action')" = "copied_removed" ]
  [ -f "$dest_path/summary.json" ]
  [ -f "$dest_path/logs/1.log" ]
  [ -f "$dest_path/tmp.omitted.txt" ]
  [ ! -e "$dest_path/tmp" ]
  [ -z "$(find "$ORCHESTRATOR_ROOT/failed-runs/source-run" -maxdepth 1 -name 'run.tmp.omitted.*' -type d -print -quit)" ]
  [ ! -e "$source_path" ]
}

@test "archive copy fallback succeeds when locked run tmp must be retained" {
  local source_path dest_path archive_json
  source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
  source_path="$ORCHESTRATOR_ROOT/runs/source-run"
  dest_path="$ORCHESTRATOR_ROOT/failed-runs/source-run/run"
  mkdir -p "$source_path/logs" "$source_path/results" "$source_path/tmp/locked-cache"
  mkdir -p "$(dirname "$dest_path")"
  printf 'summary\n' > "$source_path/summary.json"
  printf 'log\n' > "$source_path/logs/1.log"
  printf '{"ok":true}\n' > "$source_path/results/1.json"
  printf 'cache\n' > "$source_path/tmp/locked-cache/cache.bin"
  export CLEAN_TEST_REAL_MV CLEAN_TEST_REAL_RM
  CLEAN_TEST_REAL_MV="$(command -v mv)"
  CLEAN_TEST_REAL_RM="$(command -v rm)"
  setup_mock_command_path
  export CLEAN_TEST_SOURCE="$source_path"
  export CLEAN_TEST_TMP="$source_path/tmp"
  write_mock_command mv <<'SCRIPT'
#!/usr/bin/env bash
case "${1:-}" in
  "$CLEAN_TEST_SOURCE"|"$CLEAN_TEST_TMP")
    printf 'mv: cannot move %s: Permission denied\n' "$1" >&2
    exit 1
    ;;
esac
exec "$CLEAN_TEST_REAL_MV" "$@"
SCRIPT
  write_mock_command rm <<'SCRIPT'
#!/usr/bin/env bash
last_arg="${@: -1}"
case "$last_arg" in
  "$CLEAN_TEST_TMP")
    printf 'rm: cannot remove %s: Permission denied\n' "$last_arg" >&2
    exit 1
    ;;
esac
exec "$CLEAN_TEST_REAL_RM" "$@"
SCRIPT
  write_mock_command pwsh <<'SCRIPT'
#!/usr/bin/env bash
printf '0\n'
SCRIPT

  archive_json="$(_clean_archive_path_json "$source_path" "$dest_path" "run")"
  PATH="$TEST_ORIGINAL_PATH"

  [ "$(printf '%s\n' "$archive_json" | jq -r '.ok')" = "true" ]
  [ "$(printf '%s\n' "$archive_json" | jq -r '.action')" = "copied_retained_tmp" ]
  [ "$(normalize_logged_path "$(printf '%s\n' "$archive_json" | jq -r '.retained_tmp_path')")" = "$(normalize_logged_path "$source_path/tmp")" ]
  [ -f "$dest_path/summary.json" ]
  [ -f "$dest_path/logs/1.log" ]
  [ -f "$dest_path/results/1.json" ]
  [ -f "$dest_path/tmp.omitted.txt" ]
  [ ! -e "$dest_path/tmp" ]
  [ -d "$source_path/tmp" ]
  [ ! -e "$source_path/summary.json" ]
  [ ! -e "$source_path/logs" ]
  [ ! -e "$source_path/results" ]
}

@test "archive helper refuses sources outside g8ldfish runtime archive boundaries" {
  local source_path dest_path archive_json
  source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
  source_path="$TEST_ROOT/not-g8ldfish-runtime"
  dest_path="$ORCHESTRATOR_ROOT/failed-runs/001/run"
  mkdir -p "$source_path"
  printf 'keep\n' > "$source_path/file.txt"

  archive_json="$(_clean_archive_path_json "$source_path" "$dest_path" "run")"

  [ "$(printf '%s\n' "$archive_json" | jq -r '.ok')" = "false" ]
  [ "$(printf '%s\n' "$archive_json" | jq -r '.action')" = "unsafe_archive_path" ]
  [ -f "$source_path/file.txt" ]
  [ ! -e "$dest_path" ]
}

@test "clean includes unregistered runtime process cleanup before archive" {
  local prep_json
  source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
  _load_config
  mkdir -p "$ORCHESTRATOR_ROOT/runs/001"
  jq -n '{status:"partial_failure",run_id:"001",failed:[],blocked:[]}' > "$ORCHESTRATOR_ROOT/runs/001/summary.json"

  _runtime_cleanup_unregistered_processes_json() {
    jq -n '[{
      kind:"unregistered_runtime",
      pid:12345,
      parent_pid:null,
      run_id:"001",
      match_reason:"runs_path:node_runtime",
      command:"node .g8ldfish/internal/orchestrator/runs/001/tmp/server.js",
      action:"terminated"
    }]'
  }
  _clean_archive_run_artifacts() {
    jq -n '[{ok:true,run_id:"001",archive_dir:"/archive",artifacts:[],cleaned_worktrees:[]}]'
  }

  prep_json="$(_clean_prepare_all_runs_json failed false)"

  [ "$(printf '%s\n' "$prep_json" | jq -r '.actions.stopped_processes_count')" = "1" ]
  [ "$(printf '%s\n' "$prep_json" | jq -r '.actions.unregistered_processes_count')" = "1" ]
  [ "$(printf '%s\n' "$prep_json" | jq -r '.actions.stopped_processes[0].kind')" = "unregistered_runtime" ]
  [ "$(printf '%s\n' "$prep_json" | jq -r '.actions.stopped_processes[0].match_reason')" = "runs_path:node_runtime" ]
}

@test "clean never signals a reused pid from an agent-exited handoff" {
  local record_file stopped_json
  source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
  _load_config
  mkdir -p "$ORCHESTRATOR_ROOT/runtime/processes"
  record_file="$ORCHESTRATOR_ROOT/runtime/processes/$$.json"
  jq -n --arg pid "$$" '{
    pid:($pid | tonumber),
    run_id:"001",
    agent_id:"001-1",
    phase:"implement",
    process_status:"agent_exited"
  }' > "$record_file"
  _signal_pid_tree() {
    printf 'signalled\n' > "$TEST_ROOT/unexpected-signal"
  }

  stopped_json="$(_clean_stop_registered_process_file_json "$record_file")"

  [ "$(printf '%s\n' "$stopped_json" | jq -r '.action')" = "stale_record_removed" ]
  [ "$(printf '%s\n' "$stopped_json" | jq -r '.live')" = "false" ]
  [ ! -f "$TEST_ROOT/unexpected-signal" ]
  [ ! -f "$record_file" ]
}

@test "clean reports unregistered runtime stop failures without counting them as stopped" {
  local prep_json
  source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
  _load_config
  mkdir -p "$ORCHESTRATOR_ROOT/runs/001"
  jq -n '{status:"partial_failure",run_id:"001",failed:[],blocked:[]}' > "$ORCHESTRATOR_ROOT/runs/001/summary.json"

  _runtime_cleanup_unregistered_processes_json() {
    jq -n '[{
      kind:"unregistered_runtime",
      pid:12345,
      parent_pid:null,
      run_id:"001",
      match_reason:"runs_path:node_runtime",
      command:"node .g8ldfish/internal/orchestrator/runs/001/tmp/server.js",
      action:"stop_failed"
    }]'
  }
  _clean_archive_run_artifacts() {
    jq -n '[{ok:true,run_id:"001",archive_dir:"/archive",artifacts:[],cleaned_worktrees:[]}]'
  }

  prep_json="$(_clean_prepare_all_runs_json failed false)"

  [ "$(printf '%s\n' "$prep_json" | jq -r '.actions.stopped_processes_count')" = "0" ]
  [ "$(printf '%s\n' "$prep_json" | jq -r '.actions.unregistered_processes_count')" = "0" ]
  [ "$(printf '%s\n' "$prep_json" | jq -r '.actions.runtime_stop_failed_count')" = "1" ]
  [ "$(printf '%s\n' "$prep_json" | jq -r '.actions.stopped_processes[0].action')" = "stop_failed" ]
}

@test "shared clean prep can preserve an explicit retry ticket scope" {
  local prep_json
  source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
  _load_config
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"selected retry","description":"one","status":"In Progress","priority":"P1","size":"S"},
  {"id":2,"title":"other failed work","description":"two","status":"In Progress","priority":"P1","size":"S"}
]}
JSON
  mkdir -p "$ORCHESTRATOR_ROOT/runs/001"
  jq -n '{status:"partial_failure",run_id:"001",failed:["1","2"],blocked:[]}' > "$ORCHESTRATOR_ROOT/runs/001/summary.json"

  prep_json="$(_clean_prepare_retry_runs_json '["001"]' '["1"]' leave false false retry)"

  [ "$(printf '%s\n' "$prep_json" | jq -r '.tickets | map(.id) | join(",")')" = "1" ]
  [ "$(adapter_ticket_field 1 status)" = "Ready" ]
  [ "$(adapter_ticket_field 2 status)" = "In Progress" ]
}
