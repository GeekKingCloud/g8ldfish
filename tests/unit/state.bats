#!/usr/bin/env bats

setup() {
  export ORCHESTRATOR_REPO="${ORCHESTRATOR_REPO:-$(cd "$BATS_TEST_DIRNAME/../.." && pwd -P)}"
  source "$ORCHESTRATOR_REPO/tests/helpers/setup.bash"
  setup_test_repo

  export RUN_ID=420
  export RUN_DIR="$ORCHESTRATOR_ROOT/runs/$RUN_ID"
  export INTEGRATION_BRANCH="$RUN_ID"
  export INTEGRATION_DIR="$PROJECT_ROOT"
  mkdir -p "$RUN_DIR" "$TEST_ROOT/fixtures"

  cat > "$TEST_ROOT/fixtures/ticket.json" <<'JSON'
{"id":"12","title":"State ticket","description":"Track state updates.","status":"Ready","type":"Task","priority":"P1","size":"M","disciplines":["Core"],"accountable":[],"dependencies":[],"comments":[]}
JSON

  cat > "$TEST_ROOT/fixtures/result.json" <<'JSON'
{
  "id": "12",
  "title": "State ticket",
  "attempt": 2,
  "phase": "implement",
  "status": "completed",
  "reason": "",
  "summary": "Worker finished cleanly.",
  "recommended_next_step": "verify",
  "agent_id": "420-12",
  "branch": "worker/12-state-ticket",
  "worktree": "/tmp/state-worktree",
  "completion_verdict": "complete",
  "unmet_acceptance": ["Add docs"],
  "unmet_proof": ["Browser proof"],
  "proof_status": "blocked",
  "implementation_status": "complete",
  "local_verification_status": "passed",
  "cleanup_status": "complete",
  "block_classification": "runtime_required",
  "provisional_integration": true,
  "completion_report_file": "/tmp/completion-report.json",
  "verification_contract": {
    "completion_mode": "target_runtime",
    "target_runtime": "browser"
  }
}
JSON

  cat > "$TEST_ROOT/fixtures/reevaluation.json" <<'JSON'
{
  "status": "partially_accomplished",
  "goal_accomplished": false,
  "summary": "The main flow works, but browser proof is still missing.",
  "why_not": ["No browser proof is recorded yet."],
  "evidence": ["Independent verify remained blocked on browser proof."],
  "pr_summary": "The core flow landed, but browser proof is still missing."
}
JSON

  cat > "$TEST_ROOT/fixtures/recovery.json" <<'JSON'
{
  "status": "manual_review_required",
  "reason": "Browser proof is still missing.",
  "round": 1,
  "parent_run_id": "300"
}
JSON

  printf 'verification evidence\n' > "$TEST_ROOT/fixtures/evidence.md"
  printf 'VERIFICATION_LEVEL=heavy\n' >> "$CONFIG_FILE"
}

teardown() {
  teardown_test_repo
}

run_state_helper() {
  local command="$1"
  run env \
    ORCHESTRATOR_REPO="$ORCHESTRATOR_REPO" \
    PROJECT_ROOT="$PROJECT_ROOT" \
    TEST_ROOT="$TEST_ROOT" \
    RUN_ID="$RUN_ID" \
    RUN_DIR="$RUN_DIR" \
    INTEGRATION_BRANCH="$INTEGRATION_BRANCH" \
    INTEGRATION_DIR="$INTEGRATION_DIR" \
    COMMAND="$command" \
    "$(test_bash)" -c '
      set -euo pipefail
      source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
      _setup "$PROJECT_ROOT"
      _ensure_config
      _load_config
      export RUN_ID RUN_DIR INTEGRATION_BRANCH INTEGRATION_DIR
      eval "$COMMAND"
    '
}

@test "_state_init writes run metadata and enabled config flags" {
  run_state_helper '
    _state_init
    cat "$RUN_DIR/state.json"
  '
  [ "$status" -eq 0 ]
  [ "$(printf "%s\n" "$output" | jq -r '.run_id')" = "$RUN_ID" ]
  [ "$(printf "%s\n" "$output" | jq -r '.integration_branch')" = "$INTEGRATION_BRANCH" ]
  [ "$(printf "%s\n" "$output" | jq -r '.config.synthesis_step')" = "true" ]
  [ "$(printf "%s\n" "$output" | jq -r '.config.verification_level')" = "heavy" ]
  [ "$(printf "%s\n" "$output" | jq -r '.config.scratchpad')" = "true" ]
  [ -d "$RUN_DIR/scratchpad" ]
}

