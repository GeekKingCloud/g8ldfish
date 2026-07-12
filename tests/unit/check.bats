#!/usr/bin/env bats

setup() {
  export ORCHESTRATOR_REPO="${ORCHESTRATOR_REPO:-$(cd "$BATS_TEST_DIRNAME/../.." && pwd -P)}"
  source "$ORCHESTRATOR_REPO/tests/helpers/setup.bash"
  setup_test_repo
}

teardown() {
  teardown_test_repo
}

write_checked_run() {
  mkdir -p "$ORCHESTRATOR_ROOT/runs/001/results" "$ORCHESTRATOR_ROOT/runs/001/logs" "$ORCHESTRATOR_ROOT/runs/001/notes"
  cat > "$ORCHESTRATOR_ROOT/runs/001/results/14.json" <<'JSON'
{
  "id": "14",
  "title": "Create Shot Management Interactions",
  "status": "failed",
  "reason": "agent_timed_out",
  "phase": "implement",
  "summary": "Agent execution hit its time budget.",
  "recommended_next_step": "retry_continue",
  "log_file": "run-log-14.log",
  "completion_report_file": "completion-14.json",
  "independent_verification": {
    "ok": true,
    "candidate_sha": "dddddddddddddddddddddddddddddddddddddddd",
    "status": "failed",
    "checks": [{"claim":"The interaction works.","status":"failed","evidence":"The focused interaction check failed."}],
    "findings": [{"severity":"medium","category":"correctness","evidence":"The interaction check failed.","impact":"The behavior is incomplete.","fix":"Repair the interaction.","closure_condition":"The focused check passes."}],
    "summary": "Independent verification failed.",
    "recommended_next_step": "retry_fresh"
  },
  "evidence": {
    "worker_exit_code": 124,
    "worker_timeout_seconds": 1200
  }
}
JSON
  cat > "$ORCHESTRATOR_ROOT/runs/001/summary.json" <<'JSON'
{
  "status": "partial_failure",
  "run_id": "001",
  "run_dir": "RUN_DIR",
  "state_file": "STATE_FILE",
  "goal_status": "not_accomplished",
  "ready_for_pr": false,
  "processed": ["13"],
  "failed": ["14"],
  "blocked": ["18"],
  "approval_needed": [],
  "issues": [
    {
      "id": "14",
      "title": "Create Shot Management Interactions",
      "category": "failed",
      "status": "failed",
      "phase": "implement",
      "reason": "agent_timed_out",
      "summary": "Agent execution hit its time budget.",
      "attempt": 3,
      "recommended_fix": "Give the worker more time and retry the ticket.",
      "agent_fix_prompt": "Finish ticket 14 and verify the incomplete behavior.",
      "recommended_next_step": "retry_continue",
      "unmet_acceptance": ["The interaction still needs an end-to-end pass."],
      "unmet_proof": ["No target interaction proof was captured."],
      "log_file": "run-log-14.log",
      "completion_report_file": "completion-14.json",
      "quality_review": {
        "status": "failed",
        "highest_severity": "medium",
        "report_file": "quality-review-14.json",
        "findings": [
          {
            "severity": "medium",
            "category": "verification",
            "evidence": "The worker did not leave enough verification evidence."
          },
          {
            "severity": "low",
            "category": "cleanup",
            "evidence": "The worker left a stale generated artifact note."
          }
        ]
      },
      "evidence": {
        "worker_exit_code": 124,
        "worker_timeout_seconds": 1200,
        "automated_repair_attempts": 3,
        "automated_repair_exhausted": true
      }
    },
    {
      "id": "18",
      "title": "Ensure Cross-Platform UI Consistency",
      "category": "blocked",
      "status": "blocked",
      "phase": "blocked",
      "reason": "await_dependencies",
      "summary": "Ticket did not run because one or more dependencies are still unfinished.",
      "recommended_next_step": "await_dependencies",
      "evidence": {}
    }
  ],
  "backlog_complete": false,
  "spec_reevaluation": {
    "status": "not_run"
  },
  "recovery": {
    "status": "not_needed"
  }
}
JSON
}

