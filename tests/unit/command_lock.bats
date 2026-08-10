#!/usr/bin/env bats

setup() {
  export ORCHESTRATOR_REPO="${ORCHESTRATOR_REPO:-$(cd "$BATS_TEST_DIRNAME/../.." && pwd -P)}"
  source "$ORCHESTRATOR_REPO/tests/helpers/setup.bash"
  setup_test_repo
}

teardown() {
  if [[ -n "${LOCK_TEST_PID:-}" ]]; then
    kill "$LOCK_TEST_PID" >/dev/null 2>&1 || true
  fi
  teardown_test_repo
}

write_command_lock_for_pid() {
  local pid="$1" process_identity=""
  source "$ORCHESTRATOR_REPO/funcs/agent/launchers.sh"
  process_identity="$(_process_identity_token "$pid" 2>/dev/null || true)"
  mkdir -p "$ORCHESTRATOR_ROOT/runtime/command-lock"
  jq -n \
    --arg pid "$pid" \
    --arg project_root "$PROJECT_ROOT" \
    --arg config_root "$CONFIG_ROOT" \
    --arg process_identity "$process_identity" \
    '{
      pid: ($pid | tonumber),
      command: "run",
      project_root: $project_root,
      config_root: $config_root,
      process_identity: (if $process_identity == "" then null else $process_identity end),
      started_at: "2026-04-27T00:00:00Z"
    }' > "$ORCHESTRATOR_ROOT/runtime/command-lock/info.json"
}

write_spec_source() {
  printf '# Product Spec\n\nLock test spec.\n' > "$TEST_ROOT/spec.md"
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
if [[ "${ORCHESTRATOR_EXECUTION_PHASE:-}" == "spec" ]]; then
  cat > "$ORCHESTRATOR_AGENT_TASK_OUTPUT_FILE" <<'JSON'
{"ok":true,"spec":"# Product Spec\n\nLock test spec.","summary":"Aggregated lock test spec.","references":[]}
JSON
  exit 0
fi
exit 1
SCRIPT
}

@test "project command lock blocks a second g8ldfish command for the same project" {
  sleep 30 &
  LOCK_TEST_PID="$!"
  write_command_lock_for_pid "$LOCK_TEST_PID"
  write_spec_source

  run bash "$ORCHESTRATOR_REPO/spec.sh" --g8ldfish-internal-source "$TEST_ROOT/spec.md" --json

  [ "$status" -ne 0 ]
  [[ "$output" == *"Another g8ldfish command is already running for this project"* ]]
  [[ "$output" == *"pid $LOCK_TEST_PID"* ]]
}

@test "stale project command lock is reclaimed" {
  write_command_lock_for_pid 999999
  write_spec_source

  run bash "$ORCHESTRATOR_REPO/spec.sh" --g8ldfish-internal-source "$TEST_ROOT/spec.md" --json

  [ "$status" -eq 0 ]
  [ "$(jq -r '.ok' <<< "$output")" = "true" ]
  [ ! -d "$ORCHESTRATOR_ROOT/runtime/command-lock" ]
}

@test "same process can re-enter the project command lock" {
  run env ORCHESTRATOR_REPO="$ORCHESTRATOR_REPO" PROJECT_ROOT="$PROJECT_ROOT" "$(test_bash)" -c '
    set -euo pipefail
    source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
    _setup "$PROJECT_ROOT"
    _ensure_config
    _acquire_project_command_lock retry
    _acquire_project_command_lock run
  '

  [ "$status" -eq 0 ]
}

@test "run context handoff accepts only the direct child with the secret token" {
  run env ORCHESTRATOR_REPO="$ORCHESTRATOR_REPO" PROJECT_ROOT="$PROJECT_ROOT" "$(test_bash)" -c '
    set -euo pipefail
    source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
    _setup "$PROJECT_ROOT"
    _ensure_config
    _acquire_project_command_lock run
    _command_lock_enable_context_handoff
    env ORCHESTRATOR_REPO="$ORCHESTRATOR_REPO" PROJECT_ROOT="$PROJECT_ROOT" G8LDFISH_CONTEXT_HANDOFF_TOKEN="$G8LDFISH_CONTEXT_HANDOFF_TOKEN" "'"$(test_bash)"'" -c '\''
      set -euo pipefail
      source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
      _setup "$PROJECT_ROOT"
      _assert_internal_run_context_handoff
    '\''
  '

  [ "$status" -eq 0 ]
}