@test "_state_register_ticket and attempt markers append phase history" {
  run_state_helper '
    _state_init
    _state_register_ticket "$TEST_ROOT/fixtures/ticket.json" "implement" "dispatch_worker" 2
    _state_record_ticket_attempt "12" "3" "verify" "running"
    cat "$RUN_DIR/state.json"
  '
  [ "$status" -eq 0 ]
  [ "$(printf "%s\n" "$output" | jq -r '.tickets["12"].attempt')" = "3" ]
  [ "$(printf "%s\n" "$output" | jq -r '.tickets["12"].phase')" = "verify" ]
  [ "$(printf "%s\n" "$output" | jq -r '.tickets["12"].phase_history | length')" = "2" ]
  [ "$(printf "%s\n" "$output" | jq -r '.tickets["12"].phase_history[0].phase')" = "implement" ]
  [ "$(printf "%s\n" "$output" | jq -r '.tickets["12"].phase_history[1].next_action')" = "running" ]
  [ "$(printf "%s\n" "$output" | jq -r '.tickets["12"].execution_started_at == .tickets["12"].phase_history[1].timestamp')" = "true" ]
}

@test "ticket contract snapshots remain immutable across attempts" {
  first_oid="$(printf 'a%.0s' {1..40})"
  second_oid="$(printf 'b%.0s' {1..40})"
  run_state_helper "
    _state_init
    _state_register_ticket \"$TEST_ROOT/fixtures/ticket.json\" implement dispatch_worker 1 '{}'
    _state_record_ticket_contract_snapshot 12 1 '$first_oid' '{}' '{}'
  "
  [ "$status" -eq 0 ]

  run_state_helper "_state_record_ticket_contract_snapshot 12 2 '$first_oid' '{\"completion_mode\":\"target_runtime_required\"}' '{}'"
  [ "$status" -ne 0 ]
  [[ "$output" == *"verification contract changed between attempts"* ]]

  run_state_helper "_state_record_ticket_contract_snapshot 12 2 '$second_oid' '{}' '{}'"
  [ "$status" -ne 0 ]
  [[ "$output" == *"contract changed between attempts"* ]]
  [ "$(jq -r '.tickets["12"].ticket_contract_oid' "$RUN_DIR/state.json")" = "$first_oid" ]
  [ "$(jq -r '.tickets["12"].attempt_contracts["1"].ticket_contract_oid' "$RUN_DIR/state.json")" = "$first_oid" ]
  [ "$(jq -r '.tickets["12"].attempt_contracts["2"] // empty' "$RUN_DIR/state.json")" = "" ]
}

@test "proof auto-repair usage increments only when scheduled verification starts" {
  run_state_helper '
    _state_init
    _state_register_ticket "$TEST_ROOT/fixtures/ticket.json" "implement" "dispatch_worker" 3
    _state_schedule_ticket_proof_auto_repair "12" 2 explicit
    printf "%s\n" "$(_state_scheduled_ticket_proof_auto_repair_ids)"
    jq -r ".tickets[\"12\"] | [.proof_auto_repair_count // 0, .proof_auto_repair_scheduled_count, .proof_auto_repair_allowed, .proof_auto_repair_policy_source] | @tsv" "$RUN_DIR/state.json"
    _state_record_ticket_attempt "12" "4" "proof_verify" "running"
    printf "%s\n" "$(_state_scheduled_ticket_proof_auto_repair_ids)"
    _state_mark_ticket_proof_auto_repair_started "12" "4"
    _state_mark_ticket_proof_auto_repair_started "12" "4"
    jq -r ".tickets[\"12\"] | [.attempt, .implementation_attempt_count, .proof_auto_repair_count, .proof_auto_repair_scheduled, .proof_auto_repair_attempt_id, .phase, .next_action] | @tsv" "$RUN_DIR/state.json"
  '
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | sed -n '1p')" = '["12"]' ]
  [ "$(printf '%s\n' "$output" | sed -n '2p')" = $'0\t1\t2\texplicit' ]
  [ "$(printf '%s\n' "$output" | sed -n '3p')" = '["12"]' ]
  [ "$(printf '%s\n' "$output" | sed -n '4p')" = $'4\t0\t1\tfalse\t12:4\tproof_verify\trunning' ]
}