write_active_run() {
  mkdir -p "$ORCHESTRATOR_ROOT/runs/001/results" "$ORCHESTRATOR_ROOT/runs/001/logs" "$ORCHESTRATOR_ROOT/runs/001/notes"
  cat > "$ORCHESTRATOR_ROOT/runs/001/summary.json" <<'JSON'
{
  "status": "active",
  "run_id": "001",
  "run_dir": "RUN_DIR",
  "state_file": "STATE_FILE",
  "ready_for_pr": false,
  "issues": [],
  "backlog_complete": false
}
JSON
}

write_unconfirmed_run() {
  mkdir -p "$ORCHESTRATOR_ROOT/runs/001/results" "$ORCHESTRATOR_ROOT/runs/001/logs" "$ORCHESTRATOR_ROOT/runs/001/notes"
  cat > "$ORCHESTRATOR_ROOT/runs/001/summary.json" <<'JSON'
{
  "status": "completed",
  "run_id": "001",
  "run_dir": "RUN_DIR",
  "state_file": "STATE_FILE",
  "goal_status": "unconfirmed",
  "ready_for_pr": false,
  "processed": ["1"],
  "failed": [],
  "blocked": [],
  "pending_proof": [],
  "approval_needed": [],
  "issues": [],
  "backlog_complete": true,
  "spec_reevaluation": {
    "status": "unconfirmed",
    "goal_accomplished": false,
    "summary": "Final review timed out before it could confirm whether the integrated branch satisfies the shared spec.",
    "why_not": ["Final review timed out before it could confirm whether the integrated branch satisfies the shared spec."],
    "evidence": ["Final review attempt 3 exited 124 after a 600s budget."],
    "pr_summary": "The run integrated all scheduled tickets, but the final review timed out."
  },
  "recovery": {
    "status": "manual_review_required",
    "reason": "Final review timed out before it could confirm whether the integrated branch satisfies the shared spec.",
    "round": 0,
    "parent_run_id": null,
    "error": "Final review used 3 attempt(s); last attempt 3 log: logs/spec-reevaluation.attempt-3.log.",
    "recommended_fix": "Rerun or repair the final review proof path, then confirm the run integration branch against the spec before preparing a PR.",
    "agent_fix_prompt": "Inspect g8ldfish run 001 final review artifacts and rerun the final review honestly."
  }
}
JSON
}

write_presummary_run() {
  mkdir -p "$ORCHESTRATOR_ROOT/runs/001/runtime/adapter"
  cat > "$ORCHESTRATOR_ROOT/runs/001/state.json" <<'JSON'
{
  "run_id": "001",
  "status": "active",
  "tickets": {}
}
JSON
  cat > "$ORCHESTRATOR_ROOT/runs/001/runtime/adapter/atoshell-list_tickets-1-output.json" <<'JSON'
{
  "ok": true,
  "tickets": [
    [
      {
        "id": "1",
        "title": "one",
        "description": "one",
        "status": "Ready",
        "type": "Implementation",
        "priority": "Medium",
        "size": "M",
        "disciplines": [],
        "accountable": [],
        "dependencies": [],
        "comments": []
      }
    ]
  ]
}
JSON
}

write_check_worker() {
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
case "${ORCHESTRATOR_EXECUTION_PHASE:-}" in
  check)
    cat > "$ORCHESTRATOR_RUN_DIR/check_reports/001/report.md" <<'REPORT'
# g8ldfish Check Report

- Status: diagnosed
- Summary: test coding-agent check report created.
- Next: use the recommended command from deterministic check JSON.
REPORT
    ;;
  check_fix)
    cat > "$ORCHESTRATOR_RUN_DIR/check_reports/001/fix.md" <<'REPORT'
