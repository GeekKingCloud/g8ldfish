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
  mkdir -p "$TEST_HOME/g8ldfish/.git"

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

@test "update pulls the home g8ldfish checkout" {
  mkdir -p "$TEST_HOME/.local/bin"
  cat > "$TEST_HOME/g8ldfish/g8ldfish.sh" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
  printf 'old wrapper\n' > "$TEST_HOME/.local/bin/goldfish"

  run env \
    HOME="$TEST_HOME" \
    PATH="$TEST_BIN_ROOT:$TEST_ORIGINAL_PATH" \
    bash "$ORCHESTRATOR_REPO/update.sh"

  [ "$status" -eq 0 ]
  [[ "$(cat "$GIT_CALL_LOG")" == *"-C $TEST_HOME/g8ldfish pull --ff-only"* ]]
  grep -q "$TEST_HOME/g8ldfish/g8ldfish.sh" "$TEST_HOME/.local/bin/g8ldfish"
  grep -q "$TEST_HOME/g8ldfish/g8ldfish.sh" "$TEST_HOME/.local/bin/goldfish"
  grep -q "$TEST_HOME/g8ldfish/g8ldfish.sh" "$TEST_HOME/.local/bin/gf"
  grep -q "$TEST_HOME/g8ldfish/g8ldfish.sh" "$TEST_HOME/.local/bin/g8"
}

