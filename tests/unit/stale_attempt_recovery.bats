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
  local base_commit ticket_snapshot policy_json verification_contract_json snapshot_dir snapshot_oid
  local -a integration_data
  RUN_ID=001
  RUN_DIR="$ORCHESTRATOR_ROOT/runs/001"
  export RUN_ID RUN_DIR
  base_commit="$(git -C "$PROJECT_ROOT" rev-parse main)"
  ticket_snapshot="$(jq -c '{id:(.id|tostring),title:(.title // ""),status:(.status // "Ready"),failure_count:0,approval_entry:null}' "$RUN_DIR/tickets/1.json")"
  jq -n --arg base_commit "$base_commit" --argjson ticket "$ticket_snapshot" '{
    schema_version:"1",
    run_id:"001",
    captured_at:"2026-07-10T00:00:00Z",
    base:{ref:"main",commit:$base_commit},
    ticket_ids:["1"],
    tickets:[$ticket]
  }' > "$RUN_DIR/ticket-cohort.json"
  RUN_BASE_REF=main
  RUN_BASE_COMMIT="$base_commit"
  INTEGRATION_BRANCH="$(_integration_branch_name 001)"
  mapfile -t integration_data < <(_prepare_integration_worktree 001 "$INTEGRATION_BRANCH" "$base_commit")
  INTEGRATION_BRANCH="${integration_data[0]}"
  INTEGRATION_DIR="${integration_data[1]}"
  export RUN_BASE_REF RUN_BASE_COMMIT INTEGRATION_BRANCH INTEGRATION_DIR
  _write_run_metadata
  _state_init
  policy_json="$(_ticket_execution_policy_json "$RUN_DIR/tickets/1.json")"
  verification_contract_json="$(_ticket_deterministic_verification_contract_json "$RUN_DIR/tickets/1.json")"
  snapshot_dir="$RUN_DIR/tmp/ticket-contracts"
  mkdir -p "$snapshot_dir"
  cp "$RUN_DIR/tickets/1.json" "$snapshot_dir/1.attempt-1.json"
  chmod 400 "$snapshot_dir/1.attempt-1.json"
  snapshot_oid="$(git -C "$PROJECT_ROOT" hash-object --no-filters "$snapshot_dir/1.attempt-1.json")"
  _state_register_ticket "$RUN_DIR/tickets/1.json" 'implement' 'running' 0 "$policy_json"
  _state_record_ticket_attempt 1 1 'implement' 'running'
  _state_record_ticket_contract_snapshot 1 1 "$snapshot_oid" "$verification_contract_json" "$policy_json"
}

write_stale_process_record() {
  local assigned_base_sha="${1:-$(git -C "$PROJECT_ROOT" rev-parse HEAD)}"
  jq -n \
    --arg pid '999999' \
    --arg run_id '001' \
    --arg run_dir "$ORCHESTRATOR_ROOT/runs/001" \
    --arg agent_id '001-1' \
    --arg assigned_base_sha "$assigned_base_sha" \
    --arg output_file "$ORCHESTRATOR_ROOT/runs/001/logs/1.attempt-1.log" \
    '{
      pid: ($pid | tonumber),
      run_id: $run_id,
      run_dir: $run_dir,
      agent_id: $agent_id,
      assigned_base_sha: $assigned_base_sha,
      process_status: "agent_exited",
      phase: "implement",
      output_file: $output_file,
      command: "test worker"
  }' > "$ORCHESTRATOR_ROOT/runtime/processes/999999.json"
}

bind_stale_process_worktree() {
  local worktree="$1" branch
  branch="$(git -C "$worktree" branch --show-current)"
  jq --arg worktree "$worktree" --arg branch "$branch" \
    '.worktree = $worktree | .worker_branch = $branch' \
    "$ORCHESTRATOR_ROOT/runtime/processes/999999.json" > "$ORCHESTRATOR_ROOT/runtime/processes/999999.json.tmp"
  mv "$ORCHESTRATOR_ROOT/runtime/processes/999999.json.tmp" "$ORCHESTRATOR_ROOT/runtime/processes/999999.json"
}