# g8ldfish Check Fix

- Status: attempted
- Summary: test coding-agent fix path executed.
- Next: rerun g8ldfish check.
REPORT
    ;;
esac
SCRIPT
}

@test "check reports latest run issues and recommended steps" {
  write_checked_run
  write_check_worker

  run bash "$ORCHESTRATOR_REPO/check.sh"

  [ "$status" -eq 0 ]
  [[ "$output" == *"g8ldfish check"* ]]
  [[ "$output" == *"Run                 001"* ]]
  [[ "$output" == *"Status              needs attention"* ]]
  [[ "$output" == *"Check report"* ]]
  [[ "$output" == *"Ticket 14 needs attention"* ]]
  [[ "$output" == *"What happened: Agent execution hit its time budget."* ]]
  [[ "$output" == *"What Goldfish tried: 3 automatic attempts. The configured retry limit was reached."* ]]
  [[ "$output" == *"What remains:"* ]]
  [[ "$output" == *"No target interaction proof was captured."* ]]
  [[ "$output" == *"Recommended fix: Give the worker more time and retry the ticket."* ]]
  [[ "$output" == *"Reusable agent prompt:"* ]]
  [[ "$output" == *"Next command: g8ldfish retry 001 --tickets 14 --scale"* ]]
  [[ "$output" == *"Waiting: 1 ticket(s) will continue after the issue above is fixed."* ]]
  [[ "$output" != *"Ticket 14: g8ldfish retry 001 --tickets 14 --scale"* ]]
  [[ "$output" != *"Ticket 18: Finish or rerun unfinished dependencies"* ]]
}

@test "check json reports issues and next steps" {
  write_checked_run
  write_check_worker

  run bash "$ORCHESTRATOR_REPO/check.sh" --json

  [ "$status" -eq 0 ]
  [ "$(jq -r '.ok' <<< "$output")" = "true" ]
  [ "$(jq -r '.run_id' <<< "$output")" = "001" ]
  [ "$(jq -r '.check_report.report_file | endswith("/check_reports/001/report.md")' <<< "$output")" = "true" ]
  [ -f "$(jq -r '.check_report.report_file' <<< "$output")" ]
  [ "$(jq -r '.issues[0].id' <<< "$output")" = "14" ]
  [ "$(jq -r '.next_steps[0].command' <<< "$output")" = "g8ldfish retry 001 --tickets 14 --scale" ]
}

@test "check json reports active run continuation next step" {
  write_active_run
  write_check_worker

  run bash "$ORCHESTRATOR_REPO/check.sh" --json

  [ "$status" -eq 0 ]
  [ "$(jq -r '.ok' <<< "$output")" = "true" ]
  [ "$(jq -r '.status' <<< "$output")" = "active" ]
  [ "$(jq -r '.next_steps[0].reason' <<< "$output")" = "active" ]
  [ "$(jq -r '.next_steps[0].recommended_next_step' <<< "$output")" = "continue_run" ]
  [ "$(jq -r '.next_steps[0].command' <<< "$output")" = "g8ldfish resume 001" ]
}

@test "check json diagnoses runs that stopped before summary creation" {
  write_presummary_run
  write_check_worker

  run bash "$ORCHESTRATOR_REPO/check.sh" --json

  [ "$status" -eq 0 ]
  [ "$(jq -r '.ok' <<< "$output")" = "true" ]
  [ "$(jq -r '.status' <<< "$output")" = "pre_summary_failure" ]
  [ "$(jq -r '.summary_file // "missing"' <<< "$output")" = "missing" ]
  [ "$(jq -r '.issues[0].reason' <<< "$output")" = "summary_missing" ]
  [ "$(jq -r '.issues[0].evidence.nested_ticket_output_count' <<< "$output")" = "1" ]
  [ "$(jq -r '.adapter_artifacts[0].nested_ticket_array_count' <<< "$output")" = "1" ]
  [ "$(jq -r '.next_steps[0].recommended_next_step' <<< "$output")" = "inspect_pre_summary_failure" ]
  [ "$(jq -r '.check_report.report_file | endswith("/check_reports/001/report.md")' <<< "$output")" = "true" ]
}

