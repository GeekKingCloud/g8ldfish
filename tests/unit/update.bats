#!/usr/bin/env bats
# tests/unit/update.bats - Tests for update.sh

setup() {
  export ORCHESTRATOR_REPO="${ORCHESTRATOR_REPO:-$(cd "$BATS_TEST_DIRNAME/../.." && pwd -P)}"
  source "$ORCHESTRATOR_REPO/tests/helpers/setup.bash"
  setup_temp_test_root
  setup_mock_command_path
  export REAL_BASH="$(command -v bash)"
  export REAL_CAT="$(command -v cat)"
  export REAL_CHMOD="$(command -v chmod)"
  export REAL_MKDIR="$(command -v mkdir)"
  export REAL_JQ="$(command -v jq)"
  export GIT_CALL_LOG="$TEST_ROOT/git-call.log"
  export TEST_HOME="$TEST_ROOT/home"
  mkdir -p "$TEST_HOME/.goldfish/.git"

  write_mock_command bash <<EOF
#!$REAL_BASH
exec "$REAL_BASH" "\$@"
EOF

write_mock_command git <<EOF
#!$REAL_BASH
set -euo pipefail
printf '%s\n' "\$*" >> "$GIT_CALL_LOG"
exit 0
EOF

  write_mock_command jq <<EOF
#!$REAL_BASH
exec "$REAL_JQ" "\$@"
EOF

  write_mock_command cat <<EOF
#!$REAL_BASH
exec "$REAL_CAT" "\$@"
EOF

  write_mock_command mkdir <<EOF
#!$REAL_BASH
exec "$REAL_MKDIR" "\$@"
EOF

  write_mock_command chmod <<EOF
#!$REAL_BASH
exec "$REAL_CHMOD" "\$@"
EOF

  PATH="$TEST_ORIGINAL_PATH"
}

teardown() {
  teardown_temp_test_root
}

@test "update pulls the home Goldfish checkout" {
  run env \
    HOME="$TEST_HOME" \
    PATH="$TEST_BIN_ROOT:$TEST_ORIGINAL_PATH" \
    bash "$ORCHESTRATOR_REPO/update.sh"

  [ "$status" -eq 0 ]
  [[ "$(cat "$GIT_CALL_LOG")" == *"-C $TEST_HOME/.goldfish pull --ff-only"* ]]
}

@test "update does not execute a remote installer for non-git installs" {
  rm -rf "$TEST_HOME/.goldfish/.git"
  : > "$GIT_CALL_LOG"
  write_mock_command curl <<'EOF'
#!/usr/bin/env bash
printf 'curl should not run\n' >&2
exit 99
EOF

  run env \
    HOME="$TEST_HOME" \
    PATH="$TEST_BIN_ROOT:$TEST_ORIGINAL_PATH" \
    bash "$ORCHESTRATOR_REPO/update.sh"

  [ "$status" -eq 0 ]
  [[ "$output" == *"Automatic CLI update is not available"* ]]
  [[ "$output" == *"Reinstall manually with:"* ]]
  [[ ! -s "$GIT_CALL_LOG" ]]
}

@test "update --help prints update usage" {
  run bash "$ORCHESTRATOR_REPO/update.sh" --help
  [ "$status" -eq 0 ]
  [[ "$output" == *"goldfish update [options]"* ]]
  [[ "$output" == *"--walk"* ]]
}

@test "update rejects install path arguments" {
  run env HOME="$TEST_HOME" PATH="$TEST_BIN_ROOT:$TEST_ORIGINAL_PATH" bash "$ORCHESTRATOR_REPO/update.sh" "$TEST_ROOT/custom-install"
  [ "$status" -eq 1 ]
  [[ "$output" == *"Error: unexpected argument"* ]]
}

@test "update syncs only the current project by default" {
  project="$TEST_ROOT/project"
  nested="$project/sub/dir"
  mkdir -p "$project/.goldfish" "$nested"

  cd "$project"
  run env HOME="$TEST_HOME" PATH="$TEST_BIN_ROOT:$TEST_ORIGINAL_PATH" bash "$ORCHESTRATOR_REPO/update.sh"
  [ "$status" -eq 0 ]
  [[ "$output" == *"Project: $project"* ]]
  [ -f "$project/.goldfish/config.env" ]
  grep -q '^CODING_AGENT_DEFAULT=$' "$project/.goldfish/config.env"

  rm -f "$project/.goldfish/config.env"
  cd "$nested"
  run env HOME="$TEST_HOME" PATH="$TEST_BIN_ROOT:$TEST_ORIGINAL_PATH" bash "$ORCHESTRATOR_REPO/update.sh"
  [ "$status" -eq 0 ]
  [[ "$output" == *"[SKIP] Not inside a Goldfish project"* ]]
  [ ! -f "$project/.goldfish/config.env" ]
}