set_stale_process_attempt() {
  local attempt="$1"
  jq --arg agent_id "001-1-r${attempt}" \
    --arg output_file "$ORCHESTRATOR_ROOT/runs/001/logs/1.attempt-${attempt}.log" \
    '.agent_id = $agent_id | .output_file = $output_file' \
    "$ORCHESTRATOR_ROOT/runtime/processes/999999.json" > "$ORCHESTRATOR_ROOT/runtime/processes/999999.json.tmp"
  mv "$ORCHESTRATOR_ROOT/runtime/processes/999999.json.tmp" "$ORCHESTRATOR_ROOT/runtime/processes/999999.json"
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
  local ticket_contract_oid verification_contract_json execution_policy_json

  base_sha="$(git -C "$PROJECT_ROOT" rev-parse HEAD)"
  git -C "$PROJECT_ROOT" checkout -b worker/1-stale-complete "$base_sha" >/dev/null
  printf 'worker\n' > "$PROJECT_ROOT/recovered-result.txt"
  git -C "$PROJECT_ROOT" add recovered-result.txt
  git -C "$PROJECT_ROOT" commit -m "worker: #1 stale complete" >/dev/null
  worker_commit="$(git -C "$PROJECT_ROOT" rev-parse HEAD)"
  integration_branch="$(_integration_branch_name 001)"
  git -C "$PROJECT_ROOT" checkout main >/dev/null
  git -C "$INTEGRATION_DIR" cherry-pick "$worker_commit" >/dev/null
  integrated_commit="$(git -C "$INTEGRATION_DIR" rev-parse HEAD)"
  INTEGRATION_BRANCH="$integration_branch"
  export INTEGRATION_BRANCH INTEGRATION_DIR
  _write_run_metadata
  ticket_contract_oid="$(jq -r '.tickets["1"].attempt_contracts["1"].ticket_contract_oid' "$RUN_DIR/state.json")"
  verification_contract_json="$(jq -c '.tickets["1"].attempt_contracts["1"].verification_contract' "$RUN_DIR/state.json")"
  execution_policy_json="$(jq -c '.tickets["1"].attempt_contracts["1"].execution_policy' "$RUN_DIR/state.json")"

  jq -n \
    --arg worker_commit "$worker_commit" \
    --arg integrated_commit "$integrated_commit" \
    --arg integration_branch "$integration_branch" \
    --arg ticket_contract_oid "$ticket_contract_oid" \
    --argjson verification_contract "$verification_contract_json" \
    --argjson execution_policy "$execution_policy_json" \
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
      ticket_contract_oid: $ticket_contract_oid,
      execution_policy: $execution_policy,
      verification_contract: $verification_contract,
      completion_report: {}
    }' > "$result_file"
}

