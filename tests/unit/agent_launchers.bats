#!/usr/bin/env bats

setup() {
  export ORCHESTRATOR_REPO="${ORCHESTRATOR_REPO:-$(cd "$BATS_TEST_DIRNAME/../.." && pwd -P)}"
  source "$ORCHESTRATOR_REPO/tests/helpers/setup.bash"
  setup_test_repo
}

teardown() {
  teardown_test_repo
}

@test "_extract_session_id_from_json_line returns a session id from JSON events" {
  run_test_bash "set -euo pipefail; source \"$ORCHESTRATOR_REPO/funcs/agent/launchers.sh\"; _extract_session_id_from_json_line '{\"event\":\"thread.started\",\"session_id\":\"123e4567-e89b-12d3-a456-426614174000\"}'"
  [ "$status" -eq 0 ]
  [ "$output" = "123e4567-e89b-12d3-a456-426614174000" ]
}

@test "_extract_session_id_from_json_line returns empty output when no session id is present" {
  run_test_bash "set -euo pipefail; source \"$ORCHESTRATOR_REPO/funcs/agent/launchers.sh\"; _extract_session_id_from_json_line 'plain log line without any session marker'"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "_render_coding_agent_event_line renders Codex-style payload messages" {
  run_test_bash "set -euo pipefail; source \"$ORCHESTRATOR_REPO/funcs/agent/launchers.sh\"; _render_coding_agent_event_line '{\"payload\":{\"message\":\"hello from payload\"}}'"
  [ "$status" -eq 0 ]
  [ "$output" = "hello from payload" ]
}

@test "_render_coding_agent_event_line renders Claude-style message content" {
  run_test_bash "set -euo pipefail; source \"$ORCHESTRATOR_REPO/funcs/agent/launchers.sh\"; _render_coding_agent_event_line '{\"type\":\"assistant\",\"message\":{\"content\":[{\"type\":\"text\",\"text\":\"hello from message content\"}]}}'"
  [ "$status" -eq 0 ]
  [ "$output" = "hello from message content" ]
}

@test "_render_coding_agent_event_line renders Codex item text events" {
  run_test_bash "set -euo pipefail; source \"$ORCHESTRATOR_REPO/funcs/agent/launchers.sh\"; _render_coding_agent_event_line '{\"item\":{\"id\":\"item_72\",\"type\":\"agent_message\",\"text\":\"[[orchestrator-progress]] {\\\"type\\\":\\\"step\\\",\\\"phase\\\":\\\"implement\\\",\\\"status\\\":\\\"running\\\",\\\"summary\\\":\\\"working\\\"}\"}}'"
  [ "$status" -eq 0 ]
  [ "$output" = '[[orchestrator-progress]] {"type":"step","phase":"implement","status":"running","summary":"working"}' ]
}

@test "_resolved_coding_agent_command returns the selected adapter runner" {
  run env \
    ORCHESTRATOR_REPO="$ORCHESTRATOR_REPO" \
    SELECTED_CODING_AGENT_RUNNER_FILE="$ORCHESTRATOR_CODING_AGENT_ADAPTER_ROOT/stub/adapter.sh" \
    "$(test_bash)" -c 'set -euo pipefail; source "$ORCHESTRATOR_REPO/funcs/agent/launchers.sh"; _resolved_coding_agent_command'
  [ "$status" -eq 0 ]
  [ "$output" = "$ORCHESTRATOR_CODING_AGENT_ADAPTER_ROOT/stub/adapter.sh" ]
}

@test "_register_launched_process preserves the worker assigned base" {
  run_test_bash '
    set -euo pipefail
    source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
    source "$ORCHESTRATOR_REPO/funcs/agent/launchers.sh"
    export ORCHESTRATOR_AGENT_ID="001-1"
    export ORCHESTRATOR_TICKET_ID="1"
    export ORCHESTRATOR_ASSIGNED_BASE_SHA="abc123"
    export ORCHESTRATOR_WORKTREE="$TEST_ROOT/worktree"
    export ORCHESTRATOR_WORKER_BRANCH="worker/1-test"
    _register_launched_process "$$" "single" "$TEST_ROOT/worker.log" "test worker"
    _finish_launched_process_record "$ORCHESTRATOR_ROOT/runtime/processes/$$.json" 0
    jq -c "{agent_id, assigned_base_sha, worktree, worker_branch}" "$ORCHESTRATOR_ROOT/runtime/processes/$$.json"
  '
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | jq -r '.agent_id')" = "001-1" ]
  [ "$(printf '%s\n' "$output" | jq -r '.assigned_base_sha')" = "abc123" ]
  [ "$(normalize_logged_path "$(printf '%s\n' "$output" | jq -r '.worktree')")" = "$(normalize_logged_path "$TEST_ROOT/worktree")" ]
  [ "$(printf '%s\n' "$output" | jq -r '.worker_branch')" = "worker/1-test" ]
}

