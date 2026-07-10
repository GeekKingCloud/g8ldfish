#!/usr/bin/env bats

setup() {
  export ORCHESTRATOR_REPO="${ORCHESTRATOR_REPO:-$(cd "$BATS_TEST_DIRNAME/../.." && pwd -P)}"
  source "$ORCHESTRATOR_REPO/tests/helpers/setup.bash"
  setup_test_repo
  source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
  _load_config
}

teardown() {
  teardown_test_repo
}

write_recovery_ticket() {
  local status="${1:-In Progress}"
  write_backlog <<JSON
{"tickets":[
  {"id":1,"title":"stale complete","description":"Recover stale completed work.","status":"$status","priority":"P1","size":"S","disciplines":["Core"]}
]}
JSON
  mkdir -p "$ORCHESTRATOR_ROOT/runs/001/tickets" "$ORCHESTRATOR_ROOT/runs/001/results" "$ORCHESTRATOR_ROOT/runs/001/logs" "$ORCHESTRATOR_ROOT/runs/001/notes" "$ORCHESTRATOR_ROOT/runtime/processes"
  _adapter_operation_get_ticket 1 > "$ORCHESTRATOR_ROOT/runs/001/tickets/1.json"
}

write_recovery_state() {
  RUN_ID=001
  RUN_DIR="$ORCHESTRATOR_ROOT/runs/001"
  export RUN_ID RUN_DIR
  _state_init
  _state_register_ticket "$RUN_DIR/tickets/1.json" 'implement' 'running' 0
  _state_record_ticket_attempt 1 1 'implement' 'running'
}

write_stale_process_record() {
  jq -n \
    --arg pid '999999' \
    --arg run_id '001' \
    --arg run_dir "$ORCHESTRATOR_ROOT/runs/001" \
    --arg agent_id '001-1' \
    --arg output_file "$ORCHESTRATOR_ROOT/runs/001/logs/1.attempt-1.log" \
    '{
      pid: ($pid | tonumber),
      run_id: $run_id,
      run_dir: $run_dir,
      agent_id: $agent_id,
      phase: "implement",
      output_file: $output_file,
      command: "test worker"
    }' > "$ORCHESTRATOR_ROOT/runtime/processes/999999.json"
}

write_complete_report() {
  cat > "$ORCHESTRATOR_ROOT/runs/001/notes/1.attempt-1.completion.json" <<'JSON'
{
  "verdict": "complete",
  "acceptance": [],
  "proof": [],
  "remaining_gaps": [],
  "requires_manual_follow_up": false,
  "phases": {
    "implementation": "complete",
    "local_verification": "passed",
    "proof": "not_run",
    "cleanup": "complete"
  }
}
JSON
}

write_already_integrated_success_result() {
  local result_file="$ORCHESTRATOR_ROOT/runs/001/results/1.json"
  local base_sha worker_commit integrated_commit integration_branch

  base_sha="$(git -C "$PROJECT_ROOT" rev-parse HEAD)"
  git -C "$PROJECT_ROOT" checkout -b worker/1-stale-complete "$base_sha" >/dev/null
  printf 'worker\n' > "$PROJECT_ROOT/recovered-result.txt"
  git -C "$PROJECT_ROOT" add recovered-result.txt
  git -C "$PROJECT_ROOT" commit -m "worker: #1 stale complete" >/dev/null
  worker_commit="$(git -C "$PROJECT_ROOT" rev-parse HEAD)"
  integration_branch="$(_integration_branch_name 001)"
  git -C "$PROJECT_ROOT" checkout -b "$integration_branch" "$base_sha" >/dev/null
  git -C "$PROJECT_ROOT" cherry-pick "$worker_commit" >/dev/null
  integrated_commit="$(git -C "$PROJECT_ROOT" rev-parse HEAD)"
  git -C "$PROJECT_ROOT" checkout main >/dev/null

  jq -n \
    --arg worker_commit "$worker_commit" \
    --arg integrated_commit "$integrated_commit" \
    --arg integration_branch "$integration_branch" \
    '{
      id: "1",
      title: "stale complete",
      status: "success",
      reason: "",
      agent_id: "001-1",
      branch: "worker/1-stale-complete",
      worktree: "",
      commit_sha: $worker_commit,
      integrated_commit_sha: $integrated_commit,
      integration_branch: $integration_branch,
      phase: "completed",
      attempt: 1,
      summary: "Worker passed.",
      recommended_next_step: "done",
      completion_verdict: "complete",
      unmet_acceptance: [],
      unmet_proof: [],
      proof_status: "not_required",
      implementation_status: "complete",
      local_verification_status: "passed",
      cleanup_status: "complete",
      provisional_integration: false,
      pending_proof: false,
      verification_contract: {},
      completion_report: {}
    }' > "$result_file"
}

