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

make_unconfirmed_run_auto_fixable() {
  local ticket_id="${1:-1}" head cohort_file cohort_oid
  head="$(git -C "$PROJECT_ROOT" rev-parse HEAD)"
  git -C "$PROJECT_ROOT" branch g8ldfish_001 "$head"
  jq -n --arg id "$ticket_id" --arg head "$head" '{id:$id,status:"success",integrated_commit_sha:$head}' \
    > "$ORCHESTRATOR_ROOT/runs/001/results/${ticket_id}.json"
  cat > "$ORCHESTRATOR_ROOT/runs/001/state.json" <<'JSON'
{
  "run_id": "001",
  "integration_branch": "g8ldfish_001",
  "run_verification": {},
  "tickets": {}
}
JSON
  jq \
    --arg branch 'g8ldfish_001' \
    --arg ticket_id "$ticket_id" \
    '.backlog_complete = true | .verification_level = "medium" | .integration_branch = $branch | .processed = [$ticket_id]' \
    "$ORCHESTRATOR_ROOT/runs/001/summary.json" > "$ORCHESTRATOR_ROOT/runs/001/summary.json.tmp"
  mv "$ORCHESTRATOR_ROOT/runs/001/summary.json.tmp" "$ORCHESTRATOR_ROOT/runs/001/summary.json"
  jq -n \
    --arg run_id '001' \
    --arg run_dir "$ORCHESTRATOR_ROOT/runs/001" \
    --arg branch 'g8ldfish_001' \
    --arg base_commit "$head" \
    '{
      run_id:$run_id,
      run_dir:$run_dir,
      integration_branch:$branch,
      integration_dir:"",
      integration_branch_established:true,
      base:{ref:"main",commit:$base_commit},
      retry:null,
      rerun:null,
      recovery:{round:0,parent_run_id:null}
    }' > "$ORCHESTRATOR_ROOT/runs/001/run.json"
  cohort_file="$ORCHESTRATOR_ROOT/runs/001/ticket-cohort.json"
  jq -n \
    --arg run_id '001' \
    --arg head "$head" \
    --arg ticket_id "$ticket_id" \
    '{
      schema_version:"1",
      run_id:$run_id,
      captured_at:"2026-07-13T00:00:00Z",
      base:{ref:"main",commit:$head},
      ticket_ids:[$ticket_id],
      tickets:[{id:$ticket_id,title:"Integrated ticket",status:"Done",failure_count:0,approval_entry:null}]
    }' > "$cohort_file"
  cohort_oid="$(git -C "$PROJECT_ROOT" hash-object --no-filters "$cohort_file")"
  mkdir -p "$ORCHESTRATOR_ROOT/runtime/run-trust"
  jq -n \
    --arg run_id '001' \
    --arg branch 'g8ldfish_001' \
    --arg head "$head" \
    --arg ticket_id "$ticket_id" \
    --arg cohort_oid "$cohort_oid" \
    '{
      schema_version:1,
      run_id:$run_id,
      captured_at:"2026-07-13T00:00:00Z",
      integration_branch:$branch,
      integration_head:$head,
      cohort:{oid:$cohort_oid,ticket_ids:[$ticket_id]},
      base:{ref:"main",commit:$head}
    }' > "$ORCHESTRATOR_ROOT/runtime/run-trust/001.json"
}

write_dependency_only_run() {
  mkdir -p "$ORCHESTRATOR_ROOT/runs/001"
  cat > "$ORCHESTRATOR_ROOT/runs/001/summary.json" <<'JSON'
{
  "status": "blocked",
  "run_id": "001",
  "ready_for_pr": false,
  "processed": [],
  "failed": [],
  "blocked": ["18", "19"],
  "pending_proof": [],
  "approval_needed": [],
  "issues": [
    {
      "id": "18",
      "title": "Dependent UI",
      "category": "blocked",
      "status": "blocked",
      "reason": "await_dependencies",
      "summary": "Ticket 18 is waiting for unfinished dependencies.",
      "recommended_next_step": "await_dependencies"
    },
    {
      "id": "19",
      "title": "Dependent API",
      "category": "blocked",
      "status": "blocked",
      "reason": "await_dependencies",
      "summary": "Ticket 19 is waiting for unfinished dependencies.",
      "recommended_next_step": "await_dependencies"
    }
  ],
  "backlog_complete": false,
  "spec_reevaluation": {"status":"not_run"},
  "recovery": {"status":"not_needed"}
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
  "ok": false,
  "error": "secret-token-should-stay-in-adapter-artifact",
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
  export ORCHESTRATOR_TEST_RUN_REEVALUATE_BODY=1
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
case "${ORCHESTRATOR_EXECUTION_PHASE:-}" in
  check)
    report_dir="$(dirname "$ORCHESTRATOR_PROMPT_FILE")"
    cat > "$report_dir/report.md" <<'REPORT'
# g8ldfish Check Report

- Status: diagnosed
- Summary: test coding-agent check report created.
- Next: use the recommended command from deterministic check JSON.
REPORT
    ;;
  reevaluate)
    cat > "$ORCHESTRATOR_REEVALUATION_JSON_FILE" <<'JSON'
{"status":"accomplished","goal_accomplished":true,"summary":"The bounded recovery confirmed the integrated branch.","why_not":[],"evidence":["The exact integration head satisfied the shared spec."],"pr_summary":"The recovered final review confirmed PR readiness."}
JSON
    cat > "$ORCHESTRATOR_REEVALUATION_REPORT_FILE" <<'REPORT'
# Spec Reevaluation

The bounded recovery confirmed the integrated branch.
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
  [[ "$output" == *"Run                001"* ]]
  [[ "$output" == *"Status             needs attention"* ]]
  [[ "$output" == *"Check report"* ]]
  [[ "$output" == *"Ticket 14 needs attention"* ]]
  [[ "$output" == *"What happened: Agent execution hit its time budget."* ]]
  [[ "$output" == *"What Goldfish tried: Goldfish made 3 automatic attempt(s) and preserved the resulting evidence."* ]]
  [[ "$output" == *"What remains:"* ]]
  [[ "$output" == *"No target interaction proof was captured."* ]]
  [[ "$output" == *"Recommended fix: Give the worker more time and retry the ticket."* ]]
  [[ "$output" == *"Reusable agent prompt:"* ]]
  [[ "$output" == *"Next command: g8ldfish retry 001"* ]]
  [[ "$output" == *"Waiting: 1 ticket(s) will continue after the root issue is fixed."* ]]
  [[ "$output" != *"Ticket 14: g8ldfish retry 001"* ]]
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
  [ "$(jq -r '.next_steps[0].command' <<< "$output")" = "g8ldfish retry 001" ]
}

@test "check streams large diagnostic evidence without process argument overflow" {
  write_checked_run
  jq '.issues[0].evidence.large = ("LARGE_REPORT_SENTINEL:" + ("x" * 262144))' \
    "$ORCHESTRATOR_ROOT/runs/001/summary.json" > "$ORCHESTRATOR_ROOT/runs/001/summary.json.tmp"
  mv "$ORCHESTRATOR_ROOT/runs/001/summary.json.tmp" "$ORCHESTRATOR_ROOT/runs/001/summary.json"

  run bash "$ORCHESTRATOR_REPO/check.sh" --json

  [ "$status" -eq 0 ]
  [ "$(jq -r '.ok' <<< "$output")" = "true" ]
  [ "$(jq -r '.issues[0].evidence.large | startswith("LARGE_REPORT_SENTINEL:")' <<< "$output")" = "true" ]
  [ "$(jq -r '.issues[0].evidence.large | length' <<< "$output")" -gt 262144 ]
}

