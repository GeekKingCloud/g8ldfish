#!/usr/bin/env bats

setup() {
  export ORCHESTRATOR_REPO="${ORCHESTRATOR_REPO:-$(cd "$BATS_TEST_DIRNAME/../.." && pwd -P)}"
  source "$ORCHESTRATOR_REPO/tests/helpers/setup.bash"
  setup_test_repo
}

teardown() {
  teardown_test_repo
}

setup_dispatch_stub_repo() {
  local stub_repo="$TEST_ROOT/dispatch-stub"
  mkdir -p "$stub_repo/funcs"
  cp "$ORCHESTRATOR_REPO/g8ldfish.sh" "$stub_repo/g8ldfish.sh"
  cp "$ORCHESTRATOR_REPO/VERSION" "$stub_repo/VERSION"
  cat > "$stub_repo/funcs/helpers.sh" <<'SCRIPT'
_stdin_is_tty() { return 1; }
_terminal_safe_line() { printf '%s' "$1"; }
SCRIPT

  local command_name
  for command_name in init scan spec run resume retry clean check cancel install update uninstall; do
    cat > "$stub_repo/$command_name.sh" <<SCRIPT
#!/usr/bin/env bash
printf '%s\n' "$command_name"
SCRIPT
    chmod +x "$stub_repo/$command_name.sh"
  done

  printf '%s\n' "$stub_repo"
}

@test "g8ldfish.sh help command advertises the public commands" {
  run bash "$ORCHESTRATOR_REPO/g8ldfish.sh" help
  [ "$status" -eq 0 ]
  [[ "$output" == *"Usage"* ]]
  [[ "$output" == *"init"* ]]
  [[ "$output" == *"scan"* ]]
  [[ "$output" == *"spec"* ]]
  [[ "$output" != *"  context"* ]]
  [[ "$output" == *"run"* ]]
  [[ "$output" == *"resume"* ]]
  [[ "$output" == *"retry"* ]]
  [[ "$output" == *"clean"* ]]
  [[ "$output" == *"check"* ]]
  [[ "$output" == *"cancel"* ]]
  [[ "$output" == *"install"* ]]
  [[ "$output" == *"update"* ]]
  [[ "$output" == *"uninstall"* ]]
  [[ "$output" == *"Run without arguments for an interactive menu."* ]]
}

@test "g8ldfish.sh help command advertises fish and cyberpunk aliases" {
  run bash "$ORCHESTRATOR_REPO/g8ldfish.sh" help
  [ "$status" -eq 0 ]
  [[ "$output" == *"  init       | spawn      | boot       — Set up .g8ldfish/ runtime state for a project"* ]]
  [[ "$output" == *"  scan       | snoop      | probe      — Create or distill worker-facing project context"* ]]
  [[ "$output" == *"  spec       | case       | eval       — Aggregate future-state spec material"* ]]
  [[ "$output" == *"  run        | swim       | execute    — Orchestrate ready tickets with short-lived workers"* ]]
  [[ "$output" == *"  resume     | awaken     | unpause    — Resume an existing run without retry prep"* ]]
  [[ "$output" == *"  retry      | loop       | stim       — Prepare and rerun a failed run or selected tickets"* ]]
  [[ "$output" == *"  clean      | scavenge   | sweep      — Prepare a fresh run without launching workers"* ]]
  [[ "$output" == *"  check      | peek       | ping       — Report run status, issues, and next steps"* ]]
  [[ "$output" == *"  cancel     | forget     | terminate  — Stop live g8ldfish work recorded for this project"* ]]
  [[ "$output" == *"  install                              — Install g8ldfish locally"* ]]
  [[ "$output" == *"  update     | migrate    | patch      — Update a local g8ldfish install"* ]]
  [[ "$output" == *"  uninstall  | flush      | purge      — Remove a local g8ldfish install"* ]]
  [[ "$output" != *"  install    |"* ]]
}

@test "g8ldfish.sh menu keeps Atoshell-style alignment" {
  run bash -lc '
    set -euo pipefail
    grep -F "|            g8ldfish — Menu                       |" "$1/g8ldfish.sh" >/dev/null
    grep -F "  9) cancel      — Stop live g8ldfish work recorded for this project" "$1/g8ldfish.sh" >/dev/null
    grep -F "  11) uninstall  — Remove a local g8ldfish install" "$1/g8ldfish.sh" >/dev/null
  ' _ "$ORCHESTRATOR_REPO"
  [ "$status" -eq 0 ]
}

@test "dispatcher normalizes fish and cyberpunk aliases to canonical command scripts" {
  local stub_repo
  stub_repo="$(setup_dispatch_stub_repo)"

  local alias_name canonical_name
  while IFS=: read -r alias_name canonical_name; do
    run bash "$stub_repo/g8ldfish.sh" "$alias_name"
    [ "$status" -eq 0 ]
    [ "$output" = "$canonical_name" ]
  done <<'EOF'
spawn:init
boot:init
migrate:update
patch:update
flush:uninstall
purge:uninstall
snoop:scan
probe:scan
case:spec
eval:spec
swim:run
execute:run
awaken:resume
unpause:resume
scavenge:clean
sweep:clean
loop:retry
stim:retry
peek:check
ping:check
forget:cancel
terminate:cancel
EOF
}

