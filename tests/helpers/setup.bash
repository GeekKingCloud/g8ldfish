# setup.bash — shared Bats fixture helpers for g8ldfish unit tests

# ── Temporary Roots ───────────────────────────────────────────────────────────
setup_temp_test_root() {
  export TEST_ROOT="${TEST_ROOT:-$(mktemp -d)}"
}

teardown_temp_test_root() {
  [[ -n "${TEST_ROOT:-}" ]] && rm -rf "$TEST_ROOT"
}

# ── Mock Command Path ─────────────────────────────────────────────────────────
# Tests put fake commands first on PATH instead of modifying project config.
setup_mock_command_path() {
  export TEST_ORIGINAL_PATH="${TEST_ORIGINAL_PATH:-$PATH}"
  export TEST_BIN_ROOT="${TEST_BIN_ROOT:-$TEST_ROOT/mockbin}"
  mkdir -p "$TEST_BIN_ROOT"
  export PATH="$TEST_BIN_ROOT:$TEST_ORIGINAL_PATH"
}

test_bash() {
  printf '%s\n' "${BASH:-bash}"
}

run_test_bash() {
  run "$(test_bash)" -c "$@"
}

write_mock_command() {
  local name="$1"
  cat > "$TEST_BIN_ROOT/$name"
  chmod +x "$TEST_BIN_ROOT/$name"
}

# ── Cross-Shell Path Normalization ────────────────────────────────────────────
normalize_logged_path() {
  local path="${1:-}"
  [[ -n "$path" ]] || {
    printf '\n'
    return 0
  }

  if command -v cygpath > /dev/null 2>&1; then
    cygpath -m "$path"
  else
    (
      cd "$(dirname "$path")" 2>/dev/null && printf '%s/%s\n' "$(pwd -P)" "$(basename "$path")"
    ) || printf '%s\n' "$path"
  fi
}

# ── Uninstall Confirmation Control ────────────────────────────────────────────
set_uninstall_confirmation_response() {
  export G8LDFISH_UNINSTALL_CONFIRM_RESPONSE="$1"
}

clear_uninstall_confirmation_response() {
  unset G8LDFISH_UNINSTALL_CONFIRM_RESPONSE
}

