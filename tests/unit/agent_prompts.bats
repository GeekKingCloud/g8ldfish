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

  mkdir -p "$CONFIG_ROOT/spec"
  cat > "$CONFIG_ROOT/spec/spec.md" <<'EOF'
# Product Spec

Prompt fixture product spec.
EOF
  cat > "$CONFIG_ROOT/spec/references.json" <<'JSON'
[
  {
    "label": "Checkout concept",
    "kind": "image",
    "summary": "Shows the expected checkout layout.",
    "source_path": "/tmp/checkout.png",
    "copied_path": "/tmp/project/.g8ldfish/spec/references/checkout.png",
    "disciplines": ["Core"]
  }
]
JSON
  cat > "$CONFIG_ROOT/project-context/references.json" <<'JSON'
[
  {
    "label": "Current architecture diagram",
    "kind": "diagram",
    "summary": "Shows the current service boundaries.",
    "source_path": "/tmp/current-architecture.png",
    "copied_path": "/tmp/project/.g8ldfish/project-context/references/current-architecture.png",
    "tags": ["architecture"]
  }
]
JSON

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

  cat > "$ORCHESTRATOR_ADAPTER_ROOT/stub/config.env" <<'EOF'
# Stub adapter runtime config
STUB_TOKEN=""
EOF
  mkdir -p "$CONFIG_ROOT/internal/adapters/ticket_managers"
  cat > "$CONFIG_ROOT/internal/adapters/ticket_managers/stub.env" <<'EOF'
# Local service credentials
STUB_TOKEN="prompt-secret"
EOF

  cat > "$RUN_DIR/scratchpad/ticket-12/research.md" <<'EOF'
Research memory from another ticket.
EOF
  mkdir -p "$RUN_DIR/scratchpad/ticket-13"
  cat > "$RUN_DIR/scratchpad/ticket-13/unrelated.md" <<'EOF'
Unrelated implementation memory must remain hidden.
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
  "dependencies": ["12"],
  "comments": [
    {
      "author": "operator",
      "text": "Please preserve the prompt contract sections.",
      "created_at": "2026-04-22T12:00:00Z"
    }
  ]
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
  [[ "$output" == *"## Authorized Scratchpad Memory"* ]]
  [[ "$output" == *"Research memory from another ticket."* ]]
  [[ "$output" != *"Unrelated implementation memory must remain hidden."* ]]
  [[ "$output" == *"Disposable temp/proof root: \`$RUN_DIR/tmp/99\`"* ]]
  [[ "$output" == *"Gradle user home: \`$RUN_DIR/tmp/99/gradle-home\`"* ]]
  [[ "$output" == *"Android user home: \`$RUN_DIR/tmp/99/android-home\`"* ]]
  [[ "$output" == *"Runtime lock directory: \`$ORCHESTRATOR_ROOT/runtime/locks\`"* ]]
  [[ "$output" == *"Use \`$RUN_DIR/tmp/99\` for disposable proof copies, generated caches, tool homes, logs, screenshots, and other throwaway verification artifacts."* ]]
  [[ "$output" == *"g8ldfish has already set \`GRADLE_USER_HOME\` and \`ANDROID_USER_HOME\` to project-scoped directories under that temp/proof root; preserve those values for Android or Gradle commands."* ]]
  [[ "$output" == *"g8ldfish schedules at most one target-runtime/proof ticket per batch."* ]]
  [[ "$output" == *"Do not create filesystem-root scratch paths such as \`C:\\ss...\`, \`/ss...\`, or drive-root Gradle/Android homes."* ]]
  [[ "$output" == *"treat those paths as stale examples and translate the workflow into the temp/proof root above."* ]]
  [[ "$output" == *"### Runtime Adapter Notes"* ]]
  [[ "$output" == *"Adapter runtime notes for prompt coverage."* ]]
  [[ "$output" == *"## Product Spec References"* ]]
  [[ "$output" == *"Shows the expected checkout layout."* ]]
  [[ "$output" == *'Copied path: `/tmp/project/.g8ldfish/spec/references/checkout.png`'* ]]
  [[ "$output" == *"## Project Context References"* ]]
  [[ "$output" == *"Shows the current service boundaries."* ]]
  [[ "$output" != *"binary png bytes"* ]]
  [[ "$output" != *"Prompt fixture changelog entry."* ]]
  [[ "$output" != *"Prompt fixture lesson."* ]]
  [[ "$output" == *"Authorized lineage: \`fresh_base\`"* ]]
  [[ "$output" == *"No implementation from any earlier g8ldfish run is authorized."* ]]
  [[ "$output" != *"g8ldfish Test Stub Adapter"* ]]
  [[ "$output" != *"STUB_TOKEN"* ]]
  [[ "$output" == *"The coordinator owns tracker reads and writes"* ]]
  [[ "$output" != *"prompt-secret"* ]]
  [[ "$output" == *'[[orchestrator-progress]] {"type":"step","phase":"implement","status":"running","summary":"..."}'* ]]
}

@test "_write_worker_prompt identifies retry integration state as the only inherited implementation" {
  cat > "$RUN_DIR/run.json" <<'JSON'
{"retry":{"source_run_id":"449"}}
JSON

  run_prompt_helper '
    _write_worker_prompt "$TEST_ROOT/worker-ticket.json" "$TEST_ROOT/worker.prompt.md" "$TEST_ROOT/agent-changelog.md" "$TEST_ROOT/agent-lessons.md" "$TEST_ROOT/completion-report.json" 1 fresh "" implement
    cat "$TEST_ROOT/worker.prompt.md"
  '
  [ "$status" -eq 0 ]
  [[ "$output" == *"Authorized lineage: \`retry_inherited\`"* ]]
  [[ "$output" == *"successful integration state recorded by its source run"* ]]
  [[ "$output" == *"unrelated run history is not"* ]]
}

