#!/usr/bin/env bats

setup() {
  G8LDFISH_REPO="${G8LDFISH_REPO:-$(cd "$BATS_TEST_DIRNAME/../../../../.." && pwd -P)}"
  ADAPTER="$G8LDFISH_REPO/adapters/coding_agents/cursor/adapter.sh"
  CLASSIFIER="$G8LDFISH_REPO/adapters/coding_agents/cursor/failure_classifier.sh"
  TEST_ROOT="$(mktemp -d)"
  PROMPT_FILE="$BATS_TEST_DIRNAME/../prompt.md"
  BIN_DIR="$TEST_ROOT/bin"
  mkdir -p "$BIN_DIR"
}

@test "cursor failure classifier normalizes plain access failures" {
  run bash -c 'printf "%s\n" "Cursor rate limit reached" | bash "$1"' _ "$CLASSIFIER"
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | jq -r '.reason')" = "coding_agent_unavailable" ]
  [ "$(printf '%s\n' "$output" | jq -r '.message')" = "Cursor rate limit reached" ]
}

@test "cursor failure classifier ignores unrelated plain failures" {
  run bash -c 'printf "%s\n" "Project test failed" | bash "$1"' _ "$CLASSIFIER"
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | jq -r '.reason')" = "agent_failed" ]
}

@test "cursor failure classifier normalizes authentication failures" {
  run bash -c 'printf "%s\n" "Not authenticated" | bash "$1"' _ "$CLASSIFIER"
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | jq -r '.reason')" = "coding_agent_unavailable" ]
}

teardown() {
  [[ -n "${TEST_ROOT:-}" ]] && rm -rf "$TEST_ROOT"
}

@test "cursor coding-agent adapter reports managed JSON-stream capabilities" {
  run env ORCHESTRATOR_LAUNCHER_SELF_TEST=1 bash "$ADAPTER"
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | jq -r '.managed')" = "true" ]
  [ "$(printf '%s\n' "$output" | jq -r '.json_stream')" = "true" ]
  [ "$(printf '%s\n' "$output" | jq -r '.session_resume')" = "true" ]
  [ "$(printf '%s\n' "$output" | jq -r '.read_only_containment')" = "false" ]
}

@test "cursor coding-agent adapter passes force flag and prompt stdin" {
cat > "$BIN_DIR/cursor-agent" <<'SCRIPT'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$@" > "$CURSOR_ARGS_LOG"
cat > "$CURSOR_STDIN_LOG"
SCRIPT
  chmod +x "$BIN_DIR/cursor-agent"

  run env \
    PATH="$BIN_DIR:$PATH" \
    ORCHESTRATOR_PROMPT_FILE="$PROMPT_FILE" \
    ORCHESTRATOR_ACTIVE_POLICY_MODE=dangerous \
    CURSOR_ARGS_LOG="$TEST_ROOT/args.log" \
    CURSOR_STDIN_LOG="$TEST_ROOT/stdin.log" \
    bash "$ADAPTER"
  [ "$status" -eq 0 ]
  grep -Fxq -- '--force' "$TEST_ROOT/args.log"
  grep -Fxq -- '--output-format' "$TEST_ROOT/args.log"
  grep -Fxq 'stream-json' "$TEST_ROOT/args.log"
  [ "$(cat "$TEST_ROOT/stdin.log")" = "$(cat "$PROMPT_FILE")" ]
}

@test "cursor coding-agent adapter passes model only on fresh launch" {
cat > "$BIN_DIR/cursor-agent" <<'SCRIPT'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$@" > "$CURSOR_ARGS_LOG"
cat > "$CURSOR_STDIN_LOG"
SCRIPT
  chmod +x "$BIN_DIR/cursor-agent"

  run env \
    PATH="$BIN_DIR:$PATH" \
    ORCHESTRATOR_PROMPT_FILE="$PROMPT_FILE" \
    ORCHESTRATOR_CODING_AGENT_MODEL=g8ldfish-test-model \
    CURSOR_ARGS_LOG="$TEST_ROOT/args.log" \
    CURSOR_STDIN_LOG="$TEST_ROOT/stdin.log" \
    bash "$ADAPTER"
  [ "$status" -eq 0 ]
  grep -Fxq -- '--model' "$TEST_ROOT/args.log"
  grep -Fxq 'g8ldfish-test-model' "$TEST_ROOT/args.log"
  ! grep -Fxq -- '--resume' "$TEST_ROOT/args.log"
  [ "$(cat "$TEST_ROOT/stdin.log")" = "$(cat "$PROMPT_FILE")" ]
}

@test "cursor coding-agent adapter does not override model on resume" {
cat > "$BIN_DIR/cursor-agent" <<'SCRIPT'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$@" > "$CURSOR_ARGS_LOG"
cat > "$CURSOR_STDIN_LOG"
SCRIPT
  chmod +x "$BIN_DIR/cursor-agent"

  run env \
    PATH="$BIN_DIR:$PATH" \
    ORCHESTRATOR_PROMPT_FILE="$PROMPT_FILE" \
    ORCHESTRATOR_CODING_AGENT_RESUME_SESSION_ID="123e4567-e89b-12d3-a456-426614174000" \
    ORCHESTRATOR_CODING_AGENT_MODEL=g8ldfish-test-model \
    CURSOR_ARGS_LOG="$TEST_ROOT/args.log" \
    CURSOR_STDIN_LOG="$TEST_ROOT/stdin.log" \
    bash -c 'printf "wrap-up prompt" | bash "$1"' _ "$ADAPTER"
  [ "$status" -eq 0 ]
  grep -Fxq -- '--resume' "$TEST_ROOT/args.log"
  grep -Fxq '123e4567-e89b-12d3-a456-426614174000' "$TEST_ROOT/args.log"
  ! grep -Fxq -- '--model' "$TEST_ROOT/args.log"
  ! grep -Fxq 'g8ldfish-test-model' "$TEST_ROOT/args.log"
  [ "$(cat "$TEST_ROOT/stdin.log")" = "wrap-up prompt" ]
}