@test "invalid restart source fails before stale-attempt recovery mutates tickets" {
  write_recovery_ticket "In Progress"
  write_recovery_state
  write_stale_process_record
  write_already_integrated_success_result

  run bash "$ORCHESTRATOR_REPO/run.sh" --restart 001 --dangerous --quiet --json

  [ "$status" -eq 1 ]
  [[ "$output" == *"no authoritative ticket cohort snapshot"* ]]
  [ "$(adapter_ticket_field 1 status)" = "In Progress" ]
  [ "$(jq -r '.recovered_after_stale_process // false' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "false" ]
  [ -f "$ORCHESTRATOR_ROOT/runtime/processes/999999.json" ]
}

@test "stale recovery repairs an already integrated success result" {
  write_recovery_ticket "In Progress"
  write_recovery_state
  write_stale_process_record
  write_already_integrated_success_result

  recovered="$(_stale_attempt_recover_runs_json '["001"]')"

  [ "$(printf '%s\n' "$recovered" | jq -r '.[0].status')" = "recovered" ]
  [ "$(jq -r '.recovered_after_stale_process' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "true" ]
  [ "$(jq -r '.recovery_source' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "result_file" ]
  [ "$(adapter_ticket_field 1 status)" = "Done" ]
  [ "$(jq -r '.tickets["1"].phase' "$ORCHESTRATOR_ROOT/runs/001/state.json")" = "completed" ]
  [ "$(jq -r '.tickets["1"].history[-1].reason' "$ORCHESTRATOR_ROOT/runs/001/state.json")" = "stale_process_completed_attempt" ]
}

@test "stale recovery rejects already integrated success with bogus commit proof" {
  write_recovery_ticket "In Progress"
  write_recovery_state
  write_stale_process_record
  write_already_integrated_success_result
  jq '.integrated_commit_sha = "def456"' "$ORCHESTRATOR_ROOT/runs/001/results/1.json" > "$ORCHESTRATOR_ROOT/runs/001/results/1.json.tmp"
  mv "$ORCHESTRATOR_ROOT/runs/001/results/1.json.tmp" "$ORCHESTRATOR_ROOT/runs/001/results/1.json"

  recovered="$(_stale_attempt_recover_runs_json '["001"]')"

  [ "$(printf '%s\n' "$recovered" | jq 'length')" -eq 0 ]
  [ "$(adapter_ticket_field 1 status)" = "In Progress" ]
  [ "$(jq -r '.recovered_after_stale_process // false' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "false" ]
}

@test "stale recovery rejects already integrated success with failed verification metadata" {
  write_recovery_ticket "In Progress"
  write_recovery_state
  write_stale_process_record
  write_already_integrated_success_result
  jq '.local_verification_status = "failed"' "$ORCHESTRATOR_ROOT/runs/001/results/1.json" > "$ORCHESTRATOR_ROOT/runs/001/results/1.json.tmp"
  mv "$ORCHESTRATOR_ROOT/runs/001/results/1.json.tmp" "$ORCHESTRATOR_ROOT/runs/001/results/1.json"

  recovered="$(_stale_attempt_recover_runs_json '["001"]')"

  [ "$(printf '%s\n' "$recovered" | jq 'length')" -eq 0 ]
  [ "$(adapter_ticket_field 1 status)" = "In Progress" ]
  [ "$(jq -r '.recovered_after_stale_process // false' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "false" ]
}

@test "stale recovery does not promote pre-integration success result to done" {
  write_recovery_ticket "In Progress"
  write_recovery_state
  write_stale_process_record
  cat > "$ORCHESTRATOR_ROOT/runs/001/results/1.json" <<JSON
{
  "id": "1",
  "title": "stale complete",
  "status": "success",
  "reason": "",
  "agent_id": "001-1",
  "branch": "worker/1-stale-complete",
  "worktree": "",
  "commit_sha": "abc123",
  "phase": "verify",
  "attempt": 1,
  "summary": "Worker passed.",
  "recommended_next_step": "integrate",
  "completion_verdict": "complete",
  "unmet_acceptance": [],
  "unmet_proof": [],
  "proof_status": "not_required",
  "implementation_status": "complete",
  "local_verification_status": "passed",
  "cleanup_status": "complete",
  "verification_contract": {},
  "completion_report": {}
}
JSON

  recovered="$(_stale_attempt_recover_runs_json '["001"]')"

  [ "$(printf '%s\n' "$recovered" | jq 'length')" -eq 0 ]
  [ "$(adapter_ticket_field 1 status)" = "In Progress" ]
  [ "$(jq -r '.recovered_after_stale_process // false' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "false" ]
  [ "$(jq -r '.tickets["1"].phase' "$ORCHESTRATOR_ROOT/runs/001/state.json")" = "implement" ]
}

@test "stale recovery integrates a complete report with dirty worker worktree" {
  write_recovery_ticket "In Progress"
  write_recovery_state
  write_stale_process_record
  write_complete_report
  base_sha="$(git -C "$PROJECT_ROOT" rev-parse HEAD)"
  mapfile -t worker_data < <(_prepare_worker_worktree 001 1 "stale complete" "$base_sha" 1)
  printf 'recovered\n' > "${worker_data[1]}/recovered.txt"

  recovered="$(_stale_attempt_recover_runs_json '["001"]')"

  [ "$(printf '%s\n' "$recovered" | jq -r '.[0].status')" = "recovered" ]
  [ "$(jq -r '.status' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "success" ]
  [ "$(jq -r '.recovery_source' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "completion_report" ]
  [ -n "$(jq -r '.commit_sha' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" ]
  [ -n "$(jq -r '.integrated_commit_sha' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" ]
  [ -f "$ORCHESTRATOR_ROOT/worktrees/001/integration/recovered.txt" ]
  [ "$(adapter_ticket_field 1 status)" = "Done" ]
}

@test "stale recovery honors the run metadata branch after the configured prefix changes" {
  local source_worktree="$TEST_ROOT/stale-source"
  write_recovery_ticket "In Progress"
  write_recovery_state
  write_stale_process_record
  write_complete_report
  git -C "$PROJECT_ROOT" worktree add -b retry-source "$source_worktree" main > /dev/null
  printf 'inherited stale baseline\n' > "$source_worktree/inherited-stale.txt"
  git -C "$source_worktree" add inherited-stale.txt
  git -C "$source_worktree" commit -m 'inherited stale recovery baseline' > /dev/null
  base_sha="$(git -C "$source_worktree" rev-parse HEAD)"
  git -C "$PROJECT_ROOT" worktree remove "$source_worktree" > /dev/null
  cat > "$ORCHESTRATOR_ROOT/runs/001/run.json" <<JSON
{
  "run_id": "001",
  "run_dir": "$ORCHESTRATOR_ROOT/runs/001",
  "integration_branch": "legacy_001",
  "integration_dir": "$ORCHESTRATOR_ROOT/worktrees/001/integration",
  "retry": {
    "source_run_id": "000",
    "source_integration_branch": "legacy_000",
    "source_commit": "$base_sha",
    "baseline_kind": "integration_branch"
  },
  "recovery": {"round": 0, "parent_run_id": null}
}
JSON
  G8LDFISH_BRANCH=newfish
  export G8LDFISH_BRANCH
  mapfile -t worker_data < <(_prepare_worker_worktree 001 1 "stale complete" "$base_sha" 1)
  printf 'recovered on recorded branch\n' > "${worker_data[1]}/recorded-branch.txt"

  recovered="$(_stale_attempt_recover_runs_json '["001"]')"

  [ "$(printf '%s\n' "$recovered" | jq -r '.[0].status')" = "recovered" ]
  [ "$(git -C "$PROJECT_ROOT" show legacy_001:inherited-stale.txt)" = "inherited stale baseline" ]
  [ "$(git -C "$PROJECT_ROOT" show legacy_001:recorded-branch.txt)" = "recovered on recorded branch" ]
  [ -z "$(git -C "$PROJECT_ROOT" branch --list newfish_001)" ]
  [ "$(jq -r '.integration_branch' "$ORCHESTRATOR_ROOT/runs/001/run.json")" = "legacy_001" ]
}

@test "stale recovery reuses an existing worker commit" {
  write_recovery_ticket "In Progress"
  write_recovery_state
  write_stale_process_record
  write_complete_report
  base_sha="$(git -C "$PROJECT_ROOT" rev-parse HEAD)"
  mapfile -t worker_data < <(_prepare_worker_worktree 001 1 "stale complete" "$base_sha" 1)
  printf 'committed\n' > "${worker_data[1]}/committed.txt"
  git -C "${worker_data[1]}" add committed.txt
  git -C "${worker_data[1]}" commit -m "worker: #1 stale complete" >/dev/null
  worker_commit="$(git -C "${worker_data[1]}" rev-parse HEAD)"

  _stale_attempt_recover_runs_json '["001"]' >/dev/null

  [ "$(jq -r '.commit_sha' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "$worker_commit" ]
  [ -f "$ORCHESTRATOR_ROOT/worktrees/001/integration/committed.txt" ]
}

@test "stale recovery ignores incomplete completion reports" {
  write_recovery_ticket "In Progress"
  write_recovery_state
  write_stale_process_record
  cat > "$ORCHESTRATOR_ROOT/runs/001/notes/1.attempt-1.completion.json" <<'JSON'
{
  "verdict": "incomplete",
  "acceptance": [],
  "proof": [],
  "remaining_gaps": ["not done"],
  "requires_manual_follow_up": true
}
JSON
  base_sha="$(git -C "$PROJECT_ROOT" rev-parse HEAD)"
  mapfile -t worker_data < <(_prepare_worker_worktree 001 1 "stale complete" "$base_sha" 1)
  printf 'ignored\n' > "${worker_data[1]}/ignored.txt"

  recovered="$(_stale_attempt_recover_runs_json '["001"]')"

  [ "$(printf '%s\n' "$recovered" | jq 'length')" -eq 0 ]
  [ ! -f "$ORCHESTRATOR_ROOT/runs/001/results/1.json" ]
  [ "$(adapter_ticket_field 1 status)" = "In Progress" ]
}

@test "stale recovery records integration failure without marking done" {
  VERIFY_CMD="false"
  export VERIFY_CMD
  write_recovery_ticket "In Progress"
  write_recovery_state
  write_stale_process_record
  write_complete_report
  base_sha="$(git -C "$PROJECT_ROOT" rev-parse HEAD)"
  mapfile -t worker_data < <(_prepare_worker_worktree 001 1 "stale complete" "$base_sha" 1)
  printf 'worker\n' > "${worker_data[1]}/app.txt"
  git -C "${worker_data[1]}" add app.txt
  git -C "${worker_data[1]}" commit -m "worker: #1 stale complete" >/dev/null
  git -C "$PROJECT_ROOT" branch 001 "$base_sha"
  git -C "$PROJECT_ROOT" worktree add "$ORCHESTRATOR_ROOT/worktrees/001/integration" 001 >/dev/null
  printf 'integration\n' > "$ORCHESTRATOR_ROOT/worktrees/001/integration/app.txt"
  git -C "$ORCHESTRATOR_ROOT/worktrees/001/integration" add app.txt
  git -C "$ORCHESTRATOR_ROOT/worktrees/001/integration" commit -m "integration change" >/dev/null

  recovered="$(_stale_attempt_recover_runs_json '["001"]')"

  [ "$(printf '%s\n' "$recovered" | jq -r '.[0].status')" = "failed" ]
  [ "$(jq -r '.reason' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "stale_attempt_integration_failed" ]
  [ "$(adapter_ticket_field 1 status)" = "In Progress" ]
}

@test "retry prep excludes recovered stale completed tickets" {
  write_recovery_ticket "In Progress"
  write_recovery_state
  write_stale_process_record
  write_already_integrated_success_result

  prep_json="$(_clean_prepare_retry_runs_json '["001"]' '["1"]' leave false false retry)"

  [ "$(printf '%s\n' "$prep_json" | jq '.tickets | length')" -eq 0 ]
  [ "$(printf '%s\n' "$prep_json" | jq '.actions.recovered_attempts_count')" -eq 1 ]
  [ "$(adapter_ticket_field 1 status)" = "Done" ]
}

@test "resume latest recovers stale completed attempt before scheduling" {
  write_recovery_ticket "In Progress"
  write_recovery_state
  write_stale_process_record
  write_already_integrated_success_result
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
printf 'worker should not run\n' >&2
exit 99
SCRIPT

  run bash "$ORCHESTRATOR_REPO/resume.sh" latest --quiet --json

  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | jq -r '.run_id')" = "001" ]
  [ "$(printf '%s\n' "$output" | jq -r '.processed | join(",")')" = "1" ]
  [ "$(printf '%s\n' "$output" | jq -r '.stale_recovery.recovered_count')" = "1" ]
  [ "$(printf '%s\n' "$output" | jq -r '.stale_recovery.error_count')" = "0" ]
  [ "$(jq -r '.recovered_after_stale_process' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "true" ]
  [ "$(adapter_ticket_field 1 status)" = "Done" ]
  [ "$(grep -R "worker should not run" "$ORCHESTRATOR_ROOT/runs/001/logs" 2>/dev/null || true)" = "" ]
}

@test "stale recovery returns structured error for unexpected helper failure" {
  write_recovery_ticket "In Progress"
  write_recovery_state
  write_stale_process_record
  record_json="$(_stale_attempt_record_for_file_json "$ORCHESTRATOR_ROOT/runtime/processes/999999.json")"
  _stale_attempt_recover_record_json() {
    printf 'simulated helper failure\n' >&2
    return 42
  }

  recovered="$(_stale_attempt_recover_records_json "[$record_json]")"

  [ "$(printf '%s\n' "$recovered" | jq -r '.[0].status')" = "error" ]
  [ "$(printf '%s\n' "$recovered" | jq -r '.[0].reason')" = "stale_attempt_recovery_error" ]
  [ "$(printf '%s\n' "$recovered" | jq -r '.[0].ticket_id')" = "1" ]
  [ "$(printf '%s\n' "$recovered" | jq -r '.[0].exit_code')" = "42" ]
  [[ "$(printf '%s\n' "$recovered" | jq -r '.[0].error')" == *"simulated helper failure"* ]]
}
