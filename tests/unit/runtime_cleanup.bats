#!/usr/bin/env bats

setup() {
  export ORCHESTRATOR_REPO="${ORCHESTRATOR_REPO:-$(cd "$BATS_TEST_DIRNAME/../.." && pwd -P)}"
  source "$ORCHESTRATOR_REPO/tests/helpers/setup.bash"
  setup_test_repo
}

teardown() {
  teardown_test_repo
}

run_runtime_cleanup_helper() {
  local command="$1"
  run env \
    ORCHESTRATOR_REPO="$ORCHESTRATOR_REPO" \
    PROJECT_ROOT="$PROJECT_ROOT" \
    COMMAND="$command" \
    "$(test_bash)" -c '
      set -euo pipefail
      source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
      _setup "$PROJECT_ROOT"
      _ensure_config
      _load_config
      eval "$COMMAND"
    '
}

@test "runtime cleanup matches only project-scoped node runtime processes" {
  run_runtime_cleanup_helper '
    _runtime_cleanup_process_line_match_json "111 $ORCHESTRATOR_ROOT/worktrees/002/8-ticket/node_modules/.bin/react-native start --port 8081"
  '

  [ "$status" -eq 0 ]
  [ "$(printf "%s\n" "$output" | jq -r '.kind')" = "unregistered_runtime" ]
  [ "$(printf "%s\n" "$output" | jq -r '.pid')" = "111" ]
  [ "$(printf "%s\n" "$output" | jq -r '.run_id')" = "002" ]
  [ "$(printf "%s\n" "$output" | jq -r '.match_reason')" = "worktrees_path:node_runtime" ]
}

@test "runtime cleanup matches project-scoped jvm and shell runtime processes" {
  run_runtime_cleanup_helper '
    _runtime_cleanup_process_line_match_json "222 $ORCHESTRATOR_ROOT/runs/003/tmp/gradle/java -jar worker.jar"
    _runtime_cleanup_process_line_match_json "333 $ORCHESTRATOR_ROOT/runtime/locks/proof/bash worker.sh"
  '

  [ "$status" -eq 0 ]
  [ "$(printf "%s\n" "$output" | jq -s -r '.[0].match_reason')" = "runs_path:jvm_runtime" ]
  [ "$(printf "%s\n" "$output" | jq -s -r '.[0].run_id')" = "003" ]
  [ "$(printf "%s\n" "$output" | jq -s -r '.[1].match_reason')" = "runtime_path:shell_runtime" ]
  [ "$(printf "%s\n" "$output" | jq -s -r '.[1].run_id')" = "null" ]
}

@test "runtime cleanup ignores global process names without g8ldfish runtime paths" {
  run_runtime_cleanup_helper '
    _runtime_cleanup_process_line_match_json "444 /usr/bin/node unrelated.js"
  '

  [ "$status" -ne 0 ]
  [ "$output" = "" ]
}

@test "runtime cleanup ignores g8ldfish paths without known runtime process families" {
  run_runtime_cleanup_helper '
    _runtime_cleanup_process_line_match_json "555 $ORCHESTRATOR_ROOT/runs/004/summary.json"
  '

  [ "$status" -ne 0 ]
  [ "$output" = "" ]
}

@test "runtime cleanup ignores sibling paths that only share a runtime prefix" {
  run_runtime_cleanup_helper '
    if _runtime_cleanup_process_line_match_json "556 $ORCHESTRATOR_ROOT/runs-old/004/tmp/node server.js"; then exit 1; fi
    if _runtime_cleanup_process_line_match_json "557 $ORCHESTRATOR_ROOT/worktrees-old/004/app/node server.js"; then exit 1; fi
    if _runtime_cleanup_process_line_match_json "558 $ORCHESTRATOR_ROOT/runtime-old/locks/bash worker.sh"; then exit 1; fi
  '

  [ "$status" -eq 0 ]
  [ "$output" = "" ]
}

