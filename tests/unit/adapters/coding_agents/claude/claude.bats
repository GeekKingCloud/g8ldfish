#!/usr/bin/env bats

setup() {
  G8LDFISH_REPO="${G8LDFISH_REPO:-$(cd "$BATS_TEST_DIRNAME/../../../../.." && pwd -P)}"
  ADAPTER="$G8LDFISH_REPO/adapters/coding_agents/claude/adapter.sh"
  CLASSIFIER="$G8LDFISH_REPO/adapters/coding_agents/claude/failure_classifier.sh"
  TEST_ROOT="$(mktemp -d)"
  PROMPT_FILE="$BATS_TEST_DIRNAME/../prompt.md"
  BIN_DIR="$TEST_ROOT/bin"
  mkdir -p "$BIN_DIR"
}

@test "claude failure classifier normalizes result-field access failures" {
  run bash -c 'printf "%s\n" '"'"'{"type":"result","is_error":true,"api_error_status":429,"result":"Monthly spend limit reached"}'"'"' | bash "$1"' _ "$CLASSIFIER"
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | jq -r '.reason')" = "coding_agent_unavailable" ]
  [ "$(printf '%s\n' "$output" | jq -r '.message')" = "Monthly spend limit reached" ]
}

@test "claude failure classifier safely reads string messages" {
  run bash -c 'printf "%s\n" '"'"'{"type":"result","is_error":true,"api_error_status":429,"message":"Rate limit exceeded"}'"'"' | bash "$1"' _ "$CLASSIFIER"
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | jq -r '.reason')" = "coding_agent_unavailable" ]
  [ "$(printf '%s\n' "$output" | jq -r '.message')" = "Rate limit exceeded" ]
}

@test "claude failure classifier safely reads nested error messages" {
  run bash -c 'printf "%s\n" '"'"'{"type":"result","is_error":true,"error":{"message":"Billing access unavailable"}}'"'"' | bash "$1"' _ "$CLASSIFIER"
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | jq -r '.reason')" = "coding_agent_unavailable" ]
  [ "$(printf '%s\n' "$output" | jq -r '.message')" = "Billing access unavailable" ]
}

@test "claude failure classifier normalizes authentication failures" {
  run bash -c 'printf "%s\n" '"'"'{"type":"result","is_error":true,"message":"Not authenticated"}'"'"' | bash "$1"' _ "$CLASSIFIER"
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | jq -r '.reason')" = "coding_agent_unavailable" ]
}

@test "claude failure classifier ignores product quota JSON without a Claude result envelope" {
  run bash -c 'printf "%s\n" '"'"'{"is_error":true,"api_error_status":429,"message":"Product API quota exceeded"}'"'"' | bash "$1"' _ "$CLASSIFIER"
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | jq -r '.reason')" = "agent_failed" ]
}

teardown() {
  [[ -n "${TEST_ROOT:-}" ]] && rm -rf "$TEST_ROOT"
}

@test "claude coding-agent adapter reports managed JSON-stream capabilities" {
  run env ORCHESTRATOR_LAUNCHER_SELF_TEST=1 bash "$ADAPTER"
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | jq -r '.managed')" = "true" ]
  [ "$(printf '%s\n' "$output" | jq -r '.json_stream')" = "true" ]
  [ "$(printf '%s\n' "$output" | jq -r '.session_resume')" = "true" ]
  [ "$(printf '%s\n' "$output" | jq -r '.read_only_containment')" = "false" ]
}

@test "claude coding-agent adapter passes resume session to claude" {
cat > "$BIN_DIR/claude" <<'SCRIPT'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$@" > "$CLAUDE_ARGS_LOG"
cat > "$CLAUDE_STDIN_LOG"
SCRIPT
  chmod +x "$BIN_DIR/claude"

  run env \
    PATH="$BIN_DIR:$PATH" \
    ORCHESTRATOR_PROMPT_FILE="$PROMPT_FILE" \
    ORCHESTRATOR_CODING_AGENT_RESUME_SESSION_ID="123e4567-e89b-12d3-a456-426614174000" \
    CLAUDE_ARGS_LOG="$TEST_ROOT/args.log" \
    CLAUDE_STDIN_LOG="$TEST_ROOT/stdin.log" \
    bash "$ADAPTER"
  [ "$status" -eq 0 ]
  grep -Fxq -- '--resume' "$TEST_ROOT/args.log"
  grep -Fxq '123e4567-e89b-12d3-a456-426614174000' "$TEST_ROOT/args.log"
  [ "$(cat "$TEST_ROOT/stdin.log")" = "$(cat "$PROMPT_FILE")" ]
}

