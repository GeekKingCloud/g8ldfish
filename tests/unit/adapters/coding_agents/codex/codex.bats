#!/usr/bin/env bats

setup() {
  G8LDFISH_REPO="${G8LDFISH_REPO:-$(cd "$BATS_TEST_DIRNAME/../../../../.." && pwd -P)}"
  ADAPTER="$G8LDFISH_REPO/adapters/coding_agents/codex/adapter.sh"
  CLASSIFIER="$G8LDFISH_REPO/adapters/coding_agents/codex/failure_classifier.sh"
  TEST_ROOT="$(mktemp -d)"
  PROMPT_FILE="$BATS_TEST_DIRNAME/../prompt.md"
  BIN_DIR="$TEST_ROOT/bin"
  mkdir -p "$BIN_DIR"
}

@test "codex failure classifier normalizes structured access failures" {
  run bash -c 'printf "%s\n" '"'"'{"type":"turn.failed","error":{"message":"Usage limit reached"}}'"'"' | bash "$1"' _ "$CLASSIFIER"
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | jq -r '.reason')" = "coding_agent_unavailable" ]
  [ "$(printf '%s\n' "$output" | jq -r '.message')" = "Usage limit reached" ]
}

@test "codex failure classifier ignores unrelated structured failures" {
  run bash -c 'printf "%s\n" '"'"'{"type":"turn.failed","error":{"message":"Project test failed"}}'"'"' | bash "$1"' _ "$CLASSIFIER"
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | jq -r '.reason')" = "agent_failed" ]
}

@test "codex failure classifier normalizes authentication failures" {
  run bash -c 'printf "%s\n" '"'"'{"type":"error","message":"Invalid API key"}'"'"' | bash "$1"' _ "$CLASSIFIER"
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | jq -r '.reason')" = "coding_agent_unavailable" ]
}

teardown() {
  [[ -n "${TEST_ROOT:-}" ]] && rm -rf "$TEST_ROOT"
}

@test "codex coding-agent adapter reports managed JSON-stream capabilities" {
  run env ORCHESTRATOR_LAUNCHER_SELF_TEST=1 bash "$ADAPTER"
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | jq -r '.managed')" = "true" ]
  [ "$(printf '%s\n' "$output" | jq -r '.json_stream')" = "true" ]
  [ "$(printf '%s\n' "$output" | jq -r '.session_resume')" = "true" ]
  [ "$(printf '%s\n' "$output" | jq -r '.read_only_containment')" = "true" ]
  [ "$(printf '%s\n' "$output" | jq -r '.read_only_containment_kind')" = "codex_isolated_home_read_only_sandbox" ]
  [ "$(printf '%s\n' "$output" | jq -r '.read_only_attestation.isolated_home_contents')" = "auth_only" ]
  [ "$(printf '%s\n' "$output" | jq -r '.read_only_attestation.project_trust_state')" = "false" ]
  [ "$(printf '%s\n' "$output" | jq -r '.read_only_attestation.effective_command | index("--ignore-user-config") != null')" = "true" ]
  [ "$(printf '%s\n' "$output" | jq -r '.read_only_attestation.effective_command | index("--ignore-rules") != null')" = "true" ]
  [ "$(printf '%s\n' "$output" | jq -r '.read_only_attestation.effective_command | index("--ephemeral") != null')" = "true" ]
  [ "$(printf '%s\n' "$output" | jq -r '.read_only_attestation.effective_command | index("CODEX_HOME=<isolated-auth-only-home>") != null')" = "true" ]
}

@test "codex capability attestation fails closed when the effective command loses an isolation flag" {
  local mutated_root="$TEST_ROOT/mutated/adapters/coding_agents"

  mkdir -p "$mutated_root/codex"
  cp "$G8LDFISH_REPO/adapters/coding_agents/coding_agent_boot.sh" "$mutated_root/coding_agent_boot.sh"
  sed '/^    --ignore-rules$/d' "$ADAPTER" > "$mutated_root/codex/adapter.sh"

  run env ORCHESTRATOR_LAUNCHER_SELF_TEST=1 bash "$mutated_root/codex/adapter.sh"

  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | jq -r '.read_only_containment')" = "false" ]
  [ "$(printf '%s\n' "$output" | jq -r '.read_only_containment_kind')" = "none" ]
}

