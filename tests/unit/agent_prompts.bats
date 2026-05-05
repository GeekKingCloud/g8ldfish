#!/usr/bin/env bats

setup() {
  export ORCHESTRATOR_REPO="${ORCHESTRATOR_REPO:-$(cd "$BATS_TEST_DIRNAME/../.." && pwd -P)}"
  source "$ORCHESTRATOR_REPO/tests/helpers/setup.bash"
  setup_test_repo

  export RUN_ID=450
  export RUN_DIR="$ORCHESTRATOR_ROOT/runs/$RUN_ID"
  mkdir -p "$RUN_DIR/runtime/adapter" "$RUN_DIR/notes" "$RUN_DIR/scratchpad/ticket-12"

  cat > "$CONFIG_ROOT/project_context.md" <<'EOF'
# Project Context

Prompt fixture project context.
EOF

  cat > "$CONFIG_ROOT/spec.md" <<'EOF'
# Product Spec

Prompt fixture product spec.
EOF

  mkdir -p "$WORKER_ROOT/research"
  cat > "$WORKER_ROOT/research/summary.md" <<'EOF'
# Research

Prompt fixture research context.
EOF

  cat > "$CONFIG_ROOT/changelog.md" <<'EOF'
# Changelog

- Prompt fixture changelog entry.
EOF

  cat > "$WORKER_ROOT/lessons_learned.md" <<'EOF'
# Lessons

- Prompt fixture lesson.
EOF

  cat > "$RUN_DIR/runtime/adapter/worker-context.json" <<'JSON'
{"ok":true,"worker_notes":"Adapter runtime notes for prompt coverage.","env":{}}
JSON

  mkdir -p "$CONFIG_ROOT/adapters/ticket_managers"
  cat > "$CONFIG_ROOT/adapters/ticket_managers/stub.env" <<'EOF'
# Local service credentials
STUB_TOKEN="prompt-secret"
EOF

  cat > "$RUN_DIR/scratchpad/ticket-12/research.md" <<'EOF'
Research memory from another ticket.
EOF

  cat > "$TEST_ROOT/worker-ticket.json" <<'JSON'
{
  "id": "99",
  "title": "Prompt coverage ticket",
  "description": "Exercise worker prompt rendering.",
  "status": "Ready",
  "type": "Task",
  "priority": "P1",
  "size": "M",
  "disciplines": ["Core"],
  "accountable": [],
  "dependencies": [],
  "comments": [
    {
      "author": "operator",
      "text": "Please preserve the prompt contract sections.",
      "created_at": "2026-04-22T12:00:00Z"
    }
  ]
}
JSON

  cat > "$TEST_ROOT/review-ticket.json" <<'JSON'
{
  "id": "977",
  "title": "Review PR #12 comment #77",
  "description": "## Review Feedback\n\n- PR: #12\n- Comment ID: 77\n\n## Comment\n\nPlease rename the helper.",
  "status": "Ready",
  "type": "Review",
  "priority": "P1",
  "size": "S",
  "disciplines": ["review"],
  "accountable": [],
  "dependencies": [],
  "comments": []
}
JSON

  cat > "$TEST_ROOT/result.json" <<'JSON'
{
  "id": "99",
  "title": "Prompt coverage ticket",
  "attempt": 2,
  "commit_sha": "abc123",
  "summary": "Candidate implementation is ready for independent verification.",
  "recommended_next_step": "verify"
}
JSON

  cat > "$TEST_ROOT/spec-reevaluation.json" <<'JSON'
{
  "status": "not_accomplished",
  "goal_accomplished": false,
  "summary": "A browser proof gap remains.",
  "why_not": ["Browser proof is still missing."],
  "evidence": ["Independent verify remained blocked."],
  "pr_summary": "The core change landed, but the browser proof gap remains."
}
JSON
}

teardown() {
  teardown_test_repo
}

