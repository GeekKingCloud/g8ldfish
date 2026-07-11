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
  local pid="$1"
  mkdir -p "$ORCHESTRATOR_ROOT/runtime/command-lock"
  jq -n \
    --arg pid "$pid" \
    --arg project_root "$PROJECT_ROOT" \
    --arg config_root "$CONFIG_ROOT" \
    '{
      pid: ($pid | tonumber),
      command: "run",
      project_root: $project_root,
      config_root: $config_root,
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

  run bash "$ORCHESTRATOR_REPO/spec.sh" --from "$TEST_ROOT/spec.md" --json

  [ "$status" -ne 0 ]
  [[ "$output" == *"Another g8ldfish command is already running for this project"* ]]
  [[ "$output" == *"pid $LOCK_TEST_PID"* ]]
}

@test "stale project command lock is reclaimed" {
  write_command_lock_for_pid 999999
  write_spec_source

  run bash "$ORCHESTRATOR_REPO/spec.sh" --from "$TEST_ROOT/spec.md" --json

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

@test "live registered worker process blocks a new g8ldfish command" {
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
      mode: "single",
      project_root: $project_root,
      config_root: $config_root,
      run_id: "001",
      run_dir: "",
      agent_id: "001-1",
      phase: "implement",
      output_file: "",
      command: "sleep",
      started_at: "2026-04-27T00:00:00Z"
    }' > "$ORCHESTRATOR_ROOT/runtime/processes/$LOCK_TEST_PID.json"

  run bash "$ORCHESTRATOR_REPO/spec.sh" --from "$TEST_ROOT/spec.md" --json

  [ "$status" -ne 0 ]
  [[ "$output" == *"Another g8ldfish process is already active for this project"* ]]
  [[ "$output" == *"pid $LOCK_TEST_PID"* ]]
  [[ "$output" == *"run 001"* ]]
  [[ "$output" == *"agent 001-1"* ]]
}

@test "agent-exited handoff never blocks or signals a reused live pid" {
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
      process_status: "agent_exited",
      project_root: $project_root,
      config_root: $config_root,
      run_id: "001",
      agent_id: "001-1",
      phase: "implement"
    }' > "$ORCHESTRATOR_ROOT/runtime/processes/$LOCK_TEST_PID.json"

  run bash "$ORCHESTRATOR_REPO/spec.sh" --from "$TEST_ROOT/spec.md" --json

  [ "$status" -eq 0 ]
  kill -0 "$LOCK_TEST_PID"
  [ -f "$ORCHESTRATOR_ROOT/runtime/processes/$LOCK_TEST_PID.json" ]
}