@test "run context handoff rejects a forged secret from the direct child" {
  run env ORCHESTRATOR_REPO="$ORCHESTRATOR_REPO" PROJECT_ROOT="$PROJECT_ROOT" "$(test_bash)" -c '
    set -euo pipefail
    source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
    _setup "$PROJECT_ROOT"
    _ensure_config
    _acquire_project_command_lock run
    _command_lock_enable_context_handoff
    env ORCHESTRATOR_REPO="$ORCHESTRATOR_REPO" PROJECT_ROOT="$PROJECT_ROOT" G8LDFISH_CONTEXT_HANDOFF_TOKEN="forged" "'"$(test_bash)"'" -c '\''
      set -euo pipefail
      source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
      _setup "$PROJECT_ROOT"
      _assert_internal_run_context_handoff
    '\''
  '

  [ "$status" -ne 0 ]
  [[ "$output" == *"invalid run handoff token"* ]]
}

@test "command lock exec handoff accepts only the authenticated exec successor" {
  run env ORCHESTRATOR_REPO="$ORCHESTRATOR_REPO" PROJECT_ROOT="$PROJECT_ROOT" "$(test_bash)" -c '
    set -euo pipefail
    source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
    _setup "$PROJECT_ROOT"
    _ensure_config
    _acquire_project_command_lock retry
    predecessor_pid="$$"
    _command_lock_prepare_exec_handoff retry run
    exec env ORCHESTRATOR_REPO="$ORCHESTRATOR_REPO" PROJECT_ROOT="$PROJECT_ROOT" EXPECTED_PID="$predecessor_pid" G8LDFISH_COMMAND_LOCK_EXEC_HANDOFF_TOKEN="$G8LDFISH_COMMAND_LOCK_EXEC_HANDOFF_TOKEN" "'"$(test_bash)"'" -c '\''
      set -euo pipefail
      source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
      _setup "$PROJECT_ROOT"
      [ "$$" = "$EXPECTED_PID" ]
      _acquire_project_command_lock run false "" retry
      [ "$(jq -r ".pid" "$ORCHESTRATOR_ROOT/runtime/command-lock/info.json")" = "$$" ]
      jq -r ".command" "$ORCHESTRATOR_ROOT/runtime/command-lock/info.json"
    '\''
  '

  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | tail -1)" = "run" ]
}

@test "command lock exec handoff rejects a forged child token" {
  run env ORCHESTRATOR_REPO="$ORCHESTRATOR_REPO" PROJECT_ROOT="$PROJECT_ROOT" "$(test_bash)" -c '
    set -euo pipefail
    source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
    _setup "$PROJECT_ROOT"
    _ensure_config
    _acquire_project_command_lock retry
    _command_lock_prepare_exec_handoff retry run
    env ORCHESTRATOR_REPO="$ORCHESTRATOR_REPO" PROJECT_ROOT="$PROJECT_ROOT" G8LDFISH_COMMAND_LOCK_EXEC_HANDOFF_TOKEN=forged "'"$(test_bash)"'" -c '\''
      set -euo pipefail
      source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
      _setup "$PROJECT_ROOT"
      _acquire_project_command_lock run
    '\''
  '

  [ "$status" -ne 0 ]
  [[ "$output" == *"Another g8ldfish command is already running"* ]]
}

