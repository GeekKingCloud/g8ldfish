#!/usr/bin/env bats

setup() {
  export ORCHESTRATOR_REPO="${ORCHESTRATOR_REPO:-$(cd "$BATS_TEST_DIRNAME/../.." && pwd -P)}"
  source "$ORCHESTRATOR_REPO/tests/helpers/setup.bash"
  setup_test_repo
}

teardown() {
  if [[ -n "${CANCEL_TEST_PID:-}" ]]; then
    kill "$CANCEL_TEST_PID" >/dev/null 2>&1 || true
  fi
  teardown_test_repo
}

write_registry_record() {
  local pid="$1"
  mkdir -p "$ORCHESTRATOR_ROOT/runtime/processes"
  jq -n \
    --arg pid "$pid" \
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
      output_file: "worker.log",
      command: "sleep 30",
      started_at: "2026-04-28T00:00:00Z"
    }' > "$ORCHESTRATOR_ROOT/runtime/processes/${pid}.json"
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
      started_at: "2026-04-28T00:00:00Z"
    }' > "$ORCHESTRATOR_ROOT/runtime/command-lock/info.json"
}

@test "cancel --json reports idle when no work is recorded" {
  rm -rf "$ORCHESTRATOR_ROOT/runtime/processes" "$ORCHESTRATOR_ROOT/runtime/command-lock"

  run bash "$ORCHESTRATOR_REPO/cancel.sh" --json

  [ "$status" -eq 0 ]
  [ "$(jq -r '.ok' <<< "$output")" = "true" ]
  [ "$(jq -r '.status' <<< "$output")" = "idle" ]
  [ "$(jq -r '.cancelled_count' <<< "$output")" = "0" ]
}

@test "cancel -j emits json" {
  run bash "$ORCHESTRATOR_REPO/cancel.sh" -j

  [ "$status" -eq 0 ]
  [ "$(jq -r '.ok' <<< "$output")" = "true" ]
  [ "$(jq -r '.status' <<< "$output")" = "idle" ]
}

@test "cancel removes stale registry records" {
  write_registry_record 999999

  run bash "$ORCHESTRATOR_REPO/cancel.sh" --json

  [ "$status" -eq 0 ]
  [ "$(jq -r '.stale_count' <<< "$output")" = "1" ]
  [ "$(jq -r '.items[0].action' <<< "$output")" = "stale_record_removed" ]
  [ ! -f "$ORCHESTRATOR_ROOT/runtime/processes/999999.json" ]
}

@test "cancel prints human-readable stale registry cleanup" {
  write_registry_record 999999

  run bash "$ORCHESTRATOR_REPO/cancel.sh"

  [ "$status" -eq 0 ]
  [[ "$output" == *"Removed 1 stale g8ldfish record(s)."* ]]
  [[ "$output" == *"Removed stale process record: recorded PID 999999 was not running."* ]]
  [[ "$output" == *"Run: 001"* ]]
  [[ "$output" == *"Command: sleep 30"* ]]
  [[ "$output" == *"Phase: implement"* ]]
  [[ "$output" == *"Log: worker.log"* ]]
  [[ "$output" != *"registry: pid"* ]]
}

@test "cancel stops live registered process trees" {
  sleep 30 &
  CANCEL_TEST_PID="$!"
  write_registry_record "$CANCEL_TEST_PID"

  run bash "$ORCHESTRATOR_REPO/cancel.sh" --json

  [ "$status" -eq 0 ]
  [ "$(jq -r '.cancelled_count' <<< "$output")" = "1" ]
  [[ "$(jq -r '.items[0].action' <<< "$output")" =~ ^(terminated|killed)$ ]]
  ! kill -0 "$CANCEL_TEST_PID" >/dev/null 2>&1
  CANCEL_TEST_PID=""
}

@test "cancel stops live command-lock owner and clears the lock" {
  sleep 30 &
  CANCEL_TEST_PID="$!"
  write_command_lock_for_pid "$CANCEL_TEST_PID"

  run bash "$ORCHESTRATOR_REPO/cancel.sh" --json

  [ "$status" -eq 0 ]
  [ "$(jq -r '.cancelled_count' <<< "$output")" = "1" ]
  [ ! -d "$ORCHESTRATOR_ROOT/runtime/command-lock" ]
  ! kill -0 "$CANCEL_TEST_PID" >/dev/null 2>&1
  CANCEL_TEST_PID=""
}

@test "cancel stops unregistered project-scoped runtime processes" {
  setup_mock_command_path
  cat > "$TEST_BIN_ROOT/uname" <<'SCRIPT'
#!/usr/bin/env bash
printf 'Linux\n'
SCRIPT
  cat > "$TEST_BIN_ROOT/ps" <<'SCRIPT'
#!/usr/bin/env bash
printf '%s %s\n' "$CANCEL_TEST_PID" "$ORCHESTRATOR_ROOT/runs/001/tmp/node server.js"
SCRIPT
  chmod +x "$TEST_BIN_ROOT/uname" "$TEST_BIN_ROOT/ps"
  hash -r

  sleep 30 &
  CANCEL_TEST_PID="$!"
  export CANCEL_TEST_PID

  run bash "$ORCHESTRATOR_REPO/cancel.sh" --json

  [ "$status" -eq 0 ]
  [ "$(jq -r '[.items[] | select(.kind == "unregistered_runtime")] | length' <<< "$output")" = "1" ]
  [[ "$(jq -r '.items[] | select(.kind == "unregistered_runtime") | .action' <<< "$output")" =~ ^(terminated|killed)$ ]]
  ! kill -0 "$CANCEL_TEST_PID" >/dev/null 2>&1
  CANCEL_TEST_PID=""
}

@test "cancel --json fails when unregistered runtime process stop fails" {
  setup_mock_command_path
  cat > "$TEST_BIN_ROOT/uname" <<'SCRIPT'
#!/usr/bin/env bash
printf 'MINGW64_NT\n'
SCRIPT
  cat > "$TEST_BIN_ROOT/pwsh" <<'SCRIPT'
#!/usr/bin/env bash
cat <<'JSON'
[{"kind":"unregistered_runtime","pid":12345,"parent_pid":null,"run_id":null,"match_reason":"runtime_path:node_runtime","command":"node .g8ldfish/internal/orchestrator/runtime/tmp/server.js","action":"stop_failed"}]
JSON
SCRIPT
  chmod +x "$TEST_BIN_ROOT/uname" "$TEST_BIN_ROOT/pwsh"
  hash -r

  run bash "$ORCHESTRATOR_REPO/cancel.sh" --json

  [ "$status" -eq 1 ]
  [ "$(jq -r '.ok' <<< "$output")" = "false" ]
  [ "$(jq -r '.status' <<< "$output")" = "failed" ]
  [ "$(jq -r '.failed_count' <<< "$output")" = "1" ]
  [ "$(jq -r '.items[0].action' <<< "$output")" = "stop_failed" ]
}

@test "cancel clears stale command locks" {
  write_command_lock_for_pid 999999

  run bash "$ORCHESTRATOR_REPO/cancel.sh" --json

  [ "$status" -eq 0 ]
  [ "$(jq -r '.stale_count' <<< "$output")" = "1" ]
  [ ! -d "$ORCHESTRATOR_ROOT/runtime/command-lock" ]
}

@test "dispatcher routes cancel" {
  run bash "$ORCHESTRATOR_REPO/g8ldfish.sh" cancel --json

  [ "$status" -eq 0 ]
  [ "$(jq -r '.ok' <<< "$output")" = "true" ]
}