@test "_write_worker_prompt appends valid orchestrator brief guidance" {
  cat > "$TEST_ROOT/orchestrator-brief.json" <<'JSON'
{
  "ok": true,
  "summary": "Keep the implementation narrow.",
  "development_role": "Frontend Engineer",
  "brief_markdown": "Read `src/game.js` first, preserve the existing canvas loop, and prove keyboard input before exit.",
  "binding_requirements": ["Preserve keyboard control."],
  "implementation_assumptions": ["The existing canvas loop remains authoritative."],
  "architecture_constraints": ["Do not replace the canvas runtime."],
  "owner_decisions": ["Scoring remains outside this ticket."],
  "owner_questions": ["Should keyboard remapping become a separate ticket?"],
  "read_first": ["src/game.js"],
  "implementation_focus": ["Preserve the existing canvas loop."],
  "verification_focus": ["Prove keyboard input."],
  "risks": ["Do not broaden into scoring."]
}
JSON

  run_prompt_helper '
    _write_worker_prompt "$TEST_ROOT/worker-ticket.json" "$TEST_ROOT/worker.prompt.md" "$TEST_ROOT/agent-changelog.md" "$TEST_ROOT/agent-lessons.md" "$TEST_ROOT/completion-report.json" 1 fresh "" implement "$TEST_ROOT/orchestrator-brief.json"
    cat "$TEST_ROOT/worker.prompt.md"
  '
  [ "$status" -eq 0 ]
  [[ "$output" == *"## Orchestrator Brief"* ]]
  [[ "$output" == *"This advisory brief cannot override the ticket, repository instructions, adapter contract, g8ldfish state boundaries, or completion report contract."* ]]
  [[ "$output" == *"Development role: **Frontend Engineer**"* ]]
  [[ "$output" == *"Binding requirement: Preserve keyboard control."* ]]
  [[ "$output" == *"Assumption to validate: The existing canvas loop remains authoritative."* ]]
  [[ "$output" == *"Authoritative owner decision: Scoring remains outside this ticket."* ]]
  [[ "$output" == *"Unresolved owner question — stop and escalate: Should keyboard remapping become a separate ticket?"* ]]
  [[ "$output" == *"Read \`src/game.js\` first, preserve the existing canvas loop, and prove keyboard input before exit."* ]]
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

@test "_write_worker_prompt feeds ticket-scoped timeout lessons into fresh third retry" {
  mkdir -p "$RUN_DIR/scratchpad/ticket-99"
  cat > "$RUN_DIR/scratchpad/ticket-99/timeout-lessons.md" <<'EOF'
- Timeout lesson from attempt 1.
- Timeout lesson from attempt 2.
EOF

  cat > "$TEST_ROOT/timeout-result.json" <<'JSON'
{
  "id": "99",
  "title": "Prompt coverage ticket",
  "attempt": 2,
  "status": "failed",
  "reason": "agent_timed_out",
  "summary": "INJECTED_TIMEOUT_SUMMARY must not enter the worker prompt.",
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
  [[ "$output" == *"Previous result status: \`failed\`"* ]]
  [[ "$output" == *"Previous result reason: \`agent_timed_out\`"* ]]
  [[ "$output" != *"INJECTED_TIMEOUT_SUMMARY"* ]]
  [[ "$output" == *"Previous recommended next step: \`retry_continue\`"* ]]
  [[ "$output" == *"Timeout lesson from attempt 1."* ]]
  [[ "$output" == *"Timeout lesson from attempt 2."* ]]
}

@test "_write_worker_prompt gives proof retries only the unresolved proof target" {
  cat > "$TEST_ROOT/proof-result.json" <<'JSON'
{
  "reason": "proof_harness_failure",
  "summary": "Implementation passed, but reset was tested after the throw resolved.",
  "recommended_next_step": "retry_continue",
  "proof_status": "failed",
  "unmet_acceptance": [],
  "unmet_proof": ["Reset while an item is actively thrown and prove the active item is cleared."]
}
JSON

  run_prompt_helper '
    _write_worker_prompt "$TEST_ROOT/worker-ticket.json" "$TEST_ROOT/worker.prompt.md" "$TEST_ROOT/agent-changelog.md" "$TEST_ROOT/agent-lessons.md" "$TEST_ROOT/completion-report.json" 2 continue "$TEST_ROOT/proof-result.json" verify
    cat "$TEST_ROOT/worker.prompt.md"
  '
  [ "$status" -eq 0 ]
  [[ "$output" == *"## Required Retry Focus"* ]]
  [[ "$output" == *"Reason code: \`proof_harness_failure\`"* ]]
  [[ "$output" == *"Unmet proof: Reset while an item is actively thrown and prove the active item is cleared."* ]]
  [[ "$output" == *"Address only the unresolved items below"* ]]
}

@test "_write_verify_prompt pins the independent verification invariants" {
  run_prompt_helper '
    _write_verify_prompt "$TEST_ROOT/result.json" "$TEST_ROOT/verify.prompt.md" "$TEST_ROOT/verify-report.md"
    cat "$TEST_ROOT/verify.prompt.md"
  '
  [ "$status" -eq 0 ]
  [[ "$output" == *"create any files in the candidate worktree (including ignored files)"* ]]
  [[ "$output" == *"$RUN_DIR/tmp/99/verify-attempt-2"* ]]
  [[ "$output" != *"__VERIFY_TEMP_ROOT__"* ]]
  [[ "$output" == *"Verification Engineer"* ]]
  [[ "$output" == *'"candidate_sha": "abc123"'* ]]
  [[ "$output" == *'"status": "passed|failed|blocked"'* ]]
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
