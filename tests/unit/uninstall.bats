#!/usr/bin/env bats

setup() {
  export ORCHESTRATOR_REPO="${ORCHESTRATOR_REPO:-$(cd "$BATS_TEST_DIRNAME/../.." && pwd -P)}"
  source "$ORCHESTRATOR_REPO/tests/helpers/setup.bash"
  setup_temp_test_root
  clear_uninstall_confirmation_response
  export TEST_HOME="$TEST_ROOT/home"
  mkdir -p "$TEST_HOME/.goldfish" "$TEST_HOME/.local/bin"
  printf 'installed\n' > "$TEST_HOME/.goldfish/sentinel.txt"
  printf 'wrapper\n' > "$TEST_HOME/.local/bin/goldfish"
  printf 'wrapper\n' > "$TEST_HOME/.local/bin/goldfish.cmd"
  printf 'wrapper\n' > "$TEST_HOME/.local/bin/gf"
  printf 'wrapper\n' > "$TEST_HOME/.local/bin/gf.cmd"
}

teardown() {
  clear_uninstall_confirmation_response
  teardown_temp_test_root
}

@test "uninstall has no command-local help" {
  run env HOME="$TEST_HOME" bash "$ORCHESTRATOR_REPO/uninstall.sh" --help
  [ "$status" -eq 0 ]
  [[ "$output" != *"goldfish uninstall [install-path]"* ]]
  [[ ! -e "$TEST_HOME/.local/bin/goldfish" ]]
  [[ ! -e "$TEST_HOME/.local/bin/goldfish.cmd" ]]
  [[ ! -e "$TEST_HOME/.local/bin/gf" ]]
  [[ ! -e "$TEST_HOME/.local/bin/gf.cmd" ]]
  [[ -d "$TEST_HOME/.goldfish" ]]
}

@test "uninstall removes launchers and keeps install directory without confirmation" {
  run env HOME="$TEST_HOME" bash "$ORCHESTRATOR_REPO/uninstall.sh"
  [ "$status" -eq 0 ]
  [[ "$output" == *"[REMOVED]  $TEST_HOME/.local/bin/goldfish"* ]]
  [[ "$output" == *"[REMOVED]  $TEST_HOME/.local/bin/goldfish.cmd"* ]]
  [[ "$output" == *"[REMOVED]  $TEST_HOME/.local/bin/gf"* ]]
  [[ "$output" == *"[REMOVED]  $TEST_HOME/.local/bin/gf.cmd"* ]]
  [[ "$output" == *"[KEPT]     $TEST_HOME/.goldfish"* ]]
  [[ ! -e "$TEST_HOME/.local/bin/goldfish" ]]
  [[ ! -e "$TEST_HOME/.local/bin/goldfish.cmd" ]]
  [[ ! -e "$TEST_HOME/.local/bin/gf" ]]
  [[ ! -e "$TEST_HOME/.local/bin/gf.cmd" ]]
  [[ -d "$TEST_HOME/.goldfish" ]]
}

@test "uninstall keeps install directory on a negative confirmation response" {
  set_uninstall_confirmation_response "n"

  run env HOME="$TEST_HOME" GOLDFISH_UNINSTALL_CONFIRM_RESPONSE="$GOLDFISH_UNINSTALL_CONFIRM_RESPONSE" bash "$ORCHESTRATOR_REPO/uninstall.sh"
  [ "$status" -eq 0 ]
  [[ "$output" == *"[KEPT]     $TEST_HOME/.goldfish"* ]]
  [[ -d "$TEST_HOME/.goldfish" ]]
}

@test "uninstall removes the home install directory on a positive confirmation response" {
  local keep_dir="$TEST_ROOT/keep-me"
  mkdir -p "$keep_dir"
  printf 'keep\n' > "$keep_dir/sentinel.txt"
  set_uninstall_confirmation_response "yes"

  run env HOME="$TEST_HOME" GOLDFISH_UNINSTALL_CONFIRM_RESPONSE="$GOLDFISH_UNINSTALL_CONFIRM_RESPONSE" bash "$ORCHESTRATOR_REPO/uninstall.sh"
  [ "$status" -eq 0 ]
  [[ ! -d "$TEST_HOME/.goldfish" ]]
  [[ -d "$keep_dir" ]]
}