@test "_cleanup_completed_worker_process_records removes durable handoffs after run finalization" {
  run_test_bash '
    set -euo pipefail
    source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
    source "$ORCHESTRATOR_REPO/funcs/agent/launchers.sh"
    export RUN_ID="001"
    export ORCHESTRATOR_AGENT_ID="001-1"
    export ORCHESTRATOR_TICKET_ID="1"
    export ORCHESTRATOR_WORKTREE="$TEST_ROOT/worktree"
    _register_launched_process "$$" "single" "$TEST_ROOT/worker.log" "test worker"
    _finish_launched_process_record "$ORCHESTRATOR_ROOT/runtime/processes/$$.json" 0
    test -f "$ORCHESTRATOR_ROOT/runtime/processes/$$.json"
    _cleanup_completed_worker_process_records "$RUN_ID"
    test ! -f "$ORCHESTRATOR_ROOT/runtime/processes/$$.json"
  '
  [ "$status" -eq 0 ]
}

@test "_build_managed_coding_agent_resume_command delegates resume to the adapter runner" {
  setup_mock_coding_agent_cli
  run env \
    ORCHESTRATOR_REPO="$ORCHESTRATOR_REPO" \
    ORCHESTRATOR_LAUNCHER_SELF_TEST_ENABLED=1 \
    PATH="$TEST_BIN_ROOT:$PATH" \
    "$(test_bash)" -c 'set -euo pipefail; source "$ORCHESTRATOR_REPO/funcs/agent/launchers.sh"; _build_managed_coding_agent_resume_command "$ORCHESTRATOR_CODING_AGENT_ADAPTER_ROOT/managed/adapter.sh" "123e4567-e89b-12d3-a456-426614174000"'
  [ "$status" -eq 0 ]
  [[ "$output" == *'ORCHESTRATOR_CODING_AGENT_RESUME_SESSION_ID='* ]]
  [[ "$output" == *"$ORCHESTRATOR_CODING_AGENT_ADAPTER_ROOT/managed/adapter.sh"* ]]
}

@test "_ticket_worker_timeout_seconds honors the configured size buckets" {
  cat > "$TEST_ROOT/ticket.json" <<'JSON'
{"id":"12","title":"Timeout","size":"XL"}
JSON

  run env \
    ORCHESTRATOR_REPO="$ORCHESTRATOR_REPO" \
    WORKER_TIMEOUT_XL=4321 \
    TICKET_FILE="$TEST_ROOT/ticket.json" \
    "$(test_bash)" -c '
      set -euo pipefail
      source "$ORCHESTRATOR_REPO/funcs/agent/launchers.sh"
      _ticket_worker_timeout_seconds "$TICKET_FILE"
    '
  [ "$status" -eq 0 ]
  [ "$output" = "4321" ]
}

@test "_ticket_worker_timeout_seconds adds retry buffers after prior agent timeouts" {
  cat > "$TEST_ROOT/ticket.json" <<'JSON'
{"id":"12","title":"Timeout","size":"S"}
JSON
  cat > "$TEST_ROOT/attempt-1.json" <<'JSON'
{"reason":"agent_timed_out","evidence":{"worker_timeout_retry_count":0}}
JSON
  cat > "$TEST_ROOT/attempt-2.json" <<'JSON'
{"reason":"agent_timed_out","evidence":{"worker_timeout_retry_count":1}}
JSON
  cat > "$TEST_ROOT/attempt-5.json" <<'JSON'
{"reason":"agent_timed_out","evidence":{"worker_timeout_retry_count":4}}
JSON
  cat > "$TEST_ROOT/verify-timeout.json" <<'JSON'
{"reason":"worker_verify_timed_out","evidence":{"worker_timeout_retry_count":0}}
JSON

  run env \
    ORCHESTRATOR_REPO="$ORCHESTRATOR_REPO" \
    WORKER_TIMEOUT_S=10 \
    WORKER_TIMEOUT_FAIL_BUFFER=7 \
    TICKET_FILE="$TEST_ROOT/ticket.json" \
    FIRST_RESULT="$TEST_ROOT/attempt-1.json" \
    SECOND_RESULT="$TEST_ROOT/attempt-2.json" \
    FIFTH_RESULT="$TEST_ROOT/attempt-5.json" \
    VERIFY_RESULT="$TEST_ROOT/verify-timeout.json" \
    "$(test_bash)" -c '
      set -euo pipefail
      source "$ORCHESTRATOR_REPO/funcs/agent/launchers.sh"
      _ticket_worker_timeout_seconds "$TICKET_FILE"
      _ticket_worker_timeout_seconds "$TICKET_FILE" "$FIRST_RESULT"
      _ticket_worker_timeout_seconds "$TICKET_FILE" "$SECOND_RESULT"
      _ticket_worker_timeout_seconds "$TICKET_FILE" "$FIFTH_RESULT"
      _ticket_worker_timeout_seconds "$TICKET_FILE" "$VERIFY_RESULT"
    '
  [ "$status" -eq 0 ]
  [ "$output" = $'10\n17\n24\n45\n10' ]
}