# ── Fixture Project Bootstrap ─────────────────────────────────────────────────
# The default fixture is a real git project with g8ldfish initialized against stub
# ticket-manager and coding-agent adapters. Individual tests can replace the
# worker body while preserving the same project/runtime layout.
setup_test_repo() {
  export TEST_ROOT
  TEST_ROOT="$(mktemp -d)"
  export PROJECT_ROOT="$TEST_ROOT/project"
  export ORCHESTRATOR_ADAPTER_ROOT="$TEST_ROOT/adapters"
  export ORCHESTRATOR_CODING_AGENT_ADAPTER_ROOT="$TEST_ROOT/coding-agent-adapters"
  export ORCHESTRATOR_TEST_ADAPTER_BODY_FILE="$ORCHESTRATOR_REPO/tests/helpers/stub-adapter.bash"
  export ORCHESTRATOR_TEST_ADAPTER_STORE_FILE="$TEST_ROOT/stub-adapter/tickets.json"
  export ORCHESTRATOR_TEST_ADAPTER_OPERATION_LOG="$TEST_ROOT/stub-adapter/operations.jsonl"
  export G8LDFISH_TEST_WORKER_PATH="$TEST_ROOT/worker.sh"
  export G8LDFISH_TEST_REVIEW_WORKER_PATH="$TEST_ROOT/final-review-worker.sh"
  export G8LDFISH_ROOT="$PROJECT_ROOT/.g8ldfish"
  export CONFIG_ROOT="$G8LDFISH_ROOT"
  export CONFIG_FILE="$G8LDFISH_ROOT/config.env"
  export ORCHESTRATOR_ROOT="$G8LDFISH_ROOT/internal/orchestrator"
  export WORKER_ROOT="$G8LDFISH_ROOT/internal/worker"
  export AGENT_TEMP_ROOT="$WORKER_ROOT/temp"
  mkdir -p "$PROJECT_ROOT"
  mkdir -p "$ORCHESTRATOR_ADAPTER_ROOT/stub" "$(dirname "$ORCHESTRATOR_TEST_ADAPTER_STORE_FILE")"
  mkdir -p "$ORCHESTRATOR_CODING_AGENT_ADAPTER_ROOT/stub"
  cat > "$ORCHESTRATOR_ADAPTER_ROOT/stub/AGENTS.md" <<'EOF'
# g8ldfish Test Stub Adapter

This adapter exists only for g8ldfish core tests. It implements the adapter operation
contract against a temporary canonical-ticket fixture file.
EOF
  cat > "$ORCHESTRATOR_ADAPTER_ROOT/stub/operations.sh" <<'SCRIPT'
#!/usr/bin/env bash
set -euo pipefail

: "${ORCHESTRATOR_TEST_ADAPTER_BODY_FILE:?missing ORCHESTRATOR_TEST_ADAPTER_BODY_FILE}"
# shellcheck source=/dev/null
source "$ORCHESTRATOR_TEST_ADAPTER_BODY_FILE"
run_test_adapter_operation
SCRIPT
  chmod +x "$ORCHESTRATOR_ADAPTER_ROOT/stub/operations.sh"
  printf '# test stub adapter config\n' > "$ORCHESTRATOR_ADAPTER_ROOT/stub/config.env"
  mkdir -p "$ORCHESTRATOR_ADAPTER_ROOT/scaffold-a" "$ORCHESTRATOR_ADAPTER_ROOT/scaffold-b"
  printf '# g8ldfish Test Scaffold Adapter\n\nScaffold-only adapter fixture for core tests.\n' > "$ORCHESTRATOR_ADAPTER_ROOT/scaffold-a/AGENTS.md"
  printf '# test scaffold config\n' > "$ORCHESTRATOR_ADAPTER_ROOT/scaffold-a/config.env"
  printf '# g8ldfish Test Scaffold Adapter\n\nScaffold-only adapter fixture for core tests.\n' > "$ORCHESTRATOR_ADAPTER_ROOT/scaffold-b/AGENTS.md"
  printf '# test scaffold config\n' > "$ORCHESTRATOR_ADAPTER_ROOT/scaffold-b/config.env"
  cat > "$ORCHESTRATOR_CODING_AGENT_ADAPTER_ROOT/stub/adapter.sh" <<'SCRIPT'
#!/usr/bin/env bash
set -euo pipefail

if [[ "${ORCHESTRATOR_LAUNCHER_SELF_TEST:-0}" == "1" ]]; then
  printf '{"managed":false,"json_stream":false,"session_resume":false,"read_only_containment":true,"read_only_containment_kind":"test_fixture"}\n'
  exit 0
fi

if [[ "${ORCHESTRATOR_EXECUTION_PHASE:-implement}" == "reevaluate" ]]; then
  exec "${G8LDFISH_TEST_REVIEW_WORKER_PATH:?missing external final-review worker}"
fi
exec "${G8LDFISH_TEST_WORKER_PATH:?missing external test worker}"
SCRIPT
  chmod +x "$ORCHESTRATOR_CODING_AGENT_ADAPTER_ROOT/stub/adapter.sh"
  printf '{"tickets":[]}\n' > "$ORCHESTRATOR_TEST_ADAPTER_STORE_FILE"
  : > "$ORCHESTRATOR_TEST_ADAPTER_OPERATION_LOG"
  git -C "$PROJECT_ROOT" init -b main > /dev/null
  git -C "$PROJECT_ROOT" config user.name 'Test User'
  git -C "$PROJECT_ROOT" config user.email 'test@example.com'
  git -C "$PROJECT_ROOT" config core.autocrlf false
  printf 'hello\n' > "$PROJECT_ROOT/app.txt"
  git -C "$PROJECT_ROOT" add app.txt
  git -C "$PROJECT_ROOT" commit -m 'init' > /dev/null

  (cd "$PROJECT_ROOT" && bash "$ORCHESTRATOR_REPO/init.sh" > /dev/null)
  cat > "$CONFIG_FILE" <<EOF2
ADAPTER=stub
BASE_BRANCH=main
BASE_REMOTE=origin
VERIFY_CMD="test -f app.txt"
CODING_AGENT_DEFAULT=stub
EOF2
  cat > "$CONFIG_ROOT/project_context.md" <<'EOF2'
# Project Context

## Original Ask

Exercise g8ldfish unit fixtures against a tiny local project.

## Scan Findings

### Repo Classification

- **Classification**: existing prototype
- **Evidence**: the fixture has a git repo, app.txt, and deterministic verification command.
- **Planning Implication**: tests should use this configured context unless they explicitly own context setup behavior.

### Architecture And Key Files

- `app.txt` is the minimal tracked fixture file.

### Repo Conventions

Keep fixture changes narrow and deterministic.

### Verification Commands

- `test -f app.txt`

### Missing Foundations

None for the unit fixture.

### Execution Constraints

Use stub adapters and local files only.

## Current State Notes

The unit fixture is already initialized with usable context.

## Constraints

Do not depend on external services.

## Planning Notes

Ticket fixtures provide the target work.
EOF2
  cp "$CONFIG_ROOT/project_context.md" "$CONFIG_ROOT/project-context/analysis.md"
  jq -n '{
    classification:"existing prototype",
    evidence:["Fixture has a git repo, app.txt, and deterministic verification command."],
    key_files:["app.txt"],
    missing_foundations:[],
    constraints:["Use stub adapters and local files only."],
    verification_commands:["test -f app.txt"]
  }' > "$CONFIG_ROOT/project-context/metadata.json"
  cat > "$CONFIG_ROOT/spec/spec.md" <<'EOF2'