run_prompt_helper() {
  local command="$1"
  run env \
    ORCHESTRATOR_REPO="$ORCHESTRATOR_REPO" \
    PROJECT_ROOT="$PROJECT_ROOT" \
    TEST_ROOT="$TEST_ROOT" \
    RUN_ID="$RUN_ID" \
    RUN_DIR="$RUN_DIR" \
    COMMAND="$command" \
    "$(test_bash)" -c '
      set -euo pipefail
      source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
      _setup "$PROJECT_ROOT"
      _ensure_config
      _load_config
      export RUN_ID RUN_DIR
      eval "$COMMAND"
    '
}

@test "_write_worker_prompt includes progress markers, comments, scratchpad memory, and adapter notes" {
  run_prompt_helper '
    _write_worker_prompt "$TEST_ROOT/worker-ticket.json" "$TEST_ROOT/worker.prompt.md" "$TEST_ROOT/agent-changelog.md" "$TEST_ROOT/agent-lessons.md" "$TEST_ROOT/completion-report.json" 3 fresh "" implement
    cat "$TEST_ROOT/worker.prompt.md"
  '
  [ "$status" -eq 0 ]
  [[ "$output" == *"## Repository Instructions"* ]]
  [[ "$output" == *"every project-owned \`AGENTS.md\` file"* ]]
  [[ "$output" == *"## Ticket Comments"* ]]
  [[ "$output" == *"Please preserve the prompt contract sections."* ]]
  [[ "$output" == *"## Scratchpad Memory"* ]]
  [[ "$output" == *"Research memory from another ticket."* ]]
  [[ "$output" == *"Disposable temp/proof root: \`$RUN_DIR/tmp/99\`"* ]]
  [[ "$output" == *"Gradle user home: \`$RUN_DIR/tmp/99/gradle-home\`"* ]]
  [[ "$output" == *"Android user home: \`$RUN_DIR/tmp/99/android-home\`"* ]]
  [[ "$output" == *"Runtime lock directory: \`$ORCHESTRATOR_ROOT/runtime/locks\`"* ]]
  [[ "$output" == *"Use \`$RUN_DIR/tmp/99\` for disposable proof copies, generated caches, tool homes, logs, screenshots, and other throwaway verification artifacts."* ]]
  [[ "$output" == *"Goldfish has already set \`GRADLE_USER_HOME\` and \`ANDROID_USER_HOME\` to project-scoped directories under that temp/proof root; preserve those values for Android or Gradle commands."* ]]
  [[ "$output" == *"Goldfish schedules at most one target-runtime/proof ticket per batch."* ]]
  [[ "$output" == *"Do not create filesystem-root scratch paths such as \`C:\\ss...\`, \`/ss...\`, or drive-root Gradle/Android homes."* ]]
  [[ "$output" == *"treat those paths as stale examples and translate the workflow into the temp/proof root above."* ]]
  [[ "$output" == *"### Runtime Adapter Notes"* ]]
  [[ "$output" == *"Adapter runtime notes for prompt coverage."* ]]
  [[ "$output" == *"$WORKER_ROOT/lessons_learned.md"* ]]
  [[ "$output" == *"### Project Adapter Override Keys"* ]]
  [[ "$output" == *"STUB_TOKEN=<redacted>"* ]]
  [[ "$output" != *"prompt-secret"* ]]
  [[ "$output" != *"# Goldfish Pull Request Review Brief"* ]]
  [[ "$output" == *'[[orchestrator-progress]] {"type":"step","phase":"implement","status":"running","summary":"..."}'* ]]
}