@test "check normalizes missing root guidance with exact executable commands" {
  write_checked_run
  jq 'del(.issues[0].recommended_fix, .issues[0].agent_fix_prompt, .issues[0].unmet_acceptance, .issues[0].unmet_proof)' \
    "$ORCHESTRATOR_ROOT/runs/001/summary.json" > "$ORCHESTRATOR_ROOT/runs/001/summary.json.tmp"
  mv "$ORCHESTRATOR_ROOT/runs/001/summary.json.tmp" "$ORCHESTRATOR_ROOT/runs/001/summary.json"
  write_check_worker

  run bash "$ORCHESTRATOR_REPO/check.sh" --json

  [ "$status" -eq 0 ]
  [ "$(jq -r '.issues[0] | [.what_happened,.what_tried,.what_remains,.recommended_fix,.agent_fix_prompt,.next_command] | all(type == "string" and length > 0)' <<< "$output")" = "true" ]
  [ "$(jq -r '.issues[0].next_command' <<< "$output")" = "g8ldfish retry 001" ]
  [ "$(jq -r '.issues[1].next_command' <<< "$output")" = "g8ldfish resume 001" ]
}

@test "check renders deterministic diagnosis without launching the configured agent" {
  write_checked_run
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
if [[ "${ORCHESTRATOR_EXECUTION_PHASE:-}" == "check" ]]; then
  printf 'unexpected check agent launch\n' > "$ORCHESTRATOR_PROJECT_ROOT/check-agent-called"
  exit 7
fi
SCRIPT

  run bash "$ORCHESTRATOR_REPO/check.sh" --json

  [ "$status" -eq 0 ]
  [ "$(jq -r '.ok' <<< "$output")" = "true" ]
  [ "$(jq -r '.check_report.status' <<< "$output")" = "deterministic" ]
  [ "$(jq -r '.check_report.agent_generated' <<< "$output")" = "false" ]
  [ "$(jq -r '.check_report.error' <<< "$output")" = "null" ]
  [ ! -e "$PROJECT_ROOT/check-agent-called" ]
  [ "$(jq -r '.issues[0].what_happened' <<< "$output")" = "Agent execution hit its time budget." ]
  [ "$(jq -r '.issues[0].next_command' <<< "$output")" = "g8ldfish retry 001" ]
}

@test "check collapses dependency-only diagnosis into one coherent resume step" {
  write_dependency_only_run
  write_check_worker

  run bash "$ORCHESTRATOR_REPO/check.sh"

  [ "$status" -eq 0 ]
  [[ "$output" == *"Waiting: 2 ticket(s) are waiting for unfinished dependencies."* ]]
  [[ "$output" == *"- g8ldfish resume 001"* ]]
  [[ "$output" != *"after the root issue"* ]]

  run bash "$ORCHESTRATOR_REPO/check.sh" --json

  [ "$status" -eq 0 ]
  [ "$(jq -r '.next_steps | length' <<< "$output")" -eq 1 ]
  [ "$(jq -r '.next_steps[0].command' <<< "$output")" = "g8ldfish resume 001" ]
  [ "$(jq -r '[.issues[].next_command] | unique == ["g8ldfish resume 001"]' <<< "$output")" = "true" ]
}

@test "check quiet suppresses human and agent progress output" {
  write_checked_run
  write_check_worker

  run bash "$ORCHESTRATOR_REPO/check.sh" --quiet

  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "check quiet suppresses recovery prompts" {
  write_unconfirmed_run

  run bash "$ORCHESTRATOR_REPO/check.sh" --quiet

  [ "$status" -eq 0 ]
  [ -z "$output" ]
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
  [ "$(jq -r '.issues[0].next_command' <<< "$output")" = "g8ldfish resume 001" ]
  [ "$(jq -r '.issues[0].evidence.nested_ticket_output_count' <<< "$output")" = "1" ]
  [ "$(jq -r '.adapter_artifacts[0].nested_ticket_array_count' <<< "$output")" = "1" ]
  [ "$(jq -r '.adapter_artifacts[0].error_present' <<< "$output")" = "true" ]
  [ "$(jq -r '.issues[0].evidence.adapter_error_count' <<< "$output")" = "1" ]
  [[ "$output" != *"secret-token-should-stay-in-adapter-artifact"* ]]
  [ "$(jq -r '.next_steps[0].recommended_next_step' <<< "$output")" = "inspect_pre_summary_failure" ]
  [ "$(jq -r '.next_steps[0].command' <<< "$output")" = "g8ldfish resume 001" ]
  [ "$(jq -r '.check_report.report_file | endswith("/check_reports/001/report.md")' <<< "$output")" = "true" ]
}

@test "check prints pre-summary runs without treating them as missing" {
  write_presummary_run
  write_check_worker

  run bash "$ORCHESTRATOR_REPO/check.sh"

  [ "$status" -eq 0 ]
  [[ "$output" == *"Status             stopped before startup completed"* ]]
  [[ "$output" == *"Summary            not written"* ]]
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
  [[ "$output" == *"Final review       not confirmed"* ]]
  [[ "$output" == *"PR readiness       not ready"* ]]
  [[ "$output" == *"Failed             -"* ]]
  [[ "$output" == *"Blocked            -"* ]]
  [[ "$output" == *"Pending proof      -"* ]]
  [[ "$output" == *"Awaiting approval  -"* ]]
  [[ "$output" == *"Recovery Guidance"* ]]
  [[ "$output" == *"What Goldfish tried"* ]]
  [[ "$output" == *"What remains"* ]]
  [[ "$output" == *"Recommended fix"* ]]
  [[ "$output" == *"Reusable Agent Prompt"* ]]
  [[ "$output" == *"git status --short"* ]]
  [[ "$output" != *"final_review_unconfirmed"* ]]
  [[ "$output" != *"No retry needed."* ]]
}

@test "check strips terminal controls from artifact text without changing JSON evidence" {
  local report_file="$TEST_ROOT/hostile-check-report.json"
  jq -n --arg hostile "$(printf '\033]0;owned\a\033[31m\302\200\342\200\256visible evidence\033[0m\r')" '{
    run_id:"001",
    scope:"run",
    status:"blocked",
    ready_for_pr:false,
    processed:[],failed:["1"],blocked:[],pending_proof:[],approval_needed:[],
    summary_file:$hostile,
    check_report:{available:false,error:$hostile},
    spec_reevaluation:{status:"unconfirmed"},
    recovery:{
      status:"manual_review_required",
      what_happened:$hostile,
      error:$hostile,
      what_tried:$hostile,
      what_remains:$hostile,
      recommended_fix:$hostile,
      agent_fix_prompt:$hostile,
      next_command:$hostile
    },
    fix:{
      status:"failed",
      before:{status:$hostile,final_review_status:$hostile,ready_for_pr:false},
      after:{status:$hostile,final_review_status:$hostile,ready_for_pr:false},
      error:$hostile
    },
    issues:[{
      id:"1",category:"failed",reason:$hostile,summary:$hostile,error:$hostile,
      what_happened:$hostile,what_tried:$hostile,what_remains:$hostile,
      recommended_fix:$hostile,agent_fix_prompt:$hostile,next_command:$hostile,
      recommended_next_step:$hostile,
      quality_review:{status:"failed",highest_severity:"high",report_file:$hostile,findings:[{severity:"high",category:"security",evidence:$hostile}]},
      independent_verification:{status:"failed",candidate_sha:$hostile,findings:[{severity:"high",category:"security",evidence:$hostile}]},
      log_file:$hostile,completion_report_file:$hostile,evidence:{worker_exit_code:1}
    }],
    next_steps:[{ticket_id:"1",command:$hostile}]
  }' > "$report_file"

  run env REPORT_FILE="$report_file" ORCHESTRATOR_JSON=false ORCHESTRATOR_QUIET=false bash -c '
    set -euo pipefail
    source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
    report_json="$(cat "$REPORT_FILE")"
    VERBOSE_OUTPUT=true
    _print_check_report "$report_json"
    VERBOSE_OUTPUT=false
    _print_check_report "$report_json"
  '

  [ "$status" -eq 0 ]
  [[ "$output" != *$'\033'* ]]
  [[ "$output" != *$'\r'* ]]
  [[ "$output" != *$'\302\200'* ]]
  [[ "$output" != *$'\342\200\256'* ]]
  [[ "$output" == *"visible evidence"* ]]
  jq -e '.recovery.what_happened | contains("\u001b")' "$report_file" > /dev/null
  jq -e '.recovery.what_happened | contains("\u0080") and contains("\u202e")' "$report_file" > /dev/null
}