@test "runtime cleanup matches Windows-style project runtime command lines" {
  run_runtime_cleanup_helper '
    worktree_path="$(_path_for_windows_process_match "$ORCHESTRATOR_ROOT/worktrees/005/9-ticket")"
    run_path="$(_path_for_windows_process_match "$ORCHESTRATOR_ROOT/runs/006/tmp/gradle")"
    runtime_path="$(_path_for_windows_process_match "$ORCHESTRATOR_ROOT/runtime/locks/proof")"
    _runtime_cleanup_process_match_json 601 "" "$worktree_path\\node.exe node_modules\\react-native\\cli.js start"
    _runtime_cleanup_process_match_json 602 "" "$run_path\\java.exe -jar worker.jar"
    _runtime_cleanup_process_match_json 603 "" "pwsh.exe -File $runtime_path\\cleanup.ps1"
  '

  [ "$status" -eq 0 ]
  [ "$(printf "%s\n" "$output" | jq -s -r '.[0].match_reason')" = "worktrees_path:node_runtime" ]
  [ "$(printf "%s\n" "$output" | jq -s -r '.[0].run_id')" = "005" ]
  [ "$(printf "%s\n" "$output" | jq -s -r '.[1].match_reason')" = "runs_path:jvm_runtime" ]
  [ "$(printf "%s\n" "$output" | jq -s -r '.[1].run_id')" = "006" ]
  [ "$(printf "%s\n" "$output" | jq -s -r '.[2].match_reason')" = "runtime_path:shell_runtime" ]
}

@test "runtime cleanup ignores global Windows-style node and java command lines" {
  run_runtime_cleanup_helper '
    _runtime_cleanup_process_match_json 701 "" "C:\\Program Files\\nodejs\\node.exe C:\\tmp\\server.js"
    _runtime_cleanup_process_match_json 702 "" "C:\\Program Files\\Java\\bin\\java.exe -jar C:\\tmp\\worker.jar"
  '

  [ "$status" -ne 0 ]
  [ "$output" = "" ]
}

@test "selected-run cleanup skips runtime-root matches with no run id" {
  run_runtime_cleanup_helper '
    _runtime_cleanup_run_filter_allows "" "[\"001\"]"
  '

  [ "$status" -ne 0 ]
}

@test "all-project cleanup allows runtime-root matches with no run id" {
  run_runtime_cleanup_helper '
    _runtime_cleanup_run_filter_allows "" "[]"
  '

  [ "$status" -eq 0 ]
}

@test "process registry captures and verifies a stable launched-process identity" {
  run_runtime_cleanup_helper '
    sleep 30 &
    launched_pid="$!"
    trap '\''kill "$launched_pid" 2>/dev/null || true; wait "$launched_pid" 2>/dev/null || true'\'' EXIT
    _register_launched_process "$launched_pid" direct "$TEST_ROOT/agent.log" "sleep 30"
    record_file="$ORCHESTRATOR_ROOT/runtime/processes/$launched_pid.json"
    identity="$(jq -r '\''.process_identity // empty'\'' "$record_file")"
    [[ -n "$identity" ]]
    _process_identity_matches "$launched_pid" "$identity"
    if _process_identity_matches "$launched_pid" "${identity}-reused"; then exit 1; fi
    jq -n --arg identity "$identity" '\''{identity:$identity,matched:true}'\''
  '

  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | jq -r '.matched')" = "true" ]
  [[ "$(printf '%s\n' "$output" | jq -r '.identity')" == proc:* || "$(printf '%s\n' "$output" | jq -r '.identity')" == ps:* ]]
}

@test "process identity rejects coarse minute-only ps output" {
  setup_mock_command_path
write_mock_command ps <<'SCRIPT'
#!/usr/bin/env bash
printf 'Fri Jul 11 08:42 2026\n'
SCRIPT

  run_runtime_cleanup_helper '
    if _process_identity_token 987654; then exit 1; fi
  '

  [ "$status" -eq 0 ]
  [ "$output" = "" ]
}

@test "unregistered POSIX cleanup reports stop_failed when PID survives KILL" {
  run_runtime_cleanup_helper '
    _pid_is_live() { return 0; }
    _signal_pid_tree() { return 0; }
    _wait_for_background_command() { return 1; }
    _runtime_cleanup_posix_identity_and_scope_match() { return 0; }
    _runtime_cleanup_stop_pid_action 424242 "proc:100" "[]"
  '

  [ "$status" -eq 0 ]
  [ "$output" = "stop_failed" ]
}