@test "_write_worker_prompt appends review instructions only for review tickets" {
  run_prompt_helper '
    _write_worker_prompt "$TEST_ROOT/review-ticket.json" "$TEST_ROOT/review.prompt.md" "$TEST_ROOT/agent-changelog.md" "$TEST_ROOT/agent-lessons.md" "$TEST_ROOT/completion-report.json" 1 fresh "" implement
    cat "$TEST_ROOT/review.prompt.md"
  '
  [ "$status" -eq 0 ]
  [[ "$output" == *"# Goldfish Pull Request Review Brief"* ]]
  [[ "$output" == *"not a normal backlog ticket"* ]]
  [[ "$output" == *"Make the narrowest coherent change set that satisfies those actionable review concerns."* ]]
  [[ "$output" == *"## Project Context"* ]]
  [[ "$output" == *"Prompt fixture project context."* ]]
  [[ "$output" == *"## Project Context Metadata"* ]]
  [[ "$output" == *'"classification": "existing prototype"'* ]]
  [[ "$output" == *"## Product Spec"* ]]
  [[ "$output" == *"Prompt fixture product spec."* ]]
  [[ "$output" == *"### Runtime Adapter Notes"* ]]
  [[ "$output" == *"Adapter runtime notes for prompt coverage."* ]]
  [[ "$output" == *"# Completion Report Contract"* ]]
  [[ "$output" == *'[[orchestrator-progress]] {"type":"step","phase":"implement","status":"running","summary":"..."}'* ]]
}

@test "_write_worker_prompt omits binary and invalid UTF-8 scratchpad artifacts" {
  run_prompt_helper '
    printf "\211PNG\r\n\032\nbinary png bytes\n" > "$RUN_DIR/scratchpad/ticket-12/proof-after-analysis.png"
    printf "valid scratchpad note\n" > "$RUN_DIR/scratchpad/ticket-12/evidence.md"
    printf "invalid utf8: \377\n" > "$RUN_DIR/scratchpad/ticket-12/bad-note.md"
    _write_worker_prompt "$TEST_ROOT/worker-ticket.json" "$TEST_ROOT/worker.prompt.md" "$TEST_ROOT/agent-changelog.md" "$TEST_ROOT/agent-lessons.md" "$TEST_ROOT/completion-report.json" 3 fresh "" implement
    cat "$TEST_ROOT/worker.prompt.md"
  '
  [ "$status" -eq 0 ]
  [[ "$output" == *"valid scratchpad note"* ]]
  [[ "$output" == *'### `scratchpad/ticket-12/proof-after-analysis.png`'* ]]
  [[ "$output" == *'### `scratchpad/ticket-12/bad-note.md`'* ]]
  [[ "$output" == *"Binary artifact omitted from prompt. See file on disk."* ]]
  [[ "$output" == *"File size:"* ]]
  [[ "$output" != *"PNG"* ]]
  [[ "$output" != *"invalid utf8:"* ]]
}

@test "_write_worker_prompt feeds timeout lessons into fresh third retry" {
  cat >> "$WORKER_ROOT/lessons_learned.md" <<'EOF'

## Run 450 Ticket #99 - Prompt coverage ticket

- Timeout lesson from attempt 1.

## Run 450 Ticket #99 - Prompt coverage ticket

- Timeout lesson from attempt 2.
EOF

  cat > "$TEST_ROOT/timeout-result.json" <<'JSON'
{
  "id": "99",
  "title": "Prompt coverage ticket",
  "attempt": 2,
  "reason": "agent_timed_out",
  "summary": "Agent execution hit its time budget, completed timeout wrap-up, and left retry context.",
  "recommended_next_step": "retry_continue",
  "evidence": {
    "worker_timeout_retry_count": 1
  }
}
JSON

  run_prompt_helper '
    retry_mode="$(_worker_retry_mode_for_reason agent_timed_out 3)"
    test "$retry_mode" = fresh
    _write_worker_prompt "$TEST_ROOT/worker-ticket.json" "$TEST_ROOT/worker.prompt.md" "$TEST_ROOT/agent-changelog.md" "$TEST_ROOT/agent-lessons.md" "$TEST_ROOT/completion-report.json" 3 "$retry_mode" "$TEST_ROOT/timeout-result.json" implement
    cat "$TEST_ROOT/worker.prompt.md"
  '
  [ "$status" -eq 0 ]
  [[ "$output" == *"- Attempt: \`3\`"* ]]
  [[ "$output" == *"- Retry mode: \`fresh\`"* ]]
  [[ "$output" == *"Previous result summary: Agent execution hit its time budget, completed timeout wrap-up, and left retry context."* ]]
  [[ "$output" == *"Previous recommended next step: \`retry_continue\`"* ]]
  [[ "$output" == *"Timeout lesson from attempt 1."* ]]
  [[ "$output" == *"Timeout lesson from attempt 2."* ]]
}