@test "g8ldfish.sh does not expose removed context command" {
  run bash "$ORCHESTRATOR_REPO/g8ldfish.sh" context
  [ "$status" -eq 1 ]
  [[ "$output" == *"unknown command: context"* ]]
}

@test "g8ldfish.sh does not expose removed continue alias" {
  run bash "$ORCHESTRATOR_REPO/g8ldfish.sh" continue
  [ "$status" -eq 1 ]
  [[ "$output" == *"unknown command: continue"* ]]
}

@test "g8ldfish.sh accepts --help and -h" {
  run bash "$ORCHESTRATOR_REPO/g8ldfish.sh" --help
  [ "$status" -eq 0 ]
  [[ "$output" == *"Usage"* ]]

  run bash "$ORCHESTRATOR_REPO/g8ldfish.sh" -h
  [ "$status" -eq 0 ]
  [[ "$output" == *"Usage"* ]]
}

@test "repo bin/g8ldfish wrapper routes to g8ldfish.sh" {
  local direct_help

  run bash "$ORCHESTRATOR_REPO/g8ldfish.sh" help
  [ "$status" -eq 0 ]
  direct_help="$output"

  run bash "$ORCHESTRATOR_REPO/bin/g8ldfish" help
  [ "$status" -eq 0 ]
  [ "$output" = "$direct_help" ]
}

@test "repo bin/goldfish compatibility alias routes to g8ldfish.sh" {
  local direct_help

  run bash "$ORCHESTRATOR_REPO/g8ldfish.sh" help
  [ "$status" -eq 0 ]
  direct_help="$output"

  run bash "$ORCHESTRATOR_REPO/bin/goldfish" help
  [ "$status" -eq 0 ]
  [ "$output" = "$direct_help" ]
}

@test "repo bin/g8ldfish wrapper preserves the current Bash" {
  local real_bash
  real_bash="$(command -v bash)"
  setup_mock_command_path
  write_mock_command bash <<'SCRIPT'
#!/usr/bin/env bash
printf 'wrong bash selected\n' >&2
exit 97
SCRIPT

  run env PATH="$TEST_BIN_ROOT:$TEST_ORIGINAL_PATH" "$real_bash" "$ORCHESTRATOR_REPO/bin/g8ldfish" --quiet init
  [ "$status" -eq 0 ]
  [[ "$output" != *"wrong bash selected"* ]]
}

@test "repo bin/gf wrapper routes to g8ldfish.sh" {
  local direct_help

  run bash "$ORCHESTRATOR_REPO/g8ldfish.sh" help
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

@test "dispatcher prints the g8ldfish version" {
  local expected_version
  expected_version="$(cat "$ORCHESTRATOR_REPO/VERSION")"

  run bash "$ORCHESTRATOR_REPO/g8ldfish.sh" version
  [ "$status" -eq 0 ]
  [ "$output" = "g8ldfish $expected_version" ]
}

@test "dispatcher accepts --version and -v" {
  local expected_version
  expected_version="$(cat "$ORCHESTRATOR_REPO/VERSION")"

  run bash "$ORCHESTRATOR_REPO/g8ldfish.sh" --version
  [ "$status" -eq 0 ]
  [ "$output" = "g8ldfish $expected_version" ]

  run bash "$ORCHESTRATOR_REPO/g8ldfish.sh" -v
  [ "$status" -eq 0 ]
  [ "$output" = "g8ldfish $expected_version" ]
}

@test "dispatcher rejects unknown commands with a stable error" {
  run bash "$ORCHESTRATOR_REPO/g8ldfish.sh" not-a-command
  [ "$status" -eq 1 ]
  [[ "$output" == *"Error: unknown command: not-a-command"* ]]
  [[ "$output" == *"Run \"g8ldfish help\" for available commands."* ]]
}

@test "dispatcher rejects leading json as an unknown command" {
  run bash "$ORCHESTRATOR_REPO/g8ldfish.sh" --json init
  [ "$status" -eq 1 ]
  [[ "$output" == *"Error: unknown command: --json"* ]]
  [[ "$output" == *"Run \"g8ldfish help\" for available commands."* ]]
}

@test "dispatcher rejects leading -j as an unknown command" {
  run bash "$ORCHESTRATOR_REPO/g8ldfish.sh" -j init
  [ "$status" -eq 1 ]
  [[ "$output" == *"Error: unknown command: -j"* ]]
  [[ "$output" == *"Run \"g8ldfish help\" for available commands."* ]]
}

@test "dispatcher supports leading quiet mode before the command" {
  run bash "$ORCHESTRATOR_REPO/g8ldfish.sh" --quiet init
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

  run env PATH="$TEST_BIN_ROOT:$TEST_ORIGINAL_PATH" "$real_bash" "$ORCHESTRATOR_REPO/g8ldfish.sh" --quiet init
  [ "$status" -eq 0 ]
  [[ "$output" != *"wrong bash selected"* ]]
}

@test "dispatcher supports -q quiet alias before the command" {
  run bash "$ORCHESTRATOR_REPO/g8ldfish.sh" -q init
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "empty non-interactive invocation fails safely" {
  run bash "$ORCHESTRATOR_REPO/g8ldfish.sh"
  [ "$status" -eq 1 ]
  [[ "$output" == *"Error: a command is required in non-interactive mode."* ]]
  [[ "$output" == *"Run \"g8ldfish help\" for available commands."* ]]
}