# Product Spec

## Goal

Execute the unit-test ticket queue against the fixture project.

## Desired Behavior

Each test defines its own ticket outcome and verification expectations.

## Proof Expectations

Use the fixture verification command and test-specific completion reports.

## Constraints

Do not depend on network services or real ticket managers.
EOF2

  write_worker <<'SCRIPT'
#!/usr/bin/env bash
:
SCRIPT
  cd "$PROJECT_ROOT"
}

# ── Fixture Teardown ──────────────────────────────────────────────────────────
# Remove worktrees through git before deleting TEST_ROOT so failed tests do not
# leave stale worktree registrations in the temporary repository.
teardown_test_repo() {
  local run_dir worktree

  if [[ -n "${PROJECT_ROOT:-}" && -d "${PROJECT_ROOT:-}/.git" && -d "${ORCHESTRATOR_ROOT:-}/worktrees" ]]; then
    for run_dir in "$ORCHESTRATOR_ROOT"/worktrees/*; do
      [[ -d "$run_dir" ]] || continue
      for worktree in "$run_dir"/*; do
        [[ -d "$worktree" ]] || continue
        if [[ -f "$worktree/.git" ]]; then
          git -C "$PROJECT_ROOT" worktree remove --force "$worktree" > /dev/null 2>&1 || true
        fi
      done
    done
    git -C "$PROJECT_ROOT" worktree prune > /dev/null 2>&1 || true
  fi

  rm -rf "$TEST_ROOT"
}

# ── Stub Adapter Ticket Store ─────────────────────────────────────────────────
write_backlog() {
  local payload tickets_json
  payload="$(cat)"
  # Test fixtures can be concise, but the adapter-facing ticket list should
  # mirror the canonical ticket schema that g8ldfish consumes.
  source "$ORCHESTRATOR_REPO/funcs/tickets.sh"
  tickets_json="$(printf '%s\n' "$payload" | jq -c '.tickets // []' | _normalize_ticket_json | _sort_ticket_array)"
  mkdir -p "$(dirname "$ORCHESTRATOR_TEST_ADAPTER_STORE_FILE")"
  printf '%s\n' "$tickets_json" | jq -c '{tickets:.}' > "$ORCHESTRATOR_TEST_ADAPTER_STORE_FILE"
}

adapter_ticket_field() {
  local ticket_id="$1" field="$2"
  jq -r --arg id "$ticket_id" --arg field "$field" '
    [.tickets[]? | select((.id | tostring) == $id)][0][$field] // empty
  ' "$ORCHESTRATOR_TEST_ADAPTER_STORE_FILE"
}

adapter_ticket_comments_text() {
  local ticket_id="$1"
  jq -r --arg id "$ticket_id" '
    ([.tickets[]? | select((.id | tostring) == $id)][0].comments // [])
    | map(.text)
    | join("\n---\n")
  ' "$ORCHESTRATOR_TEST_ADAPTER_STORE_FILE"
}

# ── Worker Shim ───────────────────────────────────────────────────────────────
# Tests provide only the body that differs. The shim preserves g8ldfish's phase
# contracts by supplying default adapter, reevaluation, recovery, and completion
# artifacts when a test does not explicitly own those phases.
write_worker() {
  local worker_body_file="$TEST_ROOT/worker-body.sh"
  cat > "$worker_body_file"
cat > "$G8LDFISH_TEST_WORKER_PATH" <<EOF
#!/usr/bin/env bash
set -euo pipefail

write_adapter_output() {
  printf '%s\n' "\$1" > "\$ORCHESTRATOR_ADAPTER_OUTPUT_FILE"
}

run_default_adapter_operation() {
  local request_file="\${ORCHESTRATOR_ADAPTER_REQUEST_FILE:?missing adapter request file}"
  local adapter

  if [[ -n "\${ORCHESTRATOR_TEST_ADAPTER_BODY_FILE:-}" && -f "\$ORCHESTRATOR_TEST_ADAPTER_BODY_FILE" ]]; then
    # shellcheck source=/dev/null
    source "\$ORCHESTRATOR_TEST_ADAPTER_BODY_FILE"
    run_test_adapter_operation
    return \$?
  fi

  adapter="\${ORCHESTRATOR_ADAPTER:-\$(jq -r '.adapter' "\$request_file")}"
  write_adapter_output "\$(jq -nc --arg adapter "\$adapter" '{ok:false,error:("No test adapter body configured for adapter: " + \$adapter)}')"
  return 1
}

phase="\${ORCHESTRATOR_EXECUTION_PHASE:-implement}"
worker_status=0
if [[ "\$phase" == "adapter" && "\${ORCHESTRATOR_TEST_RUN_ADAPTER_BODY:-0}" != "1" ]]; then
  run_default_adapter_operation || worker_status=\$?
elif [[ "\$phase" == "reevaluate" && "\${ORCHESTRATOR_TEST_RUN_REEVALUATE_BODY:-0}" != "1" ]]; then
  worker_status=0
elif [[ "\$phase" == "recover" && "\${ORCHESTRATOR_TEST_RUN_RECOVER_BODY:-0}" != "1" ]]; then
  worker_status=0
elif [[ "\$phase" == "ticket_contract_assessment" && "\${ORCHESTRATOR_TEST_RUN_TICKET_CONTRACT_ASSESSMENT_BODY:-0}" != "1" && -n "\${ORCHESTRATOR_AGENT_TASK_OUTPUT_FILE:-}" ]]; then
  printf '{"ok":false,"error":"No test agent-task body configured for %s."}\n' "\$phase" > "\$ORCHESTRATOR_AGENT_TASK_OUTPUT_FILE"
  worker_status=0
elif [[ "\$phase" == "completion_assessment" && "\${ORCHESTRATOR_TEST_RUN_COMPLETION_ASSESSMENT_BODY:-0}" != "1" && -n "\${ORCHESTRATOR_AGENT_TASK_OUTPUT_FILE:-}" ]]; then
  printf '{"ok":false,"error":"No test agent-task body configured for %s."}\n' "\$phase" > "\$ORCHESTRATOR_AGENT_TASK_OUTPUT_FILE"
  worker_status=0
elif [[ "\$phase" == "quality_review" && "\${ORCHESTRATOR_TEST_RUN_QUALITY_REVIEW_BODY:-0}" != "1" && -n "\${ORCHESTRATOR_AGENT_TASK_OUTPUT_FILE:-}" ]]; then
  candidate_sha="\$(jq -r '.result.candidate_sha // .result.commit_sha // .result.assigned_base_sha // empty' "\$ORCHESTRATOR_AGENT_TASK_REQUEST_FILE")"
  jq -nc --arg candidate_sha "\$candidate_sha" '{ok:true,candidate_sha:\$candidate_sha,status:"passed",highest_severity:"none",findings:[],summary:"Default test quality review passed.",cap_reason:"",recommended_next_step:"integrate"}' > "\$ORCHESTRATOR_AGENT_TASK_OUTPUT_FILE"
  worker_status=0
elif [[ "\$phase" == "verify" && "\${ORCHESTRATOR_TEST_RUN_INDEPENDENT_VERIFY_BODY:-0}" != "1" && -n "\${ORCHESTRATOR_VERIFY_REPORT_FILE:-}" ]]; then
  candidate_sha="\$(git rev-parse HEAD)"
  jq -nc --arg candidate_sha "\$candidate_sha" '{ok:true,candidate_sha:\$candidate_sha,status:"passed",checks:[{claim:"The candidate satisfies the focused test fixture contract.",status:"passed",evidence:"Default test verifier inspected the exact candidate."}],findings:[],summary:"Default test independent verification passed.",recommended_next_step:"integrate"}' > "\$ORCHESTRATOR_VERIFY_REPORT_FILE"
  worker_status=0
elif [[ "\$phase" == "orchestrator_brief" && "\${ORCHESTRATOR_TEST_RUN_ORCHESTRATOR_BRIEF_BODY:-0}" != "1" && -n "\${ORCHESTRATOR_AGENT_TASK_OUTPUT_FILE:-}" ]]; then
  printf '{"ok":false,"error":"No test agent-task body configured for %s."}\n' "\$phase" > "\$ORCHESTRATOR_AGENT_TASK_OUTPUT_FILE"
  worker_status=0
elif [[ "\$phase" == "batch_assess" && "\${ORCHESTRATOR_TEST_RUN_BATCH_ASSESSMENT_BODY:-0}" != "1" && -n "\${ORCHESTRATOR_BATCH_ASSESSMENT_JSON_FILE:-}" ]]; then
  printf '{"tickets":[]}\n' > "\$ORCHESTRATOR_BATCH_ASSESSMENT_JSON_FILE"
  worker_status=0
else
  bash "$worker_body_file" || worker_status=\$?
fi

if [[ "\$phase" == "implement" && "\$worker_status" -eq 0 && -n "\${ORCHESTRATOR_COMPLETION_REPORT_FILE:-}" && ! -f "\$ORCHESTRATOR_COMPLETION_REPORT_FILE" ]]; then
  cat <<'JSON' > "\$ORCHESTRATOR_COMPLETION_REPORT_FILE"
{
  "verdict": "complete",
  "acceptance": [],
  "proof": [],
  "remaining_gaps": [],
  "requires_manual_follow_up": false
}
JSON
fi

if [[ "\$phase" == "reevaluate" && "\$worker_status" -eq 0 ]]; then
  if [[ -n "\${ORCHESTRATOR_REEVALUATION_JSON_FILE:-}" && ! -s "\$ORCHESTRATOR_REEVALUATION_JSON_FILE" ]]; then
    cat <<'JSON' > "\$ORCHESTRATOR_REEVALUATION_JSON_FILE"
{
  "status": "accomplished",
  "goal_accomplished": true,
  "summary": "The integrated branch appears to satisfy the current shared spec.",
  "why_not": [],
  "evidence": ["Default test reevaluation ran after the branch rolled up successfully."],
  "pr_summary": "The integrated branch appears to satisfy the current shared spec based on the default test reevaluation."
}
JSON
  fi
  if [[ -n "\${ORCHESTRATOR_REEVALUATION_REPORT_FILE:-}" && ! -s "\$ORCHESTRATOR_REEVALUATION_REPORT_FILE" ]]; then
    cat <<'REPORT' > "\$ORCHESTRATOR_REEVALUATION_REPORT_FILE"
# Spec Reevaluation

## Outcome

- Status: accomplished
- Goal accomplished: true
- Summary: The integrated branch appears to satisfy the current shared spec.

## Evidence

- Default test reevaluation ran after the branch rolled up successfully.

## Remaining Gaps

- None.

## PR Summary

The integrated branch appears to satisfy the current shared spec based on the default test reevaluation.
REPORT
  fi
fi

if [[ "\$phase" == "recover" && "\$worker_status" -eq 0 ]]; then
  if [[ -n "\${ORCHESTRATOR_RECOVERY_ASSESSMENT_JSON_FILE:-}" && ! -f "\$ORCHESTRATOR_RECOVERY_ASSESSMENT_JSON_FILE" ]]; then
    cat <<'JSON' > "\$ORCHESTRATOR_RECOVERY_ASSESSMENT_JSON_FILE"
{
  "status": "manual_review_required",
  "failure_mode": "unknown",
  "summary": "Default test recovery planner did not auto-launch a child run.",
  "unmet_goals": [],
  "evidence": [],
  "repairs": [],
  "rerun_ready": false
}
JSON
  fi
  if [[ -n "\${ORCHESTRATOR_RECOVERY_PLAN_FILE:-}" && ! -f "\$ORCHESTRATOR_RECOVERY_PLAN_FILE" ]]; then
    cat <<'REPORT' > "\$ORCHESTRATOR_RECOVERY_PLAN_FILE"
# Recovery Plan

## Outcome

- Status: manual_review_required
- Failure mode: unknown
- Summary: Default test recovery planner did not auto-launch a child run.

## Unmet Goals

- None recorded.

## Evidence

- No concrete evidence was captured.

## Repairs

- No automatic repair actions were deemed safe.
REPORT
  fi
fi

exit "\$worker_status"
EOF
  chmod +x "$G8LDFISH_TEST_WORKER_PATH"
  chmod +x "$worker_body_file"
  cp "$G8LDFISH_TEST_WORKER_PATH" "$G8LDFISH_TEST_REVIEW_WORKER_PATH"
  chmod +x "$G8LDFISH_TEST_REVIEW_WORKER_PATH"
}

# ── Managed Coding-Agent CLI Fixture ──────────────────────────────────────────
# This fixture mimics a JSON-streaming managed agent with session resume support
# so timeout steering and wrap-up paths can be tested without a real provider.
setup_mock_coding_agent_cli() {
  export TEST_BIN_ROOT="${TEST_BIN_ROOT:-$TEST_ROOT/bin}"
  mkdir -p "$TEST_BIN_ROOT"
  mkdir -p "$ORCHESTRATOR_CODING_AGENT_ADAPTER_ROOT/managed"
  export PATH="$TEST_BIN_ROOT:$PATH"

  cat > "$TEST_BIN_ROOT/coding-agent" <<'SCRIPT'
#!/usr/bin/env bash
set -euo pipefail

session_id="123e4567-e89b-12d3-a456-426614174000"
mode="${MOCK_CODING_AGENT_MODE:-resume_success}"

if [[ "${ORCHESTRATOR_LAUNCHER_SELF_TEST:-0}" == "1" ]]; then
  cat <<'JSON'
{"managed":true,"json_stream":true,"approval_events":true,"session_resume":true,"execution_mode":"approval-aware"}
JSON
  exit 0
fi

if [[ "${ORCHESTRATOR_EXECUTION_PHASE:-implement}" == "adapter" && -x "${G8LDFISH_TEST_WORKER_PATH:-}" ]]; then
  exec "$G8LDFISH_TEST_WORKER_PATH"
fi

if [[ -n "${ORCHESTRATOR_CODING_AGENT_RESUME_SESSION_ID:-}" ]]; then
  input="$(cat)"
  printf '{"session_id":"%s","payload":{"message":"[[orchestrator-progress]] {\\"type\\":\\"wrap_up\\",\\"phase\\":\\"%s\\",\\"status\\":\\"stopping\\",\\"summary\\":\\"wrapping up after timeout\\",\\"blocker\\":\\"time budget exhausted\\",\\"next_step\\":\\"resume from saved work\\"}"}}\n' "$session_id" "${ORCHESTRATOR_EXECUTION_PHASE:-implement}"
  case "$mode" in
    resume_success)
      if [[ -n "${ORCHESTRATOR_AGENT_LESSONS_FILE:-}" ]]; then
        cat <<EOF > "$ORCHESTRATOR_AGENT_LESSONS_FILE"
- Managed coding agent wrap-up wrote lessons successfully.
- Wrap-up prompt received: ${input}
EOF
      fi
      if [[ -n "${ORCHESTRATOR_AGENT_CHANGELOG_FILE:-}" ]]; then
        cat <<'EOF' > "$ORCHESTRATOR_AGENT_CHANGELOG_FILE"
- Managed coding agent captured partial progress during timeout wrap-up.
EOF
      fi
      if [[ -n "${ORCHESTRATOR_VERIFY_REPORT_FILE:-}" ]]; then
        cat <<'EOF' > "$ORCHESTRATOR_VERIFY_REPORT_FILE"
Managed coding agent verify wrap-up captured partial verification state.
EOF
      fi
      exit 0
      ;;
    resume_fail)
      exit 1
      ;;
  esac
fi

trap 'exit 130' INT
printf '{"session_id":"%s","payload":{"message":"[[orchestrator-progress]] {\\"type\\":\\"step\\",\\"phase\\":\\"%s\\",\\"status\\":\\"running\\",\\"summary\\":\\"managed coding agent starting\\",\\"next_step\\":\\"wait for timeout\\"}"}}\n' "$session_id" "${ORCHESTRATOR_EXECUTION_PHASE:-implement}"
printf '{"payload":{"message":"[[orchestrator-progress]] {\\"type\\":\\"blocker\\",\\"phase\\":\\"%s\\",\\"status\\":\\"running\\",\\"summary\\":\\"waiting in mock coding agent\\",\\"blocker\\":\\"mock timeout\\",\\"next_step\\":\\"run wrap-up resume\\"}"}}\n' "${ORCHESTRATOR_EXECUTION_PHASE:-implement}"
sleep "${MOCK_CODING_AGENT_SLEEP:-3}"
SCRIPT
  chmod +x "$TEST_BIN_ROOT/coding-agent"
  cat > "$ORCHESTRATOR_CODING_AGENT_ADAPTER_ROOT/managed/adapter.sh" <<'SCRIPT'
#!/usr/bin/env bash
set -euo pipefail

exec coding-agent
SCRIPT
  chmod +x "$ORCHESTRATOR_CODING_AGENT_ADAPTER_ROOT/managed/adapter.sh"
}