@test "command lock exec handoff rejects a non-exec child with the valid token" {
  run env ORCHESTRATOR_REPO="$ORCHESTRATOR_REPO" PROJECT_ROOT="$PROJECT_ROOT" "$(test_bash)" -c '
    set -euo pipefail
    source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
    _setup "$PROJECT_ROOT"
    _ensure_config
    _acquire_project_command_lock retry
    _command_lock_prepare_exec_handoff retry run
    env ORCHESTRATOR_REPO="$ORCHESTRATOR_REPO" PROJECT_ROOT="$PROJECT_ROOT" G8LDFISH_COMMAND_LOCK_EXEC_HANDOFF_TOKEN="$G8LDFISH_COMMAND_LOCK_EXEC_HANDOFF_TOKEN" "'"$(test_bash)"'" -c '\''
      set -euo pipefail
      source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
      _setup "$PROJECT_ROOT"
      _acquire_project_command_lock run
    '\''
  '

  [ "$status" -ne 0 ]
  [[ "$output" == *"Another g8ldfish command is already running"* ]]
}

@test "live registered worker process blocks a new g8ldfish command" {
  sleep 30 &
  LOCK_TEST_PID="$!"
  write_spec_source
  mkdir -p "$ORCHESTRATOR_ROOT/runtime/processes"
  source "$ORCHESTRATOR_REPO/funcs/agent/launchers.sh"
  process_identity="$(_process_identity_token "$LOCK_TEST_PID")"
  jq -n \
    --arg pid "$LOCK_TEST_PID" \
    --arg project_root "$PROJECT_ROOT" \
    --arg config_root "$CONFIG_ROOT" \
    --arg process_identity "$process_identity" \
    '{
      pid: ($pid | tonumber),
      owner_pid: ($pid | tonumber),
      mode: "single",
      project_root: $project_root,
      config_root: $config_root,
      process_identity: $process_identity,
      run_id: "001",
      run_dir: "",
      agent_id: "001-1",
      phase: "implement",
      output_file: "",
      command: "sleep",
      started_at: "2026-04-27T00:00:00Z"
    }' > "$ORCHESTRATOR_ROOT/runtime/processes/$LOCK_TEST_PID.json"

  run bash "$ORCHESTRATOR_REPO/spec.sh" --g8ldfish-internal-source "$TEST_ROOT/spec.md" --json

  [ "$status" -ne 0 ]
  [[ "$output" == *"Another g8ldfish process is already active for this project"* ]]
  [[ "$output" == *"pid $LOCK_TEST_PID"* ]]
  [[ "$output" == *"run 001"* ]]
  [[ "$output" == *"agent 001-1"* ]]
}

@test "recovery command can acquire the project lock while registered work awaits quiescence" {
  run env ORCHESTRATOR_REPO="$ORCHESTRATOR_REPO" PROJECT_ROOT="$PROJECT_ROOT" bash -c '
    set -euo pipefail
    source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
    _setup "$PROJECT_ROOT"
    _ensure_config
    _load_config
    sleep 30 &
    worker_pid="$!"
    trap '\''kill "$worker_pid" 2>/dev/null || true; wait "$worker_pid" 2>/dev/null || true'\'' EXIT
    ORCHESTRATOR_AGENT_ID=001-1 RUN_ID=001 RUN_DIR="$ORCHESTRATOR_ROOT/runs/001" \
      _register_launched_process "$worker_pid" direct "$ORCHESTRATOR_ROOT/runs/001/logs/1.log" "sleep 30"
    _acquire_project_command_lock retry true
    test -f "$ORCHESTRATOR_ROOT/runtime/command-lock/info.json"
  '

  [ "$status" -eq 0 ]
}

@test "recovery ownership still blocks scheduling while unrelated registered work remains live" {
  run env ORCHESTRATOR_REPO="$ORCHESTRATOR_REPO" PROJECT_ROOT="$PROJECT_ROOT" bash -c '
    set -euo pipefail
    source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
    _setup "$PROJECT_ROOT"
    _ensure_config
    _load_config
    sleep 30 &
    worker_pid="$!"
    trap '\''kill "$worker_pid" 2>/dev/null || true; wait "$worker_pid" 2>/dev/null || true'\'' EXIT
    ORCHESTRATOR_AGENT_ID=099-1 RUN_ID=099 RUN_DIR="$ORCHESTRATOR_ROOT/runs/099" \
      _register_launched_process "$worker_pid" direct "$ORCHESTRATOR_ROOT/runs/099/logs/1.log" "sleep 30"
    _acquire_project_command_lock run true
    _assert_no_live_registered_project_processes
  '

  [ "$status" -eq 1 ]
  [[ "$output" == *"Another g8ldfish process is already active for this project"* ]]
  [[ "$output" == *"run 099"* ]]
}