@test "unregistered POSIX cleanup never signals when process identity changes before stop" {
  run_runtime_cleanup_helper '
    counter_file="$TEST_ROOT/identity-reads"
    printf "0\n" > "$counter_file"
    _process_identity_token() {
      identity_reads="$(cat "$counter_file")"
      identity_reads=$((identity_reads + 1))
      printf "%s\n" "$identity_reads" > "$counter_file"
      if [[ "$identity_reads" -eq 1 ]]; then printf "proc:100\n"; else printf "proc:200\n"; fi
    }
    _pid_is_live() { return 0; }
    _runtime_cleanup_current_posix_command_line() { printf "%s/runs/001/tmp/node server.js\n" "$ORCHESTRATOR_ROOT"; }
    _signal_pid_tree() { printf "signalled\n" > "$TEST_ROOT/unexpected-signal"; }
    result="$(_runtime_cleanup_unregistered_processes_from_process_list_json "[]" <<EOF
424242 $ORCHESTRATOR_ROOT/runs/001/tmp/node server.js
EOF
)"
    printf "%s\n" "$result"
    test ! -f "$TEST_ROOT/unexpected-signal"
  '

  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | jq -r '.[0].action')" = "stop_failed" ]
}

@test "unregistered runtime dry run reports matches without signaling" {
  run_runtime_cleanup_helper '
    _runtime_cleanup_posix_protected_pids_json() { printf "[]\n"; }
    _process_identity_token() { printf "proc:100\n"; }
    _signal_pid_tree() { printf "signalled\n" > "$TEST_ROOT/unexpected-signal"; }
    result="$(_runtime_cleanup_unregistered_processes_from_process_list_json "[]" true <<EOF
424242 $ORCHESTRATOR_ROOT/runs/001/tmp/node server.js
EOF
)"
    printf "%s\n" "$result"
    test ! -f "$TEST_ROOT/unexpected-signal"
  '

  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | jq -r '.[0].action')" = "matched" ]
  [ "$(printf '%s\n' "$output" | jq -r '.[0].run_id')" = "001" ]
}

@test "unregistered POSIX cleanup revalidates command scope before signal" {
  run_runtime_cleanup_helper '
    _process_identity_token() { printf "proc:100\n"; }
    _pid_is_live() { return 0; }
    _runtime_cleanup_current_posix_command_line() { printf "/usr/bin/node unrelated.js\n"; }
    _signal_pid_tree() { printf "signalled\n" > "$TEST_ROOT/unexpected-signal"; }
    result="$(_runtime_cleanup_unregistered_processes_from_process_list_json "[]" <<EOF
424242 $ORCHESTRATOR_ROOT/runs/001/tmp/node server.js
EOF
)"
    printf "%s\n" "$result"
    test ! -f "$TEST_ROOT/unexpected-signal"
  '

  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | jq -r '.[0].action')" = "stop_failed" ]
}

@test "POSIX cleanup reports canonical stop failure when process enumeration fails" {
  setup_mock_command_path
  write_mock_command ps <<'SCRIPT'
#!/usr/bin/env bash
exit 9
SCRIPT

  run_runtime_cleanup_helper '
    _runtime_cleanup_unregistered_processes_posix_json "[]"
  '

  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | jq -r '.[0].action')" = "stop_failed" ]
  [ "$(printf '%s\n' "$output" | jq -r '.[0].match_reason')" = "posix_process_enumeration" ]
}

@test "POSIX cleanup fails closed when its protected ancestor chain cannot be resolved" {
  run_runtime_cleanup_helper '
    _runtime_cleanup_posix_protected_pids_json() { return 1; }
    _signal_pid_tree() { printf "signalled\n" > "$TEST_ROOT/unexpected-signal"; }
    printf "424242 node %s/runs/001/tmp/server.js\n" "$ORCHESTRATOR_ROOT" \
      | _runtime_cleanup_unregistered_processes_from_process_list_json "[\"001\"]"
  '

  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | jq -r '.[0].action')" = "stop_failed" ]
  [ "$(printf '%s\n' "$output" | jq -r '.[0].match_reason')" = "posix_ancestor_enumeration" ]
  [ ! -f "$TEST_ROOT/unexpected-signal" ]
}