@test "_ticket_worker_timeout_seconds falls back to the default retry buffer" {
  cat > "$TEST_ROOT/ticket.json" <<'JSON'
{"id":"12","title":"Timeout","size":"S"}
JSON
  cat > "$TEST_ROOT/attempt-1.json" <<'JSON'
{"reason":"agent_timed_out","evidence":{"worker_timeout_retry_count":0}}
JSON

  run env \
    ORCHESTRATOR_REPO="$ORCHESTRATOR_REPO" \
    WORKER_TIMEOUT_S=10 \
    WORKER_TIMEOUT_FAIL_BUFFER=invalid \
    TICKET_FILE="$TEST_ROOT/ticket.json" \
    PREVIOUS_RESULT="$TEST_ROOT/attempt-1.json" \
    "$(test_bash)" -c '
      set -euo pipefail
      source "$ORCHESTRATOR_REPO/funcs/agent/launchers.sh"
      _ticket_worker_timeout_seconds "$TICKET_FILE" "$PREVIOUS_RESULT"
    '
  [ "$status" -eq 0 ]
  [ "$output" = "310" ]
}

@test "worker VERIFY_CMD uses the current Bash instead of PATH bash" {
  local real_bash
  real_bash="$(command -v bash)"
  setup_mock_command_path
  write_mock_command bash <<'SCRIPT'
#!/usr/bin/env bash
printf 'wrong bash selected\n' >&2
exit 97
SCRIPT

  run env \
    ORCHESTRATOR_REPO="$ORCHESTRATOR_REPO" \
    TEST_ROOT="$TEST_ROOT" \
    PATH="$TEST_BIN_ROOT:$TEST_ORIGINAL_PATH" \
    "$real_bash" -c '
      set -euo pipefail
      source "$ORCHESTRATOR_REPO/funcs/agent/launchers.sh"
      source "$ORCHESTRATOR_REPO/funcs/agent/pipeline.sh"
      VERIFY_CMD="printf verified > verify-shell.txt"
      VERIFY_CMD_TIMEOUT=5
      mkdir -p "$TEST_ROOT/worktree"
      log_file="$TEST_ROOT/verify.log"
      : > "$log_file"
      _run_worker_verify "$TEST_ROOT/worktree" "$log_file"
      cat "$TEST_ROOT/worktree/verify-shell.txt"
    '
  [ "$status" -eq 0 ]
  [ "$output" = "verified" ]
}

@test "_progress_marker_log_line renders human progress to stderr" {
  run env \
    ORCHESTRATOR_REPO="$ORCHESTRATOR_REPO" \
    TEST_ROOT="$TEST_ROOT" \
    "$(test_bash)" -c '
      set -euo pipefail
      source "$ORCHESTRATOR_REPO/funcs/output.sh"
      source "$ORCHESTRATOR_REPO/funcs/agent/launchers.sh"
      _progress_marker_log_line "{\"type\":\"step\",\"phase\":\"implement\",\"status\":\"running\",\"summary\":\"editing files\",\"next_step\":\"run tests\"}" "Worker ticket #7" 2> "$TEST_ROOT/progress.err"
      cat "$TEST_ROOT/progress.err"
    '
  [ "$status" -eq 0 ]
  [[ "$output" == *"[g8ldfish] Worker ticket #7 progress [implement/running]: editing files | next: run tests"* ]]
}

@test "_progress_marker_log_line still accepts legacy kind markers" {
  run env \
    ORCHESTRATOR_REPO="$ORCHESTRATOR_REPO" \
    TEST_ROOT="$TEST_ROOT" \
    "$(test_bash)" -c '
      set -euo pipefail
      source "$ORCHESTRATOR_REPO/funcs/output.sh"
      source "$ORCHESTRATOR_REPO/funcs/agent/launchers.sh"
      _progress_marker_log_line "{\"kind\":\"step\",\"phase\":\"implement\",\"status\":\"running\",\"summary\":\"editing files\"}" "Worker ticket #7" 2> "$TEST_ROOT/progress.err"
      cat "$TEST_ROOT/progress.err"
    '
  [ "$status" -eq 0 ]
  [[ "$output" == *"[g8ldfish] Worker ticket #7 progress [implement/running]: editing files"* ]]
}