@test "claude coding-agent adapter passes dangerous permission mode and prompt stdin" {
cat > "$BIN_DIR/claude" <<'SCRIPT'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$@" > "$CLAUDE_ARGS_LOG"
cat > "$CLAUDE_STDIN_LOG"
SCRIPT
  chmod +x "$BIN_DIR/claude"

  run env \
    PATH="$BIN_DIR:$PATH" \
    ORCHESTRATOR_PROMPT_FILE="$PROMPT_FILE" \
    ORCHESTRATOR_ACTIVE_POLICY_MODE=dangerous \
    CLAUDE_ARGS_LOG="$TEST_ROOT/args.log" \
    CLAUDE_STDIN_LOG="$TEST_ROOT/stdin.log" \
    bash "$ADAPTER"
  [ "$status" -eq 0 ]
  grep -Fxq -- '--print' "$TEST_ROOT/args.log"
  grep -Fxq -- '--verbose' "$TEST_ROOT/args.log"
  grep -Fxq -- '--output-format' "$TEST_ROOT/args.log"
  grep -Fxq 'stream-json' "$TEST_ROOT/args.log"
  grep -Fxq -- '--permission-mode' "$TEST_ROOT/args.log"
  grep -Fxq 'bypassPermissions' "$TEST_ROOT/args.log"
  [ "$(cat "$TEST_ROOT/stdin.log")" = "$(cat "$PROMPT_FILE")" ]
}

@test "claude coding-agent adapter passes model only on fresh launch" {
cat > "$BIN_DIR/claude" <<'SCRIPT'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$@" > "$CLAUDE_ARGS_LOG"
cat > "$CLAUDE_STDIN_LOG"
SCRIPT
  chmod +x "$BIN_DIR/claude"

  run env \
    PATH="$BIN_DIR:$PATH" \
    ORCHESTRATOR_PROMPT_FILE="$PROMPT_FILE" \
    ORCHESTRATOR_CODING_AGENT_MODEL=g8ldfish-test-model \
    CLAUDE_ARGS_LOG="$TEST_ROOT/args.log" \
    CLAUDE_STDIN_LOG="$TEST_ROOT/stdin.log" \
    bash "$ADAPTER"
  [ "$status" -eq 0 ]
  grep -Fxq -- '--model' "$TEST_ROOT/args.log"
  grep -Fxq 'g8ldfish-test-model' "$TEST_ROOT/args.log"
  ! grep -Fxq -- '--resume' "$TEST_ROOT/args.log"
  [ "$(cat "$TEST_ROOT/stdin.log")" = "$(cat "$PROMPT_FILE")" ]
}

@test "claude coding-agent adapter does not override model on resume" {
cat > "$BIN_DIR/claude" <<'SCRIPT'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$@" > "$CLAUDE_ARGS_LOG"
cat > "$CLAUDE_STDIN_LOG"
SCRIPT
  chmod +x "$BIN_DIR/claude"

  run env \
    PATH="$BIN_DIR:$PATH" \
    ORCHESTRATOR_PROMPT_FILE="$PROMPT_FILE" \
    ORCHESTRATOR_CODING_AGENT_RESUME_SESSION_ID="123e4567-e89b-12d3-a456-426614174000" \
    ORCHESTRATOR_CODING_AGENT_MODEL=g8ldfish-test-model \
    CLAUDE_ARGS_LOG="$TEST_ROOT/args.log" \
    CLAUDE_STDIN_LOG="$TEST_ROOT/stdin.log" \
    bash "$ADAPTER"
  [ "$status" -eq 0 ]
  grep -Fxq -- '--resume' "$TEST_ROOT/args.log"
  grep -Fxq '123e4567-e89b-12d3-a456-426614174000' "$TEST_ROOT/args.log"
  ! grep -Fxq -- '--model' "$TEST_ROOT/args.log"
  ! grep -Fxq 'g8ldfish-test-model' "$TEST_ROOT/args.log"
}