@test "_write_verify_prompt pins the independent verification invariants" {
  run_prompt_helper '
    _write_verify_prompt "$TEST_ROOT/result.json" "$TEST_ROOT/verify.prompt.md" "$TEST_ROOT/verify-report.md"
    cat "$TEST_ROOT/verify.prompt.md"
  '
  [ "$status" -eq 0 ]
  [[ "$output" == *"without changing tracked source files"* ]]
  [[ "$output" == *"## Repository Instructions"* ]]
  [[ "$output" == *"## Candidate Result"* ]]
  [[ "$output" == *"## Progress Markers"* ]]
}

@test "work prompt builders all render the shared progress-marker contract" {
  run_prompt_helper "
    _write_worker_prompt \"$TEST_ROOT/worker-ticket.json\" \"$TEST_ROOT/worker.prompt.md\" \"$TEST_ROOT/agent-changelog.md\" \"$TEST_ROOT/agent-lessons.md\" \"$TEST_ROOT/completion-report.json\" 1 fresh \"\" implement
    _write_synthesis_prompt \"$TEST_ROOT/worker-ticket.json\" \"$TEST_ROOT/synthesis.prompt.md\" \"$TEST_ROOT/synthesis.md\"
    _write_verify_prompt \"$TEST_ROOT/result.json\" \"$TEST_ROOT/verify.prompt.md\" \"$TEST_ROOT/verify-report.md\"
    _write_spec_reevaluation_prompt \"$TEST_ROOT/reevaluate.prompt.md\" \"$TEST_ROOT/reevaluate.json\" \"$TEST_ROOT/reevaluate-report.md\" '[\"12\"]' '[\"14\"]' '[\"15\"]'
    _write_recovery_prompt \"$TEST_ROOT/recovery.prompt.md\" \"$TEST_ROOT/recovery.json\" \"$TEST_ROOT/recovery-plan.md\" \"$TEST_ROOT/spec-reevaluation.json\" '[\"12\"]' '[\"14\"]' '[\"15\"]'
    cat \"$TEST_ROOT/worker.prompt.md\"
    printf '\n---\n'
    cat \"$TEST_ROOT/synthesis.prompt.md\"
    printf '\n---\n'
    cat \"$TEST_ROOT/verify.prompt.md\"
    printf '\n---\n'
    cat \"$TEST_ROOT/reevaluate.prompt.md\"
    printf '\n---\n'
    cat \"$TEST_ROOT/recovery.prompt.md\"
  "
  [ "$status" -eq 0 ]
  [[ "$output" == *'"phase":"implement"'* ]]
  [[ "$output" == *'"phase":"synthesize"'* ]]
  [[ "$output" == *'"phase":"verify"'* ]]
  [[ "$output" == *'"phase":"reevaluate"'* ]]
  [[ "$output" == *'"phase":"recover"'* ]]
  [ "$(grep -o '## Repository Instructions' <<< "$output" | wc -l | tr -d ' ')" -eq 5 ]
  [[ "$output" != *"__PHASE__"* ]]
}

@test "_write_recovery_prompt pins the recovery JSON and report contracts" {
  run_prompt_helper "
    _write_recovery_prompt \"$TEST_ROOT/recovery.prompt.md\" \"$TEST_ROOT/recovery.json\" \"$TEST_ROOT/recovery-plan.md\" \"$TEST_ROOT/spec-reevaluation.json\" '[\"12\"]' '[\"14\"]' '[\"15\"]'
    cat \"$TEST_ROOT/recovery.prompt.md\"
  "
  [ "$status" -eq 0 ]
  [[ "$output" == *"spawn_recovery|manual_review_required|not_needed"* ]]
  [[ "$output" == *"# Recovery Plan"* ]]
  [[ "$output" == *"## Outcome"* ]]
  [[ "$output" == *"## Repairs"* ]]
}