@test "codex final review uses an auth-only home, isolation flags, and coordinator-captured output" {
  mkdir -p "$TEST_ROOT/source-codex-home" "$TEST_ROOT/codex-temp"
  printf '{"tokens":{"access_token":"test-fixture"}}\n' > "$TEST_ROOT/source-codex-home/auth.json"
cat > "$BIN_DIR/codex" <<'SCRIPT'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$@" > "$CODEX_ARGS_LOG"
printf '%s\n' "$CODEX_HOME" > "$CODEX_HOME_LOG"
for entry in "$CODEX_HOME"/*; do
  [[ -e "$entry" ]] && basename "$entry"
done | LC_ALL=C sort > "$CODEX_HOME_CONTENTS_LOG"
cat > "$CODEX_STDIN_LOG"
SCRIPT
  chmod +x "$BIN_DIR/codex"

  run env \
    PATH="$BIN_DIR:$PATH" \
    ORCHESTRATOR_PROMPT_FILE="$PROMPT_FILE" \
    ORCHESTRATOR_EXECUTION_PHASE=reevaluate \
    ORCHESTRATOR_CODING_AGENT_MODEL=review-model \
    ORCHESTRATOR_REEVALUATION_JSON_FILE="$TEST_ROOT/reevaluation.json" \
    ORCHESTRATOR_TEMP_ROOT="$TEST_ROOT/codex-temp" \
    CODEX_HOME="$TEST_ROOT/source-codex-home" \
    CODEX_ARGS_LOG="$TEST_ROOT/args.log" \
    CODEX_HOME_LOG="$TEST_ROOT/home.log" \
    CODEX_HOME_CONTENTS_LOG="$TEST_ROOT/home-contents.log" \
    CODEX_STDIN_LOG="$TEST_ROOT/stdin.log" \
    bash "$ADAPTER"
  [ "$status" -eq 0 ]
  grep -Fxq -- '--sandbox' "$TEST_ROOT/args.log"
  grep -A1 -Fx -- '--model' "$TEST_ROOT/args.log" | grep -Fxq 'review-model'
  grep -Fxq -- 'read-only' "$TEST_ROOT/args.log"
  grep -Fxq -- '--ephemeral' "$TEST_ROOT/args.log"
  grep -Fxq -- '--ignore-user-config' "$TEST_ROOT/args.log"
  grep -Fxq -- '--ignore-rules' "$TEST_ROOT/args.log"
  grep -Fxq -- '--output-last-message' "$TEST_ROOT/args.log"
  grep -Fxq -- "$TEST_ROOT/reevaluation.json" "$TEST_ROOT/args.log"
  ! grep -Fxq -- '--add-dir' "$TEST_ROOT/args.log"
  ! grep -Fxq -- '--dangerously-bypass-approvals-and-sandbox' "$TEST_ROOT/args.log"
  ! grep -Fxq -- '--disable' "$TEST_ROOT/args.log"
  [ "$(cat "$TEST_ROOT/home.log")" != "$TEST_ROOT/source-codex-home" ]
  [ "$(cat "$TEST_ROOT/home-contents.log")" = "auth.json" ]
  [ ! -e "$(cat "$TEST_ROOT/home.log")" ]
}

@test "codex coding-agent adapter passes dangerous policy flag and prompt stdin" {
cat > "$BIN_DIR/codex" <<'SCRIPT'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$@" > "$CODEX_ARGS_LOG"
cat > "$CODEX_STDIN_LOG"
SCRIPT
  chmod +x "$BIN_DIR/codex"

  run env \
    PATH="$BIN_DIR:$PATH" \
    ORCHESTRATOR_PROMPT_FILE="$PROMPT_FILE" \
    ORCHESTRATOR_ACTIVE_POLICY_MODE=dangerous \
    CODEX_ARGS_LOG="$TEST_ROOT/args.log" \
    CODEX_STDIN_LOG="$TEST_ROOT/stdin.log" \
    bash "$ADAPTER"
  [ "$status" -eq 0 ]
  grep -Fxq -- '--dangerously-bypass-approvals-and-sandbox' "$TEST_ROOT/args.log"
  grep -Fxq -- '--ignore-rules' "$TEST_ROOT/args.log"
  grep -Fxq -- '--json' "$TEST_ROOT/args.log"
  [ "$(cat "$TEST_ROOT/stdin.log")" = "$(cat "$PROMPT_FILE")" ]
}

@test "codex coding-agent adapter does not elevate adapter operations" {
cat > "$BIN_DIR/codex" <<'SCRIPT'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$@" > "$CODEX_ARGS_LOG"
cat > "$CODEX_STDIN_LOG"
SCRIPT
  chmod +x "$BIN_DIR/codex"

  run env \
    PATH="$BIN_DIR:$PATH" \
    ORCHESTRATOR_PROMPT_FILE="$PROMPT_FILE" \
    ORCHESTRATOR_EXECUTION_PHASE=adapter \
    CODEX_ARGS_LOG="$TEST_ROOT/args.log" \
    CODEX_STDIN_LOG="$TEST_ROOT/stdin.log" \
    bash "$ADAPTER"
  [ "$status" -eq 0 ]
  [[ "$(cat "$TEST_ROOT/args.log")" != *--dangerously-bypass-approvals-and-sandbox* ]]
  [[ "$(cat "$TEST_ROOT/args.log")" != *--ignore-rules* ]]
  grep -Fxq -- workspace-write "$TEST_ROOT/args.log"
  [ "$(cat "$TEST_ROOT/stdin.log")" = "$(cat "$PROMPT_FILE")" ]
}

@test "codex coding-agent adapter grants approval-aware workers writable report directories" {
cat > "$BIN_DIR/codex" <<'SCRIPT'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$@" > "$CODEX_ARGS_LOG"
cat > "$CODEX_STDIN_LOG"
SCRIPT
  chmod +x "$BIN_DIR/codex"

  run env \
    PATH="$BIN_DIR:$PATH" \
    ORCHESTRATOR_PROMPT_FILE="$PROMPT_FILE" \
    ORCHESTRATOR_RUN_DIR="$TEST_ROOT/run-001" \
    ORCHESTRATOR_REQUESTS_DIR="$TEST_ROOT/run-001/requests" \
    ORCHESTRATOR_TEMP_ROOT="$TEST_ROOT/run-001/tmp/1" \
    ORCHESTRATOR_TICKET_SCRATCHPAD_DIR="$TEST_ROOT/run-001/scratchpad/ticket-1" \
    ORCHESTRATOR_AGENT_CHANGELOG_FILE="$TEST_ROOT/worker/temp/001-1_CHANGELOG.md" \
    ORCHESTRATOR_AGENT_LESSONS_FILE="$TEST_ROOT/worker/temp/001-1_LESSONS_LEARNED.md" \
    ORCHESTRATOR_COMPLETION_REPORT_FILE="$TEST_ROOT/run-001/notes/1.attempt-1.completion.json" \
    ORCHESTRATOR_AGENT_TASK_OUTPUT_FILE="$TEST_ROOT/run-001/agent-tasks/output.json" \
    ORCHESTRATOR_VERIFY_REPORT_FILE="$TEST_ROOT/run-001/verification/report.json" \
    ORCHESTRATOR_SYNTHESIS_FILE="$TEST_ROOT/run-001/scratchpad/synthesis.md" \
    CODEX_ARGS_LOG="$TEST_ROOT/args.log" \
    CODEX_STDIN_LOG="$TEST_ROOT/stdin.log" \
    bash "$ADAPTER"
  [ "$status" -eq 0 ]
  grep -Fxq -- '--sandbox' "$TEST_ROOT/args.log"
  grep -Fxq -- 'workspace-write' "$TEST_ROOT/args.log"
  grep -Fxq -- '--add-dir' "$TEST_ROOT/args.log"
  ! grep -Fxq "$TEST_ROOT/run-001" "$TEST_ROOT/args.log"
  grep -Fxq "$TEST_ROOT/run-001/requests" "$TEST_ROOT/args.log"
  grep -Fxq "$TEST_ROOT/run-001/tmp/1" "$TEST_ROOT/args.log"
  grep -Fxq "$TEST_ROOT/run-001/scratchpad/ticket-1" "$TEST_ROOT/args.log"
  grep -Fxq "$TEST_ROOT/worker/temp" "$TEST_ROOT/args.log"
  grep -Fxq "$TEST_ROOT/run-001/notes" "$TEST_ROOT/args.log"
  grep -Fxq "$TEST_ROOT/run-001/agent-tasks" "$TEST_ROOT/args.log"
  grep -Fxq "$TEST_ROOT/run-001/verification" "$TEST_ROOT/args.log"
  grep -Fxq "$TEST_ROOT/run-001/scratchpad" "$TEST_ROOT/args.log"
  ! grep -Fxq -- '--dangerously-bypass-approvals-and-sandbox' "$TEST_ROOT/args.log"
  [ "$(cat "$TEST_ROOT/stdin.log")" = "$(cat "$PROMPT_FILE")" ]
}

@test "codex coding-agent adapter rejects a symlinked writable directory" {
  mkdir -p "$TEST_ROOT/external-write-target"
  ln -s "$TEST_ROOT/external-write-target" "$TEST_ROOT/linked-requests" 2>/dev/null \
    || skip "symlink creation is unavailable"
  [[ -L "$TEST_ROOT/linked-requests" ]] || skip "symlink creation is unavailable"
  cat > "$BIN_DIR/codex" <<'SCRIPT'
#!/usr/bin/env bash
printf 'called\n' > "$TEST_ROOT/codex-called"
SCRIPT
  chmod +x "$BIN_DIR/codex"

  run env \
    PATH="$BIN_DIR:$PATH" \
    ORCHESTRATOR_PROMPT_FILE="$PROMPT_FILE" \
    ORCHESTRATOR_REQUESTS_DIR="$TEST_ROOT/linked-requests" \
    bash "$ADAPTER"

  [ "$status" -ne 0 ]
  [[ "$output" == *"symbolic-link Codex writable directory"* ]]
  [ ! -e "$TEST_ROOT/codex-called" ]
}

@test "codex coding-agent adapter rejects a symlinked writable ancestor" {
  mkdir -p "$TEST_ROOT/run-root" "$TEST_ROOT/external-write-target"
  ln -s "$TEST_ROOT/external-write-target" "$TEST_ROOT/run-root/linked" 2>/dev/null \
    || skip "symlink creation is unavailable"
  [[ -L "$TEST_ROOT/run-root/linked" ]] || skip "symlink creation is unavailable"
  cat > "$BIN_DIR/codex" <<'SCRIPT'
#!/usr/bin/env bash
printf 'called\n' > "$TEST_ROOT/codex-called"
SCRIPT
  chmod +x "$BIN_DIR/codex"

  run env \
    PATH="$BIN_DIR:$PATH" \
    ORCHESTRATOR_PROMPT_FILE="$PROMPT_FILE" \
    ORCHESTRATOR_RUN_DIR="$TEST_ROOT/run-root" \
    ORCHESTRATOR_REQUESTS_DIR="$TEST_ROOT/run-root/linked/nested" \
    bash "$ADAPTER"

  [ "$status" -ne 0 ]
  [[ "$output" == *"escapes its trusted root"* ]]
  [ ! -e "$TEST_ROOT/codex-called" ]
}

@test "codex coding-agent adapter passes model only on fresh launch" {
cat > "$BIN_DIR/codex" <<'SCRIPT'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$@" > "$CODEX_ARGS_LOG"
cat > "$CODEX_STDIN_LOG"
SCRIPT
  chmod +x "$BIN_DIR/codex"

  run env \
    PATH="$BIN_DIR:$PATH" \
    ORCHESTRATOR_PROMPT_FILE="$PROMPT_FILE" \
    ORCHESTRATOR_CODING_AGENT_MODEL=g8ldfish-test-model \
    CODEX_ARGS_LOG="$TEST_ROOT/args.log" \
    CODEX_STDIN_LOG="$TEST_ROOT/stdin.log" \
    bash "$ADAPTER"
  [ "$status" -eq 0 ]
  grep -Fxq -- '--model' "$TEST_ROOT/args.log"
  grep -Fxq 'g8ldfish-test-model' "$TEST_ROOT/args.log"
  ! grep -Fxq -- 'resume' "$TEST_ROOT/args.log"
  [ "$(cat "$TEST_ROOT/stdin.log")" = "$(cat "$PROMPT_FILE")" ]
}

@test "codex coding-agent adapter does not override model on resume" {
cat > "$BIN_DIR/codex" <<'SCRIPT'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$@" > "$CODEX_ARGS_LOG"
cat > "$CODEX_STDIN_LOG"
SCRIPT
  chmod +x "$BIN_DIR/codex"

  run env \
    PATH="$BIN_DIR:$PATH" \
    ORCHESTRATOR_PROMPT_FILE="$PROMPT_FILE" \
    ORCHESTRATOR_CODING_AGENT_RESUME_SESSION_ID="123e4567-e89b-12d3-a456-426614174000" \
    ORCHESTRATOR_CODING_AGENT_MODEL=g8ldfish-test-model \
    CODEX_ARGS_LOG="$TEST_ROOT/args.log" \
    CODEX_STDIN_LOG="$TEST_ROOT/stdin.log" \
    bash -c 'printf "wrap-up prompt" | bash "$1"' _ "$ADAPTER"
  [ "$status" -eq 0 ]
  [[ "$(cat "$TEST_ROOT/args.log")" != *--color* ]]
  [[ "$(cat "$TEST_ROOT/args.log")" == *$'--sandbox\nworkspace-write\nresume'* ]]
  grep -Fxq -- 'resume' "$TEST_ROOT/args.log"
  grep -Fxq '123e4567-e89b-12d3-a456-426614174000' "$TEST_ROOT/args.log"
  ! grep -Fxq -- '--model' "$TEST_ROOT/args.log"
  ! grep -Fxq 'g8ldfish-test-model' "$TEST_ROOT/args.log"
  [ "$(cat "$TEST_ROOT/stdin.log")" = "wrap-up prompt" ]
}

@test "codex coding-agent adapter filters benign session persistence stderr only" {
  cat > "$BIN_DIR/codex" <<'SCRIPT'
#!/usr/bin/env bash
set -euo pipefail
printf '{"event":"thread.completed"}\n'
printf '2026-04-29T07:23:45.625932Z ERROR codex_core::session: failed to record rollout items: thread 019dd812-942e-7a20-8f04-d83359dda238 not found\n' >&2
printf 'real codex stderr diagnostic\n' >&2
SCRIPT
  chmod +x "$BIN_DIR/codex"

  run env \
    PATH="$BIN_DIR:$PATH" \
    ORCHESTRATOR_PROMPT_FILE="$PROMPT_FILE" \
    bash -c 'bash "$1" > "$2/stdout.log" 2> "$2/stderr.log"' _ "$ADAPTER" "$TEST_ROOT"

  [ "$status" -eq 0 ]
  grep -q '"event":"thread.completed"' "$TEST_ROOT/stdout.log"
  grep -q 'real codex stderr diagnostic' "$TEST_ROOT/stderr.log"
  ! grep -q 'failed to record rollout items' "$TEST_ROOT/stderr.log"
}

@test "codex coding-agent adapter cleans up private stderr FIFO directory" {
  cat > "$BIN_DIR/codex" <<'SCRIPT'
#!/usr/bin/env bash
set -euo pipefail
printf '{"event":"thread.completed"}\n'
printf 'codex diagnostic\n' >&2
SCRIPT
  chmod +x "$BIN_DIR/codex"
  mkdir -p "$TEST_ROOT/codex-temp"

  run env \
    PATH="$BIN_DIR:$PATH" \
    ORCHESTRATOR_PROMPT_FILE="$PROMPT_FILE" \
    ORCHESTRATOR_TEMP_ROOT="$TEST_ROOT/codex-temp" \
    bash "$ADAPTER"

  [ "$status" -eq 0 ]
  [ -z "$(find "$TEST_ROOT/codex-temp" -mindepth 1 -maxdepth 1 -type d -name 'g8ldfish-codex-stderr.*' -print -quit)" ]
}