@test "update walk finds the nearest parent Goldfish project" {
  project="$TEST_ROOT/project"
  nested="$project/sub/dir"
  mkdir -p "$project/.goldfish" "$nested"

  cd "$nested"
  run env HOME="$TEST_HOME" PATH="$TEST_BIN_ROOT:$TEST_ORIGINAL_PATH" bash "$ORCHESTRATOR_REPO/update.sh" --walk
  [ "$status" -eq 0 ]
  [[ "$output" == *"Project: $project"* ]]
  [ -f "$project/.goldfish/config.env" ]
  grep -q '^CODING_AGENT_DEFAULT=$' "$project/.goldfish/config.env"
}

@test "update syncs missing config keys into config.env" {
  project="$TEST_ROOT/project"
  mkdir -p "$project/.goldfish"
  cat > "$project/.goldfish/config.env" <<'EOF'
ADAPTER=
BASE_BRANCH=main
EOF

  cd "$project"
  run env HOME="$TEST_HOME" PATH="$TEST_BIN_ROOT:$TEST_ORIGINAL_PATH" bash "$ORCHESTRATOR_REPO/update.sh"
  [ "$status" -eq 0 ]
  grep -q '^CODING_AGENT_DEFAULT=$' "$project/.goldfish/config.env"
  grep -q '^GOLDFISH_TIMEZONE="UTC"$' "$project/.goldfish/config.env"
  grep -q '^SYNTHESIS_TIMEOUT=300$' "$project/.goldfish/config.env"
}

@test "update migrates legacy CODING_AGENT into CODING_AGENT_DEFAULT" {
  project="$TEST_ROOT/project"
  mkdir -p "$project/.goldfish"
  cat > "$project/.goldfish/config.env" <<'EOF'
ADAPTER=
CODING_AGENT = codex
BASE_BRANCH=main
EOF

  cd "$project"
  run env HOME="$TEST_HOME" PATH="$TEST_BIN_ROOT:$TEST_ORIGINAL_PATH" bash "$ORCHESTRATOR_REPO/update.sh"
  [ "$status" -eq 0 ]
  grep -q '^CODING_AGENT_DEFAULT=codex$' "$project/.goldfish/config.env"
  ! grep -Eq '^[[:space:]]*CODING_AGENT[[:space:]]*=' "$project/.goldfish/config.env"
}

@test "update migrates legacy runtime folders into internal layout" {
  project="$TEST_ROOT/project"
  mkdir -p "$project/.goldfish/orchestrator/runs/001" "$project/.goldfish/worker/temp" "$project/.goldfish/adapters/ticket_managers"
  cat > "$project/.goldfish/config.env" <<'EOF'
ADAPTER=
BASE_BRANCH=main
EOF
  printf '{}\n' > "$project/.goldfish/orchestrator/runs/001/state.json"
  printf 'STUB_TOKEN=legacy\n' > "$project/.goldfish/adapters/ticket_managers/stub.env"
  printf 'legacy context\n' > "$project/.goldfish/project-context.md"
  printf 'legacy lesson\n' > "$project/.goldfish/lessons-learned.md"
  printf 'legacy research\n' > "$project/.goldfish/RESEARCH.md"

  cd "$project"
  run env HOME="$TEST_HOME" PATH="$TEST_BIN_ROOT:$TEST_ORIGINAL_PATH" bash "$ORCHESTRATOR_REPO/update.sh"
  [ "$status" -eq 0 ]
  [ -f "$project/.goldfish/internal/orchestrator/runs/001/state.json" ]
  [ -f "$project/.goldfish/project_context.md" ]
  [ -d "$project/.goldfish/internal/worker/temp" ]
  [ -f "$project/.goldfish/internal/worker/lessons_learned.md" ]
  [ -f "$project/.goldfish/internal/worker/research/summary.md" ]
  [ -f "$project/.goldfish/internal/adapters/ticket_managers/stub.env" ]
  [ ! -e "$project/.goldfish/orchestrator" ]
  [ ! -e "$project/.goldfish/worker" ]
  [ ! -e "$project/.goldfish/adapters" ]
  [ ! -e "$project/.goldfish/project-context.md" ]
  [ ! -e "$project/.goldfish/lessons-learned.md" ]
  [ ! -e "$project/.goldfish/RESEARCH.md" ]
}