@test "_progress_marker_log_line skips incomplete markers" {
  run env \
    ORCHESTRATOR_REPO="$ORCHESTRATOR_REPO" \
    TEST_ROOT="$TEST_ROOT" \
    "$(test_bash)" -c '
      set -euo pipefail
      source "$ORCHESTRATOR_REPO/funcs/output.sh"
      source "$ORCHESTRATOR_REPO/funcs/agent/launchers.sh"
      _progress_marker_log_line "{\"type\":\"step\",\"summary\":\"missing required fields\"}" "Worker ticket #7" 2> "$TEST_ROOT/progress.err"
      cat "$TEST_ROOT/progress.err"
    '
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "_wait_for_managed_coding_agent_parser kills a parser that does not drain" {
  run env \
    ORCHESTRATOR_REPO="$ORCHESTRATOR_REPO" \
    PROJECT_ROOT="$PROJECT_ROOT" \
    WORKER_ROOT="$WORKER_ROOT" \
    MANAGED_CODING_AGENT_PARSER_DRAIN=1 \
    "$(test_bash)" -c '
      set -euo pipefail
      source "$ORCHESTRATOR_REPO/funcs/config.sh"
      source "$ORCHESTRATOR_REPO/funcs/agent/launchers.sh"
      sleep 30 &
      parser_pid=$!
      _wait_for_managed_coding_agent_parser "$parser_pid"
      if kill -0 "$parser_pid" >/dev/null 2>&1; then
        kill "$parser_pid" >/dev/null 2>&1 || true
        exit 1
      fi
    '
  [ "$status" -eq 0 ]
}

@test "_signal_pid_tree dispatches to host-specific implementations" {
  run env \
    ORCHESTRATOR_REPO="$ORCHESTRATOR_REPO" \
    "$(test_bash)" -c '
      set -euo pipefail
      source "$ORCHESTRATOR_REPO/funcs/agent/launchers.sh"
      uname() { printf "%s\n" "$HOST_UNAME"; }
      _signal_pid_tree_windows() { printf "windows:%s:%s\n" "$1" "$2"; }
      _signal_pid_tree_macos() { printf "macos:%s:%s\n" "$1" "$2"; }
      _signal_pid_tree_linux() { printf "linux:%s:%s\n" "$1" "$2"; }
      _signal_pid_tree_posix() { printf "posix:%s:%s\n" "$1" "$2"; }
      HOST_UNAME=MSYS_NT-10.0
      _signal_pid_tree 101 TERM
      HOST_UNAME=Darwin
      _signal_pid_tree 202 KILL
      HOST_UNAME=Linux
      _signal_pid_tree 303 TERM
      HOST_UNAME=FreeBSD
      _signal_pid_tree 404 TERM
    '
  [ "$status" -eq 0 ]
  [[ "$output" == *"windows:101:TERM"* ]]
  [[ "$output" == *"macos:202:KILL"* ]]
  [[ "$output" == *"linux:303:TERM"* ]]
  [[ "$output" == *"posix:404:TERM"* ]]
}

@test "_child_pids dispatches to host-specific process listing implementations" {
  run env \
    ORCHESTRATOR_REPO="$ORCHESTRATOR_REPO" \
    "$(test_bash)" -c '
      set -euo pipefail
      source "$ORCHESTRATOR_REPO/funcs/agent/launchers.sh"
      uname() { printf "%s\n" "$HOST_UNAME"; }
      _child_pids_windows() { printf "windows:%s\n" "$1"; }
      _child_pids_macos() { printf "macos:%s\n" "$1"; }
      _child_pids_linux() { printf "linux:%s\n" "$1"; }
      _child_pids_posix() { printf "posix:%s\n" "$1"; }
      HOST_UNAME=MSYS_NT-10.0
      _child_pids 101
      HOST_UNAME=Darwin
      _child_pids 202
      HOST_UNAME=Linux
      _child_pids 303
      HOST_UNAME=FreeBSD
      _child_pids 404
    '
  [ "$status" -eq 0 ]
  [[ "$output" == *"windows:101"* ]]
  [[ "$output" == *"macos:202"* ]]
  [[ "$output" == *"linux:303"* ]]
  [[ "$output" == *"posix:404"* ]]
}

@test "_harvest_timeout_context bounds long log excerpts before jq" {
  {
    local long_line
    printf 'prefix\n'
    printf -v long_line '%*s' 5000 ''
    printf '%s\n' "${long_line// /X}"
  } > "$TEST_ROOT/long.log"

  source "$ORCHESTRATOR_REPO/funcs/agent/launchers.sh"
  _harvest_timeout_context implement "$TEST_ROOT/long.log" "$TEST_ROOT/timeout-note.md" "" > "$TEST_ROOT/harvest.json"

  [ "$(jq -r '.timeout_harvest_source' "$TEST_ROOT/harvest.json")" = "log_tail" ]
  [ "$(jq -r '(.timeout_log_excerpt // "") | length' "$TEST_ROOT/harvest.json")" -le 4000 ]
}