@test "_state_ticket_elapsed_text excludes queued dependency wait" {
  run_state_helper '
    _state_init
    jq ".tickets[\"12\"] = {
      id:\"12\",
      title:\"State ticket\",
      execution_started_at:\"2026-04-30T11:00:00Z\",
      phase_history:[
        {phase:\"queued\", next_action:\"await_ready\", timestamp:\"2026-04-30T10:00:00Z\"},
        {phase:\"blocked\", next_action:\"await_dependencies\", timestamp:\"2026-04-30T10:01:15Z\"},
        {phase:\"implement\", next_action:\"running\", timestamp:\"2026-04-30T11:00:00Z\"},
        {phase:\"completed\", timestamp:\"2026-04-30T11:02:03Z\"}
      ]
    }" "$RUN_DIR/state.json" > "$RUN_DIR/state.json.tmp"
    mv "$RUN_DIR/state.json.tmp" "$RUN_DIR/state.json"
    _state_ticket_elapsed_text "12"
  '
  [ "$status" -eq 0 ]
  [ "$output" = "2m 3s" ]
}

@test "_state_record_ticket_attempt preserves the first execution start across retries" {
  run_state_helper '
    _state_init
    _timestamp() { printf "2026-04-30T11:00:00Z\n"; }
    _state_record_ticket_attempt "12" "1" "implement" "running"
    _timestamp() { printf "2026-04-30T11:05:00Z\n"; }
    _state_record_ticket_attempt "12" "2" "implement" "running"
    cat "$RUN_DIR/state.json"
  '
  [ "$status" -eq 0 ]
  [ "$(printf "%s\n" "$output" | jq -r '.tickets["12"].execution_started_at')" = "2026-04-30T11:00:00Z" ]
}

@test "_state_ticket_elapsed_text sums active attempts without counting paused wall time" {
  run_state_helper '
    _state_init
    jq ".tickets[\"12\"] = {
      id:\"12\",
      title:\"Paused ticket\",
      phase_history:[
        {phase:\"implement\", next_action:\"running\", timestamp:\"2026-04-30T10:00:00Z\"},
        {phase:\"failed\", next_action:\"retry_continue\", timestamp:\"2026-04-30T10:02:00Z\"},
        {phase:\"retrying\", next_action:\"retry_continue\", timestamp:\"2026-04-30T10:02:01Z\"},
        {phase:\"implement\", next_action:\"running\", timestamp:\"2026-05-01T11:00:00Z\"},
        {phase:\"failed\", next_action:\"manual_review\", timestamp:\"2026-05-01T11:03:00Z\"}
      ]
    }" "$RUN_DIR/state.json" > "$RUN_DIR/state.json.tmp"
    mv "$RUN_DIR/state.json.tmp" "$RUN_DIR/state.json"
    _state_ticket_elapsed_text "12"
  '
  [ "$status" -eq 0 ]
  [ "$output" = "5m 0s" ]
}

@test "_state_ticket_elapsed_text caps interrupted active stages at their runtime budget" {
  run_state_helper '
    _state_init
    jq ".tickets[\"12\"] = {
      id:\"12\",
      title:\"Interrupted review\",
      phase_history:[
        {phase:\"verify\", next_action:\"running\", timestamp:\"2026-04-30T10:00:00Z\"},
        {phase:\"failed\", next_action:\"retry_continue\", timestamp:\"2026-05-01T10:00:00Z\"}
      ]
    }" "$RUN_DIR/state.json" > "$RUN_DIR/state.json.tmp"
    mv "$RUN_DIR/state.json.tmp" "$RUN_DIR/state.json"
    QUALITY_REVIEW_TIMEOUT=600 _state_ticket_elapsed_text "12"
  '
  [ "$status" -eq 0 ]
  [ "$output" = "10m 10s" ]
}

@test "_state_ticket_elapsed_text recovers the running boundary from old or malformed state" {
  run_state_helper '
    _state_init
    jq ".tickets[\"12\"] = {
      id:\"12\",
      title:\"State ticket\",
      execution_started_at:\"not-a-timestamp\",
      phase_history:[
        {phase:\"queued\", next_action:\"await_ready\", timestamp:\"2026-04-30T10:00:00Z\"},
        {phase:\"implement\", next_action:\"running\", timestamp:\"2026-04-30T11:00:00Z\"},
        {phase:\"completed\", timestamp:\"2026-04-30T11:02:03Z\"}
      ]
    }" "$RUN_DIR/state.json" > "$RUN_DIR/state.json.tmp"
    mv "$RUN_DIR/state.json.tmp" "$RUN_DIR/state.json"
    _state_ticket_elapsed_text "12"
  '
  [ "$status" -eq 0 ]
  [ "$output" = "2m 3s" ]
}

@test "_state_ticket_elapsed_text parses configured timezone offsets" {
  run_state_helper '
    _state_init
    jq ".tickets[\"12\"] = {
      id:\"12\",
      title:\"State ticket\",
      phase_history:[
        {phase:\"implement\", timestamp:\"2026-04-30T04:00:00-06:00\"},
        {phase:\"completed\", timestamp:\"2026-04-30T05:02:03-06:00\"}
      ]
    }" "$RUN_DIR/state.json" > "$RUN_DIR/state.json.tmp"
    mv "$RUN_DIR/state.json.tmp" "$RUN_DIR/state.json"
    _state_ticket_elapsed_text "12"
  '
  [ "$status" -eq 0 ]
  [ "$output" = "1h 2m 3s" ]
}

@test "_state_record_worker, verification, and result metadata persist branch and proof details" {
  run_state_helper '
    _state_init
    _state_register_ticket "$TEST_ROOT/fixtures/ticket.json" "implement" "dispatch_worker" 2
    _state_record_worker "12" "implement" "verify" "$TEST_ROOT/fixtures/result.json"
    _state_record_verification "12" "independent_verify" "passed" "$TEST_ROOT/fixtures/evidence.md" "rollup"
    _state_sync_result_metadata "12" "$TEST_ROOT/fixtures/result.json"
    cat "$RUN_DIR/state.json"
  '
  [ "$status" -eq 0 ]
  [ "$(printf "%s\n" "$output" | jq -r '.tickets["12"].worker.agent_id')" = "420-12" ]
  [ "$(printf "%s\n" "$output" | jq -r '.tickets["12"].history | length')" = "1" ]
  [ "$(printf "%s\n" "$output" | jq -r '.tickets["12"].verification.independent_verify.status')" = "passed" ]
  [ "$(printf "%s\n" "$output" | jq -r '.tickets["12"].completion_verdict')" = "complete" ]
  [ "$(printf "%s\n" "$output" | jq -r '.tickets["12"].proof_status')" = "blocked" ]
  [ "$(printf "%s\n" "$output" | jq -r '.tickets["12"].verification_contract.target_runtime')" = "browser" ]
  [ "$(printf "%s\n" "$output" | jq -r '.tickets["12"].provisional_integration')" = "true" ]
}

@test "run finalization invalidates readiness before one final outcome write" {
  run_state_helper '
    _state_init
    _state_record_run_final_outcome "$(jq -c . "$TEST_ROOT/fixtures/reevaluation.json")" "partially_accomplished" "true" "$(jq -c . "$TEST_ROOT/fixtures/recovery.json")"
    _state_prepare_run_finalization
    jq -c "{ready_for_pr,finalization_pending}" "$RUN_DIR/state.json"
    _state_record_run_final_outcome "$(jq -c . "$TEST_ROOT/fixtures/reevaluation.json")" "partially_accomplished" "true" "$(jq -c . "$TEST_ROOT/fixtures/recovery.json")"
    cat "$RUN_DIR/state.json"
  '
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | sed -n '1p' | jq -r '.ready_for_pr')" = "false" ]
  [ "$(printf '%s\n' "$output" | sed -n '1p' | jq -r '.finalization_pending')" = "true" ]
  [ "$(printf '%s\n' "$output" | sed -n '2,$p' | jq -r '.run_verification.spec_reevaluation.status')" = "partially_accomplished" ]
  [ "$(printf '%s\n' "$output" | sed -n '2,$p' | jq -r '.goal_status')" = "partially_accomplished" ]
  [ "$(printf '%s\n' "$output" | sed -n '2,$p' | jq -r '.ready_for_pr')" = "true" ]
  [ "$(printf '%s\n' "$output" | sed -n '2,$p' | jq -r 'has("finalization_pending")')" = "false" ]
  [ "$(printf '%s\n' "$output" | sed -n '2,$p' | jq -r '.recovery.reason')" = "Browser proof is still missing." ]
}

@test "a summary temp symlink fault leaves state not ready" {
  local victim summary_file

  summary_file="$RUN_DIR/summary.json"
  victim="$TEST_ROOT/summary-victim"
  printf 'keep\n' > "$victim"
  ln -s "$victim" "$summary_file.tmp" 2>/dev/null || skip "symlink creation is unavailable"
  [[ -L "$summary_file.tmp" ]] || skip "this platform does not represent the test path as a symbolic link"

  run_state_helper '
    _state_init
    _state_record_run_final_outcome "$(jq -c . "$TEST_ROOT/fixtures/reevaluation.json")" "partially_accomplished" "true" "$(jq -c . "$TEST_ROOT/fixtures/recovery.json")"
    _state_prepare_run_finalization
    printf "{}\n" | _atomic_replace_canonical_file "$RUN_DIR/summary.json" "run summary"
  '

  [ "$status" -ne 0 ]
  [ "$(jq -r '.ready_for_pr' "$RUN_DIR/state.json")" = "false" ]
  [ "$(jq -r '.finalization_pending' "$RUN_DIR/state.json")" = "true" ]
  [ "$(cat "$victim")" = "keep" ]
}
