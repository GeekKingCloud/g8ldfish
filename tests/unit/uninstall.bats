#!/usr/bin/env bats

setup() {
  export ORCHESTRATOR_REPO="${ORCHESTRATOR_REPO:-$(cd "$BATS_TEST_DIRNAME/../.." && pwd -P)}"
  source "$ORCHESTRATOR_REPO/tests/helpers/setup.bash"
  setup_temp_test_root
  clear_uninstall_confirmation_response
  export TEST_HOME="$TEST_ROOT/home"
  mkdir -p "$TEST_HOME/g8ldfish" "$TEST_HOME/.local/bin"
  printf 'installed\n' > "$TEST_HOME/g8ldfish/sentinel.txt"
  printf 'wrapper\n' > "$TEST_HOME/.local/bin/g8ldfish"
  printf 'wrapper\n' > "$TEST_HOME/.local/bin/g8ldfish.cmd"
  printf 'wrapper\n' > "$TEST_HOME/.local/bin/goldfish"
  printf 'wrapper\n' > "$TEST_HOME/.local/bin/goldfish.cmd"
  printf 'wrapper\n' > "$TEST_HOME/.local/bin/gf"
  printf 'wrapper\n' > "$TEST_HOME/.local/bin/gf.cmd"
  printf 'wrapper\n' > "$TEST_HOME/.local/bin/g8"
  printf 'wrapper\n' > "$TEST_HOME/.local/bin/g8.cmd"
}

teardown() {
  clear_uninstall_confirmation_response
  teardown_temp_test_root
}

@test "uninstall --help prints usage without removing launchers" {
  run env HOME="$TEST_HOME" bash "$ORCHESTRATOR_REPO/uninstall.sh" --help
  [ "$status" -eq 0 ]
  [[ "$output" == *"Usage:"* ]]
  [[ "$output" == *"g8ldfish uninstall"* ]]
  [[ "$output" == *"Aliases: flush, purge"* ]]
  [[ -e "$TEST_HOME/.local/bin/g8ldfish" ]]
  [[ -e "$TEST_HOME/.local/bin/g8ldfish.cmd" ]]
  [[ -e "$TEST_HOME/.local/bin/goldfish" ]]
  [[ -e "$TEST_HOME/.local/bin/goldfish.cmd" ]]
  [[ -e "$TEST_HOME/.local/bin/gf" ]]
  [[ -e "$TEST_HOME/.local/bin/gf.cmd" ]]
  [[ -e "$TEST_HOME/.local/bin/g8" ]]
  [[ -e "$TEST_HOME/.local/bin/g8.cmd" ]]
  [[ -d "$TEST_HOME/g8ldfish" ]]
}

@test "uninstall removes launchers and keeps install directory without confirmation" {
  run env HOME="$TEST_HOME" bash "$ORCHESTRATOR_REPO/uninstall.sh"
  [ "$status" -eq 0 ]
  [[ "$output" == *"[REMOVED]  $TEST_HOME/.local/bin/g8ldfish"* ]]
  [[ "$output" == *"[REMOVED]  $TEST_HOME/.local/bin/g8ldfish.cmd"* ]]
  [[ "$output" == *"[REMOVED]  $TEST_HOME/.local/bin/goldfish"* ]]
  [[ "$output" == *"[REMOVED]  $TEST_HOME/.local/bin/goldfish.cmd"* ]]
  [[ "$output" == *"[REMOVED]  $TEST_HOME/.local/bin/gf"* ]]
  [[ "$output" == *"[REMOVED]  $TEST_HOME/.local/bin/gf.cmd"* ]]
  [[ "$output" == *"[REMOVED]  $TEST_HOME/.local/bin/g8"* ]]
  [[ "$output" == *"[REMOVED]  $TEST_HOME/.local/bin/g8.cmd"* ]]
  [[ "$output" == *"[KEPT]     $TEST_HOME/g8ldfish"* ]]
  [[ ! -e "$TEST_HOME/.local/bin/g8ldfish" ]]
  [[ ! -e "$TEST_HOME/.local/bin/g8ldfish.cmd" ]]
  [[ ! -e "$TEST_HOME/.local/bin/goldfish" ]]
  [[ ! -e "$TEST_HOME/.local/bin/goldfish.cmd" ]]
  [[ ! -e "$TEST_HOME/.local/bin/gf" ]]
  [[ ! -e "$TEST_HOME/.local/bin/gf.cmd" ]]
  [[ ! -e "$TEST_HOME/.local/bin/g8" ]]
  [[ ! -e "$TEST_HOME/.local/bin/g8.cmd" ]]
  [[ -d "$TEST_HOME/g8ldfish" ]]
}

@test "uninstall unknown option strips terminal controls from human error" {
  run env HOME="$TEST_HOME" bash "$ORCHESTRATOR_REPO/uninstall.sh" $'--bad\e]52;c;SGVsbG8=\aopt'
  [ "$status" -ne 0 ]
  [[ "$output" == *"--badopt"* ]]
  [[ "$output" != *$'\e'* ]]
  [[ "$output" != *$'\a'* ]]
  [[ -e "$TEST_HOME/.local/bin/g8ldfish" ]]
}

@test "uninstall keeps install directory on a negative confirmation response" {
  set_uninstall_confirmation_response "n"

  run env HOME="$TEST_HOME" G8LDFISH_UNINSTALL_CONFIRM_RESPONSE="$G8LDFISH_UNINSTALL_CONFIRM_RESPONSE" bash "$ORCHESTRATOR_REPO/uninstall.sh"
  [ "$status" -eq 0 ]
  [[ "$output" == *"[KEPT]     $TEST_HOME/g8ldfish"* ]]
  [[ -d "$TEST_HOME/g8ldfish" ]]
}

@test "uninstall removes the home install directory on a positive confirmation response" {
  local keep_dir="$TEST_ROOT/keep-me"
  mkdir -p "$keep_dir"
  printf 'keep\n' > "$keep_dir/sentinel.txt"
  set_uninstall_confirmation_response "yes"

  run env HOME="$TEST_HOME" G8LDFISH_UNINSTALL_CONFIRM_RESPONSE="$G8LDFISH_UNINSTALL_CONFIRM_RESPONSE" bash "$ORCHESTRATOR_REPO/uninstall.sh"
  [ "$status" -eq 0 ]
  [[ ! -d "$TEST_HOME/g8ldfish" ]]
  [[ -d "$keep_dir" ]]
}