@test "terminal sanitizer strips raw C1 control bytes" {
  run bash -c 'source "$1"; printf "\23331mred\235title\234visible\234" | _terminal_safe_text' \
    _ "$ORCHESTRATOR_REPO/funcs/output.sh"

  [ "$status" -eq 0 ]
  [ "$output" = "31mredtitlevisible" ]
}

@test "check report is deterministic and does not create an agent prompt" {
  write_checked_run
  write_check_worker

  run bash "$ORCHESTRATOR_REPO/check.sh" --json

  [ "$status" -eq 0 ]
  report_dir="$(dirname "$(jq -r '.check_report.report_file' <<< "$output")")"
  [ "$(jq -r '.check_report.status' <<< "$output")" = "deterministic" ]
  [ -f "$report_dir/report.md" ]
  [ ! -e "$report_dir/prompt.md" ]
  [ ! -e "$report_dir/logs/report.log" ]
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
  [ "$(jq -r '.next_steps[0].command' <<< "$output")" = "g8ldfish retry 001" ]
  [ "$(jq -r '.check_report.report_file | endswith("/check_reports/001/report.md")' <<< "$output")" = "true" ]
  [ -f "$(jq -r '.check_report.report_file' <<< "$output")" ]
}

@test "check ticket preserves proof recovery policy fields" {
  write_checked_run
  rm -f "$ORCHESTRATOR_ROOT/runs/001/summary.json"
  jq '
    .status = "blocked"
    | .phase = "proof_verify"
    | .reason = "proof_inconclusive"
    | .summary = "Proof remains incomplete."
    | .recommended_next_step = "proof_blocked"
    | .implementation_status = "complete"
    | .local_verification_status = "passed"
    | .proof_status = "blocked"
    | .provisional_integration = true
    | .unmet_proof = ["The browser proof is incomplete."]
    | .block_classification = "proof_inconclusive"
    | .completion_report = {requires_manual_follow_up:false,block_classification:"proof_inconclusive"}
    | .execution_policy = {proof_auto_repair_attempts:1}
  ' "$ORCHESTRATOR_ROOT/runs/001/results/14.json" > "$ORCHESTRATOR_ROOT/runs/001/results/14.json.tmp"
  mv "$ORCHESTRATOR_ROOT/runs/001/results/14.json.tmp" "$ORCHESTRATOR_ROOT/runs/001/results/14.json"

  run bash "$ORCHESTRATOR_REPO/check.sh" 1 --ticket 14 --json

  [ "$status" -eq 0 ]
  [ "$(jq -r '.issues[0].automatic_proof_repair_available' <<< "$output")" = "true" ]
  [ "$(jq -r '.issues[0].provisional_integration' <<< "$output")" = "true" ]
  [ "$(jq -r '.issues[0].block_classification' <<< "$output")" = "proof_inconclusive" ]
  [ "$(jq -r '.issues[0].next_command' <<< "$output")" = "g8ldfish check 001 --fix" ]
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

@test "check fix reuses diagnosis and reports non-auto-fixable before and after state" {
  write_checked_run
  write_check_worker

  run bash "$ORCHESTRATOR_REPO/check.sh" 1 --json
  [ "$status" -eq 0 ]
  first_report="$(jq -r '.check_report.report_file' <<< "$output")"

  run bash "$ORCHESTRATOR_REPO/check.sh" 1 --fix --json

  [ "$status" -eq 0 ]
  [ "$(jq -r '.fix.pre_fix_report.reused' <<< "$output")" = "true" ]
  [ "$(jq -r '.fix.pre_fix_report.report_file' <<< "$output")" = "$first_report" ]
  [ "$(jq -r '.fix.post_fix_report.reused' <<< "$output")" = "false" ]
  [ "$(jq -r '.check_report.report_file' <<< "$output")" != "$first_report" ]
  [ "$(jq -r '.fix.status' <<< "$output")" = "not_auto_fixable" ]
  [ "$(jq -r '.fix.attempted' <<< "$output")" = "false" ]
  [ "$(jq -r '.fix.changed' <<< "$output")" = "false" ]
  [ "$(jq -r '.fix.action.auto_fixable' <<< "$output")" = "false" ]
  [ "$(jq -r '.fix.evidence.command_lock.acquired' <<< "$output")" = "true" ]
  [ "$(jq -r '.fix.before.root_issue_count' <<< "$output")" -eq 1 ]
  [ "$(jq -r '.fix.after.root_issue_count' <<< "$output")" -eq 1 ]
  [ "$(jq -S -c '.fix.action' <<< "$output")" = "$(jq -S -c '.fix_eligibility' "$(jq -r '.fix.pre_fix_report.input_file' <<< "$output")")" ]
  [ ! -e "$(dirname "$first_report")/fix.md" ]
}

@test "check fix reruns only the bounded final review and records structured post-fix evidence" {
  local canonical reviewed_head attempt

  write_unconfirmed_run
  make_unconfirmed_run_auto_fixable
  write_check_worker
  for attempt in 1 2 3; do
    jq -n --argjson attempt "$attempt" '{attempt:$attempt,attempt_sequence:$attempt,exit_code:1}' \
      > "$ORCHESTRATOR_ROOT/runs/001/spec-reevaluation.attempt-${attempt}.json"
    printf 'prior attempt %s report\n' "$attempt" > "$ORCHESTRATOR_ROOT/runs/001/spec-reevaluation.attempt-${attempt}.md"
  done
  mkdir -p "$ORCHESTRATOR_ROOT/runs/001/tmp/final-review/attempt-3"
  printf 'preserve prior packet\n' > "$ORCHESTRATOR_ROOT/runs/001/tmp/final-review/attempt-3/sentinel"

  run bash "$ORCHESTRATOR_REPO/check.sh" 1 --fix --json

  [ "$status" -eq 0 ]
  [ "$(jq -r '.fix.action.action' <<< "$output")" = "rerun_final_review" ]
  [ "$(jq -r '.fix.action.auto_fixable' <<< "$output")" = "true" ]
  [ "$(jq -r '.fix.status' <<< "$output")" = "resolved" ]
  [ "$(jq -r '.fix.attempted' <<< "$output")" = "true" ]
  [ "$(jq -r '.fix.changed' <<< "$output")" = "true" ]
  [ "$(jq -r '.fix.before.final_review_status' <<< "$output")" = "unconfirmed" ]
  [ "$(jq -r '.fix.after.final_review_status' <<< "$output")" = "accomplished" ]
  [ "$(jq -r '.fix.after.ready_for_pr' <<< "$output")" = "true" ]
  [ "$(jq -r '.fix.evidence.action.final_review_status' <<< "$output")" = "accomplished" ]
  [ "$(jq -r '.fix.evidence.action.integration_worktree_removed' <<< "$output")" = "true" ]
  canonical="$ORCHESTRATOR_ROOT/worktrees/001/integration"
  reviewed_head="$(jq -r '.fix.evidence.action.integration_head' <<< "$output")"
  [ ! -e "$canonical" ]
  [ "$(git -C "$PROJECT_ROOT" rev-parse refs/heads/g8ldfish_001)" = "$reviewed_head" ]
  [ "$(jq -r '.spec_reevaluation.reviewed_commit_sha' "$ORCHESTRATOR_ROOT/runs/001/summary.json")" = "$(git -C "$PROJECT_ROOT" rev-parse refs/heads/g8ldfish_001)" ]
  [ "$(jq -r '.run_verification.spec_reevaluation.reviewed_commit_sha' "$ORCHESTRATOR_ROOT/runs/001/state.json")" = "$(git -C "$PROJECT_ROOT" rev-parse refs/heads/g8ldfish_001)" ]
  grep -Fqx -- "- Reviewed commit: $(git -C "$PROJECT_ROOT" rev-parse refs/heads/g8ldfish_001)" "$ORCHESTRATOR_ROOT/runs/001/pr-message.md"
  [ "$(jq -r '.check_report.reused' <<< "$output")" = "false" ]
  [ "$(jq -r '.check_report.status' <<< "$output")" = "deterministic" ]
  [ "$(jq -r '.check_report.agent_generated' <<< "$output")" = "false" ]
  [ "$(jq -r '.spec_reevaluation.status' "$(jq -r '.check_report.input_file' <<< "$output")")" = "accomplished" ]
  [ "$(jq -r '.fix.post_fix_report.report_file' <<< "$output")" = "$(jq -r '.check_report.report_file' <<< "$output")" ]
  [ "$(jq -r '.spec_reevaluation.status' "$ORCHESTRATOR_ROOT/runs/001/summary.json")" = "accomplished" ]
  [ "$(jq -r '.attempt' "$ORCHESTRATOR_ROOT/runs/001/spec-reevaluation.attempt-1.json")" = "1" ]
  [ "$(cat "$ORCHESTRATOR_ROOT/runs/001/spec-reevaluation.attempt-3.md")" = "prior attempt 3 report" ]
  [ -f "$ORCHESTRATOR_ROOT/runs/001/tmp/final-review/attempt-3/sentinel" ]
  [ -s "$ORCHESTRATOR_ROOT/runs/001/spec-reevaluation.attempt-4.json" ]
  [ "$(jq -r '.spec_reevaluation.final_review_attempt' "$ORCHESTRATOR_ROOT/runs/001/summary.json")" = "4" ]
  [[ "$(jq -r '.next_steps[0].command' <<< "$output")" == git\ log\ --oneline\ --decorate* ]]
  [[ "$(jq -r '.next_steps[0].command' <<< "$output")" != *"g8ldfish check"* ]]
}

@test "check fix exact-head validation supports canonical alphanumeric ticket ids" {
  write_unconfirmed_run
  make_unconfirmed_run_auto_fixable 'ABC_1'
  write_check_worker

  run bash "$ORCHESTRATOR_REPO/check.sh" 1 --fix --json

  [ "$status" -eq 0 ]
  [ "$(jq -r '.fix.status' <<< "$output")" = "resolved" ]
  [ "$(jq -r '.fix.action.target.head' <<< "$output")" = "$(jq -r '.integrated_commit_sha' "$ORCHESTRATOR_ROOT/runs/001/results/ABC_1.json")" ]
}

@test "check fix ignores poisoned run integration_dir and uses only the canonical Git worktree" {
  local victim canonical

  write_unconfirmed_run
  make_unconfirmed_run_auto_fixable
  victim="$TEST_ROOT/victim"
  mkdir -p "$victim"
  printf 'keep\n' > "$victim/sentinel"
  jq --arg poisoned "$ORCHESTRATOR_ROOT/worktrees/001/../../../../victim" '.integration_dir = $poisoned' \
    "$ORCHESTRATOR_ROOT/runs/001/run.json" > "$TEST_ROOT/run.json"
  mv "$TEST_ROOT/run.json" "$ORCHESTRATOR_ROOT/runs/001/run.json"
  write_check_worker

  run bash "$ORCHESTRATOR_REPO/check.sh" 1 --fix --json

  [ "$status" -eq 0 ]
  [ "$(jq -r '.fix.status' <<< "$output")" = "resolved" ]
  canonical="$ORCHESTRATOR_ROOT/worktrees/001/integration"
  [ "$(normalize_logged_path "$(jq -r '.integration_dir' "$ORCHESTRATOR_ROOT/runs/001/summary.json")")" = "$(normalize_logged_path "$canonical")" ]
  [ -f "$victim/sentinel" ]
}

@test "check fix takes branch identity from immutable trust instead of poisoned run metadata" {
  write_unconfirmed_run
  make_unconfirmed_run_auto_fixable
  jq '.integration_branch = "attacker_branch" | .base.commit = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"' \
    "$ORCHESTRATOR_ROOT/runs/001/run.json" > "$TEST_ROOT/run.json"
  mv "$TEST_ROOT/run.json" "$ORCHESTRATOR_ROOT/runs/001/run.json"
  write_check_worker

  run bash "$ORCHESTRATOR_REPO/check.sh" 1 --fix --json

  [ "$status" -eq 0 ]
  [ "$(jq -r '.fix.status' <<< "$output")" = "resolved" ]
  [ "$(jq -r '.fix.action.target.integration_branch' <<< "$output")" = "g8ldfish_001" ]
  [ "$(jq -r '.fix.action.target.head' <<< "$output")" = "$(git -C "$PROJECT_ROOT" rev-parse refs/heads/g8ldfish_001)" ]
}

@test "check refuses bounded recovery after immutable cohort mutation" {
  write_unconfirmed_run
  make_unconfirmed_run_auto_fixable
  jq '.tickets[0].title = "mutated by worker"' "$ORCHESTRATOR_ROOT/runs/001/ticket-cohort.json" > "$TEST_ROOT/cohort.json"
  mv "$TEST_ROOT/cohort.json" "$ORCHESTRATOR_ROOT/runs/001/ticket-cohort.json"

  run bash "$ORCHESTRATOR_REPO/check.sh" 1 --json

  [ "$status" -eq 0 ]
  [ "$(jq -r '.fix_eligibility.auto_fixable' <<< "$output")" = "false" ]
  [ "$(jq -r '.next_steps[0].command' <<< "$output")" = "git status --short --branch" ]
  [[ "$(jq -r '.recovery.agent_fix_prompt' <<< "$output")" != *"check 001 --fix"* ]]
}

@test "non-auto-fixable final review does not recommend check fix again" {
  write_unconfirmed_run

  run bash "$ORCHESTRATOR_REPO/check.sh" 1 --json

  [ "$status" -eq 0 ]
  [ "$(jq -r '.fix_eligibility.auto_fixable' <<< "$output")" = "false" ]
  [ "$(jq -r '.next_steps[0].command' <<< "$output")" = "git status --short --branch" ]
  [ "$(jq -r '.recovery.next_command' <<< "$output")" = "git status --short --branch" ]
  [[ "$(jq -c '{next_steps,recovery,issues}' <<< "$output")" != *"g8ldfish check 001 --fix"* ]]
}

@test "check fix rejects a noncanonical integration worktree without removing it" {
  local wrong_worktree

  write_unconfirmed_run
  make_unconfirmed_run_auto_fixable
  wrong_worktree="$TEST_ROOT/wrong-integration"
  git -C "$PROJECT_ROOT" worktree add "$wrong_worktree" g8ldfish_001 >/dev/null
  write_check_worker

  run bash "$ORCHESTRATOR_REPO/check.sh" 1 --fix --json

  [ "$status" -eq 0 ]
  [ "$(jq -r '.fix.action.auto_fixable' <<< "$output")" = "false" ]
  [ "$(jq -r '.fix.action.reason' <<< "$output")" = "The recorded integration branch is checked out in a noncanonical worktree; bounded recovery fails closed." ]
  [ -d "$wrong_worktree" ]
  [ ! -e "$ORCHESTRATOR_ROOT/worktrees/001/integration" ]
}

@test "check fix preserves dirty canonical integration worktree changes" {
  local canonical

  write_unconfirmed_run
  make_unconfirmed_run_auto_fixable
  canonical="$ORCHESTRATOR_ROOT/worktrees/001/integration"
  mkdir -p "$(dirname "$canonical")"
  git -C "$PROJECT_ROOT" worktree add "$canonical" g8ldfish_001 >/dev/null
  printf 'preserve me\n' > "$canonical/operator-note.txt"

  run bash "$ORCHESTRATOR_REPO/check.sh" 1 --fix --json

  [ "$status" -eq 0 ]
  [ "$(jq -r '.fix.action.auto_fixable' <<< "$output")" = "false" ]
  [ "$(jq -r '.fix.action.reason' <<< "$output")" = "The canonical integration worktree has uncommitted changes; bounded recovery preserved them and stopped." ]
  [ -f "$canonical/operator-note.txt" ]
}

@test "check fix rejects a symlinked canonical worktree ancestor" {
  local outside linked

  write_unconfirmed_run
  make_unconfirmed_run_auto_fixable
  outside="$TEST_ROOT/outside-worktrees"
  linked="$ORCHESTRATOR_ROOT/worktrees/001"
  mkdir -p "$outside" "$(dirname "$linked")"
  ln -s "$outside" "$linked" 2>/dev/null || skip "symlink creation is unavailable"
  [[ -L "$linked" ]] || skip "this platform does not represent the test path as a symbolic link"

  run bash "$ORCHESTRATOR_REPO/check.sh" 1 --fix --json

  [ "$status" -eq 0 ]
  [ "$(jq -r '.fix.action.auto_fixable' <<< "$output")" = "false" ]
  [ "$(jq -r '.fix.action.reason' <<< "$output")" = "The canonical integration worktree path is outside its owned root or crosses a symbolic link." ]
  [ ! -e "$outside/integration" ]
}

@test "check fix rejects the integration branch in the main project worktree before dispatch" {
  write_unconfirmed_run
  make_unconfirmed_run_auto_fixable
  git -C "$PROJECT_ROOT" checkout g8ldfish_001 >/dev/null
  write_check_worker

  run bash "$ORCHESTRATOR_REPO/check.sh" 1 --fix --json

  [ "$status" -eq 0 ]
  [ "$(jq -r '.fix.action.auto_fixable' <<< "$output")" = "false" ]
  [ "$(jq -r '.fix.attempted' <<< "$output")" = "false" ]
  [ "$(jq -r '.fix.action.reason' <<< "$output")" = "The integration branch is checked out in the main project worktree; switch away before bounded recovery." ]
  [ ! -e "$ORCHESTRATOR_ROOT/worktrees/001/integration" ]
}

@test "check consumption revokes stale readiness when the reviewed branch moves" {
  local integration_dir

  write_unconfirmed_run
  make_unconfirmed_run_auto_fixable
  write_check_worker
  run bash "$ORCHESTRATOR_REPO/check.sh" 1 --fix --json
  [ "$status" -eq 0 ]
  integration_dir="$ORCHESTRATOR_ROOT/worktrees/001/integration"
  mkdir -p "$(dirname "$integration_dir")"
  git -C "$PROJECT_ROOT" worktree add "$integration_dir" g8ldfish_001 >/dev/null
  git -C "$integration_dir" commit --allow-empty -m 'move after review' >/dev/null

  run bash "$ORCHESTRATOR_REPO/check.sh" 1 --json

  [ "$status" -eq 0 ]
  [ "$(jq -r '.ready_for_pr' <<< "$output")" = "false" ]
  [ "$(jq -r '.spec_reevaluation.status' <<< "$output")" = "unconfirmed" ]
  [ "$(jq -r '[.issues[].reason] | index("final_review_stale") != null' <<< "$output")" = "true" ]
}

@test "check consumption revokes readiness when canonical final review JSON is missing" {
  write_unconfirmed_run
  make_unconfirmed_run_auto_fixable
  write_check_worker
  run bash "$ORCHESTRATOR_REPO/check.sh" 1 --fix --json
  [ "$status" -eq 0 ]
  rm "$ORCHESTRATOR_ROOT/runs/001/spec-reevaluation.json"

  run bash "$ORCHESTRATOR_REPO/check.sh" 1 --json

  [ "$status" -eq 0 ]
  [ "$(jq -r '.ready_for_pr' <<< "$output")" = "false" ]
  [ "$(jq -r '[.issues[].reason] | index("final_review_stale") != null' <<< "$output")" = "true" ]
}

@test "check consumption ignores poisoned PR paths and requires the canonical artifact" {
  local victim reviewed

  write_unconfirmed_run
  make_unconfirmed_run_auto_fixable
  write_check_worker
  run bash "$ORCHESTRATOR_REPO/check.sh" 1 --fix --json
  [ "$status" -eq 0 ]
  reviewed="$(jq -r '.spec_reevaluation.reviewed_commit_sha' "$ORCHESTRATOR_ROOT/runs/001/summary.json")"
  victim="$TEST_ROOT/unrelated-pr.md"
  printf '%s\n' "- Reviewed commit: $reviewed" '- Ready for PR: true' > "$victim"
  rm "$ORCHESTRATOR_ROOT/runs/001/pr-message.md"
  jq --arg victim "$victim" '.pr_message_file = $victim' "$ORCHESTRATOR_ROOT/runs/001/summary.json" > "$TEST_ROOT/summary.json"
  mv "$TEST_ROOT/summary.json" "$ORCHESTRATOR_ROOT/runs/001/summary.json"

  run bash "$ORCHESTRATOR_REPO/check.sh" 1 --json

  [ "$status" -eq 0 ]
  [ "$(jq -r '.ready_for_pr' <<< "$output")" = "false" ]
  [ "$(jq -r '[.issues[].reason] | index("final_review_stale") != null' <<< "$output")" = "true" ]
}

@test "check fix rejects and cleans final review agent worktree mutations" {
  local canonical

  write_unconfirmed_run
  make_unconfirmed_run_auto_fixable
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
if [[ "${ORCHESTRATOR_EXECUTION_PHASE:-}" == "reevaluate" ]]; then
  printf 'unexpected mutation\n' > "$ORCHESTRATOR_WORKTREE/reviewer-mutation.txt"
fi
SCRIPT

  run env ORCHESTRATOR_TEST_RUN_REEVALUATE_BODY=1 bash "$ORCHESTRATOR_REPO/check.sh" 1 --fix --json

  [ "$status" -eq 0 ]
  [ "$(jq -r '.fix.status' <<< "$output")" = "failed" ]
  [[ "$(jq -r '.fix.error' <<< "$output")" == *"modified the integration worktree"* ]]
  [ "$(jq -r '.final_review_attempts' "$ORCHESTRATOR_ROOT/runs/001/spec-reevaluation.json")" -eq 1 ]
  [ "$(jq -r '.failure_reason' "$ORCHESTRATOR_ROOT/runs/001/spec-reevaluation.json")" = "reviewer_mutated_worktree" ]
  canonical="$ORCHESTRATOR_ROOT/worktrees/001/integration"
  [ -d "$canonical" ]
  [ ! -e "$canonical/reviewer-mutation.txt" ]
  [ "$(jq -r '.spec_reevaluation.status' "$ORCHESTRATOR_ROOT/runs/001/summary.json")" = "unconfirmed" ]
}

@test "check fix never launches a pre-lock diagnosis agent" {
  write_unconfirmed_run
  make_unconfirmed_run_auto_fixable
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
if [[ "${ORCHESTRATOR_EXECUTION_PHASE:-}" == "check" ]]; then
  printf 'unexpected check agent launch\n' > "$ORCHESTRATOR_PROJECT_ROOT/check-agent-called"
fi
SCRIPT

  run bash "$ORCHESTRATOR_REPO/check.sh" 1 --fix --json

  [ "$status" -eq 0 ]
  [ ! -e "$PROJECT_ROOT/check-agent-called" ]
  [ "$(jq -r '.fix.pre_fix_report.agent_generated' <<< "$output")" = "false" ]
}

@test "check fix rejects an integration branch rewound to an earlier processed ticket" {
  local first_head second_head cohort_oid

  write_unconfirmed_run
  make_unconfirmed_run_auto_fixable
  first_head="$(git -C "$PROJECT_ROOT" rev-parse HEAD)"
  git -C "$PROJECT_ROOT" commit --allow-empty -m "second integrated ticket" >/dev/null
  second_head="$(git -C "$PROJECT_ROOT" rev-parse HEAD)"
  git -C "$PROJECT_ROOT" branch -f g8ldfish_001 "$second_head"
  jq -n --arg head "$second_head" '{id:"2",status:"success",integrated_commit_sha:$head}' \
    > "$ORCHESTRATOR_ROOT/runs/001/results/2.json"
  jq '.processed = ["1", "2"]' "$ORCHESTRATOR_ROOT/runs/001/summary.json" \
    > "$ORCHESTRATOR_ROOT/runs/001/summary.json.tmp"
  mv "$ORCHESTRATOR_ROOT/runs/001/summary.json.tmp" "$ORCHESTRATOR_ROOT/runs/001/summary.json"
  jq '.ticket_ids = ["1", "2"] | .tickets += [{id:"2",title:"Second integrated ticket",status:"Done",failure_count:0,approval_entry:null}]' \
    "$ORCHESTRATOR_ROOT/runs/001/ticket-cohort.json" > "$TEST_ROOT/cohort.json"
  mv "$TEST_ROOT/cohort.json" "$ORCHESTRATOR_ROOT/runs/001/ticket-cohort.json"
  cohort_oid="$(git -C "$PROJECT_ROOT" hash-object --no-filters "$ORCHESTRATOR_ROOT/runs/001/ticket-cohort.json")"
  jq --arg head "$second_head" --arg cohort_oid "$cohort_oid" \
    '.integration_head = $head | .cohort = {oid:$cohort_oid,ticket_ids:["1","2"]}' \
    "$ORCHESTRATOR_ROOT/runtime/run-trust/001.json" > "$TEST_ROOT/trust.json"
  mv "$TEST_ROOT/trust.json" "$ORCHESTRATOR_ROOT/runtime/run-trust/001.json"
  write_check_worker

  run bash "$ORCHESTRATOR_REPO/check.sh" 1 --json
  [ "$status" -eq 0 ]
  [ "$(jq -r '.fix_eligibility.auto_fixable' <<< "$output")" = "true" ]

  git -C "$PROJECT_ROOT" branch -f g8ldfish_001 "$first_head"
  run bash "$ORCHESTRATOR_REPO/check.sh" 1 --fix --json

  [ "$status" -eq 0 ]
  [ "$(jq -r '.fix.action.auto_fixable' <<< "$output")" = "false" ]
  [ "$(jq -r '.fix.attempted' <<< "$output")" = "false" ]
  [ "$(jq -r '.spec_reevaluation.status' "$ORCHESTRATOR_ROOT/runs/001/summary.json")" = "unconfirmed" ]
}

@test "check fix does not reuse a same-diagnosis report after run artifacts change" {
  write_checked_run
  write_check_worker
  run bash "$ORCHESTRATOR_REPO/check.sh" 1 --json
  [ "$status" -eq 0 ]
  first_identity="$(jq -S -c '.check_report.input_identity' <<< "$output")"
  jq '.issues[0].evidence.artifact_revision = 2' "$ORCHESTRATOR_ROOT/runs/001/summary.json" > "$TEST_ROOT/summary.json"
  mv "$TEST_ROOT/summary.json" "$ORCHESTRATOR_ROOT/runs/001/summary.json"

  run bash "$ORCHESTRATOR_REPO/check.sh" 1 --fix --json

  [ "$status" -eq 0 ]
  [ "$(jq -r '.fix.pre_fix_report.reused' <<< "$output")" = "false" ]
  [ "$(jq -S -c '.fix.pre_fix_report.input_identity' <<< "$output")" != "$first_identity" ]
}

@test "check fix rerenders when cached deterministic report prose was changed" {
  local first_report

  write_checked_run
  run bash "$ORCHESTRATOR_REPO/check.sh" 1 --json
  [ "$status" -eq 0 ]
  first_report="$(jq -r '.check_report.report_file' <<< "$output")"
  printf '# attacker-controlled cached report\n' > "$first_report"

  run bash "$ORCHESTRATOR_REPO/check.sh" 1 --fix --json

  [ "$status" -eq 0 ]
  [ "$(jq -r '.fix.pre_fix_report.reused' <<< "$output")" = "false" ]
  [ "$(jq -r '.fix.pre_fix_report.report_file' <<< "$output")" != "$first_report" ]
}

@test "check fix rerenders when cached deterministic input was changed" {
  local first_report first_input

  write_checked_run
  run bash "$ORCHESTRATOR_REPO/check.sh" 1 --json
  [ "$status" -eq 0 ]
  first_report="$(jq -r '.check_report.report_file' <<< "$output")"
  first_input="$(jq -r '.check_report.input_file' <<< "$output")"
  jq '.issues = []' "$first_input" > "$TEST_ROOT/tampered-input.json"
  mv "$TEST_ROOT/tampered-input.json" "$first_input"

  run bash "$ORCHESTRATOR_REPO/check.sh" 1 --fix --json

  [ "$status" -eq 0 ]
  [ "$(jq -r '.fix.pre_fix_report.reused' <<< "$output")" = "false" ]
  [ "$(jq -r '.fix.pre_fix_report.report_file' <<< "$output")" != "$first_report" ]
}

@test "check reports malformed summary as a deterministic invalid artifact" {
  write_checked_run
  printf '{not-json\n' > "$ORCHESTRATOR_ROOT/runs/001/summary.json"

  run bash "$ORCHESTRATOR_REPO/check.sh" 1 --json

  [ "$status" -eq 0 ]
  [ "$(jq -r '.status' <<< "$output")" = "invalid_artifact" ]
  [ "$(jq -r '.issues[0].reason' <<< "$output")" = "invalid_artifact" ]
  [ "$(jq -r '.issues[0].invalid_artifact.kind' <<< "$output")" = "summary" ]
  [[ "$output" != *"did not stabilize"* ]]
}

@test "check reports malformed state as a deterministic invalid artifact" {
  write_active_run
  printf '[]\n' > "$ORCHESTRATOR_ROOT/runs/001/state.json"

  run bash "$ORCHESTRATOR_REPO/check.sh" 1 --json

  [ "$status" -eq 0 ]
  [ "$(jq -r '.status' <<< "$output")" = "invalid_artifact" ]
  [ "$(jq -r '.issues[0].invalid_artifact.kind' <<< "$output")" = "state" ]
  [[ "$output" != *"did not stabilize"* ]]
}

@test "check reports a structurally malformed summary as a deterministic invalid artifact" {
  write_checked_run
  jq '.issues = true | .processed = {}' "$ORCHESTRATOR_ROOT/runs/001/summary.json" > "$TEST_ROOT/summary.json"
  mv "$TEST_ROOT/summary.json" "$ORCHESTRATOR_ROOT/runs/001/summary.json"

  run bash "$ORCHESTRATOR_REPO/check.sh" 1 --json

  [ "$status" -eq 0 ]
  [ "$(jq -r '.status' <<< "$output")" = "invalid_artifact" ]
  [ "$(jq -r '.issues[0].invalid_artifact.kind' <<< "$output")" = "summary" ]
  [[ "$output" != *"did not stabilize"* ]]
}

@test "check reports malformed nested issue evidence as a deterministic invalid artifact" {
  write_checked_run
  jq '.issues[0].unmet_acceptance = true' "$ORCHESTRATOR_ROOT/runs/001/summary.json" > "$TEST_ROOT/summary.json"
  mv "$TEST_ROOT/summary.json" "$ORCHESTRATOR_ROOT/runs/001/summary.json"

  run bash "$ORCHESTRATOR_REPO/check.sh" 1 --json

  [ "$status" -eq 0 ]
  [ "$(jq -r '.status' <<< "$output")" = "invalid_artifact" ]
  [ "$(jq -r '.issues[0].invalid_artifact.kind' <<< "$output")" = "summary" ]
  [[ "$output" != *"did not stabilize"* ]]
}

@test "ticket check reports malformed state history as a deterministic invalid artifact" {
  write_checked_run
  jq -n '{tickets:{"14":{id:"14",history:true}}}' > "$ORCHESTRATOR_ROOT/runs/001/state.json"

  run bash "$ORCHESTRATOR_REPO/check.sh" 1 --ticket 14 --json

  [ "$status" -eq 0 ]
  [ "$(jq -r '.status' <<< "$output")" = "invalid_artifact" ]
  [ "$(jq -r '.issues[0].invalid_artifact.kind' <<< "$output")" = "state" ]
  [[ "$output" != *"did not stabilize"* ]]
}

@test "ticket check reports structurally malformed result evidence as an invalid artifact" {
  write_checked_run
  jq '.quality_review = true' "$ORCHESTRATOR_ROOT/runs/001/results/14.json" > "$TEST_ROOT/result.json"
  mv "$TEST_ROOT/result.json" "$ORCHESTRATOR_ROOT/runs/001/results/14.json"

  run bash "$ORCHESTRATOR_REPO/check.sh" 1 --ticket 14 --json

  [ "$status" -eq 0 ]
  [ "$(jq -r '.status' <<< "$output")" = "invalid_artifact" ]
  [ "$(jq -r '.issues[0].invalid_artifact.kind' <<< "$output")" = "result" ]
  [[ "$output" != *"did not stabilize"* ]]
}

@test "check does not follow a symlinked canonical summary" {
  local victim summary_file

  write_checked_run
  victim="$TEST_ROOT/external-summary.json"
  summary_file="$ORCHESTRATOR_ROOT/runs/001/summary.json"
  printf '{"secret":"outside-summary-secret"}\n' > "$victim"
  rm "$summary_file"
  ln -s "$victim" "$summary_file" 2>/dev/null || skip "symlink creation is unavailable"
  [[ -L "$summary_file" ]] || skip "this platform does not represent the test path as a symbolic link"

  run bash "$ORCHESTRATOR_REPO/check.sh" 1 --json

  [ "$status" -eq 0 ]
  [ "$(jq -r '.issues[0].invalid_artifact.kind' <<< "$output")" = "summary" ]
  [[ "$output" != *"outside-summary-secret"* ]]
}

@test "ticket check does not follow a symlinked canonical result" {
  local victim result_file

  write_checked_run
  victim="$TEST_ROOT/external-result.json"
  result_file="$ORCHESTRATOR_ROOT/runs/001/results/14.json"
  printf '{"secret":"outside-result-secret"}\n' > "$victim"
  rm "$result_file"
  ln -s "$victim" "$result_file" 2>/dev/null || skip "symlink creation is unavailable"
  [[ -L "$result_file" ]] || skip "this platform does not represent the test path as a symbolic link"

  run bash "$ORCHESTRATOR_REPO/check.sh" 1 --ticket 14 --json

  [ "$status" -eq 0 ]
  [ "$(jq -r '.issues[0].invalid_artifact.kind' <<< "$output")" = "result" ]
  [[ "$output" != *"outside-result-secret"* ]]
}

@test "ticket check rejects an out-of-root completion report without reading it" {
  local victim result_file

  write_checked_run
  victim="$TEST_ROOT/14.attempt-3.completion.json"
  result_file="$ORCHESTRATOR_ROOT/runs/001/results/14.json"
  printf '{"secret":"outside-completion-secret"}\n' > "$victim"
  jq --arg completion "$victim" '.completion_report_file = $completion' "$result_file" > "$TEST_ROOT/result.json"
  mv "$TEST_ROOT/result.json" "$result_file"

  run bash "$ORCHESTRATOR_REPO/check.sh" 1 --ticket 14 --json

  [ "$status" -eq 0 ]
  [ "$(jq -r '.issues[0].invalid_artifact.kind' <<< "$output")" = "completion_report" ]
  [[ "$output" != *"outside-completion-secret"* ]]
  [[ "$output" != *"$victim"* ]]
}

@test "check report directories allocate atomically" {
  run bash -c '
    set -euo pipefail
    source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
    _check_next_report_dir 001 > "$TEST_ROOT/first" &
    first_pid=$!
    _check_next_report_dir 001 > "$TEST_ROOT/second" &
    second_pid=$!
    wait "$first_pid" "$second_pid"
    first="$(cat "$TEST_ROOT/first")"
    second="$(cat "$TEST_ROOT/second")"
    [[ "$first" != "$second" && -d "$first" && -d "$second" ]]
  '

  [ "$status" -eq 0 ]
}

@test "check rejects a symlinked report root" {
  local outside linked

  write_checked_run
  outside="$TEST_ROOT/outside-reports"
  linked="$ORCHESTRATOR_ROOT/runs/001/check_reports"
  mkdir -p "$outside"
  ln -s "$outside" "$linked" 2>/dev/null || skip "symlink creation is unavailable"
  [[ -L "$linked" ]] || skip "this platform does not represent the test path as a symbolic link"

  run bash "$ORCHESTRATOR_REPO/check.sh" 1 --json

  [ "$status" -eq 0 ]
  [ "$(jq -r '.check_report.ok' <<< "$output")" = "false" ]
  [[ "$(jq -r '.check_report.error' <<< "$output")" == *"symbolic-link path"* ]]
  [ -z "$(find "$outside" -mindepth 1 -print -quit)" ]
}

@test "check report allocator propagates a symlinked root failure" {
  local outside linked

  write_checked_run
  outside="$TEST_ROOT/outside-reports"
  linked="$ORCHESTRATOR_ROOT/runs/001/check_reports"
  mkdir -p "$outside"
  ln -s "$outside" "$linked" 2>/dev/null || skip "symlink creation is unavailable"
  [[ -L "$linked" ]] || skip "this platform does not represent the test path as a symbolic link"

  run bash -c '
    set -euo pipefail
    source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
    ORCHESTRATOR_JSON=true
    export ORCHESTRATOR_JSON
    _check_next_report_dir 001
  '

  [ "$status" -ne 0 ]
  [ "$(jq -r '.ok' <<< "$output")" = "false" ]
  [[ "$(jq -r '.error' <<< "$output")" == *"symbolic-link path"* ]]
  [ -z "$(find "$outside" -mindepth 1 -print -quit)" ]
}

@test "check report generator and ensure propagate allocator failure" {
  write_checked_run

  run bash -c '
    set -euo pipefail
    source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
    ORCHESTRATOR_JSON=true
    export ORCHESTRATOR_JSON
    snapshot="$(_check_capture_report_snapshot_json 001)"
    report="$(jq -c .report <<< "$snapshot")"
    identity="$(jq -c .input_identity <<< "$snapshot")"
    _check_next_report_dir() {
      _json_error "injected allocator failure"
      return 73
    }
    set +e
    generated="$(_check_generate_deterministic_report_json 001 "$report" "" "$identity")"
    generated_status=$?
    set -e
    ensured="$(_check_ensure_deterministic_report_json 001 "$report" false "" "$identity")"
    jq -n \
      --argjson generated "$generated" \
      --argjson ensured "$ensured" \
      --argjson generated_status "$generated_status" \
      "{generated:\$generated,ensured:\$ensured,generated_status:\$generated_status}"
  '

  [ "$status" -eq 0 ]
  [ "$(jq -r '.generated_status' <<< "$output")" -ne 0 ]
  [ "$(jq -r '.generated.ok' <<< "$output")" = "false" ]
  [ "$(jq -r '.generated.error' <<< "$output")" = "injected allocator failure" ]
  [ "$(jq -r '.ensured.ok' <<< "$output")" = "false" ]
  [ "$(jq -r '.ensured.error' <<< "$output")" = "injected allocator failure" ]
  [ ! -e "$ORCHESTRATOR_ROOT/runs/001/check_reports" ]
}

@test "check fix does not mutate after a report root rejection" {
  local outside linked summary_file result_file summary_oid result_oid

  write_checked_run
  outside="$TEST_ROOT/outside-reports"
  linked="$ORCHESTRATOR_ROOT/runs/001/check_reports"
  summary_file="$ORCHESTRATOR_ROOT/runs/001/summary.json"
  result_file="$ORCHESTRATOR_ROOT/runs/001/results/14.json"
  summary_oid="$(git hash-object --no-filters "$summary_file")"
  result_oid="$(git hash-object --no-filters "$result_file")"
  mkdir -p "$outside"
  ln -s "$outside" "$linked" 2>/dev/null || skip "symlink creation is unavailable"
  [[ -L "$linked" ]] || skip "this platform does not represent the test path as a symbolic link"

  run bash "$ORCHESTRATOR_REPO/check.sh" 1 --fix --json

  [ "$status" -eq 0 ]
  [ "$(jq -r '.check_report.ok' <<< "$output")" = "false" ]
  [ "$(jq -r 'has("fix")' <<< "$output")" = "false" ]
  [ "$(git hash-object --no-filters "$summary_file")" = "$summary_oid" ]
  [ "$(git hash-object --no-filters "$result_file")" = "$result_oid" ]
  [ ! -e "$ORCHESTRATOR_ROOT/runtime/command-lock" ]
  [ -z "$(find "$outside" -mindepth 1 -print -quit)" ]
}

@test "check rejects a canonical report temp symlink" {
  local report_dir victim

  write_checked_run
  report_dir="$ORCHESTRATOR_ROOT/runs/001/check_reports/001"
  victim="$TEST_ROOT/report-victim"
  mkdir -p "$report_dir"
  printf 'keep\n' > "$victim"
  ln -s "$victim" "$report_dir/input.json.tmp" 2>/dev/null || skip "symlink creation is unavailable"
  [[ -L "$report_dir/input.json.tmp" ]] || skip "this platform does not represent the test path as a symbolic link"

  run bash -c '
    set -euo pipefail
    source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
    RUN_ID=001
    RUN_DIR="$ORCHESTRATOR_ROOT/runs/001"
    export RUN_ID RUN_DIR
    snapshot="$(_check_capture_report_snapshot_json 001)"
    _check_next_report_dir() { printf "%s\n" "$ORCHESTRATOR_ROOT/runs/001/check_reports/001"; }
    _check_generate_deterministic_report_json 001 "$(jq -c .report <<< "$snapshot")" "" "$(jq -c .input_identity <<< "$snapshot")"
  '

  [ "$status" -ne 0 ]
  [ "$(cat "$victim")" = "keep" ]
}

@test "active ticket log appends do not destabilize a check report snapshot" {
  write_checked_run
  printf 'worker started\n' > "$ORCHESTRATOR_ROOT/runs/001/logs/14.attempt-1.log"

  run bash -c '
    set -euo pipefail
    source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
    RUN_ID=001
    RUN_DIR="$ORCHESTRATOR_ROOT/runs/001"
    export RUN_ID RUN_DIR
    eval "$(declare -f _check_artifact_manifest_json | sed "1s/_check_artifact_manifest_json/_original_check_artifact_manifest_json/")"
    printf "0\n" > "$TEST_ROOT/manifest-calls"
    _check_artifact_manifest_json() {
      local result calls
      result="$(_original_check_artifact_manifest_json "$@")"
      calls="$(cat "$TEST_ROOT/manifest-calls")"
      printf "%s\n" "$((calls + 1))" > "$TEST_ROOT/manifest-calls"
      printf "progress %s\n" "$calls" >> "$RUN_DIR/logs/14.attempt-1.log"
      printf "%s\n" "$result"
    }
    snapshot="$(_check_capture_report_snapshot_json 001 14)"
    jq -e ".input_identity.artifacts | any(.path == \"logs/14.attempt-*.log\" and .kind == \"path_set\")" <<< "$snapshot" >/dev/null
    [[ "$(cat "$TEST_ROOT/manifest-calls")" -eq 2 ]]
  '

  [ "$status" -eq 0 ]
}

@test "authoritative diagnosis mutation retries to a coherent artifact identity" {
  write_checked_run

  run bash -c '
    set -euo pipefail
    source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
    RUN_ID=001
    RUN_DIR="$ORCHESTRATOR_ROOT/runs/001"
    export RUN_ID RUN_DIR
    eval "$(declare -f _check_artifact_manifest_json | sed "1s/_check_artifact_manifest_json/_original_check_artifact_manifest_json/")"
    printf "0\n" > "$TEST_ROOT/manifest-calls"
    _check_artifact_manifest_json() {
      local result calls
      result="$(_original_check_artifact_manifest_json "$@")"
      calls="$(cat "$TEST_ROOT/manifest-calls")"
      printf "%s\n" "$((calls + 1))" > "$TEST_ROOT/manifest-calls"
      if [[ "$calls" -eq 0 ]]; then
        jq ".evidence.artifact_revision = 2" "$RUN_DIR/results/14.json" > "$TEST_ROOT/result.json"
        mv "$TEST_ROOT/result.json" "$RUN_DIR/results/14.json"
      fi
      printf "%s\n" "$result"
    }
    snapshot="$(_check_capture_report_snapshot_json 001 14)"
    jq -e --arg oid "$(git -C "$PROJECT_ROOT" hash-object --no-filters "$RUN_DIR/results/14.json")" \
      ".input_identity.artifacts | any(.path == \"results/14.json\" and .oid == \$oid)" <<< "$snapshot" >/dev/null
    jq -e ".report.result.evidence.artifact_revision == 2" <<< "$snapshot" >/dev/null
    [[ "$(cat "$TEST_ROOT/manifest-calls")" -ge 4 ]]
  '

  [ "$status" -eq 0 ]
}

@test "completed review command shell-escapes a dynamic trusted branch" {
  write_unconfirmed_run
  make_unconfirmed_run_auto_fixable
  jq '.integration_branch = "g8ldfish_001;echo_INJECTED"' "$ORCHESTRATOR_ROOT/runtime/run-trust/001.json" > "$TEST_ROOT/trust.json"
  mv "$TEST_ROOT/trust.json" "$ORCHESTRATOR_ROOT/runtime/run-trust/001.json"

  run bash -c '
    set -euo pipefail
    source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
    _check_completed_review_command 001 "{}"
  '

  [ "$status" -eq 0 ]
  [[ "$output" == *"g8ldfish_001\\;echo_INJECTED"* ]]
  [[ "$output" != *"g8ldfish_001;echo_INJECTED"* ]]
}

@test "check report allocation stops after bounded collisions" {
  run bash -c '
    set -euo pipefail
    source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
    mkdir() {
      if [[ "$1" == "-p" ]]; then
        command mkdir "$@"
      else
        command mkdir -p "$1"
        return 1
      fi
    }
    _check_next_report_dir 001
  '

  [ "$status" -ne 0 ]
  [[ "$output" == *"after 100 collisions"* ]]
}

@test "check report allocation surfaces a real mkdir failure immediately" {
  run bash -c '
    set -euo pipefail
    source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
    mkdir() {
      if [[ "$1" == "-p" ]]; then
        command mkdir "$@"
      else
        printf "synthetic allocation failure\n" >&2
        return 73
      fi
    }
    _check_next_report_dir 001
  '

  [ "$status" -ne 0 ]
  [[ "$output" == *"synthetic allocation failure"* ]]
  [[ "$output" != *"collisions"* ]]
}

@test "check fix generates deterministic reports and releases the project command lock" {
  write_checked_run
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
if [[ "${ORCHESTRATOR_EXECUTION_PHASE:-}" == "check" ]]; then
  printf 'unexpected check agent launch\n' > "$ORCHESTRATOR_PROJECT_ROOT/check-agent-called"
fi
SCRIPT

  run bash "$ORCHESTRATOR_REPO/check.sh" 1 --fix --json

  [ "$status" -eq 0 ]
  [ ! -e "$PROJECT_ROOT/check-agent-called" ]
  [ "$(jq -r '.fix.pre_fix_report.agent_generated' <<< "$output")" = "false" ]
  [ "$(jq -r '.fix.post_fix_report.agent_generated' <<< "$output")" = "false" ]
  [ ! -d "$ORCHESTRATOR_ROOT/runtime/command-lock" ]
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
