#!/usr/bin/env bats
# tests/unit/install.bats - Tests for install.sh

setup() {
  export ORCHESTRATOR_REPO="${ORCHESTRATOR_REPO:-$(cd "$BATS_TEST_DIRNAME/../.." && pwd -P)}"
  source "$ORCHESTRATOR_REPO/tests/helpers/setup.bash"
  setup_temp_test_root
  setup_mock_command_path

  export REAL_BASH="$(command -v bash)"
  export REAL_CAT="$(command -v cat)"
  export REAL_CHMOD="$(command -v chmod)"
  export REAL_MKDIR="$(command -v mkdir)"
  export GIT_CALL_LOG="$TEST_ROOT/git-call.log"
  export TEST_HOME="$TEST_ROOT/home"
  mkdir -p "$TEST_HOME"

  write_mock_command bash <<EOF
#!$REAL_BASH
exec "$REAL_BASH" "\$@"
EOF

write_mock_command git <<EOF
#!$REAL_BASH
set -euo pipefail
printf '%s\n' "\$*" >> "$GIT_CALL_LOG"
case "\$1" in
  clone)
    dest="\${@: -1}"
    mkdir -p "\$dest/.git"
    cat > "\$dest/g8ldfish.sh" <<'INNER'
#!/usr/bin/env bash
exit 0
INNER
    chmod +x "\$dest/g8ldfish.sh"
    ;;
  -C)
    exit 0
    ;;
  *)
    exit 0
    ;;
esac
EOF

  write_mock_command jq <<EOF
#!$REAL_BASH
exit 0
EOF

  write_mock_command cygpath <<EOF
#!$REAL_BASH
if [[ "\${1:-}" == "-w" ]]; then
  printf '%s\n' "\${2:-}"
else
  printf '%s\n' "\${1:-}"
fi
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

@test "install creates g8ldfish wrappers under the home install paths" {
  run env \
    HOME="$TEST_HOME" \
    PATH="$TEST_BIN_ROOT:$TEST_ORIGINAL_PATH" \
    bash "$ORCHESTRATOR_REPO/install.sh"

  [ "$status" -eq 0 ]
  [[ -f "$TEST_HOME/.local/bin/g8ldfish" ]]
  [[ -f "$TEST_HOME/.local/bin/g8ldfish.cmd" ]]
  [[ -f "$TEST_HOME/.local/bin/goldfish" ]]
  [[ -f "$TEST_HOME/.local/bin/goldfish.cmd" ]]
  [[ -f "$TEST_HOME/.local/bin/gf" ]]
  [[ -f "$TEST_HOME/.local/bin/gf.cmd" ]]
  [[ -f "$TEST_HOME/.local/bin/g8" ]]
  [[ -f "$TEST_HOME/.local/bin/g8.cmd" ]]
  grep -q "$TEST_HOME/g8ldfish/g8ldfish.sh" "$TEST_HOME/.local/bin/g8ldfish"
  grep -q "$TEST_HOME/g8ldfish/g8ldfish.sh" "$TEST_HOME/.local/bin/g8ldfish.cmd"
  grep -q "$TEST_HOME/g8ldfish/g8ldfish.sh" "$TEST_HOME/.local/bin/goldfish"
  grep -q "$TEST_HOME/g8ldfish/g8ldfish.sh" "$TEST_HOME/.local/bin/goldfish.cmd"
  grep -q "$TEST_HOME/g8ldfish/g8ldfish.sh" "$TEST_HOME/.local/bin/gf"
  grep -q "$TEST_HOME/g8ldfish/g8ldfish.sh" "$TEST_HOME/.local/bin/gf.cmd"
  grep -q "$TEST_HOME/g8ldfish/g8ldfish.sh" "$TEST_HOME/.local/bin/g8"
  grep -q "$TEST_HOME/g8ldfish/g8ldfish.sh" "$TEST_HOME/.local/bin/g8.cmd"
}

@test "install quotes generated launchers for special home paths" {
  local special_home="$TEST_ROOT/home with spaces % and 'quote"
  mkdir -p "$special_home"

  run env \
    HOME="$special_home" \
    PATH="$TEST_BIN_ROOT:$TEST_ORIGINAL_PATH" \
    bash "$ORCHESTRATOR_REPO/install.sh"

  [ "$status" -eq 0 ]
  "$special_home/.local/bin/g8ldfish"
  "$special_home/.local/bin/goldfish"
  "$special_home/.local/bin/gf"
  "$special_home/.local/bin/g8"
  grep -Fq "exec '" "$special_home/.local/bin/g8ldfish"
  grep -Fq "exec '" "$special_home/.local/bin/goldfish"
  grep -Fq "exec '" "$special_home/.local/bin/gf"
  grep -Fq "exec '" "$special_home/.local/bin/g8"
  ! grep -Fq 'exec "' "$special_home/.local/bin/g8ldfish"
  ! grep -Fq 'exec "' "$special_home/.local/bin/goldfish"
  ! grep -Fq 'exec "' "$special_home/.local/bin/gf"
  ! grep -Fq 'exec "' "$special_home/.local/bin/g8"
  grep -Fq '%%' "$special_home/.local/bin/g8ldfish.cmd"
  grep -Fq '%%' "$special_home/.local/bin/goldfish.cmd"
  grep -Fq '%%' "$special_home/.local/bin/gf.cmd"
  grep -Fq '%%' "$special_home/.local/bin/g8.cmd"
}

