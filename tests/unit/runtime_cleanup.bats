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
