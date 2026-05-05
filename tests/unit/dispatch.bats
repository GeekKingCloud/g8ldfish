#!/usr/bin/env bats

setup() {
  export ORCHESTRATOR_REPO="${ORCHESTRATOR_REPO:-$(cd "$BATS_TEST_DIRNAME/../.." && pwd -P)}"
  source "$ORCHESTRATOR_REPO/tests/helpers/setup.bash"
  setup_test_repo
}

teardown() {
  teardown_test_repo
}

@test "goldfish.sh help command advertises the public commands" {
  run bash "$ORCHESTRATOR_REPO/goldfish.sh" help
  [ "$status" -eq 0 ]
  [[ "$output" == *"Usage"* ]]
  [[ "$output" == *"init"* ]]
  [[ "$output" == *"scan"* ]]
  [[ "$output" == *"spec"* ]]
  [[ "$output" != *"  context"* ]]
  [[ "$output" == *"run"* ]]
  [[ "$output" == *"retry"* ]]
  [[ "$output" == *"clean"* ]]
  [[ "$output" == *"check"* ]]
  [[ "$output" == *"cancel"* ]]
  [[ "$output" == *"install"* ]]
  [[ "$output" == *"update"* ]]
  [[ "$output" == *"uninstall"* ]]
  [[ "$output" == *"Run without arguments for an interactive menu."* ]]
}

@test "goldfish.sh does not expose removed context command" {
  run bash "$ORCHESTRATOR_REPO/goldfish.sh" context
  [ "$status" -eq 1 ]
  [[ "$output" == *"unknown command: context"* ]]
}

@test "goldfish.sh does not expose unfinished review command" {
  run bash "$ORCHESTRATOR_REPO/goldfish.sh" help
  [ "$status" -eq 0 ]
  [[ "$output" != *"review"* ]]

  run bash "$ORCHESTRATOR_REPO/goldfish.sh" review --pr 12 "$PROJECT_ROOT"
  [ "$status" -eq 1 ]
  [[ "$output" == *"unknown command: review"* ]]
}

@test "goldfish.sh accepts --help and -h" {
  run bash "$ORCHESTRATOR_REPO/goldfish.sh" --help
  [ "$status" -eq 0 ]
  [[ "$output" == *"Usage"* ]]

  run bash "$ORCHESTRATOR_REPO/goldfish.sh" -h
  [ "$status" -eq 0 ]
  [[ "$output" == *"Usage"* ]]
}

@test "repo bin/goldfish wrapper routes to goldfish.sh" {
  local direct_help

  run bash "$ORCHESTRATOR_REPO/goldfish.sh" help
  [ "$status" -eq 0 ]
  direct_help="$output"

  run bash "$ORCHESTRATOR_REPO/bin/goldfish" help
  [ "$status" -eq 0 ]
  [ "$output" = "$direct_help" ]
}

@test "repo bin/goldfish wrapper preserves the current Bash" {
  local real_bash
  real_bash="$(command -v bash)"
  setup_mock_command_path
  write_mock_command bash <<'SCRIPT'
#!/usr/bin/env bash
printf 'wrong bash selected\n' >&2
exit 97
SCRIPT

  run env PATH="$TEST_BIN_ROOT:$TEST_ORIGINAL_PATH" "$real_bash" "$ORCHESTRATOR_REPO/bin/goldfish" --quiet init
  [ "$status" -eq 0 ]
  [[ "$output" != *"wrong bash selected"* ]]
}

@test "repo bin/gf wrapper routes to goldfish.sh" {
  local direct_help

  run bash "$ORCHESTRATOR_REPO/goldfish.sh" help
  [ "$status" -eq 0 ]
  direct_help="$output"

  run bash "$ORCHESTRATOR_REPO/bin/gf" help
  [ "$status" -eq 0 ]
  [ "$output" = "$direct_help" ]
}

@test "repo bin/gf wrapper preserves the current Bash" {
  local real_bash
  real_bash="$(command -v bash)"
  setup_mock_command_path
  write_mock_command bash <<'SCRIPT'
#!/usr/bin/env bash
printf 'wrong bash selected\n' >&2
exit 97
SCRIPT

  run env PATH="$TEST_BIN_ROOT:$TEST_ORIGINAL_PATH" "$real_bash" "$ORCHESTRATOR_REPO/bin/gf" --quiet init
  [ "$status" -eq 0 ]
  [[ "$output" != *"wrong bash selected"* ]]
}

@test "dispatcher prints the Goldfish version" {
  run bash "$ORCHESTRATOR_REPO/goldfish.sh" version
  [ "$status" -eq 0 ]
  [ "$output" = "goldfish 1.0.0" ]
}

@test "dispatcher accepts --version and -v" {
  run bash "$ORCHESTRATOR_REPO/goldfish.sh" --version
  [ "$status" -eq 0 ]
  [ "$output" = "goldfish 1.0.0" ]

  run bash "$ORCHESTRATOR_REPO/goldfish.sh" -v
  [ "$status" -eq 0 ]
  [ "$output" = "goldfish 1.0.0" ]
}

@test "dispatcher rejects unknown commands with a stable error" {
  run bash "$ORCHESTRATOR_REPO/goldfish.sh" not-a-command
  [ "$status" -eq 1 ]
  [[ "$output" == *"Error: unknown command: not-a-command"* ]]
  [[ "$output" == *"Run \"goldfish help\" for available commands."* ]]
}

@test "dispatcher rejects leading json as an unknown command" {
  run bash "$ORCHESTRATOR_REPO/goldfish.sh" --json init
  [ "$status" -eq 1 ]
  [[ "$output" == *"Error: unknown command: --json"* ]]
  [[ "$output" == *"Run \"goldfish help\" for available commands."* ]]
}

@test "dispatcher rejects leading -j as an unknown command" {
  run bash "$ORCHESTRATOR_REPO/goldfish.sh" -j init
  [ "$status" -eq 1 ]
  [[ "$output" == *"Error: unknown command: -j"* ]]
  [[ "$output" == *"Run \"goldfish help\" for available commands."* ]]
}

@test "dispatcher supports leading quiet mode before the command" {
  run bash "$ORCHESTRATOR_REPO/goldfish.sh" --quiet init
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "dispatcher executes commands with the current Bash instead of PATH bash" {
  local real_bash
  real_bash="$(command -v bash)"
  setup_mock_command_path
  write_mock_command bash <<'SCRIPT'
#!/usr/bin/env bash
printf 'wrong bash selected\n' >&2
exit 97
SCRIPT

  run env PATH="$TEST_BIN_ROOT:$TEST_ORIGINAL_PATH" "$real_bash" "$ORCHESTRATOR_REPO/goldfish.sh" --quiet init
  [ "$status" -eq 0 ]
  [[ "$output" != *"wrong bash selected"* ]]
}

@test "dispatcher supports -q quiet alias before the command" {
  run bash "$ORCHESTRATOR_REPO/goldfish.sh" -q init
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "empty non-interactive invocation fails safely" {
  run bash "$ORCHESTRATOR_REPO/goldfish.sh"
  [ "$status" -eq 1 ]
  [[ "$output" == *"Error: a command is required in non-interactive mode."* ]]
  [[ "$output" == *"Run \"goldfish help\" for available commands."* ]]
}