@test "check prints pre-summary runs without treating them as missing" {
  write_presummary_run
  write_check_worker

  run bash "$ORCHESTRATOR_REPO/check.sh"

  [ "$status" -eq 0 ]
  [[ "$output" == *"Status              stopped before startup completed"* ]]
  [[ "$output" == *"Summary             not written"* ]]
  [[ "$output" == *"Run needs attention"* ]]
  [[ "$output" == *"What happened: This run stopped before summary.json was written."* ]]
  [[ "$output" == *"What Goldfish tried: Goldfish preserved startup state and inspected available adapter artifacts."* ]]
  [[ "$output" == *"Run startup must complete and write summary.json."* ]]
  [[ "$output" == *"Reusable agent prompt:"* ]]
  [[ "$output" == *"Next command: g8ldfish resume 001"* ]]
  [[ "$output" != *"Ticket null"* ]]
  [[ "$output" != *"has no summary yet"* ]]
}

@test "check prints final-review recovery guidance and empty lists clearly" {
  write_unconfirmed_run
  write_check_worker

  run bash "$ORCHESTRATOR_REPO/check.sh"

  [ "$status" -eq 0 ]
  [[ "$output" == *"Final review        not confirmed"* ]]
  [[ "$output" == *"PR readiness        not ready"* ]]
  [[ "$output" == *"Failed              -"* ]]
  [[ "$output" == *"Blocked             -"* ]]
  [[ "$output" == *"Pending proof       -"* ]]
  [[ "$output" == *"Awaiting approval   -"* ]]
  [[ "$output" == *"Recovery Guidance"* ]]
  [[ "$output" == *"What Goldfish tried"* ]]
  [[ "$output" == *"What remains"* ]]
  [[ "$output" == *"Recommended fix"* ]]
  [[ "$output" == *"Reusable Agent Prompt"* ]]
  [[ "$output" == *"g8ldfish check 001 --fix"* ]]
  [[ "$output" != *"final_review_unconfirmed"* ]]
  [[ "$output" != *"No retry needed."* ]]
}

@test "check report prompt includes file-backed role and repository instructions" {
  write_checked_run
  write_check_worker

  run bash "$ORCHESTRATOR_REPO/check.sh" --json

  [ "$status" -eq 0 ]
  prompt_file="$(dirname "$(jq -r '.check_report.report_file' <<< "$output")")/prompt.md"
  [ -f "$prompt_file" ]
  grep -F 'Task kind: g8ldfish_check_report' "$prompt_file"
  grep -F '## Repository Instructions' "$prompt_file"
  grep -F 'Discover and read every project-owned `AGENTS.md` file' "$prompt_file"
}

@test "check accepts explicit unpadded run id" {
  write_checked_run
  write_check_worker

  run bash "$ORCHESTRATOR_REPO/check.sh" 1 --json

  [ "$status" -eq 0 ]
  [ "$(jq -r '.run_id' <<< "$output")" = "001" ]
}

@test "check ticket diagnoses one ticket without a run summary" {
  write_checked_run
  rm -f "$ORCHESTRATOR_ROOT/runs/001/summary.json"
  write_check_worker

  run bash "$ORCHESTRATOR_REPO/check.sh" 1 --ticket 14 --json

  [ "$status" -eq 0 ]
  [ "$(jq -r '.scope' <<< "$output")" = "ticket" ]
  [ "$(jq -r '.ticket_id' <<< "$output")" = "14" ]
  [ "$(jq -r '.issues | length' <<< "$output")" -eq 1 ]
  [ "$(jq -r '.issues[0].reason' <<< "$output")" = "agent_timed_out" ]
  [ "$(jq -r '.issues[0].independent_verification.candidate_sha' <<< "$output")" = "dddddddddddddddddddddddddddddddddddddddd" ]
  [ "$(jq -r '.issues[0].independent_verification.findings[0].closure_condition' <<< "$output")" = "The focused check passes." ]
  [ "$(jq -r '.next_steps[0].command' <<< "$output")" = "g8ldfish retry 001 --tickets 14 --scale" ]
  [ "$(jq -r '.check_report.report_file | endswith("/check_reports/001/report.md")' <<< "$output")" = "true" ]
  [ -f "$(jq -r '.check_report.report_file' <<< "$output")" ]
}