@test "update does not execute a remote installer for non-git installs" {
  rm -rf "$TEST_HOME/g8ldfish/.git"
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

@test "update detects package installs before legacy checkout paths" {
  project="$TEST_ROOT/project"
  package_dir="$TEST_ROOT/package-install"
  mkdir -p "$project/.g8ldfish" "$TEST_HOME/g8ldfish/.git" "$package_dir"
  printf '{"name":"stale-checkout"}\n' > "$TEST_HOME/g8ldfish/package.json"
  cp "$ORCHESTRATOR_REPO/update.sh" "$package_dir/update.sh"
  cp -R "$ORCHESTRATOR_REPO/funcs" "$package_dir/funcs"
  cp -R "$ORCHESTRATOR_REPO/.g8ldfish.example" "$package_dir/.g8ldfish.example"
  printf '{"name":"g8ldfish"}\n' > "$package_dir/package.json"
  : > "$GIT_CALL_LOG"

  cd "$project"
  run env HOME="$TEST_HOME" PATH="$TEST_BIN_ROOT:$TEST_ORIGINAL_PATH" bash "$package_dir/update.sh"

  [ "$status" -eq 0 ]
  [[ "$output" == *"package-manager install"* ]]
  [[ "$output" == *"npm update -g g8ldfish"* ]]
  [[ ! -s "$GIT_CALL_LOG" ]]
  grep -q '^CODING_AGENT_DEFAULT=$' "$project/.g8ldfish/config.env"
}

@test "update --help prints update usage" {
  run bash "$ORCHESTRATOR_REPO/update.sh" --help
  [ "$status" -eq 0 ]
  [[ "$output" == *"g8ldfish update [options]"* ]]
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
  mkdir -p "$project/.g8ldfish" "$nested"

  cd "$project"
  run env HOME="$TEST_HOME" PATH="$TEST_BIN_ROOT:$TEST_ORIGINAL_PATH" bash "$ORCHESTRATOR_REPO/update.sh"
  [ "$status" -eq 0 ]
  [[ "$output" == *"Project: $project"* ]]
  [ -f "$project/.g8ldfish/config.env" ]
  grep -q '^CODING_AGENT_DEFAULT=$' "$project/.g8ldfish/config.env"

  rm -f "$project/.g8ldfish/config.env"
  cd "$nested"
  run env HOME="$TEST_HOME" PATH="$TEST_BIN_ROOT:$TEST_ORIGINAL_PATH" bash "$ORCHESTRATOR_REPO/update.sh"
  [ "$status" -eq 0 ]
  [[ "$output" == *"[SKIP] Not inside a g8ldfish project"* ]]
  [ ! -f "$project/.g8ldfish/config.env" ]
}

@test "update walk finds the nearest parent g8ldfish project" {
  project="$TEST_ROOT/project"
  nested="$project/sub/dir"
  mkdir -p "$project/.g8ldfish" "$nested"

  cd "$nested"
  run env HOME="$TEST_HOME" PATH="$TEST_BIN_ROOT:$TEST_ORIGINAL_PATH" bash "$ORCHESTRATOR_REPO/update.sh" --walk
  [ "$status" -eq 0 ]
  [[ "$output" == *"Project: $project"* ]]
  [ -f "$project/.g8ldfish/config.env" ]
  grep -q '^CODING_AGENT_DEFAULT=$' "$project/.g8ldfish/config.env"
}

@test "update syncs missing config keys into config.env" {
  project="$TEST_ROOT/project"
  mkdir -p "$project/.g8ldfish"
  cat > "$project/.g8ldfish/config.env" <<'EOF'
ADAPTER=
BASE_BRANCH=main
EOF

  cd "$project"
  run env HOME="$TEST_HOME" PATH="$TEST_BIN_ROOT:$TEST_ORIGINAL_PATH" bash "$ORCHESTRATOR_REPO/update.sh"
  [ "$status" -eq 0 ]
  grep -q '^CODING_AGENT_DEFAULT=$' "$project/.g8ldfish/config.env"
  grep -q '^TIMEZONE="UTC"$' "$project/.g8ldfish/config.env"
  grep -q '^VERBOSE_OUTPUT=false$' "$project/.g8ldfish/config.env"
  grep -q '^QUALITY_PROFILE=balanced$' "$project/.g8ldfish/config.env"
  grep -q '^SYNTHESIS_TIMEOUT=300$' "$project/.g8ldfish/config.env"
  grep -q '^REEVALUATION_TIMEOUT_ATTEMPT_3=600$' "$project/.g8ldfish/config.env"
  grep -q '^# ── Adapters' "$project/.g8ldfish/config.env"
  ! grep -q '^#!/usr/bin/env bash$' "$project/.g8ldfish/config.env"
  ! grep -q '^# Project config default values' "$project/.g8ldfish/config.env"
  ! grep -q 'Added by g8ldfish update' "$project/.g8ldfish/config.env"
}

@test "update migrates legacy CODING_AGENT into CODING_AGENT_DEFAULT" {
  project="$TEST_ROOT/project"
  mkdir -p "$project/.g8ldfish"
  cat > "$project/.g8ldfish/config.env" <<'EOF'
ADAPTER=
CODING_AGENT = codex
BASE_BRANCH=main
EOF

  cd "$project"
  run env HOME="$TEST_HOME" PATH="$TEST_BIN_ROOT:$TEST_ORIGINAL_PATH" bash "$ORCHESTRATOR_REPO/update.sh"
  [ "$status" -eq 0 ]
  grep -q '^CODING_AGENT_DEFAULT=codex$' "$project/.g8ldfish/config.env"
  ! grep -Eq '^[[:space:]]*CODING_AGENT[[:space:]]*=' "$project/.g8ldfish/config.env"
}

@test "update migrates legacy runtime folders into internal layout" {
  project="$TEST_ROOT/project"
  mkdir -p "$project/.g8ldfish/orchestrator/runs/001" "$project/.g8ldfish/worker/temp" "$project/.g8ldfish/adapters/ticket_managers"
  cat > "$project/.g8ldfish/config.env" <<'EOF'
ADAPTER=
BASE_BRANCH=main
EOF
  printf '{}\n' > "$project/.g8ldfish/orchestrator/runs/001/state.json"
  printf 'STUB_TOKEN=legacy\n' > "$project/.g8ldfish/adapters/ticket_managers/stub.env"
  printf 'legacy context\n' > "$project/.g8ldfish/project-context.md"
  printf 'legacy lesson\n' > "$project/.g8ldfish/lessons-learned.md"
  printf 'legacy research\n' > "$project/.g8ldfish/RESEARCH.md"

  cd "$project"
  run env HOME="$TEST_HOME" PATH="$TEST_BIN_ROOT:$TEST_ORIGINAL_PATH" bash "$ORCHESTRATOR_REPO/update.sh"
  [ "$status" -eq 0 ]
  [ -f "$project/.g8ldfish/internal/orchestrator/runs/001/state.json" ]
  [ -f "$project/.g8ldfish/project_context.md" ]
  [ -d "$project/.g8ldfish/internal/worker/temp" ]
  [ -f "$project/.g8ldfish/internal/worker/lessons_learned.md" ]
  [ -f "$project/.g8ldfish/internal/worker/research/summary.md" ]
  [ -f "$project/.g8ldfish/internal/adapters/ticket_managers/stub.env" ]
  [ ! -e "$project/.g8ldfish/orchestrator" ]
  [ ! -e "$project/.g8ldfish/worker" ]
  [ ! -e "$project/.g8ldfish/adapters" ]
  [ ! -e "$project/.g8ldfish/project-context.md" ]
  [ ! -e "$project/.g8ldfish/lessons-learned.md" ]
  [ ! -e "$project/.g8ldfish/RESEARCH.md" ]
}