@test "agent-exited handoff removes a reused pid record without signalling it" {
  sleep 30 &
  LOCK_TEST_PID="$!"
  write_spec_source
  mkdir -p "$ORCHESTRATOR_ROOT/runtime/processes"
  jq -n \
    --arg pid "$LOCK_TEST_PID" \
    --arg project_root "$PROJECT_ROOT" \
    --arg config_root "$CONFIG_ROOT" \
    '{
      pid: ($pid | tonumber),
      owner_pid: ($pid | tonumber),
      process_identity: "proc:reused",
      process_status: "agent_exited",
      project_root: $project_root,
      config_root: $config_root,
      run_id: "001",
      agent_id: "001-1",
      phase: "implement"
    }' > "$ORCHESTRATOR_ROOT/runtime/processes/$LOCK_TEST_PID.json"

  run bash "$ORCHESTRATOR_REPO/spec.sh" --g8ldfish-internal-source "$TEST_ROOT/spec.md" --json

  [ "$status" -eq 0 ]
  kill -0 "$LOCK_TEST_PID"
  [ ! -f "$ORCHESTRATOR_ROOT/runtime/processes/$LOCK_TEST_PID.json" ]
}

@test "reused command-lock pid is reclaimed without signalling the current process" {
  sleep 30 &
  LOCK_TEST_PID="$!"
  write_command_lock_for_pid "$LOCK_TEST_PID"
  jq '.process_identity = "proc:reused"' "$ORCHESTRATOR_ROOT/runtime/command-lock/info.json" > "$TEST_ROOT/lock.json"
  mv "$TEST_ROOT/lock.json" "$ORCHESTRATOR_ROOT/runtime/command-lock/info.json"
  write_spec_source

  run bash "$ORCHESTRATOR_REPO/spec.sh" --g8ldfish-internal-source "$TEST_ROOT/spec.md" --json

  [ "$status" -eq 0 ]
  kill -0 "$LOCK_TEST_PID"
  [ ! -d "$ORCHESTRATOR_ROOT/runtime/command-lock" ]
}

@test "live command lock with missing identity fails closed" {
  sleep 30 &
  LOCK_TEST_PID="$!"
  write_command_lock_for_pid "$LOCK_TEST_PID"
  jq 'del(.process_identity)' "$ORCHESTRATOR_ROOT/runtime/command-lock/info.json" > "$TEST_ROOT/lock.json"
  mv "$TEST_ROOT/lock.json" "$ORCHESTRATOR_ROOT/runtime/command-lock/info.json"
  write_spec_source

  run bash "$ORCHESTRATOR_REPO/spec.sh" --g8ldfish-internal-source "$TEST_ROOT/spec.md" --json

  [ "$status" -ne 0 ]
  [[ "$output" == *"Another g8ldfish command is already running"* ]]
  kill -0 "$LOCK_TEST_PID"
}

@test "reused registered worker pid does not block a new command" {
  sleep 30 &
  LOCK_TEST_PID="$!"
  write_spec_source
  mkdir -p "$ORCHESTRATOR_ROOT/runtime/processes"
  jq -n --arg pid "$LOCK_TEST_PID" '{
    pid:($pid | tonumber),
    process_identity:"proc:reused",
    run_id:"001",
    agent_id:"001-1",
    phase:"implement"
  }' > "$ORCHESTRATOR_ROOT/runtime/processes/$LOCK_TEST_PID.json"

  run bash "$ORCHESTRATOR_REPO/spec.sh" --g8ldfish-internal-source "$TEST_ROOT/spec.md" --json

  [ "$status" -eq 0 ]
  kill -0 "$LOCK_TEST_PID"
  [ ! -f "$ORCHESTRATOR_ROOT/runtime/processes/$LOCK_TEST_PID.json" ]
}