@test "check ticket preserves state-only independent verification evidence" {
  write_checked_run
  rm -f "$ORCHESTRATOR_ROOT/runs/001/summary.json" "$ORCHESTRATOR_ROOT/runs/001/results/14.json"
  cat > "$ORCHESTRATOR_ROOT/runs/001/state.json" <<'JSON'
{
  "run_id":"001",
  "status":"partial_failure",
  "tickets":{
    "14":{
      "id":"14",
      "title":"Create Shot Management Interactions",
      "phase":"failed",
      "next_action":"retry_fresh",
      "history":[{"reason":"independent_verify_failed","summary":"Independent verification failed."}],
      "independent_verification":{
        "ok":true,
        "candidate_sha":"eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee",
        "status":"failed",
        "checks":[{"claim":"The interaction works.","status":"failed","evidence":"The focused check failed."}],
        "findings":[{"severity":"medium","category":"correctness","evidence":"The focused check failed.","impact":"The behavior is incomplete.","fix":"Repair the interaction.","closure_condition":"The focused check passes."}],
        "summary":"Independent verification failed.",
        "recommended_next_step":"retry_fresh"
      }
    }
  }
}
JSON
  write_check_worker

  run bash "$ORCHESTRATOR_REPO/check.sh" 1 --ticket 14 --json

  [ "$status" -eq 0 ]
  [ "$(jq -r '.issues[0].independent_verification.candidate_sha' <<< "$output")" = "eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee" ]
  [ "$(jq -r '.issues[0].independent_verification.findings[0].closure_condition' <<< "$output")" = "The focused check passes." ]
}

@test "check fix reuses existing report and writes fix report" {
  write_checked_run
  write_check_worker

  run bash "$ORCHESTRATOR_REPO/check.sh" 1 --json
  [ "$status" -eq 0 ]
  first_report="$(jq -r '.check_report.report_file' <<< "$output")"

  run bash "$ORCHESTRATOR_REPO/check.sh" 1 --fix --json

  [ "$status" -eq 0 ]
  [ "$(jq -r '.check_report.reused' <<< "$output")" = "true" ]
  [ "$(jq -r '.check_report.report_file' <<< "$output")" = "$first_report" ]
  [ "$(jq -r '.fix.fix_file | endswith("/check_reports/001/fix.md")' <<< "$output")" = "true" ]
  [ -f "$(jq -r '.fix.fix_file' <<< "$output")" ]
  fix_prompt="$(dirname "$(jq -r '.fix.fix_file' <<< "$output")")/fix-prompt.md"
  grep -F 'Task kind: g8ldfish_check_fix' "$fix_prompt"
  grep -F '## Repository Instructions' "$fix_prompt"
}

@test "check rejects multiple run selectors" {
  write_checked_run

  run bash "$ORCHESTRATOR_REPO/check.sh" latest 1

  [ "$status" -eq 1 ]
  [[ "$output" == *"Only one run id may be provided"* ]]
}

@test "check fails clearly when there are no runs" {
  rm -rf "$ORCHESTRATOR_ROOT/runs"

  run bash "$ORCHESTRATOR_REPO/check.sh"

  [ "$status" -eq 1 ]
  [[ "$output" == *"No previous runs found"* ]]
}
