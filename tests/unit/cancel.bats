#!/usr/bin/env bats

setup() {
  export ORCHESTRATOR_REPO="${ORCHESTRATOR_REPO:-$(cd "$BATS_TEST_DIRNAME/../.." && pwd -P)}"
  source "$ORCHESTRATOR_REPO/tests/helpers/setup.bash"
  setup_test_repo
  setup_mock_command_path
  cat > "$TEST_BIN_ROOT/pwsh" <<'SCRIPT'
#!/usr/bin/env bash
printf '[]\n'
SCRIPT
  chmod +x "$TEST_BIN_ROOT/pwsh"
  hash -r
}

teardown() {
  if [[ -n "${CANCEL_TEST_PID:-}" ]]; then
    kill "$CANCEL_TEST_PID" >/dev/null 2>&1 || true
  fi
  teardown_test_repo
}

write_registry_record() {
  local pid="$1" process_identity=""
  source "$ORCHESTRATOR_REPO/funcs/agent/launchers.sh"
  process_identity="$(_process_identity_token "$pid" 2>/dev/null || true)"
  mkdir -p "$ORCHESTRATOR_ROOT/runtime/processes"
  jq -n \
    --arg pid "$pid" \
    --arg project_root "$PROJECT_ROOT" \
    --arg config_root "$CONFIG_ROOT" \
    --arg process_identity "$process_identity" \
    '{
      pid: ($pid | tonumber),
      owner_pid: ($pid | tonumber),
      mode: "single",
      project_root: $project_root,
      config_root: $config_root,
      process_identity: (if $process_identity == "" then null else $process_identity end),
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
case "$*" in
  *lstart*)
    printf 'Fri Jul 11 08:42:15 2026\n'
    ;;
  *args=*|*command=*)
    printf '%s %s/runs/001/tmp/node-server.sh\n' "$CANCEL_TEST_PID" "$ORCHESTRATOR_ROOT"
    ;;
  *)
    printf '%s %s\n' "$CANCEL_TEST_PID" "$ORCHESTRATOR_ROOT/runs/001/tmp/node-server.sh"
    ;;
esac
SCRIPT
  chmod +x "$TEST_BIN_ROOT/uname" "$TEST_BIN_ROOT/ps"
  hash -r

  mkdir -p "$ORCHESTRATOR_ROOT/runs/001/tmp"
  cat > "$ORCHESTRATOR_ROOT/runs/001/tmp/node-server.sh" <<'SCRIPT'
#!/usr/bin/env bash
sleep 30
SCRIPT
  chmod +x "$ORCHESTRATOR_ROOT/runs/001/tmp/node-server.sh"
  "$ORCHESTRATOR_ROOT/runs/001/tmp/node-server.sh" &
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

@test "cancel removes a reused registered pid record without signalling the process" {
  sleep 300 &
  CANCEL_TEST_PID="$!"
  write_registry_record "$CANCEL_TEST_PID"
  jq '.process_identity = "proc:reused"' "$ORCHESTRATOR_ROOT/runtime/processes/$CANCEL_TEST_PID.json" > "$TEST_ROOT/record.json"
  mv "$TEST_ROOT/record.json" "$ORCHESTRATOR_ROOT/runtime/processes/$CANCEL_TEST_PID.json"

  run bash "$ORCHESTRATOR_REPO/cancel.sh" --json

  [ "$status" -eq 0 ]
  [ "$(jq -r '.items[0].action' <<< "$output")" = "stale_pid_reuse" ]
  kill -0 "$CANCEL_TEST_PID"
  [ ! -f "$ORCHESTRATOR_ROOT/runtime/processes/$CANCEL_TEST_PID.json" ]
}

@test "cancel fails closed and preserves a live registry record with missing identity" {
  sleep 300 &
  CANCEL_TEST_PID="$!"
  write_registry_record "$CANCEL_TEST_PID"
  jq 'del(.process_identity)' "$ORCHESTRATOR_ROOT/runtime/processes/$CANCEL_TEST_PID.json" > "$TEST_ROOT/record.json"
  mv "$TEST_ROOT/record.json" "$ORCHESTRATOR_ROOT/runtime/processes/$CANCEL_TEST_PID.json"

  run bash "$ORCHESTRATOR_REPO/cancel.sh" --json

  [ "$status" -eq 1 ]
  [ "$(jq -r '.items[0].action' <<< "$output")" = "stop_failed" ]
  kill -0 "$CANCEL_TEST_PID"
  [ -f "$ORCHESTRATOR_ROOT/runtime/processes/$CANCEL_TEST_PID.json" ]
}

@test "cancel clears a reused command-lock pid without signalling the process" {
  sleep 300 &
  CANCEL_TEST_PID="$!"
  write_command_lock_for_pid "$CANCEL_TEST_PID"
  jq '.process_identity = "proc:reused"' "$ORCHESTRATOR_ROOT/runtime/command-lock/info.json" > "$TEST_ROOT/lock.json"
  mv "$TEST_ROOT/lock.json" "$ORCHESTRATOR_ROOT/runtime/command-lock/info.json"

  run bash "$ORCHESTRATOR_REPO/cancel.sh" --json

  [ "$status" -eq 0 ]
  [ "$(jq -r '.items[0].action' <<< "$output")" = "stale_pid_reuse" ]
  kill -0 "$CANCEL_TEST_PID"
  [ ! -d "$ORCHESTRATOR_ROOT/runtime/command-lock" ]
}

@test "dispatcher routes cancel" {
  run bash "$ORCHESTRATOR_REPO/g8ldfish.sh" cancel --json

  [ "$status" -eq 0 ]
  [ "$(jq -r '.ok' <<< "$output")" = "true" ]
}