@test "install --help prints install usage" {
  run env \
    HOME="$TEST_HOME" \
    PATH="$TEST_BIN_ROOT:$TEST_ORIGINAL_PATH" \
    bash "$ORCHESTRATOR_REPO/install.sh" --help

  [ "$status" -eq 0 ]
  [[ "$output" == *"Usage:"* ]]
  [[ "$output" == *"g8ldfish install [options]"* ]]
  [[ "$output" == *"bash install.sh [options]"* ]]
  [[ "$output" == *"--help|-h"* ]]
}

@test "install uses the canonical g8ldfish repository" {
  run env \
    HOME="$TEST_HOME" \
    PATH="$TEST_BIN_ROOT:$TEST_ORIGINAL_PATH" \
    bash "$ORCHESTRATOR_REPO/install.sh"

  [ "$status" -eq 0 ]
  [[ "$(cat "$GIT_CALL_LOG")" == *"clone --filter=blob:none --sparse https://github.com/GeekKingCloud/g8ldfish.git $TEST_HOME/g8ldfish"* ]]
}

@test "install rejects json flags" {
  run env \
    HOME="$TEST_HOME" \
    PATH="$TEST_BIN_ROOT:$TEST_ORIGINAL_PATH" \
    bash "$ORCHESTRATOR_REPO/install.sh" --json

  [ "$status" -eq 1 ]
  [[ "$output" == *"Error: unknown option for install: --json"* ]]

  run env \
    HOME="$TEST_HOME" \
    PATH="$TEST_BIN_ROOT:$TEST_ORIGINAL_PATH" \
    bash "$ORCHESTRATOR_REPO/install.sh" -j

  [ "$status" -eq 1 ]
  [[ "$output" == *"Error: unknown option for install: -j"* ]]
}

@test "install updates an existing checkout and refreshes g8ldfish wrappers" {
  mkdir -p "$TEST_HOME/g8ldfish/.git" "$TEST_HOME/.local/bin"
  cat > "$TEST_HOME/g8ldfish/g8ldfish.sh" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
  chmod +x "$TEST_HOME/g8ldfish/g8ldfish.sh"
  printf 'old wrapper\n' > "$TEST_HOME/.local/bin/g8ldfish"
  printf 'old wrapper\n' > "$TEST_HOME/.local/bin/goldfish"
  printf 'old wrapper\n' > "$TEST_HOME/.local/bin/gf"
  printf 'old wrapper\n' > "$TEST_HOME/.local/bin/g8"

  run env \
    HOME="$TEST_HOME" \
    PATH="$TEST_BIN_ROOT:$TEST_ORIGINAL_PATH" \
    bash "$ORCHESTRATOR_REPO/install.sh"

  [ "$status" -eq 0 ]
  [[ "$(cat "$GIT_CALL_LOG")" == *"-C $TEST_HOME/g8ldfish pull --ff-only"* ]]
  grep -q "$TEST_HOME/g8ldfish/g8ldfish.sh" "$TEST_HOME/.local/bin/g8ldfish"
  grep -q "$TEST_HOME/g8ldfish/g8ldfish.sh" "$TEST_HOME/.local/bin/g8ldfish.cmd"
  grep -q "$TEST_HOME/g8ldfish/g8ldfish.sh" "$TEST_HOME/.local/bin/goldfish"
  grep -q "$TEST_HOME/g8ldfish/g8ldfish.sh" "$TEST_HOME/.local/bin/goldfish.cmd"
  grep -q "$TEST_HOME/g8ldfish/g8ldfish.sh" "$TEST_HOME/.local/bin/gf"
  grep -q "$TEST_HOME/g8ldfish/g8ldfish.sh" "$TEST_HOME/.local/bin/gf.cmd"
  grep -q "$TEST_HOME/g8ldfish/g8ldfish.sh" "$TEST_HOME/.local/bin/g8"
  grep -q "$TEST_HOME/g8ldfish/g8ldfish.sh" "$TEST_HOME/.local/bin/g8.cmd"
}

@test "install fails clearly when jq is unavailable" {
  rm -f "$TEST_BIN_ROOT/jq"

  run env \
    HOME="$TEST_HOME" \
    PATH="$TEST_BIN_ROOT" \
    bash "$ORCHESTRATOR_REPO/install.sh"

  [ "$status" -eq 1 ]
  [[ "$output" == *"Error: jq is required but not installed."* ]]
}

@test "install detects package-manager installs before dependency checks" {
  package_dir="$TEST_ROOT/package-install"
  mkdir -p "$package_dir"
  cp "$ORCHESTRATOR_REPO/install.sh" "$package_dir/install.sh"
  printf '{"name":"g8ldfish"}\n' > "$package_dir/package.json"
  rm -f "$TEST_BIN_ROOT/git" "$TEST_BIN_ROOT/jq"

  run env \
    HOME="$TEST_HOME" \
    PATH="$TEST_BIN_ROOT:$TEST_ORIGINAL_PATH" \
    bash "$package_dir/install.sh"

  [ "$status" -eq 0 ]
  [[ "$output" == *"package-manager install"* ]]
  [[ "$output" == *"npm install -g g8ldfish"* ]]
}