@test "invalid rerun source fails before stale-attempt recovery mutates tickets" {
  write_recovery_ticket "In Progress"
  write_recovery_state
  write_stale_process_record
  write_already_integrated_success_result
  rm "$ORCHESTRATOR_ROOT/runs/001/ticket-cohort.json"

  run bash "$ORCHESTRATOR_REPO/run.sh" --rerun 001 --dangerous --quiet --json

  [ "$status" -eq 1 ]
  [[ "$output" == *"declares a ticket cohort artifact, but it is missing"* ]]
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

@test "stale integrated success rejects a corrupt frozen snapshot without consuming the process record" {
  write_recovery_ticket "In Progress"
  write_recovery_state
  write_stale_process_record
  write_already_integrated_success_result
  chmod 600 "$RUN_DIR/tmp/ticket-contracts/1.attempt-1.json"
  printf '\n' >> "$RUN_DIR/tmp/ticket-contracts/1.attempt-1.json"

  recovered="$(_stale_attempt_recover_runs_json '["001"]')"

  [ "$(printf '%s\n' "$recovered" | jq 'length')" -eq 0 ]
  [ "$(adapter_ticket_field 1 status)" = "In Progress" ]
  [ -f "$ORCHESTRATOR_ROOT/runtime/processes/999999.json" ]
}

@test "stale integrated success rejects result policy that differs from frozen state" {
  write_recovery_ticket "In Progress"
  write_recovery_state
  write_stale_process_record
  write_already_integrated_success_result
  jq '.execution_policy.proof_auto_repair_attempts = 3' "$RUN_DIR/results/1.json" > "$RUN_DIR/results/1.json.tmp"
  mv "$RUN_DIR/results/1.json.tmp" "$RUN_DIR/results/1.json"

  recovered="$(_stale_attempt_recover_runs_json '["001"]')"

  [ "$(printf '%s\n' "$recovered" | jq 'length')" -eq 0 ]
  [ "$(adapter_ticket_field 1 status)" = "In Progress" ]
  [ -f "$ORCHESTRATOR_ROOT/runtime/processes/999999.json" ]
}

@test "stale recovery accepts a proven already-satisfied result without a worker worktree" {
  write_recovery_ticket "In Progress"
  write_recovery_state
  write_stale_process_record
  write_already_integrated_success_result
  jq '
    .commit_sha = ""
    | .integrated_commit_sha = null
    | .already_satisfied = true
    | .phase = "completed"
    | .recommended_next_step = "done"
  ' "$ORCHESTRATOR_ROOT/runs/001/results/1.json" > "$ORCHESTRATOR_ROOT/runs/001/results/1.json.tmp"
  mv "$ORCHESTRATOR_ROOT/runs/001/results/1.json.tmp" "$ORCHESTRATOR_ROOT/runs/001/results/1.json"

  recovered="$(_stale_attempt_recover_runs_json '["001"]')"

  [ "$(printf '%s\n' "$recovered" | jq -r '.[0].status')" = "recovered" ]
  [ "$(printf '%s\n' "$recovered" | jq -r '.[0].recovery_source')" = "result_file" ]
  [ "$(adapter_ticket_field 1 status)" = "Done" ]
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

@test "stale recovery preserves dirty completed work as a candidate for normal gates" {
  write_recovery_ticket "In Progress"
  write_recovery_state
  write_stale_process_record
  write_complete_report
  base_sha="$(git -C "$PROJECT_ROOT" rev-parse HEAD)"
  mapfile -t worker_data < <(_prepare_worker_worktree 001 1 "stale complete" "$base_sha" 1)
  bind_stale_process_worktree "${worker_data[1]}"
  printf 'recovered\n' > "${worker_data[1]}/recovered.txt"

  recovered="$(_stale_attempt_recover_runs_json '["001"]')"

  [ "$(printf '%s\n' "$recovered" | jq -r '.[0].status')" = "candidate_recovered" ]
  [ "$(jq -r '.status' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "success" ]
  [ "$(jq -r '.recovery_source' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "completion_report" ]
  [ "$(jq -r '.recovered_candidate' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "true" ]
  [ -n "$(jq -r '.commit_sha' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" ]
  [ ! -f "$ORCHESTRATOR_ROOT/worktrees/001/integration/recovered.txt" ]
  [ "$(adapter_ticket_field 1 status)" = "Ready" ]
}

@test "stale recovery uses the frozen attempt contract after mutable ticket drift" {
  write_recovery_ticket "In Progress"
  write_recovery_state
  frozen_policy="$(jq -cS '.tickets["1"].attempt_contracts["1"].execution_policy' "$ORCHESTRATOR_ROOT/runs/001/state.json")"
  jq '.description = "Mutated after launch.\n\n## Verification Contract\n- Completion Mode: target_runtime_required\n- Target Runtime: windows\n- Required Proof:\n  - Real Windows proof.\n\n## Execution Policy\n- Proof Auto-Repair Attempts: 3"' \
    "$ORCHESTRATOR_ROOT/runs/001/tickets/1.json" > "$ORCHESTRATOR_ROOT/runs/001/tickets/1.json.tmp"
  mv "$ORCHESTRATOR_ROOT/runs/001/tickets/1.json.tmp" "$ORCHESTRATOR_ROOT/runs/001/tickets/1.json"
  write_stale_process_record
  write_complete_report
  base_sha="$(git -C "$PROJECT_ROOT" rev-parse HEAD)"
  mapfile -t worker_data < <(_prepare_worker_worktree 001 1 "stale complete" "$base_sha" 1)
  bind_stale_process_worktree "${worker_data[1]}"
  printf 'recovered\n' > "${worker_data[1]}/recovered.txt"

  recovered="$(_stale_attempt_recover_runs_json '["001"]')"

  [ "$(printf '%s\n' "$recovered" | jq -r '.[0].status')" = "candidate_recovered" ]
  [ "$(jq -cS '.execution_policy' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "$frozen_policy" ]
  [ "$(jq -r '.verification_contract.completion_mode' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "local_only" ]
}

@test "stale recovery uses the exact process-record worktree when attempts share a base" {
  write_recovery_ticket "In Progress"
  write_recovery_state
  write_stale_process_record
  write_complete_report
  base_sha="$(git -C "$PROJECT_ROOT" rev-parse HEAD)"
  mapfile -t older_worker < <(_prepare_worker_worktree 001 1 "stale complete" "$base_sha" 1)
  older_path="${older_worker[1]}-older"
  mv "${older_worker[1]}" "$older_path"
  older_worker[1]="$older_path"
  mapfile -t current_worker < <(_prepare_worker_worktree 001 1 "stale complete" "$base_sha" 2)
  printf 'older attempt\n' > "${older_worker[1]}/older-attempt.txt"
  printf 'current attempt\n' > "${current_worker[1]}/current-attempt.txt"
  git -C "${current_worker[1]}" add current-attempt.txt
  git -C "${current_worker[1]}" commit -m 'current stale attempt' >/dev/null
  bind_stale_process_worktree "${current_worker[1]}"

  recovered="$(_stale_attempt_recover_runs_json '["001"]')"

  [ "$(printf '%s\n' "$recovered" | jq -r '.[0].status')" = "candidate_recovered" ]
  candidate_sha="$(jq -r '.commit_sha' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")"
  [ "$(git -C "${current_worker[1]}" show "$candidate_sha:current-attempt.txt")" = "current attempt" ]
  [ -z "$(git -C "${current_worker[1]}" show "$candidate_sha:older-attempt.txt" 2>/dev/null || true)" ]
}

@test "stale recovery does not reuse another attempt's completion report" {
  write_recovery_ticket "In Progress"
  write_recovery_state
  write_stale_process_record
  set_stale_process_attempt 2
  write_complete_report
  base_sha="$(git -C "$PROJECT_ROOT" rev-parse HEAD)"
  mapfile -t current_worker < <(_prepare_worker_worktree 001 1 "stale complete" "$base_sha" 2)
  printf 'attempt two\n' > "${current_worker[1]}/attempt-two.txt"
  bind_stale_process_worktree "${current_worker[1]}"

  recovered="$(_stale_attempt_recover_runs_json '["001"]')"

  [ "$(printf '%s\n' "$recovered" | jq 'length')" -eq 0 ]
  [ ! -f "$ORCHESTRATOR_ROOT/runs/001/results/1.json" ]
  [ "$(adapter_ticket_field 1 status)" = "In Progress" ]
}

@test "stale recovery finalizes a published integration transaction" {
  VERIFY_CMD="printf verified > \"$PROJECT_ROOT/transaction-verified.txt\""
  export VERIFY_CMD
  write_recovery_ticket "In Progress"
  write_recovery_state
  write_stale_process_record
  write_complete_report
  base_sha="$(git -C "$PROJECT_ROOT" rev-parse HEAD)"
  mapfile -t worker_data < <(_prepare_worker_worktree 001 1 "stale complete" "$base_sha" 1)
  printf 'published\n' > "${worker_data[1]}/published.txt"
  git -C "${worker_data[1]}" add published.txt
  git -C "${worker_data[1]}" commit -m "worker: published transaction" >/dev/null
  worker_commit="$(git -C "${worker_data[1]}" rev-parse HEAD)"
  bind_stale_process_worktree "${worker_data[1]}"
  mapfile -t integration_data < <(_prepare_integration_worktree 001)
  transaction_file="$(_worker_integration_transaction_file "$ORCHESTRATOR_ROOT/runs/001" 1 1)"
  _integrate_worker_commit \
    "${integration_data[1]}" "$worker_commit" "$base_sha" "$transaction_file" \
    001 1 1 "${worker_data[0]}" "${worker_data[1]}"
  [ "$(jq -r '.run_id' "$transaction_file")" = "001" ]
  [ "$(jq -r '.ticket_id' "$transaction_file")" = "1" ]
  [ "$(jq -r '.attempt' "$transaction_file")" = "1" ]
  [ "$(jq -r '.worker_branch' "$transaction_file")" = "${worker_data[0]}" ]
  [ "$(_path_normalize_abs "$(jq -r '.worker_worktree' "$transaction_file")")" = "$(_path_normalize_abs "${worker_data[1]}")" ]
  ticket_contract_oid="$(jq -r '.tickets["1"].attempt_contracts["1"].ticket_contract_oid' "$RUN_DIR/state.json")"
  verification_contract_json="$(jq -c '.tickets["1"].attempt_contracts["1"].verification_contract' "$RUN_DIR/state.json")"
  execution_policy_json="$(jq -c '.tickets["1"].attempt_contracts["1"].execution_policy' "$RUN_DIR/state.json")"
  jq -n \
    --arg commit_sha "$worker_commit" \
    --arg base_sha "$base_sha" \
    --arg ticket_contract_oid "$ticket_contract_oid" \
    --argjson verification_contract "$verification_contract_json" \
    --argjson execution_policy "$execution_policy_json" '{
    id:"1",
    title:"stale complete",
    status:"success",
    reason:"",
    phase:"verify",
    attempt:1,
    commit_sha:$commit_sha,
    assigned_base_sha:$base_sha,
    recommended_next_step:"integrate",
    completion_verdict:"complete",
    implementation_status:"complete",
    local_verification_status:"passed",
    cleanup_status:"complete",
    proof_status:"not_required",
    unmet_acceptance:[],
    unmet_proof:[],
    ticket_contract_oid:$ticket_contract_oid,
    verification_contract:$verification_contract,
    execution_policy:$execution_policy
  }' > "$ORCHESTRATOR_ROOT/runs/001/results/1.json"
  cp "$ORCHESTRATOR_ROOT/runs/001/results/1.json" "$ORCHESTRATOR_ROOT/runs/001/results/1.json.valid"
  jq '.execution_policy.proof_auto_repair_attempts = 99' "$ORCHESTRATOR_ROOT/runs/001/results/1.json.valid" > "$ORCHESTRATOR_ROOT/runs/001/results/1.json"
  rm -rf "${worker_data[1]}"

  rejected="$(_stale_attempt_recover_runs_json '["001"]')"
  [ "$(printf '%s\n' "$rejected" | jq 'length')" -eq 0 ]
  [ "$(adapter_ticket_field 1 status)" = "In Progress" ]
  [ -f "$transaction_file" ]
  [ ! -f "$PROJECT_ROOT/transaction-verified.txt" ]
  mv "$ORCHESTRATOR_ROOT/runs/001/results/1.json.valid" "$ORCHESTRATOR_ROOT/runs/001/results/1.json"

  recovered="$(_stale_attempt_recover_runs_json '["001"]')"

  [ "$(printf '%s\n' "$recovered" | jq -r '.[0].recovery_source')" = "integration_transaction" ]
  [ "$(jq -r '.phase' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "completed" ]
  [ "$(adapter_ticket_field 1 status)" = "Done" ]
  [ "$(cat "$PROJECT_ROOT/transaction-verified.txt")" = "verified" ]
  [ -f "$ORCHESTRATOR_ROOT/worktrees/001/integration/published.txt" ]
  [ ! -f "$transaction_file" ]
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
  jq --arg base_sha "$base_sha" '.assigned_base_sha = $base_sha' "$ORCHESTRATOR_ROOT/runtime/processes/999999.json" > "$ORCHESTRATOR_ROOT/runtime/processes/999999.json.tmp"
  mv "$ORCHESTRATOR_ROOT/runtime/processes/999999.json.tmp" "$ORCHESTRATOR_ROOT/runtime/processes/999999.json"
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
  bind_stale_process_worktree "${worker_data[1]}"
  printf 'recovered on recorded branch\n' > "${worker_data[1]}/recorded-branch.txt"

  recovered="$(_stale_attempt_recover_runs_json '["001"]')"

  [ "$(printf '%s\n' "$recovered" | jq -r '.[0].status')" = "candidate_recovered" ]
  [ "$(git -C "$PROJECT_ROOT" show legacy_001:inherited-stale.txt)" = "inherited stale baseline" ]
  [ "$(git -C "$(jq -r '.worktree' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" show HEAD:recorded-branch.txt)" = "recovered on recorded branch" ]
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
  bind_stale_process_worktree "${worker_data[1]}"
  printf 'committed\n' > "${worker_data[1]}/committed.txt"
  git -C "${worker_data[1]}" add committed.txt
  git -C "${worker_data[1]}" commit -m "worker: #1 stale complete" >/dev/null
  worker_commit="$(git -C "${worker_data[1]}" rev-parse HEAD)"

  _stale_attempt_recover_runs_json '["001"]' >/dev/null

  [ "$(jq -r '.commit_sha' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "$worker_commit" ]
  [ ! -f "$ORCHESTRATOR_ROOT/worktrees/001/integration/committed.txt" ]
  [ "$(adapter_ticket_field 1 status)" = "Ready" ]
}

@test "stale recovery rejects a completed worker with unrelated history" {
  write_recovery_ticket "In Progress"
  write_recovery_state
  write_stale_process_record
  write_complete_report
  base_sha="$(git -C "$PROJECT_ROOT" rev-parse HEAD)"
  mapfile -t worker_data < <(_prepare_worker_worktree 001 1 "stale complete" "$base_sha" 1)
  bind_stale_process_worktree "${worker_data[1]}"
  git -C "${worker_data[1]}" switch --orphan unrelated-worker >/dev/null
  bind_stale_process_worktree "${worker_data[1]}"
  git -C "${worker_data[1]}" rm -rf --ignore-unmatch . >/dev/null
  printf 'unrelated\n' > "${worker_data[1]}/unrelated.txt"
  git -C "${worker_data[1]}" add unrelated.txt
  git -C "${worker_data[1]}" commit -m "worker: unrelated history" >/dev/null

  recovered="$(_stale_attempt_recover_runs_json '["001"]')"

  [ "$(printf '%s\n' "$recovered" | jq -r '.[0].status')" = "failed" ]
  [ "$(printf '%s\n' "$recovered" | jq -r '.[0].reason')" = "stale_attempt_invalid_worker_history" ]
  [ "$(jq -r '.reason' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "stale_attempt_invalid_worker_history" ]
  [ "$(adapter_ticket_field 1 status)" = "In Progress" ]
  [ ! -f "$ORCHESTRATOR_ROOT/worktrees/001/integration/unrelated.txt" ]
}

@test "stale recovery rejects shared history that does not descend from the recorded base" {
  printf 'assigned base\n' > "$PROJECT_ROOT/assigned-base.txt"
  git -C "$PROJECT_ROOT" add assigned-base.txt
  git -C "$PROJECT_ROOT" commit -m "test: assigned worker base" >/dev/null
  assigned_base_sha="$(git -C "$PROJECT_ROOT" rev-parse HEAD)"
  older_sha="$(git -C "$PROJECT_ROOT" rev-parse HEAD^)"
  write_recovery_ticket "In Progress"
  write_recovery_state
  write_stale_process_record "$assigned_base_sha"
  write_complete_report
  mapfile -t worker_data < <(_prepare_worker_worktree 001 1 "stale complete" "$older_sha" 1)
  bind_stale_process_worktree "${worker_data[1]}"
  printf 'wrong base\n' > "${worker_data[1]}/wrong-base.txt"
  git -C "${worker_data[1]}" add wrong-base.txt
  git -C "${worker_data[1]}" commit -m "worker: wrong shared base" >/dev/null

  recovered="$(_stale_attempt_recover_runs_json '["001"]')"

  [ "$(printf '%s\n' "$recovered" | jq -r '.[0].reason')" = "stale_attempt_invalid_worker_history" ]
  [ "$(adapter_ticket_field 1 status)" = "In Progress" ]
  [ ! -f "$ORCHESTRATOR_ROOT/worktrees/001/integration/wrong-base.txt" ]
}

@test "stale recovery fails closed when assigned base provenance is missing" {
  write_recovery_ticket "In Progress"
  write_recovery_state
  write_stale_process_record
  jq 'del(.assigned_base_sha)' "$ORCHESTRATOR_ROOT/runtime/processes/999999.json" > "$ORCHESTRATOR_ROOT/runtime/processes/999999.json.tmp"
  mv "$ORCHESTRATOR_ROOT/runtime/processes/999999.json.tmp" "$ORCHESTRATOR_ROOT/runtime/processes/999999.json"
  write_complete_report
  base_sha="$(git -C "$PROJECT_ROOT" rev-parse HEAD)"
  mapfile -t worker_data < <(_prepare_worker_worktree 001 1 "stale complete" "$base_sha" 1)
  bind_stale_process_worktree "${worker_data[1]}"
  printf 'valid work\n' > "${worker_data[1]}/valid.txt"
  git -C "${worker_data[1]}" add valid.txt
  git -C "${worker_data[1]}" commit -m "worker: valid work" >/dev/null

  recovered="$(_stale_attempt_recover_runs_json '["001"]')"

  [ "$(printf '%s\n' "$recovered" | jq -r '.[0].reason')" = "stale_attempt_invalid_worker_history" ]
  [ "$(adapter_ticket_field 1 status)" = "In Progress" ]
  [ ! -f "$ORCHESTRATOR_ROOT/worktrees/001/integration/valid.txt" ]
}

@test "stale recovery refuses a worktree outside the run-owned root" {
  external_repo="$TEST_ROOT/external-repo"
  git init -q "$external_repo"
  git -C "$external_repo" config user.email test@example.com
  git -C "$external_repo" config user.name "Test User"
  printf 'external\n' > "$external_repo/external.txt"
  git -C "$external_repo" add external.txt
  git -C "$external_repo" commit -m "external base" >/dev/null
  external_head="$(git -C "$external_repo" rev-parse HEAD)"
  write_recovery_ticket "In Progress"
  write_recovery_state
  write_stale_process_record
  write_complete_report
  external_branch="$(git -C "$external_repo" branch --show-current)"
  jq --arg worktree "$external_repo" --arg branch "$external_branch" \
    '.worktree = $worktree | .worker_branch = $branch' \
    "$ORCHESTRATOR_ROOT/runtime/processes/999999.json" > "$ORCHESTRATOR_ROOT/runtime/processes/999999.json.tmp"
  mv "$ORCHESTRATOR_ROOT/runtime/processes/999999.json.tmp" "$ORCHESTRATOR_ROOT/runtime/processes/999999.json"

  recovered="$(_stale_attempt_recover_runs_json '["001"]')"

  [ "$(printf '%s\n' "$recovered" | jq -r '.[0].reason')" = "stale_attempt_no_worker_worktree" ]
  [ "$(git -C "$external_repo" rev-parse HEAD)" = "$external_head" ]
  [ -z "$(git -C "$external_repo" status --short)" ]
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

@test "resume sends a recovered candidate through quality and independent verification before integration" {
  cat >> "$CONFIG_FILE" <<'EOF'
VERIFICATION_LEVEL=heavy
EOF
  _load_config
  export ORCHESTRATOR_TEST_RUN_QUALITY_REVIEW_BODY=1
  export ORCHESTRATOR_TEST_RUN_INDEPENDENT_VERIFY_BODY=1
  write_recovery_ticket "In Progress"
  write_recovery_state
  jq -e '.execution.verification_level == "heavy"' "$RUN_DIR/run.json"
  write_stale_process_record
  write_complete_report
  base_sha="$(git -C "$PROJECT_ROOT" rev-parse HEAD)"
  mapfile -t worker_data < <(_prepare_worker_worktree 001 1 "stale complete" "$base_sha" 1)
  bind_stale_process_worktree "${worker_data[1]}"
  printf 'candidate\n' > "${worker_data[1]}/candidate.txt"
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
case "${ORCHESTRATOR_EXECUTION_PHASE:-implement}" in
  quality_review)
    printf 'quality\n' >> "$TEST_ROOT/recovered-gates.log"
    candidate_sha="$(jq -r '.result.candidate_sha' "$ORCHESTRATOR_AGENT_TASK_REQUEST_FILE")"
    jq -nc --arg candidate_sha "$candidate_sha" '{ok:true,candidate_sha:$candidate_sha,status:"passed",highest_severity:"none",findings:[],summary:"Recovered candidate quality passed.",cap_reason:"",recommended_next_step:"integrate"}' > "$ORCHESTRATOR_AGENT_TASK_OUTPUT_FILE"
    ;;
  verify)
    printf 'independent\n' >> "$TEST_ROOT/recovered-gates.log"
    candidate_sha="$(git rev-parse HEAD)"
    jq -nc --arg candidate_sha "$candidate_sha" '{ok:true,candidate_sha:$candidate_sha,status:"passed",checks:[{claim:"The recovered candidate is integration-ready.",status:"passed",evidence:"The exact recovered candidate was inspected."}],findings:[],summary:"Recovered candidate independent verification passed.",recommended_next_step:"integrate"}' > "$ORCHESTRATOR_VERIFY_REPORT_FILE"
    ;;
  *)
    printf 'unexpected:%s\n' "${ORCHESTRATOR_EXECUTION_PHASE:-implement}" >> "$TEST_ROOT/recovered-gates.log"
    exit 99
    ;;
esac
SCRIPT

  run bash "$ORCHESTRATOR_REPO/resume.sh" latest --quiet --json

  [ "$status" -eq 0 ]
  if [[ "$(printf '%s\n' "$output" | jq -r '.status')" != "completed" ]]; then
    printf 'Recovered gate phases:\n'
    cat "$TEST_ROOT/recovered-gates.log" 2>/dev/null || true
    printf 'Recovered attempt 1 result:\n'
    jq '.' "$ORCHESTRATOR_ROOT/runs/001/results/1.attempt-1.json" 2>/dev/null || true
    printf 'Recovered attempt 2 result:\n'
    jq '.' "$ORCHESTRATOR_ROOT/runs/001/results/1.attempt-2.json" 2>/dev/null || true
  fi
  [ "$(printf '%s\n' "$output" | jq -r '.status')" = "completed" ]
  [ "$(cat "$TEST_ROOT/recovered-gates.log")" = $'quality\nindependent' ]
  [ "$(git -C "$PROJECT_ROOT" show g8ldfish_001:candidate.txt)" = "candidate" ]
  [ "$(adapter_ticket_field 1 status)" = "Done" ]
}

@test "stale recovery preserves a same-attempt quality failure and consumes its handoff" {
  write_recovery_ticket "In Progress"
  write_recovery_state
  write_stale_process_record
  write_complete_report
  base_sha="$(git -C "$PROJECT_ROOT" rev-parse HEAD)"
  mapfile -t worker_data < <(_prepare_worker_worktree 001 1 "stale complete" "$base_sha" 1)
  bind_stale_process_worktree "${worker_data[1]}"
  printf 'candidate\n' > "${worker_data[1]}/candidate.txt"
  git -C "${worker_data[1]}" add candidate.txt
  git -C "${worker_data[1]}" commit -m 'candidate' >/dev/null
  result_file="$ORCHESTRATOR_ROOT/runs/001/results/1.json"
  mkdir -p "$(dirname "$result_file")"
  jq -n \
    --arg base_sha "$base_sha" \
    --arg branch "${worker_data[0]}" \
    --arg worktree "${worker_data[1]}" \
    --arg commit_sha "$(git -C "${worker_data[1]}" rev-parse HEAD)" \
    '{
      id:"1",
      title:"stale complete",
      status:"failed",
      reason:"quality_review_failed",
      phase:"verify",
      attempt:1,
      branch:$branch,
      worktree:$worktree,
      commit_sha:$commit_sha,
      assigned_base_sha:$base_sha,
      quality_review:{status:"failed",summary:"Keep this exact gate failure."},
      evidence:{quality_review:{status:"failed"}},
      recommended_next_step:"retry_continue"
    }' > "$result_file"
  before="$(sha256sum "$result_file" | awk '{print $1}')"

  recovered="$(_stale_attempt_recover_runs_json '["001"]')"

  [ "$(printf '%s\n' "$recovered" | jq -r '.[0].status')" = "preserved" ]
  [ "$(sha256sum "$result_file" | awk '{print $1}')" = "$before" ]
  [ "$(jq -r '.quality_review.summary' "$result_file")" = "Keep this exact gate failure." ]
  [ ! -f "$ORCHESTRATOR_ROOT/runtime/processes/999999.json" ]
  [ "$(adapter_ticket_field 1 status)" = "In Progress" ]
}

@test "retry prep excludes recovered stale completed tickets" {
  write_recovery_ticket "In Progress"
  write_recovery_state
  write_stale_process_record
  write_already_integrated_success_result

  prep_json="$(_clean_prepare_retry_runs_json '["001"]' '["1"]' leave false retry)"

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