@test "non-Windows cleanup uses POSIX enumeration even when pwsh is installed" {
  setup_mock_command_path
  write_mock_command pwsh <<'SCRIPT'
#!/usr/bin/env bash
printf 'pwsh-called\n' > "$TEST_ROOT/unexpected-pwsh"
printf '[]\n'
SCRIPT
  write_mock_command ps <<'SCRIPT'
#!/usr/bin/env bash
exit 9
SCRIPT

  run_runtime_cleanup_helper '
    _orchestration_host_os_family() { printf "linux\n"; }
    _runtime_cleanup_unregistered_processes_json "[]"
  '

  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | jq -r '.[0].match_reason')" = "posix_process_enumeration" ]
  [ ! -f "$TEST_ROOT/unexpected-pwsh" ]
}

@test "Windows cleanup accepts an empty CIM result without POSIX fallback" {
  setup_mock_command_path
  write_mock_command pwsh <<'SCRIPT'
#!/usr/bin/env bash
printf '[]\n'
SCRIPT
  write_mock_command ps <<'SCRIPT'
#!/usr/bin/env bash
printf 'ps-called\n' > "$TEST_ROOT/unexpected-ps"
exit 9
SCRIPT

  run_runtime_cleanup_helper '
    _orchestration_host_os_family() { printf "windows\n"; }
    _runtime_cleanup_unregistered_processes_json "[]"
  '

  [ "$status" -eq 0 ]
  [ "$output" = "[]" ]
  [ ! -f "$TEST_ROOT/unexpected-ps" ]
}

@test "Windows cleanup script revalidates CIM creation date and command before stop" {
  setup_mock_command_path
  write_mock_command pwsh <<'SCRIPT'
#!/usr/bin/env bash
command_text="$*"
[[ "$command_text" == *'CreationDate'* ]]
[[ "$command_text" == *'Get-CimInstance Win32_Process -Filter'* ]]
[[ "$command_text" == *'CommandLine -ne $cmd'* ]]
printf '[]\n'
SCRIPT

  run_runtime_cleanup_helper '
    _runtime_cleanup_unregistered_processes_windows_json "[]"
  '

  [ "$status" -eq 0 ]
  [ "$output" = "[]" ]
}

@test "Windows cleanup fails closed when PowerShell returns malformed output" {
  setup_mock_command_path
  write_mock_command pwsh <<'SCRIPT'
#!/usr/bin/env bash
printf 'not-json\n'
SCRIPT

  run_runtime_cleanup_helper '
    _orchestration_host_os_family() { printf "windows\n"; }
    _runtime_cleanup_unregistered_processes_windows_json "[]"
  '

  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | jq -r '.[0].action')" = "stop_failed" ]
  [ "$(printf '%s\n' "$output" | jq -r '.[0].match_reason')" = "windows_runtime_cleanup" ]
}

@test "Windows cleanup fails closed when PowerShell exits nonzero" {
  setup_mock_command_path
  write_mock_command pwsh <<'SCRIPT'
#!/usr/bin/env bash
exit 23
SCRIPT

  run_runtime_cleanup_helper '
    _orchestration_host_os_family() { printf "windows\n"; }
    _runtime_cleanup_unregistered_processes_windows_json "[]"
  '

  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | jq -r '.[0].action')" = "stop_failed" ]
}

@test "Windows cleanup rejects non-canonical JSON instead of inventing terminated processes" {
  setup_mock_command_path
  write_mock_command pwsh <<'SCRIPT'
#!/usr/bin/env bash
printf '2\n'
SCRIPT

  run_runtime_cleanup_helper '
    _orchestration_host_os_family() { printf "windows\n"; }
    _runtime_cleanup_unregistered_processes_windows_json "[]"
  '

  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | jq -r 'length')" -eq 1 ]
  [ "$(printf '%s\n' "$output" | jq -r '.[0].action')" = "stop_failed" ]
}
