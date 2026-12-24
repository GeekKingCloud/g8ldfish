#!/usr/bin/env bats

setup() {
  export ORCHESTRATOR_REPO="${ORCHESTRATOR_REPO:-$(cd "$BATS_TEST_DIRNAME/../.." && pwd -P)}"
  source "$ORCHESTRATOR_REPO/tests/helpers/setup.bash"
  setup_test_repo
}

teardown() {
  teardown_test_repo
}

current_host_runtime() {
  local uname_s
  uname_s="$(uname -s 2>/dev/null || printf 'Linux')"
  case "$uname_s" in
    Linux) printf 'linux' ;;
    Darwin) printf 'macos' ;;
    CYGWIN*|MINGW*|MSYS*) printf 'windows' ;;
    *) printf 'linux' ;;
  esac
}

non_host_runtime() {
  case "$(current_host_runtime)" in
    windows) printf 'linux' ;;
    linux) printf 'windows' ;;
    macos) printf 'linux' ;;
    *) printf 'windows' ;;
  esac
}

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

@test "_ensure_worker_result_file writes a synthetic failure for missing worker results" {
  source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
  RUN_ID=001
  RUN_DIR="$ORCHESTRATOR_ROOT/runs/001"
  export RUN_ID RUN_DIR
  mkdir -p "$RUN_DIR/tickets" "$RUN_DIR/results" "$RUN_DIR/logs" "$RUN_DIR/notes"
  cat > "$RUN_DIR/tickets/7.json" <<'JSON'
{
  "id": "7",
  "title": "missing result worker",
  "description": "Exercise missing result fallback.",
  "status": "Ready",
  "priority": "P1",
  "size": "S"
}
JSON

  _state_init
  _state_register_ticket "$RUN_DIR/tickets/7.json" 'ready' 'await_worker' 0
  _state_record_ticket_attempt 7 2 'implement' 'running'

  _ensure_worker_result_file "$RUN_DIR/results/7.json" "$RUN_DIR/tickets/7.json"

  [ -f "$RUN_DIR/results/7.json" ]
  [ "$(jq -r '.id' "$RUN_DIR/results/7.json")" = "7" ]
  [ "$(jq -r '.status' "$RUN_DIR/results/7.json")" = "failed" ]
  [ "$(jq -r '.reason' "$RUN_DIR/results/7.json")" = "agent_failed" ]
  [ "$(jq -r '.attempt' "$RUN_DIR/results/7.json")" -eq 2 ]
  [ "$(jq -r '.evidence.missing_result_file' "$RUN_DIR/results/7.json")" = "true" ]
}

@test "_ensure_worker_result_file replaces empty worker result files" {
  source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
  RUN_ID=001
  RUN_DIR="$ORCHESTRATOR_ROOT/runs/001"
  export RUN_ID RUN_DIR
  mkdir -p "$RUN_DIR/tickets" "$RUN_DIR/results" "$RUN_DIR/logs" "$RUN_DIR/notes"
  cat > "$RUN_DIR/tickets/7.json" <<'JSON'
{
  "id": "7",
  "title": "empty result worker",
  "description": "Exercise empty result fallback.",
  "status": "Ready",
  "priority": "P1",
  "size": "S"
}
JSON
  : > "$RUN_DIR/results/7.json"

  _state_init
  _state_register_ticket "$RUN_DIR/tickets/7.json" 'ready' 'await_worker' 0
  _state_record_ticket_attempt 7 2 'implement' 'running'

  _ensure_worker_result_file "$RUN_DIR/results/7.json" "$RUN_DIR/tickets/7.json"

  [ -s "$RUN_DIR/results/7.json" ]
  [ "$(jq -r '.id' "$RUN_DIR/results/7.json")" = "7" ]
  [ "$(jq -r '.status' "$RUN_DIR/results/7.json")" = "failed" ]
  [ "$(jq -r '.reason' "$RUN_DIR/results/7.json")" = "agent_failed" ]
  [ "$(jq -r '.evidence.missing_result_file' "$RUN_DIR/results/7.json")" = "true" ]
}

@test "run ignores coding-agent failure classifiers that exit nonzero" {
  source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
  cat > "$ORCHESTRATOR_CODING_AGENT_ADAPTER_ROOT/stub/failure_classifier.sh" <<'SCRIPT'
#!/usr/bin/env bash
printf '{"reason":"coding_agent_unavailable","message":"invalid result"}\n'
exit 23
SCRIPT

  run _coding_agent_failure_assessment_json stub '{"type":"error","message":"provider unavailable"}'

  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | jq -r '.reason')" = "agent_failed" ]
  [ "$(printf '%s\n' "$output" | jq -r '.message')" = "provider unavailable" ]
}

@test "run does not leave zero-byte ticket cache when adapter get_ticket dies during queueing" {
  rm -f "$ORCHESTRATOR_ADAPTER_ROOT/stub/operations.sh"
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
if [[ "${ORCHESTRATOR_EXECUTION_PHASE:-}" == "adapter" ]]; then
  operation="$(jq -r '.operation' "$ORCHESTRATOR_ADAPTER_REQUEST_FILE")"
  case "$operation" in
    ticket_policy)
      cat > "$ORCHESTRATOR_ADAPTER_OUTPUT_FILE" <<'JSON'
{"ok":true,"complete_statuses":["Done"],"integrated_success_status":"Done","ready_status":"Ready","backlog_status":"Backlog","in_progress_status":"In Progress","worker_notes":"test","env":{}}
JSON
      ;;
    list_tickets)
      cat > "$ORCHESTRATOR_ADAPTER_OUTPUT_FILE" <<'JSON'
{"ok":true,"tickets":[{"id":1,"title":"unstable adapter read","description":"one","status":"Ready","type":"Task","priority":"P1","size":"S","disciplines":[],"accountable":[],"dependencies":[],"comments":[]}]}
JSON
      ;;
    get_ticket)
      exit 42
      ;;
    *)
      cat > "$ORCHESTRATOR_ADAPTER_OUTPUT_FILE" <<'JSON'
{"ok":true,"summary":"ok"}
JSON
      ;;
  esac
  exit 0
fi
exit 1
SCRIPT

  run env ORCHESTRATOR_TEST_RUN_ADAPTER_BODY=1 bash "$ORCHESTRATOR_REPO/run.sh" --dangerous --json
  [ "$status" -eq 1 ]
  [[ "$output" == *"No partial ticket cache was saved"* ]]
  [ ! -e "$ORCHESTRATOR_ROOT/runs/001/tickets/1.json" ]
  mkdir -p "$ORCHESTRATOR_ROOT/runs/001/tickets"
  run find "$ORCHESTRATOR_ROOT/runs/001/tickets" -type f -size 0 -print
  [ "$status" -eq 0 ]
  [ "$output" = "" ]
}

@test "fresh run blocks conflicting context on closed stdin without replacing either copy" {
  printf 'Local edits\n' > "$CONFIG_ROOT/project_context.md"
  cp "$CONFIG_ROOT/project-context/analysis.md" "$TEST_ROOT/analysis"
  run bash "$ORCHESTRATOR_REPO/run.sh" </dev/null
  [ "$(cat "$CONFIG_ROOT/project_context.md")" = 'Local edits' ]
  cmp "$CONFIG_ROOT/project-context/analysis.md" "$TEST_ROOT/analysis"
  [ "$status" -ne 0 ]
  [[ "$output" == *"--scan SOURCE"* ]]
  [ ! -d "$ORCHESTRATOR_ROOT/runs/001" ]
}

@test "fresh run blocks a placeholder spec on closed stdin without choosing ticket-only scope" {
  local example="$ORCHESTRATOR_REPO/.g8ldfish.example/spec/spec.md"
  cp "$example" "$CONFIG_ROOT/spec/spec.md"
  run bash "$ORCHESTRATOR_REPO/run.sh" </dev/null
  cmp "$example" "$CONFIG_ROOT/spec/spec.md"
  [ "$status" -ne 0 ]
  [[ "$output" == *"--spec SOURCE"* ]]
  [ ! -d "$ORCHESTRATOR_ROOT/runs/001" ]
}

@test "run blocks placeholder context and spec before loading tickets" {
  cp "$ORCHESTRATOR_REPO/.g8ldfish.example/project_context.md" "$CONFIG_ROOT/project_context.md"
  cp "$ORCHESTRATOR_REPO/.g8ldfish.example/project-context/analysis.md" "$CONFIG_ROOT/project-context/analysis.md"
  cp "$ORCHESTRATOR_REPO/.g8ldfish.example/spec/spec.md" "$CONFIG_ROOT/spec/spec.md"
  cat > "$ORCHESTRATOR_TEST_ADAPTER_STORE_FILE" <<'JSON'
{"tickets":[
  {"id":"1","title":"broken","body":"Wrong schema should not be reached.","status":"Ready","priority":"P1","size":"S"}
]}
JSON

  run bash "$ORCHESTRATOR_REPO/run.sh" --quiet --json
  [ "$status" -eq 1 ]
  [[ "$output" == *"Project context is"* ]]
  [[ "$output" != *"canonical ticket schema"* ]]
  [ ! -d "$ORCHESTRATOR_ROOT/runs/001" ]
}

@test "fresh run repeatable scan and spec flags refresh ready context" {
  printf '# Current A\n' > "$TEST_ROOT/current-a.md"
  mkdir -p "$TEST_ROOT/current-b" "$TEST_ROOT/target-b"
  printf 'Current B\n' > "$TEST_ROOT/current-b/notes.md"
  printf '# Target A\n' > "$TEST_ROOT/target-a.md"
  printf 'Target B\n' > "$TEST_ROOT/target-b/notes.md"
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
case "${ORCHESTRATOR_EXECUTION_PHASE:-}" in
  scan)
    jq -e '.task == "scan_source" and (.source_paths | length == 2)' "$ORCHESTRATOR_AGENT_TASK_REQUEST_FILE" > /dev/null
    cat > "$ORCHESTRATOR_AGENT_TASK_OUTPUT_FILE" <<'JSON'
{"ok":true,"project_context":"# Project Context\n\nRefreshed current-state context.","summary":"Merged fresh run scan inputs.","references":[]}
JSON
    ;;
  scan_sufficiency)
    cat > "$ORCHESTRATOR_AGENT_TASK_OUTPUT_FILE" <<'JSON'
{"ok":true,"status":"sufficient","summary":"Context covers the current queue.","questions":[],"missing_context":[]}
JSON
    ;;
  spec)
    jq -e '.task == "spec_source" and (.source_paths | length == 2)' "$ORCHESTRATOR_AGENT_TASK_REQUEST_FILE" > /dev/null
    cat > "$ORCHESTRATOR_AGENT_TASK_OUTPUT_FILE" <<'JSON'
{"ok":true,"spec":"# Product Spec\n\nRefreshed future-state spec.","summary":"Merged fresh run spec inputs.","references":[]}
JSON
    ;;
esac
SCRIPT

  run bash "$ORCHESTRATOR_REPO/run.sh" \
    --scan "$TEST_ROOT/current-a.md" \
    --scan "$TEST_ROOT/current-b" \
    --spec "$TEST_ROOT/target-a.md" \
    --spec "$TEST_ROOT/target-b" \
    --quiet --json

  [ "$status" -eq 0 ]
  grep -q 'Refreshed current-state context.' "$CONFIG_ROOT/project-context/analysis.md"
  grep -q 'Refreshed future-state spec.' "$CONFIG_ROOT/spec/spec.md"
}

@test "run backlog promotes every current Backlog ticket before cohort selection" {
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"first planned ticket","description":"one","status":"Backlog","priority":"P1","size":"S"},
  {"id":2,"title":"second planned ticket","description":"two","status":"Backlog","priority":"P2","size":"S"}
]}
JSON
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
printf '%s\n' "$ORCHESTRATOR_TICKET_ID" > "backlog-${ORCHESTRATOR_TICKET_ID}.txt"
SCRIPT

  run bash "$ORCHESTRATOR_REPO/run.sh" --backlog --verify low --quiet --json

  [ "$status" -eq 0 ]
  [ "$(jq -r '.ticket_ids | sort | join(",")' "$ORCHESTRATOR_ROOT/runs/001/ticket-cohort.json")" = "1,2" ]
  [ "$(adapter_ticket_field 1 status)" = "Done" ]
  [ "$(adapter_ticket_field 2 status)" = "Done" ]
  [ "$(jq -s '[.[] | select(.operation == "set_ticket_status" and .payload.status == "Ready")] | length' "$ORCHESTRATOR_TEST_ADAPTER_OPERATION_LOG")" -eq 2 ]
}

@test "run backlog restores prior promotions when a later status operation fails" {
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"first planned ticket","description":"one","status":"Backlog","priority":"P1","size":"S"},
  {"id":2,"title":"second planned ticket","description":"two","status":"Backlog","priority":"P2","size":"M"}
]}
JSON
  printf '{"1":3,"2":2}\n' > "$ORCHESTRATOR_ROOT/failure-counts.json"
  printf '{"tickets":[{"id":"1","reason":"approval"}]}\n' > "$ORCHESTRATOR_ROOT/approval-pending.json"
  failure_before="$(jq -S -c . "$ORCHESTRATOR_ROOT/failure-counts.json")"
  approval_before="$(jq -S -c . "$ORCHESTRATOR_ROOT/approval-pending.json")"

  run env \
    ORCHESTRATOR_TEST_ADAPTER_FAIL_OPERATION=set_ticket_status \
    ORCHESTRATOR_TEST_ADAPTER_FAIL_OCCURRENCES=2 \
    bash "$ORCHESTRATOR_REPO/run.sh" --backlog --quiet --json

  [ "$status" -eq 1 ]
  [ "$(adapter_ticket_field 1 status)" = "Backlog" ]
  [ "$(adapter_ticket_field 2 status)" = "Backlog" ]
  [ "$(adapter_ticket_field 1 size)" = "S" ]
  [ "$(adapter_ticket_field 2 size)" = "M" ]
  [ "$(jq -S -c . "$ORCHESTRATOR_ROOT/failure-counts.json")" = "$failure_before" ]
  [ "$(jq -S -c . "$ORCHESTRATOR_ROOT/approval-pending.json")" = "$approval_before" ]
  [ ! -d "$ORCHESTRATOR_ROOT/runs/001" ]
}

@test "interrupted run backlog promotion is restored before later work" {
  write_backlog <<'JSON'
{"tickets":[{"id":1,"title":"planned ticket","description":"one","status":"Backlog","priority":"P1","size":"S"}]}
JSON
  source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
  _setup "$PROJECT_ROOT"
  _ensure_config
  _load_config
  backlog_status="$(_adapter_operation_backlog_status)"
  ready_status="$(_adapter_operation_ready_status)"
  ticket_before_json="$(_adapter_operation_get_ticket 1 | jq -c '{id:(.id | tostring),status,size}')"
  planned_ticket_json="$(jq -nc --argjson before "$ticket_before_json" --arg status "$ready_status" '
    {id:$before.id,before:$before,after:{status:$status,size:$before.size},actions:{status:"promoted",size:"unchanged"}}
  ')"

  _clean_begin_ticket_prep_transaction_json '[]' '["1"]' 'run --backlog' >/dev/null
  transaction_file="$(_clean_ticket_prep_transaction_file)"
  _clean_update_ticket_prep_transaction "$transaction_file" \
    '.in_flight_ticket_id=$id | .applied_tickets = [$value]' 1 "$planned_ticket_json"
  _adapter_operation_set_ticket_status 1 "$ready_status" >/dev/null

  _clean_recover_incomplete_ticket_prep

  [ "$(adapter_ticket_field 1 status)" = "$backlog_status" ]
  [ ! -f "$transaction_file" ]
}

@test "run context and backlog flags are fresh-run only" {
  for flag in --scan --spec; do
    run bash "$ORCHESTRATOR_REPO/run.sh" --rerun latest "$flag" source --dangerous --quiet --json
    [ "$status" -eq 1 ]
    [[ "$output" == *"$flag is only valid for fresh runs."* ]]
  done

  run bash "$ORCHESTRATOR_REPO/run.sh" --g8ldfish-internal-resume --backlog latest --quiet --json
  [ "$status" -eq 1 ]
  [[ "$output" == *"--backlog is only valid for fresh runs."* ]]
}

@test "run retry policy preserves verify-only candidates until verification fails" {
  source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
  RUN_ID=001
  RUN_DIR="$ORCHESTRATOR_ROOT/runs/001"
  export RUN_ID RUN_DIR
  mkdir -p "$RUN_DIR/results"

  jq -n \
    --arg reason 'acceptance_incomplete' \
    --arg implementation_status 'complete' \
    --arg local_verification_status 'not_run' \
    '{
      reason: $reason,
      implementation_status: $implementation_status,
      local_verification_status: $local_verification_status
    }' > "$RUN_DIR/results/pending-verify.json"

  jq -n \
    --arg reason 'worker_verify_timed_out' \
    --arg implementation_status 'complete' \
    --arg local_verification_status 'not_run' \
    '{
      reason: $reason,
      implementation_status: $implementation_status,
      local_verification_status: $local_verification_status
    }' > "$RUN_DIR/results/verify-timeout.json"

  jq -n \
    --arg reason 'worker_verify_failed' \
    --arg implementation_status 'complete' \
    --arg local_verification_status 'failed' \
    '{
      reason: $reason,
      implementation_status: $implementation_status,
      local_verification_status: $local_verification_status
    }' > "$RUN_DIR/results/verify-failed.json"

  jq -n '{
    status:"blocked",
    reason:"proof_inconclusive",
    proof_status:"failed",
    implementation_status:"complete",
    local_verification_status:"passed",
    recommended_next_step:"retry_continue",
    unmet_acceptance:[],
    unmet_proof:["Capture reset while an item is actively thrown."]
  }' > "$RUN_DIR/results/proof-retry.json"

  [ "$(_worker_retry_mode_for_result "$RUN_DIR/results/pending-verify.json" 2)" = "continue" ]
  [ "$(_worker_execution_phase_for_result "$RUN_DIR/results/pending-verify.json" "continue")" = "verify" ]
  [ "$(_worker_retry_mode_for_result "$RUN_DIR/results/verify-timeout.json" 3)" = "continue" ]
  [ "$(_worker_execution_phase_for_result "$RUN_DIR/results/verify-timeout.json" "continue")" = "verify" ]
  [ "$(_worker_retry_mode_for_result "$RUN_DIR/results/verify-failed.json" 3)" = "fresh" ]
  [ "$(_worker_execution_phase_for_result "$RUN_DIR/results/verify-failed.json" "fresh")" = "implement" ]
  [ "$(_worker_retry_mode_for_result "$RUN_DIR/results/proof-retry.json" 2)" = "continue" ]
  [ "$(_worker_execution_phase_for_result "$RUN_DIR/results/proof-retry.json" "continue")" = "verify" ]
  [ "$(_result_allows_auto_proof_repair "$RUN_DIR/results/proof-retry.json" 1 0)" = "true" ]
  [ "$(_result_allows_auto_proof_repair "$RUN_DIR/results/proof-retry.json" 1 1)" = "false" ]
  [ "$(_pending_prioritize_scheduled_proof_repairs '["1","2","3","4"]' '["4","2","9"]')" = '["4","2","1","3"]' ]

  jq '.reason = "product_behavior_failed" | .unmet_acceptance = ["Behavior is still wrong."]' "$RUN_DIR/results/proof-retry.json" > "$RUN_DIR/results/product-retry.json"
  [ "$(_result_allows_auto_proof_repair "$RUN_DIR/results/product-retry.json" 2 0)" = "false" ]
  [ "$(_worker_retry_mode_for_result "$RUN_DIR/results/product-retry.json" 2)" = "continue" ]
  [ "$(_worker_retry_mode_for_result "$RUN_DIR/results/product-retry.json" 3)" = "fresh" ]

  jq '.provisional_integration = true' "$RUN_DIR/results/proof-retry.json" > "$RUN_DIR/results/provisional-proof-retry.json"
  [ "$(_worker_execution_phase_for_result "$RUN_DIR/results/provisional-proof-retry.json" "continue")" = "proof_verify" ]
  jq '.completion_report.requires_manual_follow_up = true' "$RUN_DIR/results/proof-retry.json" > "$RUN_DIR/results/manual-proof-retry.json"
  [ "$(_result_allows_auto_proof_repair "$RUN_DIR/results/manual-proof-retry.json" 1 0)" = "false" ]
  for classification in external_blocker permission_required runtime_required host_mismatch product_behavior_failed; do
    jq --arg classification "$classification" '.block_classification = $classification' "$RUN_DIR/results/proof-retry.json" > "$RUN_DIR/results/denied-proof-retry.json"
    [ "$(_result_allows_auto_proof_repair "$RUN_DIR/results/denied-proof-retry.json" 1 0)" = "false" ]
  done

  jq -n '{active_request:{type:"permission",subtype:"command_escalation"},evidence:{consecutive_capability_grants:2}}' > "$RUN_DIR/results/capability-previous.json"
  jq -n '{active_request:{type:"permission",subtype:"command_escalation"}}' > "$RUN_DIR/results/capability-current.json"
  [ "$(_capability_consecutive_grant_count "$RUN_DIR/results/capability-current.json" "$RUN_DIR/results/capability-previous.json")" = "3" ]
  jq -n '{active_request:{type:"bootstrap",subtype:"temp_root"},evidence:{consecutive_capability_grants:2}}' > "$RUN_DIR/results/capability-previous.json"
  [ "$(_capability_consecutive_grant_count "$RUN_DIR/results/capability-current.json" "$RUN_DIR/results/capability-previous.json")" = "1" ]
  _state_init
  [ "$(_state_increment_ticket_capability_grants 9)" = "1" ]
  [ "$(_state_increment_ticket_capability_grants 9)" = "2" ]
  [ "$(_state_increment_ticket_capability_grants 9)" = "3" ]

  printf '{"type":"permission","subtype":"command_escalation","risk":"low"}\n' > "$RUN_DIR/valid-request.json"
  [ "$(_normalize_worker_capability_request_json "$RUN_DIR/valid-request.json" 1 1 | jq -r '.type + "/" + .subtype')" = "permission/command_escalation" ]
  printf '{"type":"permission","subtype":"project_runtime","risk":"low"}\n' > "$RUN_DIR/invalid-pair.json"
  run _normalize_worker_capability_request_json "$RUN_DIR/invalid-pair.json" 1 1
  [ "$status" -eq 4 ]
  printf '{"type":"permission","subtype":"command_escalation","risk":"critical"}\n' > "$RUN_DIR/invalid-risk.json"
  run _normalize_worker_capability_request_json "$RUN_DIR/invalid-risk.json" 1 1
  [ "$status" -eq 5 ]
}

@test "medium verification review reads a worker-only range and fails closed on an invalid assignment" {
  source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
  local base candidate worker branch decision
  RUN_ID=001
  VERIFICATION_LEVEL=medium
  base="$(git -C "$PROJECT_ROOT" rev-parse HEAD)"
  mapfile -t assignment < <(_prepare_worker_worktree "$RUN_ID" 1 Notes "$base")
  branch="${assignment[0]}"
  worker="${assignment[1]}"
  printf 'notes\n' >> "$worker/README.md"
  git -C "$worker" add README.md
  git -C "$worker" commit -qam notes
  candidate="$(git -C "$worker" rev-parse HEAD)"
  printf '{"id":"1","title":"Notes","size":"S"}' > "$TEST_ROOT/ticket"
  jq -n --arg base "$base" --arg sha "$candidate" --arg path "$worker" --arg branch "$branch" \
    '{assigned_base_sha:$base,candidate_sha:$sha,worktree:$path,branch:$branch}' > "$TEST_ROOT/result"
  decision="$(_post_worker_gate_decision_json "$TEST_ROOT/ticket" "$TEST_ROOT/result")"
  jq -e '.review_required == false and .verify_required == false and .reasons == []' <<< "$decision"
  printf 'exit 0\n' > "$worker/café.sh"
  git -C "$worker" add -- café.sh
  git -C "$worker" commit -qm script
  jq --arg head "$(git -C "$worker" rev-parse HEAD)" '.candidate_sha = $head' "$TEST_ROOT/result" > "$TEST_ROOT/script-result"
  _post_worker_gate_decision_json "$TEST_ROOT/ticket" "$TEST_ROOT/script-result" | jq -e '.reasons == ["changed_surface_risk"]'
  git -C "$worker" checkout -qb wrong
  _post_worker_gate_decision_json "$TEST_ROOT/ticket" "$TEST_ROOT/script-result" | jq -e '.reasons | index("changed_surface_range_unavailable") != null'
}

@test "medium verification review keeps an early risk signal in a large ticket" {
  set -o pipefail
  source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
  local base
  VERIFICATION_LEVEL=medium
  base="$(git -C "$PROJECT_ROOT" rev-parse HEAD)"
  jq -n --arg sha "$base" '{assigned_base_sha:$sha,candidate_sha:$sha}' > "$TEST_ROOT/result"
  jq -n '{id:"1",title:"Update UI",description:("x" * 262144)}' > "$TEST_ROOT/ticket"
  _post_worker_gate_decision_json "$TEST_ROOT/ticket" "$TEST_ROOT/result" | jq -e '.reasons == ["ui_surface"]'
}

@test "medium verification review distinguishes build from UI and preserves normalized risk labels" {
  source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
  local base
  VERIFICATION_LEVEL=medium
  base="$(git -C "$PROJECT_ROOT" rev-parse HEAD)"
  jq -n --arg sha "$base" '{assigned_base_sha:$sha,candidate_sha:$sha}' > "$TEST_ROOT/result"
  printf '[{"id":1,"title":"Build notes","labels":["risk:high"]}]' | _normalize_ticket_json | jq '.[0]' > "$TEST_ROOT/ticket"
  _post_worker_gate_decision_json "$TEST_ROOT/ticket" "$TEST_ROOT/result" | jq -e '.reasons == ["risk_label"]'
  printf '{"id":"1","title":"Update UI."}' > "$TEST_ROOT/ticket"
  _post_worker_gate_decision_json "$TEST_ROOT/ticket" "$TEST_ROOT/result" | jq -e '.reasons == ["ui_surface"]'
}

@test "verification level policy supports low medium and heavy levels" {
  local base_sha candidate_sha
  source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
  RUN_ID=001
  RUN_DIR="$ORCHESTRATOR_ROOT/runs/001"
  export RUN_ID RUN_DIR
  mkdir -p "$RUN_DIR/tickets" "$RUN_DIR/results"
  cat > "$RUN_DIR/tickets/low.json" <<'JSON'
{"id":"1","title":"Rename helper","description":"Rename one internal helper.","status":"Ready","priority":"P2","size":"S","disciplines":["Core"]}
JSON
  cat > "$RUN_DIR/tickets/high.json" <<'JSON'
{"id":"2","title":"Fix runtime auth config","description":"Touch token handling and runtime config.","status":"Ready","priority":"P1","size":"L","disciplines":["Core"]}
JSON
  base_sha="$(git -C "$PROJECT_ROOT" rev-parse HEAD)"
  jq -n --arg base_sha "$base_sha" '{attempt:1,assigned_base_sha:$base_sha,candidate_sha:$base_sha,verification_contract:{required:false,completion_mode:"local_only",required_proof:[]}}' > "$RUN_DIR/results/low.json"
  jq -n --arg base_sha "$base_sha" '{attempt:1,assigned_base_sha:$base_sha,candidate_sha:$base_sha,verification_contract:{required:false,completion_mode:"local_only",required_proof:[]}}' > "$RUN_DIR/results/high.json"

  VERIFICATION_LEVEL=medium
  export VERIFICATION_LEVEL
  [ "$(_post_worker_gate_decision_json "$RUN_DIR/tickets/low.json" "$RUN_DIR/results/low.json" | jq -r '.review_required')" = "false" ]
  [ "$(_post_worker_gate_decision_json "$RUN_DIR/tickets/high.json" "$RUN_DIR/results/high.json" | jq -r '.review_required')" = "true" ]
  [[ "$(_post_worker_gate_decision_json "$RUN_DIR/tickets/high.json" "$RUN_DIR/results/high.json" | jq -r '.reasons | join(",")')" == *"size:L"* ]]
  [ "$(_post_worker_gate_decision_json "$RUN_DIR/tickets/low.json" "$RUN_DIR/results/low.json" | jq -r '[.review_required,.verify_required] | join(",")')" = "false,false" ]
  [ "$(_post_worker_gate_decision_json "$RUN_DIR/tickets/high.json" "$RUN_DIR/results/high.json" | jq -r '[.review_required,.verify_required] | join(",")')" = "true,true" ]

  mkdir -p "$PROJECT_ROOT/scripts"
  printf 'risky\n' > "$PROJECT_ROOT/scripts/install.sh"
  git -C "$PROJECT_ROOT" add scripts/install.sh
  git -C "$PROJECT_ROOT" commit -m 'test: risky first candidate commit' >/dev/null
  printf 'docs\n' >> "$PROJECT_ROOT/README.md"
  git -C "$PROJECT_ROOT" add README.md
  git -C "$PROJECT_ROOT" commit -m 'test: innocuous tip commit' >/dev/null
  candidate_sha="$(git -C "$PROJECT_ROOT" rev-parse HEAD)"
  cat > "$RUN_DIR/tickets/multi.json" <<'JSON'
{"id":"3","title":"Refine helper","description":"Make the requested bounded adjustment.","status":"Ready","priority":"P2","size":"S","disciplines":["Core"]}
JSON
  jq -n --arg base_sha "$base_sha" --arg candidate_sha "$candidate_sha" '{attempt:1,assigned_base_sha:$base_sha,candidate_sha:$candidate_sha,commit_sha:$candidate_sha,verification_contract:{required:false,completion_mode:"local_only",required_proof:[]}}' > "$RUN_DIR/results/multi.json"
  [ "$(_post_worker_gate_decision_json "$RUN_DIR/tickets/multi.json" "$RUN_DIR/results/multi.json" | jq -r '.review_required')" = "true" ]
  [[ "$(_post_worker_gate_decision_json "$RUN_DIR/tickets/multi.json" "$RUN_DIR/results/multi.json" | jq -r '.reasons | join(",")')" == *"changed_surface_risk"* ]]
  [ "$(_post_worker_gate_decision_json "$RUN_DIR/tickets/multi.json" "$RUN_DIR/results/multi.json" | jq -r '.candidate_range.base_sha')" = "$base_sha" ]
  [ "$(_post_worker_gate_decision_json "$RUN_DIR/tickets/multi.json" "$RUN_DIR/results/multi.json" | jq -r '.candidate_range.candidate_sha')" = "$candidate_sha" ]

  VERIFICATION_LEVEL=low
  export VERIFICATION_LEVEL
  [ "$(_post_worker_gate_decision_json "$RUN_DIR/tickets/high.json" "$RUN_DIR/results/high.json" | jq -r '.review_required')" = "false" ]

  VERIFICATION_LEVEL=heavy
  export VERIFICATION_LEVEL
  [ "$(_post_worker_gate_decision_json "$RUN_DIR/tickets/low.json" "$RUN_DIR/results/low.json" | jq -r '.review_required')" = "true" ]
}

@test "run records skipped quality gate for low verification level" {
  cat >> "$CONFIG_FILE" <<'EOF'
VERIFY_CMD="true"
MAX_FAILURES=1
EOF
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"security config change","description":"Touch token runtime config.","status":"Ready","priority":"P0","size":"L","disciplines":["Core"]}
]}
JSON
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
printf 'change\n' > security-config.txt
SCRIPT

  run bash "$ORCHESTRATOR_REPO/run.sh" --verify low --quiet --json
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | jq -r '.status')" = "completed" ]
  [ "$(jq -r '.verification_level' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "low" ]
  [ "$(jq -r '.quality_review.status' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "skipped" ]
  [ "$(jq -r '.tickets["1"].verification.quality.status' "$ORCHESTRATOR_ROOT/runs/001/state.json")" = "skipped" ]
  [ "$(jq -r '.tickets["1"].verification.independent.status' "$ORCHESTRATOR_ROOT/runs/001/state.json")" = "skipped" ]
}

@test "run blocks missing required runtime capabilities before workers start" {
  cat >> "$CONFIG_FILE" <<'EOF'
VERIFY_CMD="true"
MAX_FAILURES=1
EOF
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"Build Unreal prototype","description":"Create an Unreal Engine game prototype.","status":"Ready","priority":"P1","size":"M","disciplines":["Game"]}
]}
JSON
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
touch "$PROJECT_ROOT/worker-started"
SCRIPT

  run bash "$ORCHESTRATOR_REPO/run.sh" --quiet --json
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | jq -r '.status')" = "blocked" ]
  [ "$(printf '%s\n' "$output" | jq -r '.blocked | join(",")')" = "1" ]
  [ "$(printf '%s\n' "$output" | jq -r '.capability_preflight.decision.status')" = "blocked" ]
  [ "$(printf '%s\n' "$output" | jq -r '.capability_preflight.capabilities[] | select(.id == "unreal_engine") | .status')" = "missing" ]
  [ ! -f "$PROJECT_ROOT/worker-started" ]
  [ ! -d "$ORCHESTRATOR_ROOT/worktrees/001" ]
  [ "$(jq -r '.reason' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "runtime_capability_preflight_blocked" ]
  [ -f "$ORCHESTRATOR_ROOT/runs/001/run.json" ]
  source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
  _load_config
  run _run_execution_contract_json 001
  [ "$status" -eq 0 ]
}

@test "run blocks only tickets that own a missing preflight capability" {
  cat >> "$CONFIG_FILE" <<'EOF'
VERIFY_CMD="true"
MAX_FAILURES=1
EOF
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"Build Unreal prototype","description":"Create an Unreal Engine game prototype.","status":"Ready","priority":"P1","size":"M","disciplines":["Game"]},
  {"id":2,"title":"Update plain documentation","description":"Write a local project note.","status":"Ready","priority":"P2","size":"S","disciplines":["Docs"]}
]}
JSON
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
printf 'plain work\n' > plain-work.txt
SCRIPT

  run bash "$ORCHESTRATOR_REPO/run.sh" --quiet --json
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | jq -r '.status')" = "blocked" ]
  [ "$(printf '%s\n' "$output" | jq -r '.processed | join(",")')" = "2" ]
  [ "$(printf '%s\n' "$output" | jq -r '.blocked | join(",")')" = "1" ]
  [ "$(jq -r '.recommended_fix | contains("unreal_engine")' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "true" ]
  [ "$(jq -r '.agent_fix_prompt | contains("g8ldfish resume 001")' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "true" ]
  [ "$(adapter_ticket_field 1 status)" = "Ready" ]
  [ "$(adapter_ticket_field 2 status)" = "Done" ]
}

@test "medium verification review can block integration with evidence" {
  cat >> "$CONFIG_FILE" <<'EOF'
VERIFY_CMD="true"
MAX_FAILURES=1
EOF
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"frontend auth config","description":"Update UI token handling and config.","status":"Ready","priority":"P1","size":"L","disciplines":["Frontend"]}
]}
JSON
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
case "${ORCHESTRATOR_EXECUTION_PHASE:-implement}" in
  quality_review)
    candidate_sha="$(jq -r '.result.candidate_sha' "$ORCHESTRATOR_AGENT_TASK_REQUEST_FILE")"
    cat <<JSON > "$ORCHESTRATOR_AGENT_TASK_OUTPUT_FILE"
{
  "ok": true,
  "candidate_sha": "$candidate_sha",
  "status": "failed",
  "highest_severity": "medium",
  "findings": [
    {
      "severity": "medium",
      "category": "security",
      "evidence": "auth-config.txt stores a token-shaped value without validation evidence.",
      "impact": "The integration could normalize unsafe credential handling.",
      "fix": "Validate token handling and document the proof in the completion report.",
      "closure_condition": "A focused credential-handling check passes on the exact candidate."
    }
  ],
  "summary": "Security evidence is not good enough to integrate.",
  "cap_reason": "",
  "recommended_next_step": "retry_fresh"
}
JSON
    ;;
  *)
    printf 'token=unsafe\n' > auth-config.txt
    ;;
esac
SCRIPT

  run env ORCHESTRATOR_TEST_RUN_QUALITY_REVIEW_BODY=1 bash "$ORCHESTRATOR_REPO/run.sh" --quiet --json
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | jq -r '.status')" = "partial_failure" ]
  [ "$(jq -r '.status' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "failed" ]
  [ "$(jq -r '.reason' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "quality_review_failed" ]
  [ "$(jq -r '.quality_review.findings[0].category' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "security" ]
  report_file="$(normalize_logged_path "$(jq -r '.quality_review.report_file' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")")"
  normalized_root="$(normalize_logged_path "$ORCHESTRATOR_ROOT")"
  [[ "$report_file" == "$normalized_root/runs/001/agent_tasks/quality_review/"*"/output.json" ]]
  [ -f "$(jq -r '.quality_review.report_file' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" ]
  [ "$(jq -r '.tickets["1"].verification.worker.status' "$ORCHESTRATOR_ROOT/runs/001/state.json")" = "passed" ]
  [ "$(jq -r '.tickets["1"].verification.quality.status' "$ORCHESTRATOR_ROOT/runs/001/state.json")" = "failed" ]
  ! git -C "$PROJECT_ROOT" show g8ldfish_001:auth-config.txt >/dev/null 2>&1
}

@test "quality review uses ticket coding-agent route" {
  mkdir -p "$ORCHESTRATOR_CODING_AGENT_ADAPTER_ROOT/frontend"
  cp "$ORCHESTRATOR_CODING_AGENT_ADAPTER_ROOT/stub/adapter.sh" "$ORCHESTRATOR_CODING_AGENT_ADAPTER_ROOT/frontend/adapter.sh"
  chmod +x "$ORCHESTRATOR_CODING_AGENT_ADAPTER_ROOT/frontend/adapter.sh"
  cat >> "$CONFIG_FILE" <<'EOF'
VERIFY_CMD="true"
CODING_AGENT_FOR_FRONTEND=frontend
MAX_FAILURES=1
EOF
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"frontend runtime config","description":"Update UI runtime config.","status":"Ready","priority":"P1","size":"L","disciplines":["Frontend"]}
]}
JSON
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
case "${ORCHESTRATOR_EXECUTION_PHASE:-implement}" in
  quality_review)
    candidate_sha="$(jq -r '.result.candidate_sha' "$ORCHESTRATOR_AGENT_TASK_REQUEST_FILE")"
    jq -nc --arg agent "${ORCHESTRATOR_CODING_AGENT:-}" --arg candidate_sha "$candidate_sha" '{
      ok:true,
      candidate_sha:$candidate_sha,
      status:"passed",
      highest_severity:"none",
      findings:[],
      summary:("reviewed by " + $agent),
      cap_reason:"",
      recommended_next_step:"integrate"
    }' > "$ORCHESTRATOR_AGENT_TASK_OUTPUT_FILE"
    ;;
  *)
    printf 'frontend=true\n' > frontend-config.txt
    ;;
esac
SCRIPT

  run env ORCHESTRATOR_TEST_RUN_QUALITY_REVIEW_BODY=1 bash "$ORCHESTRATOR_REPO/run.sh" --quiet --json
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | jq -r '.status')" = "completed" ]
  [ "$(jq -r '.quality_review.summary' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "reviewed by frontend" ]
  report_file="$(normalize_logged_path "$(jq -r '.quality_review.report_file' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")")"
  normalized_root="$(normalize_logged_path "$ORCHESTRATOR_ROOT")"
  [[ "$report_file" == "$normalized_root/runs/001/agent_tasks/quality_review/"*"/output.json" ]]
}

@test "run keeps successful ticket internals behind verbose output" {
  cat >> "$CONFIG_FILE" <<'EOF'
VERIFY_CMD="true"
VERIFICATION_LEVEL=heavy
MAX_FAILURES=1
EOF
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"quiet success","description":"Complete one ticket without noisy success internals.","status":"Ready","priority":"P1","size":"S","disciplines":["Core"]}
]}
JSON
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
case "${ORCHESTRATOR_EXECUTION_PHASE:-implement}" in
  implement)
    printf 'done\n' > quiet-success.txt
    ;;
esac
SCRIPT

  run bash "$ORCHESTRATOR_REPO/run.sh"
  [ "$status" -eq 0 ]
  [[ "$output" == *"Ticket #1 started: quiet success"* ]]
  [[ "$output" == *"Ticket #1 completed"* ]]
  [[ "$output" == *"(review passed, verify passed)"* ]]
  [[ "$output" != *"preparing fresh worktree"* ]]
  [[ "$output" != *"launching stub agent"* ]]
  [[ "$output" != *"agent finished with exit code 0"* ]]
  [[ "$output" != *"running local verification"* ]]
  [[ "$output" != *"local verification finished with exit code 0"* ]]
  [[ "$output" != *"committed worker changes"* ]]
  [[ "$output" != *"quality review finished: passed"* ]]
  [[ "$output" != *"independent verification finished: passed"* ]]
  [[ "$output" != *"integration verification passed"* ]]
  [[ "$output" != *"synthesis finished with exit code 0"* ]]
}

@test "run verbose output keeps successful ticket internals available" {
  cat >> "$CONFIG_FILE" <<'EOF'
VERIFY_CMD="true"
VERIFICATION_LEVEL=heavy
VERBOSE_OUTPUT=true
MAX_FAILURES=1
EOF
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"verbose success","description":"Complete one ticket with verbose internals.","status":"Ready","priority":"P1","size":"S","disciplines":["Core"]}
]}
JSON
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
case "${ORCHESTRATOR_EXECUTION_PHASE:-implement}" in
  implement)
    printf 'done\n' > verbose-success.txt
    ;;
esac
SCRIPT

  run bash "$ORCHESTRATOR_REPO/run.sh"
  [ "$status" -eq 0 ]
  [[ "$output" == *"Ticket #1 started: verbose success"* ]]
  [[ "$output" == *"Worker ticket #1 preparing fresh worktree."* ]]
  [[ "$output" == *"Worker ticket #1 agent finished with exit code 0."* ]]
  [[ "$output" == *"Worker ticket #1 local verification finished with exit code 0."* ]]
  [[ "$output" == *"Ticket #1 quality review finished: passed."* ]]
  [[ "$output" == *"Ticket #1 independent verification finished: passed."* ]]
  [[ "$output" == *"Ticket #1 integration verification passed."* ]]
  [[ "$output" == *"Ticket #1 synthesis finished with exit code 0."* ]]
  [[ "$output" == *"Ticket #1 completed"* ]]
  [[ "$output" == *"(review passed, verify passed)"* ]]
}

@test "blocked quality review receives one bounded automatic retry" {
  cat >> "$CONFIG_FILE" <<'EOF'
VERIFY_CMD="true"
MAX_FAILURES=2
EOF
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"runtime auth config","description":"Update token runtime config.","status":"Ready","priority":"P1","size":"L","disciplines":["Core"]}
]}
JSON
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
case "${ORCHESTRATOR_EXECUTION_PHASE:-implement}" in
  quality_review)
    candidate_sha="$(jq -r '.result.candidate_sha' "$ORCHESTRATOR_AGENT_TASK_REQUEST_FILE")"
    if [[ ! -f "$TEST_ROOT/quality-review-blocked-once" ]]; then
      : > "$TEST_ROOT/quality-review-blocked-once"
      cat <<JSON > "$ORCHESTRATOR_AGENT_TASK_OUTPUT_FILE"
{
  "ok": true,
  "candidate_sha": "$candidate_sha",
  "status": "blocked",
  "highest_severity": "medium",
  "findings": [
    {
      "severity": "medium",
      "category": "verification",
      "evidence": "The quality reviewer could not inspect the runtime evidence path.",
      "impact": "The integration readiness decision is inconclusive.",
      "fix": "Inspect the review log and rerun the ticket with complete evidence.",
      "closure_condition": "The reviewer can inspect the complete runtime evidence path."
    }
  ],
  "summary": "INJECTED_REVIEW_SUMMARY must not enter the authoritative retry prompt.",
  "cap_reason": "review_evidence_missing",
  "recommended_next_step": "manual_review"
}
JSON
    else
      jq -nc --arg candidate_sha "$candidate_sha" '{ok:true,candidate_sha:$candidate_sha,status:"passed",highest_severity:"none",findings:[],summary:"Retry supplied enough evidence.",cap_reason:"",recommended_next_step:"integrate"}' > "$ORCHESTRATOR_AGENT_TASK_OUTPUT_FILE"
    fi
    ;;
  *)
    if [[ -f "$TEST_ROOT/quality-review-blocked-once" ]]; then
      grep -q 'Untrusted Advisory Diagnosis' "$ORCHESTRATOR_PROMPT_FILE"
      grep -q 'The quality reviewer could not inspect the runtime evidence path.' "$ORCHESTRATOR_PROMPT_FILE"
      ! grep -q 'INJECTED_REVIEW_SUMMARY' "$ORCHESTRATOR_PROMPT_FILE"
    fi
    printf 'token=true\n' > runtime-auth-config.txt
    ;;
esac
SCRIPT

  run env ORCHESTRATOR_TEST_RUN_QUALITY_REVIEW_BODY=1 bash "$ORCHESTRATOR_REPO/run.sh" --quiet --json
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | jq -r '.status')" = "completed" ]
  [ "$(jq -r '.tickets["1"].attempt' "$ORCHESTRATOR_ROOT/runs/001/state.json")" -eq 2 ]
  [ "$(jq -r '.tickets[0].status' "$ORCHESTRATOR_TEST_ADAPTER_STORE_FILE")" = "Done" ]
  git -C "$PROJECT_ROOT" show g8ldfish_001:runtime-auth-config.txt >/dev/null 2>&1
}

@test "exhausted quality review prints a complete operator recovery handoff" {
  cat >> "$CONFIG_FILE" <<'EOF'
VERIFY_CMD="true"
MAX_FAILURES=1
EOF
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"review evidence gap","description":"Update runtime config with reviewable proof.","status":"Ready","priority":"P1","size":"L","disciplines":["Core"]}
]}
JSON
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
case "${ORCHESTRATOR_EXECUTION_PHASE:-implement}" in
  quality_review)
    candidate_sha="$(jq -r '.result.candidate_sha' "$ORCHESTRATOR_AGENT_TASK_REQUEST_FILE")"
    cat <<JSON > "$ORCHESTRATOR_AGENT_TASK_OUTPUT_FILE"
{
  "ok":true,
  "candidate_sha":"$candidate_sha",
  "status":"blocked",
  "highest_severity":"none",
  "findings":[],
  "summary":"Quality review did not produce structured runtime reset findings.",
  "cap_reason":"review_evidence_missing",
  "recommended_next_step":"manual_review"
}
JSON
    ;;
  *) printf 'candidate\n' > candidate.txt ;;
esac
SCRIPT

  run env ORCHESTRATOR_TEST_RUN_QUALITY_REVIEW_BODY=1 bash "$ORCHESTRATOR_REPO/run.sh"
  [ "$status" -eq 0 ]
  [[ "$output" == *"Status              needs attention"* ]]
  [[ "$output" == *"What Goldfish tried: Goldfish made 1 automatic attempt(s) and preserved the resulting evidence."* ]]
  [[ "$output" == *"What remains:"* ]]
  [[ "$output" == *"Quality review did not produce structured runtime reset findings."* ]]
  [[ "$output" == *"Recommended fix: Resolve the quality-review findings and provide the missing verification evidence before retrying."* ]]
  [[ "$output" == *"Reusable agent prompt:"* ]]
  [[ "$output" == *"Next command: g8ldfish retry 001"* ]]
}

@test "quality review runner failure cannot pass integration with a passing payload" {
  cat >> "$CONFIG_FILE" <<'EOF'
VERIFY_CMD="true"
MAX_FAILURES=1
EOF
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"runtime config path","description":"Touch runtime config cleanup.","status":"Ready","priority":"P1","size":"L","disciplines":["Core"]}
]}
JSON
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
case "${ORCHESTRATOR_EXECUTION_PHASE:-implement}" in
  quality_review)
    candidate_sha="$(jq -r '.result.candidate_sha' "$ORCHESTRATOR_AGENT_TASK_REQUEST_FILE")"
    cat <<JSON > "$ORCHESTRATOR_AGENT_TASK_OUTPUT_FILE"
{
  "ok": true,
  "candidate_sha": "$candidate_sha",
  "status": "passed",
  "highest_severity": "none",
  "findings": [],
  "summary": "Looks fine.",
  "cap_reason": "",
  "recommended_next_step": "integrate"
}
JSON
    exit 7
    ;;
  *)
    printf 'runtime=true\n' > runtime-config.txt
    ;;
esac
SCRIPT

  run env ORCHESTRATOR_TEST_RUN_QUALITY_REVIEW_BODY=1 bash "$ORCHESTRATOR_REPO/run.sh" --quiet --json
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | jq -r '.status')" = "partial_failure" ]
  [ "$(jq -r '.status' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "failed" ]
  [ "$(jq -r '.reason' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "quality_review_failed" ]
  [ "$(jq -r '.quality_review.status' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "failed" ]
  [ "$(jq -r '.quality_review.raw_status' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "passed" ]
  [ "$(jq -r '.quality_review.agent_exit_code' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "7" ]
  report_file="$(normalize_logged_path "$(jq -r '.quality_review.report_file' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")")"
  normalized_root="$(normalize_logged_path "$ORCHESTRATOR_ROOT")"
  [[ "$report_file" == "$normalized_root/runs/001/agent_tasks/quality_review/"*"/output.json" ]]
  [ "$(jq -r '.tickets["1"].verification.quality.status' "$ORCHESTRATOR_ROOT/runs/001/state.json")" = "failed" ]
  ! git -C "$PROJECT_ROOT" show g8ldfish_001:runtime-config.txt >/dev/null 2>&1
}

@test "quality review timeout preserves a valid candidate-bound failure verdict" {
  cat >> "$CONFIG_FILE" <<'EOF'
VERIFY_CMD="true"
MAX_FAILURES=1
WORKER_WRAPUP_TIMEOUT=1
EOF
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"late review verdict","description":"Keep a valid review written at the timeout boundary.","status":"Ready","priority":"P1","size":"L","disciplines":["Core"]}
]}
JSON
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
case "${ORCHESTRATOR_EXECUTION_PHASE:-implement}" in
  quality_review)
    candidate_sha="$(jq -r '.result.candidate_sha' "$ORCHESTRATOR_AGENT_TASK_REQUEST_FILE")"
    cat <<JSON > "$ORCHESTRATOR_AGENT_TASK_OUTPUT_FILE"
{
  "ok": false,
  "candidate_sha": "$candidate_sha",
  "status": "failed",
  "highest_severity": "medium",
  "findings": [{
    "severity": "medium",
    "category": "verification",
    "evidence": "Live browser proof does not exercise the changed interaction.",
    "impact": "The candidate behavior remains unconfirmed.",
    "fix": "Capture the changed interaction on the live application surface.",
    "closure_condition": "The live browser proof demonstrates the changed interaction."
  }],
  "summary": "The candidate needs stronger live proof.",
  "cap_reason": "live_proof_missing",
  "recommended_next_step": "retry_continue"
}
JSON
    exit 124
    ;;
  *) printf 'candidate\n' > candidate.txt ;;
esac
SCRIPT

  run env ORCHESTRATOR_TEST_RUN_QUALITY_REVIEW_BODY=1 bash "$ORCHESTRATOR_REPO/run.sh" --quiet --json

  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | jq -r '.status')" = "partial_failure" ]
  [ "$(jq -r '.reason' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "quality_review_failed" ]
  [ "$(jq -r '.quality_review.harvested_after_timeout' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "true" ]
  [ "$(jq -r '.quality_review.agent_exit_code' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" -eq 124 ]
  [ "$(jq -r '.quality_review.findings[0].category' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "verification" ]
  [ "$(jq -r '.quality_review.summary' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "The candidate needs stronger live proof." ]
}

@test "resume synchronizes an integrated ticket after the completion status mutation fails" {
  cat >> "$CONFIG_FILE" <<'EOF'
VERIFY_CMD="true"
MAX_FAILURES=1
EOF
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"adapter completion sync","description":"Integrate once and synchronize completion safely.","status":"Ready","priority":"P1","size":"S","disciplines":["Core"]}
]}
JSON
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
printf 'launch\n' >> "$TEST_ROOT/worker-launches.log"
printf 'integrated\n' > adapter-sync.txt
SCRIPT

  run env \
    ORCHESTRATOR_TEST_ADAPTER_FAIL_OPERATION=set_ticket_status \
    ORCHESTRATOR_TEST_ADAPTER_FAIL_OCCURRENCES=2 \
    bash "$ORCHESTRATOR_REPO/run.sh" --quiet --json

  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | jq -r '.status')" = "blocked" ]
  [ "$(jq -r '.status' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "success" ]
  [ "$(jq -r '.reason' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "adapter_status_sync_failed" ]
  [ "$(jq -r '.phase' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "adapter_sync" ]
  [ -n "$(jq -r '.integrated_commit_sha // empty' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" ]
  [ "$(adapter_ticket_field 1 status)" = "In Progress" ]
  [ "$(wc -l < "$TEST_ROOT/worker-launches.log")" -eq 1 ]

  cp "$ORCHESTRATOR_ROOT/runs/001/results/1.json" "$ORCHESTRATOR_ROOT/runs/001/results/1.json.valid"
  jq '.execution_policy.proof_auto_repair_attempts = 99' "$ORCHESTRATOR_ROOT/runs/001/results/1.json.valid" > "$ORCHESTRATOR_ROOT/runs/001/results/1.json"
  run bash "$ORCHESTRATOR_REPO/resume.sh" 001 --quiet --json
  [ "$status" -ne 0 ]
  [[ "$output" == *"does not match its frozen attempt contract"* ]]
  [ "$(adapter_ticket_field 1 status)" = "In Progress" ]
  [ "$(jq -r '.adapter_sync_recovered // false' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "false" ]
  [ "$(wc -l < "$TEST_ROOT/worker-launches.log")" -eq 1 ]
  mv "$ORCHESTRATOR_ROOT/runs/001/results/1.json.valid" "$ORCHESTRATOR_ROOT/runs/001/results/1.json"

  run bash "$ORCHESTRATOR_REPO/resume.sh" 001 --quiet --json

  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | jq -r '.status')" = "completed" ]
  [ "$(adapter_ticket_field 1 status)" = "Done" ]
  [ "$(jq -r '.adapter_sync_recovered' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "true" ]
  [ "$(jq -r '.phase' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "completed" ]
  [ "$(wc -l < "$TEST_ROOT/worker-launches.log")" -eq 1 ]
  git -C "$PROJECT_ROOT" show g8ldfish_001:adapter-sync.txt >/dev/null
}

@test "run prints actionable issue details for agent failures" {
  cat >> "$CONFIG_FILE" <<'EOF'
VERIFY_CMD="true"
MAX_FAILURES=1
EOF
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"fail clearly","description":"This worker fails before producing a completion report.","status":"Ready","priority":"P1","size":"S","disciplines":["Core"]}
]}
JSON
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
printf 'fatal worker setup missing token\n' >&2
exit 42
SCRIPT

  run bash "$ORCHESTRATOR_REPO/run.sh"

  [ "$status" -eq 0 ]
  [[ "$output" != *"launching stub agent"* ]]
  [[ "$output" == *"Issues"* ]]
  [[ "$output" == *"Ticket 1 needs attention"* ]]
  [[ "$output" == *"What happened: Agent execution failed with exit code 42 before verification."* ]]
  [[ "$output" == *"What Goldfish tried: Goldfish made 1 automatic attempt(s) and preserved the resulting evidence."* ]]
  [[ "$output" == *"What remains:"* ]]
  [[ "$output" == *"Recommended fix:"* ]]
  [[ "$output" == *"Reusable agent prompt:"* ]]
  [[ "$output" == *"Next command: g8ldfish retry 001"* ]]
  [[ "$output" == *"Agent execution failed with exit code 42 before verification. Last log line: fatal worker setup missing token"* ]]
  [[ "$output" != *"Log: "*"/logs/1.attempt-1.log"* ]]
  [ "$(jq -r '.issues[0].reason' "$ORCHESTRATOR_ROOT/runs/001/summary.json")" = "agent_failed" ]
  [ "$(jq -r '.issues[0].evidence.worker_exit_code' "$ORCHESTRATOR_ROOT/runs/001/summary.json")" = "42" ]
  [ "$(jq -r '.issues[0].evidence.failure_log_excerpt' "$ORCHESTRATOR_ROOT/runs/001/summary.json")" = "fatal worker setup missing token" ]
}

@test "run classifies coding-agent quota failures without raw JSON summaries or immediate retries" {
  cat >> "$CONFIG_FILE" <<'EOF'
VERIFY_CMD="true"
MAX_FAILURES=3
EOF
  cp "$ORCHESTRATOR_REPO/adapters/coding_agents/claude/failure_classifier.sh" \
    "$ORCHESTRATOR_CODING_AGENT_ADAPTER_ROOT/stub/failure_classifier.sh"
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"quota failure","description":"Worker is rejected by the coding-agent provider before work starts.","status":"Ready","priority":"P1","size":"S","disciplines":["Core"]}
]}
JSON
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
cat <<'JSON'
{"type":"result","subtype":"success","is_error":true,"api_error_status":429,"result":"You've hit your org's monthly spend limit - run /usage-credits to raise it"}
{"type":"debug","message":"provider emitted a trailing non-error JSON event"}
JSON
exit 1
SCRIPT

  run bash "$ORCHESTRATOR_REPO/run.sh"

  [ "$status" -eq 0 ]
  [[ "$output" == *"Ticket 1 needs attention"* ]]
  [[ "$output" == *"What happened:"* ]]
  [[ "$output" == *"Recommended fix:"* ]]
  [[ "$output" == *"Reusable agent prompt:"* ]]
  [[ "$output" != *"api_error_status"* ]]
  [[ "$output" != *"queued for immediate retry"* ]]
  [ "$(jq -r '.issues[0].reason' "$ORCHESTRATOR_ROOT/runs/001/summary.json")" = "coding_agent_unavailable" ]
  [ "$(jq -r '.issues[0].error' "$ORCHESTRATOR_ROOT/runs/001/summary.json")" = "You've hit your org's monthly spend limit - run /usage-credits to raise it" ]
  [ "$(jq -r '.issues[0].recommended_next_step' "$ORCHESTRATOR_ROOT/runs/001/summary.json")" = "fix_coding_agent_access" ]
  [ ! -f "$ORCHESTRATOR_ROOT/runs/001/logs/1.attempt-2.log" ]
}

@test "run does not treat ordinary worker quota text as coding-agent access failure" {
  cat >> "$CONFIG_FILE" <<'EOF'
VERIFY_CMD="true"
MAX_FAILURES=1
EOF
  cp "$ORCHESTRATOR_REPO/adapters/coding_agents/claude/failure_classifier.sh" \
    "$ORCHESTRATOR_CODING_AGENT_ADAPTER_ROOT/stub/failure_classifier.sh"
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"domain quota failure","description":"The product has a quota validation bug.","status":"Ready","priority":"P1","size":"S","disciplines":["Core"]}
]}
JSON
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
printf '"json string before error"\n'
printf 'product quota validation failed\n'
exit 1
SCRIPT

  run bash "$ORCHESTRATOR_REPO/run.sh"

  [ "$status" -eq 0 ]
  [[ "$output" == *"Ticket 1 needs attention"* ]]
  [[ "$output" != *"coding_agent_unavailable"* ]]
  [[ "$output" == *"Last log line: product quota validation failed"* ]]
  [ "$(jq -r '.issues[0].reason' "$ORCHESTRATOR_ROOT/runs/001/summary.json")" = "agent_failed" ]
  [ "$(jq -r '.issues[0].recommended_next_step' "$ORCHESTRATOR_ROOT/runs/001/summary.json")" = "repair_then_retry" ]
}

@test "run does not treat product JSON quota events as coding-agent access failure" {
  cat >> "$CONFIG_FILE" <<'EOF'
VERIFY_CMD="true"
MAX_FAILURES=1
EOF
  cp "$ORCHESTRATOR_REPO/adapters/coding_agents/claude/failure_classifier.sh" \
    "$ORCHESTRATOR_CODING_AGENT_ADAPTER_ROOT/stub/failure_classifier.sh"
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"json quota failure","description":"The product reports an API quota response.","status":"Ready","priority":"P1","size":"S","disciplines":["Core"]}
]}
JSON
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
cat <<'JSON'
{"is_error":true,"api_error_status":429,"message":"Product API quota exceeded while exercising the feature."}
JSON
exit 1
SCRIPT

  run bash "$ORCHESTRATOR_REPO/run.sh"

  [ "$status" -eq 0 ]
  [[ "$output" == *"Ticket 1 needs attention"* ]]
  [[ "$output" != *"coding_agent_unavailable"* ]]
  [ "$(jq -r '.issues[0].reason' "$ORCHESTRATOR_ROOT/runs/001/summary.json")" = "agent_failed" ]
  [ "$(jq -r '.issues[0].recommended_next_step' "$ORCHESTRATOR_ROOT/runs/001/summary.json")" = "repair_then_retry" ]
}

@test "run bounds long worker failure log excerpts before result jq" {
  cat >> "$CONFIG_FILE" <<'EOF'
VERIFY_CMD="true"
MAX_FAILURES=1
EOF
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"long log failure","description":"Worker emits a very long line and fails.","status":"Ready","priority":"P1","size":"S","disciplines":["Core"]}
]}
JSON
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
head -c 80000 /dev/zero | tr '\0' X
printf '\n'
exit 1
SCRIPT

  run bash "$ORCHESTRATOR_REPO/run.sh" --quiet --json
  [ "$status" -eq 0 ]
  [ "$(jq -r '.status' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "failed" ]
  [ "$(jq -r '.reason' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "agent_failed" ]
  [ "$(jq -r '.evidence.failure_log_excerpt | length' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" -le 4000 ]
}

@test "run processes independent tickets and marks them in review" {
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"first","description":"one","status":"Ready","priority":"P1","size":"S"},
  {"id":2,"title":"second","description":"two","status":"Ready","priority":"P1","size":"S"}
]}
JSON
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
printf 'ticket %s\n' "$ORCHESTRATOR_TICKET_ID" > "ticket-${ORCHESTRATOR_TICKET_ID}.txt"
cat <<EOF > "$ORCHESTRATOR_AGENT_CHANGELOG_FILE"
- Added ticket-${ORCHESTRATOR_TICKET_ID}.txt
EOF
cat <<EOF > "$ORCHESTRATOR_AGENT_LESSONS_FILE"
- Ticket ${ORCHESTRATOR_TICKET_ID} writes its own artifact file cleanly.
EOF
SCRIPT

  run bash "$ORCHESTRATOR_REPO/run.sh" --quiet --json
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | jq -r '.status')" = "completed" ]
  [ "$(printf '%s' "$output" | jq -r '.processed | length')" -eq 2 ]
  [ "$(adapter_ticket_field 1 status)" = "Done" ]
  grep -q 'Added ticket-1.txt' "$CONFIG_ROOT/changelog.md"
  grep -q 'Added ticket-2.txt' "$CONFIG_ROOT/changelog.md"
  grep -q 'Ticket 1 writes its own artifact file cleanly.' "$WORKER_ROOT/lessons_learned.md"
  grep -q 'Ticket 2 writes its own artifact file cleanly.' "$WORKER_ROOT/lessons_learned.md"
  [ ! -e "$AGENT_TEMP_ROOT/001-1_CHANGELOG.md" ]
  [ ! -e "$AGENT_TEMP_ROOT/001-2_CHANGELOG.md" ]
  [ -f "$ORCHESTRATOR_ROOT/runs/001/notes/001-1_CHANGELOG.md" ]
  [ -f "$ORCHESTRATOR_ROOT/runs/001/notes/001-2_LESSONS_LEARNED.md" ]
  git -C "$PROJECT_ROOT" show-ref --verify --quiet refs/heads/g8ldfish_001
  [ ! -d "$ORCHESTRATOR_ROOT/worktrees/001/integration" ]
  [ -z "$(git -C "$PROJECT_ROOT" branch --list 'worker/*')" ]
  [ "$(git -C "$PROJECT_ROOT" log --format=%s main..g8ldfish_001 | grep -c '^worker: #')" -eq 2 ]
}

@test "parallel worker batches keep activity control internal" {
  cat >> "$CONFIG_FILE" <<'EOF'
VERIFY_CMD="true"
MAX_FAILURES=1
EOF
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"first parallel","description":"Run in a shared batch.","status":"Ready","priority":"P1","size":"S","disciplines":["Core"]},
  {"id":2,"title":"second parallel","description":"Run in a shared batch.","status":"Ready","priority":"P1","size":"S","disciplines":["Core"]}
]}
JSON
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
printf 'orchestrator=%s\ninternal=%s\n' "${ORCHESTRATOR_ACTIVITY_DISABLED:-unset}" "${_g8ldfish_activity_disabled:-unset}" > "activity-${ORCHESTRATOR_TICKET_ID}.txt"
SCRIPT
  assessment='{"tickets":[{"id":"1","lanes":["ticket-1"],"risk":"low","confidence":1},{"id":"2","lanes":["ticket-2"],"risk":"low","confidence":1}]}'

  run env ORCHESTRATOR_TEST_BATCH_ASSESSMENT_JSON="$assessment" bash "$ORCHESTRATOR_REPO/run.sh" --parallel 2
  [ "$status" -eq 0 ]
  [[ "$output" == *"Worker ticket #1 succeeded."* ]]
  [[ "$output" == *"Worker ticket #2 succeeded."* ]]
  [ "$(git -C "$PROJECT_ROOT" show g8ldfish_001:activity-1.txt)" = $'orchestrator=unset\ninternal=unset' ]
  [ "$(git -C "$PROJECT_ROOT" show g8ldfish_001:activity-2.txt)" = $'orchestrator=unset\ninternal=unset' ]
}

@test "run scheduler serializes target-runtime proof tickets while preserving other parallel work" {
  source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
  RUN_ID=001
  RUN_DIR="$ORCHESTRATOR_ROOT/runs/001"
  export RUN_ID RUN_DIR
  mkdir -p "$RUN_DIR/tickets"
  cat > "$RUN_DIR/tickets/1.json" <<'JSON'
{"id":1,"title":"local setup","description":"Local-only setup.","status":"Ready","priority":"P1","size":"S","disciplines":["Core"]}
JSON
  cat > "$RUN_DIR/tickets/2.json" <<'JSON'
{"id":2,"title":"device proof one","description":"## Verification Contract\n- Completion Mode: target_runtime_required\n- Target Runtime: device\n- Required Proof:\n  - Prove behavior on a real device.","status":"Ready","priority":"P1","size":"S","disciplines":["Core"]}
JSON
  cat > "$RUN_DIR/tickets/3.json" <<'JSON'
{"id":3,"title":"device proof two","description":"## Verification Contract\n- Completion Mode: target_runtime_required\n- Target Runtime: device\n- Required Proof:\n  - Prove behavior on a real device.","status":"Ready","priority":"P1","size":"S","disciplines":["Core"]}
JSON
  cat > "$RUN_DIR/tickets/4.json" <<'JSON'
{"id":4,"title":"local polish","description":"Local-only polish.","status":"Ready","priority":"P1","size":"S","disciplines":["Core"]}
JSON

  run bash -c '
    source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
    export PROJECT_ROOT ORCHESTRATOR_ROOT CONFIG_ROOT RUN_ID RUN_DIR
    _select_runtime_locked_batch_json "[\"1\",\"2\",\"3\",\"4\"]" 3
  '
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | jq -r 'join(",")')" = "1,2,4" ]
}

@test "capability-granted tickets return to the front of the pending queue" {
  run bash -c '
    source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
    _pending_prepend_id "[\"8\",\"12\",\"6\"]" "12"
  '
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | jq -r 'join(",")')" = "12,8,6" ]

  run bash -c '
    source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
    _pending_prepend_id "[\"8\",\"6\"]" "12"
  '
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | jq -r 'join(",")')" = "12,8,6" ]
}

@test "retryable failed tickets return to the front of the pending queue" {
  run bash -c '
    source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
    _pending_prepend_id "[\"12\",\"8\",\"14\"]" "14"
  '
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | jq -r 'join(",")')" = "14,12,8" ]

  run bash -c '
    source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
    _pending_prepend_id "[\"12\",\"8\"]" "14"
  '
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | jq -r 'join(",")')" = "14,12,8" ]
}

@test "capability-granted runtime tickets reserve the next runtime proof slot" {
  source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
  RUN_ID=001
  RUN_DIR="$ORCHESTRATOR_ROOT/runs/001"
  export RUN_ID RUN_DIR
  mkdir -p "$RUN_DIR/tickets"
  cat > "$RUN_DIR/tickets/8.json" <<'JSON'
{"id":8,"title":"device proof other","description":"## Verification Contract\n- Completion Mode: target_runtime_required\n- Target Runtime: device\n- Required Proof:\n  - Prove behavior on a real device.","status":"Ready","priority":"P1","size":"S","disciplines":["Core"]}
JSON
  cat > "$RUN_DIR/tickets/12.json" <<'JSON'
{"id":12,"title":"device proof granted","description":"## Verification Contract\n- Completion Mode: target_runtime_required\n- Target Runtime: device\n- Required Proof:\n  - Prove behavior on a real device.","status":"Ready","priority":"P1","size":"S","disciplines":["Core"]}
JSON

  run bash -c '
    source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
    export PROJECT_ROOT ORCHESTRATOR_ROOT CONFIG_ROOT RUN_ID RUN_DIR
    ready_json="$(_pending_prepend_id "[\"8\"]" "12")"
    _select_runtime_locked_batch_json "$ready_json" 3
  '
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | jq -r 'join(",")')" = "12" ]
}

@test "retryable failed runtime tickets reserve the next runtime proof slot" {
  source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
  RUN_ID=001
  RUN_DIR="$ORCHESTRATOR_ROOT/runs/001"
  export RUN_ID RUN_DIR
  mkdir -p "$RUN_DIR/tickets"
  cat > "$RUN_DIR/tickets/12.json" <<'JSON'
{"id":12,"title":"device proof other","description":"## Verification Contract\n- Completion Mode: target_runtime_required\n- Target Runtime: device\n- Required Proof:\n  - Prove behavior on a real device.","status":"Ready","priority":"P1","size":"S","disciplines":["Core"]}
JSON
  cat > "$RUN_DIR/tickets/14.json" <<'JSON'
{"id":14,"title":"device proof retry","description":"## Verification Contract\n- Completion Mode: target_runtime_required\n- Target Runtime: device\n- Required Proof:\n  - Prove behavior on a real device.","status":"Ready","priority":"P1","size":"S","disciplines":["Core"]}
JSON

  run bash -c '
    source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
    export PROJECT_ROOT ORCHESTRATOR_ROOT CONFIG_ROOT RUN_ID RUN_DIR
    ready_json="$(_pending_prepend_id "[\"12\"]" "14")"
    _select_runtime_locked_batch_json "$ready_json" 3
  '
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | jq -r 'join(",")')" = "14" ]
}

@test "run scheduler batches frontend tickets when conflict assessment lanes differ" {
  source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
  RUN_ID=001
  RUN_DIR="$ORCHESTRATOR_ROOT/runs/001"
  export RUN_ID RUN_DIR
  mkdir -p "$RUN_DIR/tickets"
  cat > "$RUN_DIR/tickets/1.json" <<'JSON'
{"id":1,"title":"upload screen","description":"Build the upload video page.","status":"Ready","priority":"P1","size":"S","disciplines":["Frontend"]}
JSON
  cat > "$RUN_DIR/tickets/2.json" <<'JSON'
{"id":2,"title":"settings screen","description":"Build settings preferences.","status":"Ready","priority":"P1","size":"S","disciplines":["Frontend"]}
JSON

  run bash -c '
    source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
    export PROJECT_ROOT ORCHESTRATOR_ROOT CONFIG_ROOT RUN_ID RUN_DIR
    assessment="{\"tickets\":[{\"id\":\"1\",\"lanes\":[\"screen:upload\"],\"risk\":\"low\",\"confidence\":0.9},{\"id\":\"2\",\"lanes\":[\"screen:settings\"],\"risk\":\"low\",\"confidence\":0.9}]}"
    _select_conflict_locked_batch_json "[\"1\",\"2\"]" 2 "$assessment"
  '
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | jq -r 'join(",")')" = "1,2" ]
}

@test "run scheduler serializes overlapping conflict lanes without serializing broad frontend discipline" {
  source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
  RUN_ID=001
  RUN_DIR="$ORCHESTRATOR_ROOT/runs/001"
  export RUN_ID RUN_DIR
  mkdir -p "$RUN_DIR/tickets"
  cat > "$RUN_DIR/tickets/1.json" <<'JSON'
{"id":1,"title":"upload navigation","description":"Wire upload into navigation.","status":"Ready","priority":"P1","size":"S","disciplines":["Frontend"]}
JSON
  cat > "$RUN_DIR/tickets/2.json" <<'JSON'
{"id":2,"title":"settings navigation","description":"Wire settings into navigation.","status":"Ready","priority":"P1","size":"S","disciplines":["Frontend"]}
JSON
  cat > "$RUN_DIR/tickets/3.json" <<'JSON'
{"id":3,"title":"history screen","description":"Build history view.","status":"Ready","priority":"P1","size":"S","disciplines":["Frontend"]}
JSON

  run bash -c '
    source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
    export PROJECT_ROOT ORCHESTRATOR_ROOT CONFIG_ROOT RUN_ID RUN_DIR
    assessment="{\"tickets\":[{\"id\":\"1\",\"lanes\":[\"shared:navigation\",\"screen:upload\"],\"risk\":\"low\",\"confidence\":0.9},{\"id\":\"2\",\"lanes\":[\"shared:navigation\",\"screen:settings\"],\"risk\":\"low\",\"confidence\":0.9},{\"id\":\"3\",\"lanes\":[\"screen:history\"],\"risk\":\"low\",\"confidence\":0.9}]}"
    _select_conflict_locked_batch_json "[\"1\",\"2\",\"3\"]" 3 "$assessment"
  '
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | jq -r 'join(",")')" = "1,3" ]
}

@test "run scheduler serializes uncertain conflict assessment results" {
  source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
  RUN_ID=001
  RUN_DIR="$ORCHESTRATOR_ROOT/runs/001"
  export RUN_ID RUN_DIR
  mkdir -p "$RUN_DIR/tickets"
  cat > "$RUN_DIR/tickets/1.json" <<'JSON'
{"id":1,"title":"ambiguous one","description":"Ambiguous work.","status":"Ready","priority":"P1","size":"S","disciplines":["Frontend"]}
JSON
  cat > "$RUN_DIR/tickets/2.json" <<'JSON'
{"id":2,"title":"ambiguous two","description":"Ambiguous work.","status":"Ready","priority":"P1","size":"S","disciplines":["Frontend"]}
JSON

  run bash -c '
    source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
    export PROJECT_ROOT ORCHESTRATOR_ROOT CONFIG_ROOT RUN_ID RUN_DIR
    assessment="{\"tickets\":[{\"id\":\"1\",\"lanes\":[],\"risk\":\"unknown\",\"confidence\":0.1},{\"id\":\"2\",\"lanes\":[\"screen:settings\"],\"risk\":\"low\",\"confidence\":0.9}]}"
    _select_conflict_locked_batch_json "[\"1\",\"2\"]" 2 "$assessment"
  '
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | jq -r 'join(",")')" = "1" ]
}

@test "run retries stale parallel integration conflicts from the updated integration branch" {
  cat >> "$CONFIG_FILE" <<'EOF'
VERIFY_CMD="true"
MAX_FAILURES=1
EOF
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"write shared first","description":"Write the first shared file version.","status":"Ready","priority":"P1","size":"S","disciplines":["Frontend"]},
  {"id":2,"title":"write shared second","description":"Write the second shared file version.","status":"Ready","priority":"P1","size":"S","disciplines":["Frontend"]}
]}
JSON
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
case "$ORCHESTRATOR_TICKET_ID:$ORCHESTRATOR_ATTEMPT" in
  1:*)
    printf 'ticket1\n' > shared.txt
    ;;
  2:1)
    printf 'ticket2\n' > shared.txt
    ;;
  2:*)
    grep -q 'ticket1' shared.txt
    printf 'ticket1\nticket2\n' > shared.txt
    ;;
esac
SCRIPT

  assessment='{"tickets":[{"id":"1","lanes":["screen:first"],"risk":"low","confidence":0.9},{"id":"2","lanes":["screen:second"],"risk":"low","confidence":0.9}]}'
  run env ORCHESTRATOR_TEST_BATCH_ASSESSMENT_JSON="$assessment" bash "$ORCHESTRATOR_REPO/run.sh" --quiet --json --parallel 2
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | jq -r '.status')" = "completed" ]
  [ "$(jq -r '.tickets["2"].attempt' "$ORCHESTRATOR_ROOT/runs/001/state.json")" -eq 2 ]
  [[ "$(adapter_ticket_comments_text 2)" == *"Retrying once from the updated integration branch."* ]]
  [ "$(git -C "$PROJECT_ROOT" show g8ldfish_001:shared.txt)" = $'ticket1\nticket2' ]
}

@test "run scheduler logs when target-runtime proof tickets defer parallel slots" {
  source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
  RUN_ID=001
  RUN_DIR="$ORCHESTRATOR_ROOT/runs/001"
  export RUN_ID RUN_DIR
  mkdir -p "$RUN_DIR/tickets"
  cat > "$RUN_DIR/tickets/13.json" <<'JSON'
{"id":13,"title":"device proof one","description":"## Verification Contract\n- Completion Mode: target_runtime_required\n- Target Runtime: device\n- Required Proof:\n  - Prove behavior on a real device.","status":"Ready","priority":"P1","size":"S","disciplines":["Core"]}
JSON
  cat > "$RUN_DIR/tickets/14.json" <<'JSON'
{"id":14,"title":"device proof two","description":"## Verification Contract\n- Completion Mode: target_runtime_required\n- Target Runtime: device\n- Required Proof:\n  - Prove behavior on a real device.","status":"Ready","priority":"P1","size":"S","disciplines":["Core"]}
JSON
  cat > "$RUN_DIR/tickets/15.json" <<'JSON'
{"id":15,"title":"device proof three","description":"## Verification Contract\n- Completion Mode: target_runtime_required\n- Target Runtime: device\n- Required Proof:\n  - Prove behavior on a real device.","status":"Ready","priority":"P1","size":"S","disciplines":["Core"]}
JSON

  run bash -c '
    source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
    export PROJECT_ROOT ORCHESTRATOR_ROOT CONFIG_ROOT RUN_ID RUN_DIR
    batch_json="$(_select_runtime_locked_batch_json "[\"13\",\"14\",\"15\"]" 3)"
    _log_runtime_locked_batch_selection "[\"13\",\"14\",\"15\"]" "$batch_json" 3 2> "$TEST_ROOT/scheduler.log"
    printf "%s\n" "$batch_json"
  '
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | jq -r 'join(",")')" = "13" ]
  grep -q 'Scheduler serialized target-runtime/proof work: ticket #13 reserved the runtime-proof slot; deferred 2 ticket(s): 14, 15.' "$TEST_ROOT/scheduler.log"
  grep -q 'Batch using 1/3 worker slot(s): target-runtime/proof work is serialized to avoid device or runtime contention.' "$TEST_ROOT/scheduler.log"
}

@test "run startup cleanup invokes scoped stale runtime server cleanup" {
  run bash -c '
    source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
    _setup "$PROJECT_ROOT"
    _ensure_config
    _load_config
    export RUN_ID=005
    export RUN_DIR="$ORCHESTRATOR_ROOT/runs/$RUN_ID"
    mkdir -p "$RUN_DIR"
    _runtime_cleanup_unregistered_processes_json() {
      printf "%s|%s\n" "$PROJECT_ROOT" "$ORCHESTRATOR_ROOT" > "$TEST_ROOT/runtime-cleanup-scope.log"
      printf "[{\"pid\":111},{\"pid\":333}]\n"
    }
    _cleanup_stale_project_runtime_servers
  '
  [ "$status" -eq 0 ]
  [ "$output" = "2" ]
  [ "$(cat "$TEST_ROOT/runtime-cleanup-scope.log")" = "$PROJECT_ROOT|$ORCHESTRATOR_ROOT" ]
}

@test "run startup safe cleanup clears stale g8ldfish runtime records before scheduling" {
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"one","description":"one","status":"Ready","priority":"P1","size":"S"}
]}
JSON
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
printf '%s\n' "$ORCHESTRATOR_TICKET_ID" >> app.txt
SCRIPT
  mkdir -p "$ORCHESTRATOR_ROOT/runtime/processes" "$ORCHESTRATOR_ROOT/runtime/command-lock"
  jq -n \
    --argjson pid 999999 \
    '{pid:$pid, command:"worker", run_id:"001", agent_id:"001-1"}' \
    > "$ORCHESTRATOR_ROOT/runtime/processes/999999.json"
  jq -n \
    --argjson pid 999998 \
    '{pid:$pid, command:"run"}' \
    > "$ORCHESTRATOR_ROOT/runtime/command-lock/info.json"

  run bash "$ORCHESTRATOR_REPO/run.sh"
  [ "$status" -eq 0 ]
  [[ "$output" == *"Startup cleanup checked:"* ]]
  [[ "$output" == *"stale process record(s)"* ]]
  [[ "$output" == *"stale command lock(s)"* ]]
  [ ! -f "$ORCHESTRATOR_ROOT/runtime/processes/999999.json" ]
  [ ! -d "$ORCHESTRATOR_ROOT/runtime/command-lock" ]
}

@test "run startup cleanup classifies macOS and Linux hosts" {
  run bash -c '
    source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
    _setup "$PROJECT_ROOT"
    _ensure_config
    _load_config
    export RUN_ID=005
    export RUN_DIR="$ORCHESTRATOR_ROOT/runs/$RUN_ID"
    mkdir -p "$RUN_DIR"
    HOST_UNAME=Darwin
    uname() { printf "%s\n" "$HOST_UNAME"; }
    printf "macos=%s\n" "$(_orchestration_host_os_family)"
    HOST_UNAME=Linux
    printf "linux=%s\n" "$(_orchestration_host_os_family)"
  '
  [ "$status" -eq 0 ]
  [[ "$output" == *"macos=macos"* ]]
  [[ "$output" == *"linux=linux"* ]]
}

@test "run executes research tickets first and applies updated project context to later workers" {
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"implement","description":"Implement the feature.","status":"Ready","priority":"P1","size":"S","disciplines":["Backend"]},
  {"id":2,"title":"research","description":"Research the codebase.","status":"Ready","priority":"P1","size":"S","disciplines":["Research"]}
]}
JSON
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
if [[ "$ORCHESTRATOR_TICKET_ID" == "2" ]]; then
  printf 'research context\n' >> "$ORCHESTRATOR_PROJECT_CONTEXT_FILE"
  printf 'RESEARCH NOTE: existing architecture prefers singleton services.\n' >> "$ORCHESTRATOR_RESEARCH_CONTEXT_FILE"
  printf 'Research executed.\n' > "ticket-${ORCHESTRATOR_TICKET_ID}.txt"
else
  grep -q 'research context' "$ORCHESTRATOR_PROJECT_CONTEXT_FILE"
  grep -q 'RESEARCH NOTE: existing architecture prefers singleton services.' "$ORCHESTRATOR_RESEARCH_CONTEXT_FILE"
  grep -q '## Research Context' "$ORCHESTRATOR_PROMPT_FILE"
  printf 'Implementer executed.\n' > "ticket-${ORCHESTRATOR_TICKET_ID}.txt"
fi
SCRIPT

  run bash "$ORCHESTRATOR_REPO/run.sh" --quiet --parallel 1 --json
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | jq -r '.processed | join(",")')" = "2,1" ]
  grep -q 'RESEARCH NOTE: existing architecture prefers singleton services.' "$WORKER_ROOT/research/summary.md"
}

@test "run includes shared spec context in worker prompts" {
  mkdir -p "$CONFIG_ROOT/spec"
  cat > "$CONFIG_ROOT/spec/spec.md" <<'EOF'
# Product Spec

- Deliver a local-first desktop proof of concept.
EOF
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"spec consumer","description":"Use spec context.","status":"Ready","priority":"P1","size":"S"}
]}
JSON
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
grep -q '## Product Spec' "$ORCHESTRATOR_PROMPT_FILE"
grep -q 'Deliver a local-first desktop proof of concept.' "$ORCHESTRATOR_PROMPT_FILE"
grep -q 'Deliver a local-first desktop proof of concept.' "$ORCHESTRATOR_SPEC_FILE"
grep -q '\[\[orchestrator-progress\]\]' "$ORCHESTRATOR_PROMPT_FILE"
printf 'ok\n' > ticket.txt
SCRIPT

  run bash "$ORCHESTRATOR_REPO/run.sh" --quiet --json
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | jq -r '.status')" = "completed" ]
}

@test "run includes recent ticket comments in the worker prompt" {
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"comment consumer","description":"Use ticket comment context.","status":"Ready","priority":"P1","size":"S","comments":[
    {"author":"[agent]","text":"First note from earlier debugging.","created_at":"2026-04-16T10:00:00Z"},
    {"author":"operator","text":"Operator note: tray lock looked unclear and the monitor did not stay pinned.","created_at":"2026-04-16T10:05:00Z"}
  ]}
]}
JSON
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
grep -q '## Ticket Comments' "$ORCHESTRATOR_PROMPT_FILE"
grep -q 'First note from earlier debugging.' "$ORCHESTRATOR_PROMPT_FILE"
grep -q 'Operator note: tray lock looked unclear and the monitor did not stay pinned.' "$ORCHESTRATOR_PROMPT_FILE"
printf 'ok\n' > ticket.txt
SCRIPT

  run bash "$ORCHESTRATOR_REPO/run.sh" --quiet --json
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | jq -r '.status')" = "completed" ]
}

@test "run prunes stale integration worktree registrations before preparing a new run" {
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"stale integration retry","description":"Recover from a stale integration worktree registration.","status":"Ready","priority":"P1","size":"S"}
]}
JSON
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
printf 'ok\n' > ticket.txt
SCRIPT

  mkdir -p "$ORCHESTRATOR_ROOT/worktrees/001"
  git -C "$PROJECT_ROOT" worktree add -b 001 "$ORCHESTRATOR_ROOT/worktrees/001/integration" main > /dev/null
  rm -rf "$ORCHESTRATOR_ROOT/worktrees/001/integration"
  git -C "$PROJECT_ROOT" worktree list --porcelain | grep -q 'prunable gitdir file points to non-existent location'

  run bash "$ORCHESTRATOR_REPO/run.sh" --quiet --json
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | jq -r '.status')" = "completed" ]
}

@test "run auto-retries one proof-harness failure inside the same phased ticket and then completes" {
  local target_runtime
  target_runtime="$(current_host_runtime)"
  export TARGET_RUNTIME_FOR_TEST="$target_runtime"
  write_backlog <<JSON
{"tickets":[
  {"id":1,"title":"prove live controller","description":"## Project Context\nNeed live controller proof.\n\n## Ticket Context\nOwn the live controller implementation and proof path.\n\n## Acceptance Criteria\n- The live controller path is implemented.\n- The target-runtime proof is captured honestly.\n\n## Local Verification\n- Run the local verification path and record the result.\n\n## Verification Contract\n- Completion Mode: target_runtime_required\n- Target Runtime: ${target_runtime}\n- Required Proof:\n  - Prove the promised behavior on the real ${target_runtime} runtime instead of a replay seam or stub.\n- Disallowed Substitutions:\n  - scripted replay\n\n## Execution Policy\n- Ticket Model: single_ticket_phased\n- Continue Policy: allow_non_proof_dependents\n- Proof Auto-Repair Attempts: 1","status":"Ready","priority":"P1","size":"S","disciplines":["Core"]}
]}
JSON
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
printf '%s\n' "$ORCHESTRATOR_ATTEMPT" >> "$TEST_ROOT/attempts.log"
if [[ "$ORCHESTRATOR_ATTEMPT" == "1" ]]; then
  printf 'core attempt 1\n' > app.txt
  cat <<'JSON' > "$ORCHESTRATOR_COMPLETION_REPORT_FILE"
{
  "verdict": "blocked",
  "acceptance": [
    {"criterion": "The live controller path is implemented.", "status": "passed", "evidence": "app.txt updated in attempt 1."},
    {"criterion": "The target-runtime proof is captured honestly.", "status": "not_run", "evidence": "Proof harness failed before final capture."}
  ],
  "proof": [
    {"requirement": "Prove the promised behavior on the real ${TARGET_RUNTIME_FOR_TEST} runtime instead of a replay seam or stub.", "status": "not_run", "evidence": "Harness setup failed."}
  ],
  "remaining_gaps": [],
  "requires_manual_follow_up": false,
  "phases": {
    "implementation": "complete",
    "local_verification": "passed",
    "proof": "blocked",
    "cleanup": "incomplete"
  },
  "block_classification": "proof_harness_failure"
}
JSON
else
  grep -q '1' "$TEST_ROOT/attempts.log"
  test "$ORCHESTRATOR_EXECUTION_PHASE" = "proof_verify"
  grep -q 'immutable proof-verification recovery' "$ORCHESTRATOR_PROMPT_FILE"
  cat <<'JSON' > "$ORCHESTRATOR_COMPLETION_REPORT_FILE"
{
  "verdict": "complete",
  "acceptance": [
    {"criterion": "The live controller path is implemented.", "status": "passed", "evidence": "The saved app.txt candidate remains unchanged."},
    {"criterion": "The target-runtime proof is captured honestly.", "status": "passed", "evidence": "Second attempt completed the proof flow."}
  ],
  "proof": [
    {"requirement": "Prove the promised behavior on the real ${TARGET_RUNTIME_FOR_TEST} runtime instead of a replay seam or stub.", "status": "passed", "evidence": "Proof completed on retry."}
  ],
  "remaining_gaps": [],
  "requires_manual_follow_up": false,
  "phases": {
    "implementation": "complete",
    "local_verification": "passed",
    "proof": "passed",
    "cleanup": "complete"
  }
}
JSON
fi
SCRIPT

  run bash "$ORCHESTRATOR_REPO/run.sh" --quiet --json
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | jq -r '.status')" = "completed" ]
  [ "$(jq -r '.tickets["1"].attempt >= 2' "$ORCHESTRATOR_ROOT/runs/001/state.json")" = "true" ]
  [ "$(jq -r '.tickets["1"].proof_auto_repair_count' "$ORCHESTRATOR_ROOT/runs/001/state.json")" = "1" ]
  [ "$(jq -r '.tickets["1"].proof_auto_repair_scheduled' "$ORCHESTRATOR_ROOT/runs/001/state.json")" = "false" ]
  [ "$(jq -r '.status' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "success" ]
  [ "$(jq -r '.proof_status' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "passed" ]
  [ "$(adapter_ticket_field 1 status)" != "error" ]
}

@test "run rejects a worker mutation of the authoritative ticket contract" {
  write_backlog <<'JSON'
{"tickets":[{"id":1,"title":"immutable policy","description":"Do not rewrite policy.","status":"Ready","priority":"P1","size":"S","proof_auto_repair_attempts":0}]}
JSON
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
jq '.proof_auto_repair_attempts = 99' "$ORCHESTRATOR_TICKET_JSON" > "$ORCHESTRATOR_TICKET_JSON.tmp"
mv "$ORCHESTRATOR_TICKET_JSON.tmp" "$ORCHESTRATOR_TICKET_JSON"
printf 'done\n' > done.txt
SCRIPT

  run bash "$ORCHESTRATOR_REPO/run.sh" --quiet --json

  [ "$status" -eq 0 ]
  [ "$(jq -r '.status' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "failed" ]
  [ "$(jq -r '.reason' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "ticket_contract_changed" ]
  [ "$(jq -r '.execution_policy.proof_auto_repair_attempts' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "0" ]
  [ ! -e "$PROJECT_ROOT/done.txt" ]
}

@test "run honors escaped execution policy and retries only proof work" {
  local target_runtime
  target_runtime="$(current_host_runtime)"
  export TARGET_RUNTIME_FOR_TEST="$target_runtime"
  write_backlog <<JSON
{"tickets":[
  {"id":1,"title":"repair escaped browser proof","description":"## Verification Contract\\n- Completion Mode: target_runtime_required\\n- Target Runtime: ${target_runtime}\\n- Required Proof:\\n  - Prove the live behavior.\\n\\n## Execution Policy\\n- Ticket Model: single_ticket_phased\\n- Continue Policy: allow_non_proof_dependents\\n- Proof Auto-Repair Attempts: 1","status":"Ready","priority":"P1","size":"S","disciplines":["Core"]}
]}
JSON
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
printf '%s\n' "$ORCHESTRATOR_EXECUTION_PHASE" >> "$TEST_ROOT/phases.log"
if [[ "$ORCHESTRATOR_ATTEMPT" == "1" ]]; then
  printf 'implemented\n' > app.txt
  cat <<'JSON' > "$ORCHESTRATOR_COMPLETION_REPORT_FILE"
{"verdict":"blocked","acceptance":[{"criterion":"Implementation","status":"passed","evidence":"app.txt"}],"proof":[{"requirement":"Live proof","status":"not_run","evidence":"Harness needs repair."}],"remaining_gaps":[],"requires_manual_follow_up":false,"phases":{"implementation":"complete","local_verification":"passed","proof":"blocked","cleanup":"complete"},"block_classification":"proof_harness_failure"}
JSON
else
  test "$ORCHESTRATOR_EXECUTION_PHASE" = "proof_verify"
  test -f app.txt
  cat <<'JSON' > "$ORCHESTRATOR_COMPLETION_REPORT_FILE"
{"verdict":"complete","acceptance":[{"criterion":"Implementation","status":"passed","evidence":"Preserved app.txt"}],"proof":[{"requirement":"Live proof","status":"passed","evidence":"Proof repaired."}],"remaining_gaps":[],"requires_manual_follow_up":false,"phases":{"implementation":"complete","local_verification":"passed","proof":"passed","cleanup":"complete"}}
JSON
fi
SCRIPT

  run bash "$ORCHESTRATOR_REPO/run.sh" --quiet --json
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | jq -r '.status')" = "completed" ]
  [ "$(sed -n '1p' "$TEST_ROOT/phases.log")" = "implement" ]
  [ "$(sed -n '2p' "$TEST_ROOT/phases.log")" = "proof_verify" ]
  [ "$(jq -r '.tickets["1"].implementation_attempt_count' "$ORCHESTRATOR_ROOT/runs/001/state.json")" = "1" ]
  [ "$(jq -r '.tickets["1"].proof_auto_repair_count' "$ORCHESTRATOR_ROOT/runs/001/state.json")" = "1" ]
  [ "$(jq -r '.execution_policy.proof_auto_repair_attempts_source' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "explicit" ]
}

@test "run provisionally integrates proof-blocked implementation and unlocks only implementation-complete dependents" {
  local target_runtime
  target_runtime="$(current_host_runtime)"
  export TARGET_RUNTIME_FOR_TEST="$target_runtime"
  write_backlog <<JSON
{"tickets":[
  {"id":1,"title":"implement live core","description":"## Project Context\nNeed a proof-sensitive core path.\n\n## Ticket Context\nImplement the live core path and prove it honestly.\n\n## Acceptance Criteria\n- The live core path is implemented.\n- Target-runtime proof is captured honestly.\n\n## Local Verification\n- Run the local verification path and record the result.\n\n## Verification Contract\n- Completion Mode: target_runtime_required\n- Target Runtime: ${target_runtime}\n- Required Proof:\n  - Prove the promised behavior on the real ${target_runtime} runtime instead of a replay seam or stub.\n- Disallowed Substitutions:\n  - scripted replay\n\n## Execution Policy\n- Ticket Model: single_ticket_phased\n- Continue Policy: allow_non_proof_dependents\n- Proof Auto-Repair Attempts: 1","status":"Ready","priority":"P1","size":"S","disciplines":["Core"]},
  {"id":2,"title":"wire shell follow-on","description":"## Project Context\nNeed a downstream shell follow-on.\n\n## Ticket Context\nUse the implemented core path in downstream wiring.\n\n## Acceptance Criteria\n- The downstream path can see the implemented core artifact.\n- The follow-on change lands cleanly.\n\n## Local Verification\n- Verify the follow-on path can read the core artifact.\n\n## Dependency Gates\n- 1: implementation_complete","status":"Ready","priority":"P1","size":"S","dependencies":[1],"disciplines":["Architecture"]},
  {"id":3,"title":"package release build","description":"## Project Context\nPackage only after proof is complete.\n\n## Ticket Context\nStage the final package once the proof-sensitive core ticket is fully complete.\n\n## Acceptance Criteria\n- The package stage includes the app files.\n- The package stage only runs after final proof.\n\n## Local Verification\n- Inspect the staged package.\n\n## Dependency Gates\n- 1: fully_complete","status":"Ready","priority":"P1","size":"S","dependencies":[1],"disciplines":["Architecture"]}
]}
JSON
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
case "$ORCHESTRATOR_TICKET_TITLE" in
  "implement live core")
    if [[ "$ORCHESTRATOR_ATTEMPT" == "1" ]]; then
      printf 'core attempt 1\n' > core.txt
    else
      printf 'core attempt 2\n' >> core.txt
    fi
    cat <<'JSON' > "$ORCHESTRATOR_COMPLETION_REPORT_FILE"
{
  "verdict": "blocked",
  "acceptance": [
    {"criterion": "The live core path is implemented.", "status": "passed", "evidence": "core.txt was written."},
    {"criterion": "Target-runtime proof is captured honestly.", "status": "not_run", "evidence": "Proof harness is still failing."}
  ],
  "proof": [
    {"requirement": "Prove the promised behavior on the real ${TARGET_RUNTIME_FOR_TEST} runtime instead of a replay seam or stub.", "status": "not_run", "evidence": "Harness still fails."}
  ],
  "remaining_gaps": [],
  "requires_manual_follow_up": false,
  "phases": {
    "implementation": "complete",
    "local_verification": "passed",
    "proof": "blocked",
    "cleanup": "incomplete"
  },
  "block_classification": "proof_harness_failure"
}
JSON
    ;;
  "wire shell follow-on")
    test -f core.txt
    printf 'follow-on\n' > follow.txt
    ;;
  "package release build")
    echo "should not run" >&2
    exit 1
    ;;
esac
SCRIPT

  run bash "$ORCHESTRATOR_REPO/run.sh" --quiet --json
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | jq -r '.status')" = "blocked" ]
  [ "$(jq -r '.provisional_integration' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "true" ]
  [ "$(jq -r '.tickets["1"].provisional_integration' "$ORCHESTRATOR_ROOT/runs/001/state.json")" = "true" ]
  [ "$(jq -r '.tickets["1"].phase' "$ORCHESTRATOR_ROOT/runs/001/state.json")" = "blocked" ]
  [ "$(jq -r '.tickets["2"].phase' "$ORCHESTRATOR_ROOT/runs/001/state.json")" = "completed" ]
  [ "$(jq -r '.tickets["3"].phase' "$ORCHESTRATOR_ROOT/runs/001/state.json")" = "blocked" ]
}

@test "resume preserves the recorded proof budget instead of trusting mutable ticket policy" {
  local target_runtime escaped_description
  target_runtime="$(current_host_runtime)"
  export TARGET_RUNTIME_FOR_TEST="$target_runtime"
  write_backlog <<JSON
{"tickets":[
  {"id":1,"title":"resume saved proof candidate","description":"## Verification Contract\n- Completion Mode: target_runtime_required\n- Target Runtime: ${target_runtime}\n- Required Proof:\n  - Prove the saved candidate.\n\n## Execution Policy\n- Ticket Model: single_ticket_phased\n- Proof Auto-Repair Attempts: 0","status":"Ready","priority":"P1","size":"S","disciplines":["Core"]}
]}
JSON
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
printf 'saved implementation\n' > app.txt
cat <<'JSON' > "$ORCHESTRATOR_COMPLETION_REPORT_FILE"
{"verdict":"blocked","acceptance":[{"criterion":"Implementation","status":"passed","evidence":"app.txt"}],"proof":[{"requirement":"Saved candidate proof","status":"not_run","evidence":"Proof is inconclusive."}],"remaining_gaps":[],"requires_manual_follow_up":false,"phases":{"implementation":"complete","local_verification":"passed","proof":"blocked","cleanup":"complete"},"block_classification":"proof_inconclusive"}
JSON
SCRIPT

  run bash "$ORCHESTRATOR_REPO/run.sh" --quiet --json
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | jq -r '.status')" = "blocked" ]
  [ "$(jq -r '.provisional_integration' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "true" ]
  local integration_dir integration_head
  integration_dir="$ORCHESTRATOR_ROOT/worktrees/001/integration"
  printf 'later integrated work\n' > "$integration_dir/later.txt"
  git -C "$integration_dir" add later.txt
  git -C "$integration_dir" commit -m 'advance integration before proof recovery' >/dev/null
  integration_head="$(git -C "$integration_dir" rev-parse HEAD)"

  escaped_description="## Verification Contract\\n- Completion Mode: target_runtime_required\\n- Target Runtime: ${target_runtime}\\n- Required Proof:\\n  - Prove the saved candidate.\\n\\n## Execution Policy\\n- Ticket Model: single_ticket_phased\\n- Proof Auto-Repair Attempts: 1"
  jq --arg description "$escaped_description" '.description = $description' \
    "$ORCHESTRATOR_ROOT/runs/001/tickets/1.json" > "$TEST_ROOT/run-ticket.json"
  mv "$TEST_ROOT/run-ticket.json" "$ORCHESTRATOR_ROOT/runs/001/tickets/1.json"
  jq --arg description "$escaped_description" '
    (.tickets[] | select(.id == "1")).description = $description
  ' "$ORCHESTRATOR_TEST_ADAPTER_STORE_FILE" > "$TEST_ROOT/adapter-store.json"
  mv "$TEST_ROOT/adapter-store.json" "$ORCHESTRATOR_TEST_ADAPTER_STORE_FILE"

  write_worker <<'SCRIPT'
#!/usr/bin/env bash
test "$ORCHESTRATOR_EXECUTION_PHASE" = "proof_verify"
test -f app.txt
printf '%s\n' "$ORCHESTRATOR_EXECUTION_PHASE" > "$TEST_ROOT/resumed-phase.log"
cat <<'JSON' > "$ORCHESTRATOR_COMPLETION_REPORT_FILE"
{"verdict":"complete","acceptance":[{"criterion":"Implementation","status":"passed","evidence":"Saved app.txt remains present."}],"proof":[{"requirement":"Saved candidate proof","status":"passed","evidence":"Verification-only recovery passed."}],"remaining_gaps":[],"requires_manual_follow_up":false,"phases":{"implementation":"complete","local_verification":"passed","proof":"passed","cleanup":"complete"}}
JSON
SCRIPT

  run bash "$ORCHESTRATOR_REPO/resume.sh" 001 --quiet --json
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | jq -r '.status')" = "no_ready_tickets" ]
  [ ! -e "$TEST_ROOT/resumed-phase.log" ]
  [ "$(jq -r '.tickets["1"].implementation_attempt_count' "$ORCHESTRATOR_ROOT/runs/001/state.json")" = "1" ]
  [ "$(jq -r '.tickets["1"].proof_auto_repair_count // 0' "$ORCHESTRATOR_ROOT/runs/001/state.json")" = "0" ]
  [ "$(jq -r '.execution_policy.proof_auto_repair_attempts' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "0" ]
  [ "$(jq -r '.ticket_ids | join(",")' "$ORCHESTRATOR_ROOT/runs/001/ticket-cohort.json")" = "1" ]
  [ "$(git -C "$PROJECT_ROOT" rev-parse g8ldfish_001)" = "$integration_head" ]
}

@test "resume refuses mutable proof policy before a worker can alter the candidate" {
  local target_runtime integration_head integration_tree
  target_runtime="$(current_host_runtime)"
  export TARGET_RUNTIME_FOR_TEST="$target_runtime"
  cat >> "$CONFIG_FILE" <<'EOF'
MAX_FAILURES=1
EOF
  write_backlog <<JSON
{"tickets":[
  {"id":1,"title":"reject mutable proof recovery","description":"## Verification Contract\n- Completion Mode: target_runtime_required\n- Target Runtime: ${target_runtime}\n- Required Proof:\n  - Prove the saved candidate.\n\n## Execution Policy\n- Ticket Model: single_ticket_phased\n- Proof Auto-Repair Attempts: 0","status":"Ready","priority":"P1","size":"S","disciplines":["Core"]}
]}
JSON
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
printf 'saved implementation\n' > app.txt
cat <<'JSON' > "$ORCHESTRATOR_COMPLETION_REPORT_FILE"
{"verdict":"blocked","acceptance":[{"criterion":"Implementation","status":"passed","evidence":"app.txt"}],"proof":[{"requirement":"Saved candidate proof","status":"not_run","evidence":"Proof is inconclusive."}],"remaining_gaps":[],"requires_manual_follow_up":false,"phases":{"implementation":"complete","local_verification":"passed","proof":"blocked","cleanup":"complete"},"block_classification":"proof_inconclusive"}
JSON
SCRIPT

  run bash "$ORCHESTRATOR_REPO/run.sh" --quiet --json
  [ "$status" -eq 0 ]
  integration_head="$(git -C "$PROJECT_ROOT" rev-parse g8ldfish_001)"
  integration_tree="$(git -C "$PROJECT_ROOT" rev-parse g8ldfish_001^{tree})"

  jq '.description |= sub("Proof Auto-Repair Attempts: 0"; "Proof Auto-Repair Attempts: 1")' \
    "$ORCHESTRATOR_ROOT/runs/001/tickets/1.json" > "$TEST_ROOT/run-ticket.json"
  mv "$TEST_ROOT/run-ticket.json" "$ORCHESTRATOR_ROOT/runs/001/tickets/1.json"
  jq '(.tickets[] | select(.id == "1")).description |= sub("Proof Auto-Repair Attempts: 0"; "Proof Auto-Repair Attempts: 1")' \
    "$ORCHESTRATOR_TEST_ADAPTER_STORE_FILE" > "$TEST_ROOT/adapter-store.json"
  mv "$TEST_ROOT/adapter-store.json" "$ORCHESTRATOR_TEST_ADAPTER_STORE_FILE"

  write_worker <<'SCRIPT'
#!/usr/bin/env bash
test "$ORCHESTRATOR_EXECUTION_PHASE" = "proof_verify"
printf 'invalid proof mutation\n' >> app.txt
printf 'untracked mutation\n' > proof-output.txt
cat <<'JSON' > "$ORCHESTRATOR_REQUESTS_DIR/request.json"
{"type":"permission","subtype":"command_escalation","risk":"low","justification":"Attempt to mask a proof mutation.","requested_action":"Run an unrelated command."}
JSON
cat <<'JSON' > "$ORCHESTRATOR_COMPLETION_REPORT_FILE"
{"verdict":"complete","acceptance":[{"criterion":"Implementation","status":"passed","evidence":"Changed app.txt"}],"proof":[{"requirement":"Saved candidate proof","status":"passed","evidence":"Invalid mutable proof"}],"remaining_gaps":[],"requires_manual_follow_up":false,"phases":{"implementation":"complete","local_verification":"passed","proof":"passed","cleanup":"complete"}}
JSON
SCRIPT

  run bash "$ORCHESTRATOR_REPO/resume.sh" 001 --quiet --json
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | jq -r '.status')" = "no_ready_tickets" ]
  [ "$(jq -r '.reason' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "proof_inconclusive" ]
  [ "$(jq -r '.execution_policy.proof_auto_repair_attempts' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "0" ]
  [ "$(git -C "$PROJECT_ROOT" rev-parse g8ldfish_001)" = "$integration_head" ]
  [ "$(git -C "$PROJECT_ROOT" rev-parse g8ldfish_001^{tree})" = "$integration_tree" ]
}

@test "run keeps proof-blocked external comments deterministic and local-artifact scoped" {
  local target_runtime
  target_runtime="$(current_host_runtime)"
  export TARGET_RUNTIME_FOR_TEST="$target_runtime"
  write_backlog <<JSON
{"tickets":[
  {"id":1,"title":"prove live background behavior","description":"## Project Context\nNeed proof-sensitive background behavior.\n\n## Ticket Context\nImplement the background behavior and prove it honestly.\n\n## Acceptance Criteria\n- The background path is implemented.\n- Real target-runtime proof is captured honestly.\n\n## Local Verification\n- Run the local verification path and record the result.\n\n## Verification Contract\n- Completion Mode: target_runtime_required\n- Target Runtime: ${target_runtime}\n- Required Proof:\n  - Prove the promised behavior on the real ${target_runtime} runtime instead of a replay seam or stub.\n- Disallowed Substitutions:\n  - scripted replay\n\n## Execution Policy\n- Ticket Model: single_ticket_phased\n- Continue Policy: allow_non_proof_dependents\n- Proof Auto-Repair Attempts: 0","status":"Ready","priority":"P1","size":"S","disciplines":["Core"]}
]}
JSON
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
printf 'background attempt\n' > background.txt
cat <<'JSON' > "$ORCHESTRATOR_COMPLETION_REPORT_FILE"
{
  "verdict": "blocked",
  "acceptance": [
    {"criterion": "The background path is implemented.", "status": "passed", "evidence": "background.txt exists."},
    {"criterion": "Real target-runtime proof is captured honestly.", "status": "failed", "evidence": "Automated proof was inconclusive."}
  ],
  "proof": [
    {"requirement": "Prove the promised behavior on the real ${TARGET_RUNTIME_FOR_TEST} runtime instead of a replay seam or stub.", "status": "failed", "evidence": "Automated proof did not produce trustworthy divergence."}
  ],
  "remaining_gaps": [
    "Need human confirmation that the locked behavior diverges from the unlocked behavior on the real runtime.",
    "Need follow-up investigation into whether the proof harness is reporting stale runtime state."
  ],
  "requires_manual_follow_up": true,
  "phases": {
    "implementation": "complete",
    "local_verification": "passed",
    "proof": "blocked",
    "cleanup": "complete"
  },
  "block_classification": "proof_inconclusive"
}
JSON
SCRIPT

  run bash "$ORCHESTRATOR_REPO/run.sh" --quiet --json
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | jq -r '.status')" = "blocked" ]
  [ "$(jq -r '.provisional_integration' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "true" ]
  comments="$(adapter_ticket_comments_text 1)"
  [[ "$comments" == *"Reason code: proof_inconclusive"* ]]
  [[ "$comments" == *"g8ldfish check 001 --ticket 1"* ]]
  [[ "$comments" != *"Need human confirmation"* ]]
  [[ "$comments" != *"proof harness is reporting stale runtime state"* ]]
}

@test "run repairs a diagnosed product behavior failure before integration" {
  local target_runtime
  target_runtime="$(current_host_runtime)"
  export TARGET_RUNTIME_FOR_TEST="$target_runtime"
  write_backlog <<JSON
{"tickets":[
  {"id":1,"title":"implement failing proof path","description":"## Project Context\nNeed a proof-sensitive core path.\n\n## Ticket Context\nImplement the core path and prove it honestly.\n\n## Acceptance Criteria\n- The core path is implemented.\n- Target-runtime proof is captured honestly.\n\n## Local Verification\n- Run the local verification path and record the result.\n\n## Verification Contract\n- Completion Mode: target_runtime_required\n- Target Runtime: ${target_runtime}\n- Required Proof:\n  - Prove the promised behavior on the real ${target_runtime} runtime instead of a replay seam or stub.\n- Disallowed Substitutions:\n  - scripted replay\n\n## Execution Policy\n- Ticket Model: single_ticket_phased\n- Continue Policy: allow_non_proof_dependents\n- Proof Auto-Repair Attempts: 1","status":"Ready","priority":"P1","size":"S","disciplines":["Core"]}
]}
JSON
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
printf '%s|%s\n' "$ORCHESTRATOR_ATTEMPT" "$ORCHESTRATOR_WORKTREE" >> "$TEST_ROOT/product-repair-attempts.log"
if [[ "$ORCHESTRATOR_ATTEMPT" == "1" ]]; then
  printf 'core but wrong\n' > broken.txt
  cat <<'JSON' > "$ORCHESTRATOR_COMPLETION_REPORT_FILE"
{
  "verdict": "blocked",
  "acceptance": [
    {"criterion": "The core path is implemented.", "status": "passed", "evidence": "broken.txt exists."},
    {"criterion": "Target-runtime proof is captured honestly.", "status": "failed", "evidence": "The actual behavior is wrong on the real runtime."}
  ],
  "proof": [
    {"requirement": "Prove the promised behavior on the real ${TARGET_RUNTIME_FOR_TEST} runtime instead of a replay seam or stub.", "status": "failed", "evidence": "Target-runtime proof showed the wrong behavior."}
  ],
  "remaining_gaps": ["The product behavior is still wrong on the target runtime."],
  "requires_manual_follow_up": false,
  "phases": {
    "implementation": "complete",
    "local_verification": "passed",
    "proof": "failed",
    "cleanup": "incomplete"
  },
  "block_classification": "product_behavior_failed"
}
JSON
else
  grep -q 'product_behavior_failed' "$ORCHESTRATOR_PROMPT_FILE"
  grep -q 'Untrusted Advisory Diagnosis' "$ORCHESTRATOR_PROMPT_FILE"
  printf 'core behavior fixed\n' > fixed.txt
  cat <<JSON > "$ORCHESTRATOR_COMPLETION_REPORT_FILE"
{
  "verdict": "complete",
  "acceptance": [
    {"criterion": "The core path is implemented.", "status": "passed", "evidence": "fixed.txt contains the corrected behavior."},
    {"criterion": "Target-runtime proof is captured honestly.", "status": "passed", "evidence": "The corrected target-runtime scenario passed."}
  ],
  "proof": [
    {"requirement": "Prove the promised behavior on the real ${TARGET_RUNTIME_FOR_TEST} runtime instead of a replay seam or stub.", "status": "passed", "evidence": "The corrected target-runtime scenario passed on ${TARGET_RUNTIME_FOR_TEST}."}
  ],
  "remaining_gaps": [],
  "requires_manual_follow_up": false,
  "phases": {"implementation":"complete","local_verification":"passed","proof":"passed","cleanup":"complete"}
}
JSON
fi
SCRIPT

  run bash "$ORCHESTRATOR_REPO/run.sh" --quiet --json
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | jq -r '.status')" = "completed" ]
  [ "$(jq -r '.tickets["1"].attempt' "$ORCHESTRATOR_ROOT/runs/001/state.json")" -eq 2 ]
  first_path="$(normalize_logged_path "$(sed -n '1s/^[^|]*|//p' "$TEST_ROOT/product-repair-attempts.log")")"
  second_path="$(normalize_logged_path "$(sed -n '2s/^[^|]*|//p' "$TEST_ROOT/product-repair-attempts.log")")"
  [ "$first_path" = "$second_path" ]
  [ "$(adapter_ticket_field 1 status)" = "Done" ]
}

@test "run reevaluates the rolled-up branch against the shared spec and writes a PR draft" {
  mkdir -p "$CONFIG_ROOT/spec"
  cat > "$CONFIG_ROOT/spec/spec.md" <<'EOF'
# Product Spec

- Deliver the final branch by creating `done.txt`.
EOF
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"finish feature","description":"Create the final file.","status":"Ready","priority":"P1","size":"S"}
]}
JSON
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
case "${ORCHESTRATOR_EXECUTION_PHASE:-implement}" in
  implement)
    printf 'done\n' > done.txt
    ;;
  reevaluate)
    grep -q 'Deliver the final branch by creating `done.txt`.' "$ORCHESTRATOR_PROMPT_FILE"
    test -f done.txt
    cat <<'JSON' > "$ORCHESTRATOR_REEVALUATION_JSON_FILE"
{
  "status": "accomplished",
  "goal_accomplished": true,
  "summary": "The integrated branch satisfies the shared spec.",
  "why_not": [],
  "evidence": ["done.txt exists in the rolled-up integration worktree."],
  "pr_summary": "The integrated branch appears to meet the stated product goal and includes the requested final artifact."
}
JSON
    cat <<'EOF' > "$ORCHESTRATOR_REEVALUATION_REPORT_FILE"
# Spec Reevaluation

## Outcome

- Status: accomplished
- Goal accomplished: true
- Summary: The integrated branch satisfies the shared spec.

## Evidence

- done.txt exists in the rolled-up integration worktree.

## Remaining Gaps

- None.

## PR Summary

The integrated branch appears to meet the stated product goal and includes the requested final artifact.
EOF
    ;;
esac
SCRIPT

  run env ORCHESTRATOR_TEST_RUN_REEVALUATE_BODY=1 bash "$ORCHESTRATOR_REPO/run.sh" --quiet --json
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | jq -r '.status')" = "completed" ]
  [ "$(printf '%s' "$output" | jq -r '.spec_reevaluation.status')" = "accomplished" ]
  [ "$(printf '%s' "$output" | jq -r '.spec_reevaluation.goal_accomplished')" = "true" ]
  [ -f "$ORCHESTRATOR_ROOT/runs/001/spec-reevaluation.json" ]
  [ -f "$ORCHESTRATOR_ROOT/runs/001/spec-reevaluation.md" ]
  [ -f "$ORCHESTRATOR_ROOT/runs/001/pr-message.md" ]
  grep -q 'done.txt exists in the rolled-up integration worktree.' "$ORCHESTRATOR_ROOT/runs/001/pr-message.md"
  grep -q 'The integrated branch appears to meet the stated product goal' "$ORCHESTRATOR_ROOT/runs/001/pr-message.md"
}

@test "run retries final reevaluation with escalating budgets before accepting a clean review" {
  cat >> "$CONFIG_FILE" <<'EOF'
REEVALUATION_MAX_ATTEMPTS=3
REEVALUATION_TIMEOUT_ATTEMPT_1=300
REEVALUATION_TIMEOUT_ATTEMPT_2=420
REEVALUATION_TIMEOUT_ATTEMPT_3=600
EOF
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"finish feature","description":"Create the final file.","status":"Ready","priority":"P1","size":"S"}
]}
JSON
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
case "${ORCHESTRATOR_EXECUTION_PHASE:-implement}" in
  implement)
    printf 'done\n' > done.txt
    ;;
  reevaluate)
    case "$ORCHESTRATOR_ATTEMPT:$ORCHESTRATOR_TIMEOUT" in
      1:300|2:420)
        exit 124
        ;;
      3:600)
        ;;
      *)
        exit 98
        ;;
    esac
    if [[ "$ORCHESTRATOR_ATTEMPT" -lt 3 ]]; then
      exit 124
    fi
    cat <<'JSON' > "$ORCHESTRATOR_REEVALUATION_JSON_FILE"
{
  "status": "accomplished",
  "goal_accomplished": true,
  "summary": "The integrated branch satisfies the shared spec after retry.",
  "why_not": [],
  "evidence": ["done.txt exists after the final review retry."],
  "pr_summary": "Ready after final review retry."
}
JSON
    ;;
esac
SCRIPT

  run env ORCHESTRATOR_TEST_RUN_REEVALUATE_BODY=1 bash "$ORCHESTRATOR_REPO/run.sh" --quiet --json
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | jq -r '.status')" = "completed" ]
  [ "$(printf '%s' "$output" | jq -r '.ready_for_pr')" = "true" ]
  [ "$(printf '%s' "$output" | jq -r '.spec_reevaluation.review_containment.os_sandbox_enforced')" = "true" ]
  [ "$(printf '%s' "$output" | jq -r '.spec_reevaluation.status')" = "accomplished" ]
  [ "$(printf '%s' "$output" | jq -r '.spec_reevaluation.final_review_attempts')" = "3" ]
  [ "$(printf '%s' "$output" | jq -r '.spec_reevaluation.final_review_budget_seconds')" = "600" ]
  [ -f "$ORCHESTRATOR_ROOT/runs/001/spec-reevaluation.attempt-1.md" ]
  [ -f "$ORCHESTRATOR_ROOT/runs/001/logs/spec-reevaluation.attempt-3.log" ]
}

@test "fresh run with empty cohort skips final goal review" {
  write_backlog <<'JSON'
{"tickets":[{"id":1,"title":"not ready","description":"Do not schedule.","status":"Backlog","priority":"P1","size":"S"}]}
JSON
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
if [[ "${ORCHESTRATOR_EXECUTION_PHASE:-implement}" == 'reevaluate' ]]; then
  printf 'unexpected\n' > "$TEST_ROOT/unexpected-final-review"
fi
SCRIPT

  run env ORCHESTRATOR_TEST_RUN_REEVALUATE_BODY=1 bash "$ORCHESTRATOR_REPO/run.sh" --quiet --json

  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | jq -r '.status')" = "no_ready_tickets" ]
  [ "$(printf '%s' "$output" | jq -r '.spec_reevaluation.status')" = "not_run" ]
  [ ! -e "$TEST_ROOT/unexpected-final-review" ]
}

@test "run fails closed before final review when processed work has no integration branch" {
  run env \
    ORCHESTRATOR_REPO="$ORCHESTRATOR_REPO" \
    PROJECT_ROOT="$PROJECT_ROOT" \
    ORCHESTRATOR_ROOT="$ORCHESTRATOR_ROOT" \
    TEST_ROOT="$TEST_ROOT" \
    bash -c '
      set -euo pipefail
      source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
      _load_config
      RUN_ID=001
      RUN_DIR="$ORCHESTRATOR_ROOT/runs/001"
      INTEGRATION_BRANCH=''
      INTEGRATION_DIR="$ORCHESTRATOR_ROOT/worktrees/001/integration"
      export RUN_ID RUN_DIR INTEGRATION_BRANCH INTEGRATION_DIR
      mkdir -p "$RUN_DIR"
      _run_spec_reevaluation() {
        printf "unexpected\n" > "$TEST_ROOT/unexpected-final-review"
      }
      _run_final_goal_gate_if_needed true '\''["1"]'\'' '\''[]'\'' '\''[]'\'' '\''[]'\''
    '

  [ "$status" -ne 0 ]
  [[ "$output" == *"integration branch"* ]]
  [ ! -e "$TEST_ROOT/unexpected-final-review" ]
}

@test "run retries a transient final-review project snapshot failure before launching the reviewer" {
  local fake_bin="$TEST_ROOT/fake-final-review-find" real_find marker
  real_find="$(command -v find)"
  marker="$TEST_ROOT/final-review-find-failed-once"
  mkdir -p "$fake_bin"
  cat > "$fake_bin/find" <<'SCRIPT'
#!/usr/bin/env bash
if [[ "$PWD" == "$G8LDFISH_TEST_PROJECT_ROOT" && "${1:-}" == "." && ! -e "$G8LDFISH_TEST_FIND_MARKER" ]]; then
  : > "$G8LDFISH_TEST_FIND_MARKER"
  exit 91
fi
exec "$G8LDFISH_TEST_REAL_FIND" "$@"
SCRIPT
  chmod +x "$fake_bin/find"

  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"finish feature","description":"Create the final file.","status":"Ready","priority":"P1","size":"S"}
]}
JSON
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
case "${ORCHESTRATOR_EXECUTION_PHASE:-implement}" in
  implement)
    printf 'done\n' > done.txt
    ;;
  reevaluate)
    cat <<'JSON' > "$ORCHESTRATOR_REEVALUATION_JSON_FILE"
{"status":"accomplished","goal_accomplished":true,"summary":"The retry reviewed the stable branch.","why_not":[],"evidence":["done.txt exists."],"pr_summary":"Ready after a stable snapshot retry."}
JSON
    ;;
esac
SCRIPT

  run env \
    PATH="$fake_bin:$PATH" \
    G8LDFISH_TEST_PROJECT_ROOT="$PROJECT_ROOT" \
    G8LDFISH_TEST_FIND_MARKER="$marker" \
    G8LDFISH_TEST_REAL_FIND="$real_find" \
    ORCHESTRATOR_TEST_RUN_REEVALUATE_BODY=1 \
    bash "$ORCHESTRATOR_REPO/run.sh" --verify low --quiet --json

  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | jq -r '.ready_for_pr')" = "true" ]
  [ "$(printf '%s' "$output" | jq -r '.spec_reevaluation.final_review_attempts')" = "2" ]
  [ "$(printf '%s' "$output" | jq -r '.spec_reevaluation.attempts[0].prelaunch_snapshot_failed')" = "true" ]
  [ "$(printf '%s' "$output" | jq -r '.spec_reevaluation.attempts[0].containment.authoritative_mutation_detection')" = "false" ]
  [[ "$(printf '%s' "$output" | jq -r '.spec_reevaluation.attempts[0].infrastructure_error')" == *"project files"* ]]
  [ "$(printf '%s' "$output" | jq -r '.spec_reevaluation.attempts[1].containment.authoritative_mutation_detection')" = "true" ]
}

@test "final-review project boundary excludes volatile tool storage but detects project file changes" {
  run_test_bash '
    set -euo pipefail
    source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
    printf "stable\n" > "$PROJECT_ROOT/product-boundary.txt"
    before="$(_final_review_project_boundary_fingerprint)"
    printf "volatile runtime change\n" > "$CONFIG_ROOT/runtime-change.txt"
    after_runtime="$(_final_review_project_boundary_fingerprint)"
    [[ "$before" == "$after_runtime" ]]
    printf "changed\n" > "$PROJECT_ROOT/product-boundary.txt"
    after_product="$(_final_review_project_boundary_fingerprint)"
    [[ "$before" != "$after_product" ]]
  '

  [ "$status" -eq 0 ]
}

@test "run retries invalid final reevaluation artifacts before accepting a clean review" {
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"finish feature","description":"Create the final file.","status":"Ready","priority":"P1","size":"S"}
]}
JSON
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
case "${ORCHESTRATOR_EXECUTION_PHASE:-implement}" in
  implement)
    printf 'done\n' > done.txt
    ;;
  reevaluate)
    if [[ "$ORCHESTRATOR_ATTEMPT" -eq 1 ]]; then
      printf 'not json\n' > "$ORCHESTRATOR_REEVALUATION_JSON_FILE"
      exit 0
    fi
    cat <<'JSON' > "$ORCHESTRATOR_REEVALUATION_JSON_FILE"
{
  "status": "accomplished",
  "goal_accomplished": true,
  "summary": "The integrated branch satisfies the shared spec after invalid output retry.",
  "why_not": [],
  "evidence": ["The second final review artifact was valid."],
  "pr_summary": "Ready after final review artifact retry."
}
JSON
    ;;
esac
SCRIPT

  run env ORCHESTRATOR_TEST_RUN_REEVALUATE_BODY=1 bash "$ORCHESTRATOR_REPO/run.sh" --quiet --json
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | jq -r '.ready_for_pr')" = "true" ]
  [ "$(printf '%s' "$output" | jq -r '.spec_reevaluation.final_review_attempts')" = "2" ]
  [ "$(printf '%s' "$output" | jq -r '.spec_reevaluation.attempts[0].validation_status')" = "invalid_json" ]
}

@test "run does not retry a valid not-accomplished final reevaluation verdict" {
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"finish feature","description":"Create the final file.","status":"Ready","priority":"P1","size":"S"}
]}
JSON
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
case "${ORCHESTRATOR_EXECUTION_PHASE:-implement}" in
  implement)
    printf 'done\n' > done.txt
    ;;
  reevaluate)
    cat <<'JSON' > "$ORCHESTRATOR_REEVALUATION_JSON_FILE"
{
  "status": "not_accomplished",
  "goal_accomplished": false,
  "summary": "The final review found a real product gap.",
  "why_not": ["Expected product behavior is still missing."],
  "evidence": ["The implementation was reviewed and did not satisfy the spec."],
  "pr_summary": "Not ready because the final review found a product gap."
}
JSON
    ;;
esac
SCRIPT

  run env ORCHESTRATOR_TEST_RUN_REEVALUATE_BODY=1 bash "$ORCHESTRATOR_REPO/run.sh" --quiet --json
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | jq -r '.ready_for_pr')" = "false" ]
  [ "$(printf '%s' "$output" | jq -r '.spec_reevaluation.status')" = "not_accomplished" ]
  [ "$(printf '%s' "$output" | jq -r '.spec_reevaluation.final_review_attempts')" = "1" ]
}

@test "run does not retry a valid partially-accomplished final reevaluation verdict" {
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"finish feature","description":"Create the final file.","status":"Ready","priority":"P1","size":"S"}
]}
JSON
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
case "${ORCHESTRATOR_EXECUTION_PHASE:-implement}" in
  implement)
    printf 'done\n' > done.txt
    ;;
  reevaluate)
    cat <<'JSON' > "$ORCHESTRATOR_REEVALUATION_JSON_FILE"
{
  "status": "partially_accomplished",
  "goal_accomplished": false,
  "summary": "The final review found partial progress with a remaining product gap.",
  "why_not": ["One spec item is still incomplete."],
  "evidence": ["The implementation was reviewed and partially satisfies the spec."],
  "pr_summary": "Not ready because final review found a remaining product gap."
}
JSON
    ;;
esac
SCRIPT

  run env ORCHESTRATOR_TEST_RUN_REEVALUATE_BODY=1 bash "$ORCHESTRATOR_REPO/run.sh" --quiet --json
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | jq -r '.ready_for_pr')" = "false" ]
  [ "$(printf '%s' "$output" | jq -r '.spec_reevaluation.status')" = "partially_accomplished" ]
  [ "$(printf '%s' "$output" | jq -r '.spec_reevaluation.final_review_attempts')" = "1" ]
}

@test "run reports final review as unconfirmed after reevaluation attempts are exhausted" {
  cat >> "$CONFIG_FILE" <<'EOF'
REEVALUATION_MAX_ATTEMPTS=3
REEVALUATION_TIMEOUT_ATTEMPT_1=300
REEVALUATION_TIMEOUT_ATTEMPT_2=420
REEVALUATION_TIMEOUT_ATTEMPT_3=600
EOF
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"finish feature","description":"Create the final file.","status":"Ready","priority":"P1","size":"S"}
]}
JSON
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
case "${ORCHESTRATOR_EXECUTION_PHASE:-implement}" in
  implement)
    printf 'done\n' > done.txt
    ;;
  reevaluate)
    case "$ORCHESTRATOR_ATTEMPT" in
      1) test "$ORCHESTRATOR_TIMEOUT" = 300 ;;
      2) test "$ORCHESTRATOR_TIMEOUT" = 420 ;;
      3) test "$ORCHESTRATOR_TIMEOUT" = 600 ;;
    esac
    exit 124
    ;;
esac
SCRIPT

  run env ORCHESTRATOR_TEST_RUN_REEVALUATE_BODY=1 bash "$ORCHESTRATOR_REPO/run.sh" --quiet --json
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | jq -r '.status')" = "completed" ]
  [ "$(printf '%s' "$output" | jq -r '.ready_for_pr')" = "false" ]
  [ "$(printf '%s' "$output" | jq -r '.goal_status')" = "unconfirmed" ]
  [ "$(printf '%s' "$output" | jq -r '.spec_reevaluation.status')" = "unconfirmed" ]
  [ "$(printf '%s' "$output" | jq -r '.spec_reevaluation.final_review_attempts')" = "3" ]
  [ "$(printf '%s' "$output" | jq -r '.spec_reevaluation.review_infrastructure_status')" = "failed" ]
  [ "$(printf '%s' "$output" | jq -r '.recovery.status')" = "manual_review_required" ]
  [ "$(printf '%s' "$output" | jq -r '.recovery.recommended_fix')" != "null" ]
  [ "$(printf '%s' "$output" | jq -r '.recovery.agent_fix_prompt')" != "null" ]
  grep -q '^## Agent Fix Prompt' "$ORCHESTRATOR_ROOT/runs/001/pr-message.md"
}

@test "run rejects final reviewer worktree mutations without retrying the policy violation" {
  printf 'operator work\n' > "$PROJECT_ROOT/operator-dirty.txt"
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"finish feature","description":"Create the final file.","status":"Ready","priority":"P1","size":"S"}
]}
JSON
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
case "${ORCHESTRATOR_EXECUTION_PHASE:-implement}" in
  implement)
    printf 'done\n' > done.txt
    ;;
  reevaluate)
    printf 'reviewer mutation\n' > "$ORCHESTRATOR_WORKTREE/reviewer-mutation.txt"
    ;;
esac
SCRIPT

  run env ORCHESTRATOR_TEST_RUN_REEVALUATE_BODY=1 bash "$ORCHESTRATOR_REPO/run.sh" --quiet --json

  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | jq -r '.status')" = "completed" ]
  [ "$(printf '%s' "$output" | jq -r '.ready_for_pr')" = "false" ]
  [ "$(printf '%s' "$output" | jq -r '.goal_status')" = "unconfirmed" ]
  [ "$(printf '%s' "$output" | jq -r '.spec_reevaluation.failure_reason')" = "reviewer_mutated_worktree" ]
  [ "$(printf '%s' "$output" | jq -r '.spec_reevaluation.final_review_attempts')" = "1" ]
  [ "$(cat "$PROJECT_ROOT/operator-dirty.txt")" = "operator work" ]
  [ "$(git -C "$PROJECT_ROOT" show g8ldfish_001:done.txt)" = "done" ]
  ! git -C "$PROJECT_ROOT" cat-file -e g8ldfish_001:reviewer-mutation.txt
  [ ! -d "$ORCHESTRATOR_ROOT/worktrees/001/integration" ]
  [ ! -e "$ORCHESTRATOR_ROOT/worktrees/001/final-review-attempt-1" ]
}

@test "run rejects final reviewer commits and preserves the authoritative branch" {
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"finish feature","description":"Create the final file.","status":"Ready","priority":"P1","size":"S"}
]}
JSON
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
case "${ORCHESTRATOR_EXECUTION_PHASE:-implement}" in
  implement)
    printf 'done\n' > done.txt
    ;;
  reevaluate)
    printf 'committed mutation\n' > reviewer-commit.txt
    git config user.email reviewer@example.com
    git config user.name Reviewer
    git add reviewer-commit.txt
    git commit -m 'reviewer mutation' >/dev/null
    ;;
esac
SCRIPT

  run env ORCHESTRATOR_TEST_RUN_REEVALUATE_BODY=1 bash "$ORCHESTRATOR_REPO/run.sh" --quiet --json

  [ "$status" -eq 0 ]
  printf '%s' "$output" | jq -e . >/dev/null
  [ "$(printf '%s' "$output" | jq -r '.spec_reevaluation.failure_reason')" = "reviewer_mutated_worktree" ]
  [ "$(printf '%s' "$output" | jq -r '.spec_reevaluation.final_review_attempts')" = "1" ]
  [ "$(git -C "$PROJECT_ROOT" show g8ldfish_001:done.txt)" = "done" ]
  ! git -C "$PROJECT_ROOT" cat-file -e g8ldfish_001:reviewer-commit.txt
  [ ! -d "$ORCHESTRATOR_ROOT/worktrees/001/integration" ]
  [ ! -e "$ORCHESTRATOR_ROOT/worktrees/001/final-review-attempt-1" ]
}

@test "run rejects ignored files created by the final reviewer" {
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"finish feature","description":"Create the final file.","status":"Ready","priority":"P1","size":"S"}
]}
JSON
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
case "${ORCHESTRATOR_EXECUTION_PHASE:-implement}" in
  implement)
    printf 'review-cache.log\n' > .gitignore
    printf 'done\n' > done.txt
    ;;
  reevaluate)
    printf 'ignored mutation\n' > review-cache.log
    ;;
esac
SCRIPT

  run env ORCHESTRATOR_TEST_RUN_REEVALUATE_BODY=1 bash "$ORCHESTRATOR_REPO/run.sh" --quiet --json

  [ "$status" -eq 0 ]
  printf '%s' "$output" | jq -e . >/dev/null
  [ "$(printf '%s' "$output" | jq -r '.spec_reevaluation.failure_reason')" = "reviewer_mutated_worktree" ]
  [ "$(printf '%s' "$output" | jq -r '.spec_reevaluation.final_review_attempts')" = "1" ]
  [ "$(git -C "$PROJECT_ROOT" show g8ldfish_001:done.txt)" = "done" ]
  ! git -C "$PROJECT_ROOT" cat-file -e g8ldfish_001:review-cache.log
  [ ! -d "$ORCHESTRATOR_ROOT/worktrees/001/integration" ]
  [ ! -e "$ORCHESTRATOR_ROOT/worktrees/001/final-review-attempt-1" ]
}

@test "run skips a planted final-review temp path without overwriting it" {
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"finish feature","description":"Create the final file.","status":"Ready","priority":"P1","size":"S"}
]}
JSON
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
case "${ORCHESTRATOR_EXECUTION_PHASE:-implement}" in
  implement)
    printf 'done\n' > done.txt
    mkdir -p "$G8LDFISH_TEST_AUTHORITATIVE_RUN_DIR/tmp/final-review"
    printf 'planted\n' > "$G8LDFISH_TEST_AUTHORITATIVE_RUN_DIR/tmp/final-review/attempt-1"
    ;;
  reevaluate)
    [[ "$(cat "$G8LDFISH_TEST_AUTHORITATIVE_RUN_DIR/tmp/final-review/attempt-1")" == 'planted' ]] || exit 97
    exit 99
    ;;
esac
SCRIPT

  run env \
    G8LDFISH_TEST_AUTHORITATIVE_RUN_DIR="$ORCHESTRATOR_ROOT/runs/001" \
    ORCHESTRATOR_TEST_RUN_REEVALUATE_BODY=1 \
    bash "$ORCHESTRATOR_REPO/run.sh" --quiet --json

  [ "$status" -eq 0 ]
  printf '%s' "$output" | jq -e . >/dev/null
  [ "$(printf '%s' "$output" | jq -r '.spec_reevaluation.failure_reason // empty')" = "" ]
  [ "$(printf '%s' "$output" | jq -r '.spec_reevaluation.final_review_attempts')" = "3" ]
  [ "$(printf '%s' "$output" | jq -r '[.spec_reevaluation.attempts[].attempt] | join(",")')" = "2,3,4" ]
  [ "$(printf '%s' "$output" | jq -r '[.spec_reevaluation.attempts[].exit_code] | unique | join(",")')" = "99" ]
}

@test "run rejects a symlinked coordinator-owned final-review output" {
  local symlink_probe="$TEST_ROOT/symlink-probe"
  ln -s "$PROJECT_ROOT" "$symlink_probe" 2>/dev/null || skip "symlink creation is unavailable"
  [[ -L "$symlink_probe" ]] || skip "this platform does not represent the test path as a symbolic link"
  rm "$symlink_probe"

  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"finish feature","description":"Create the final file.","status":"Ready","priority":"P1","size":"S"}
]}
JSON
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
case "${ORCHESTRATOR_EXECUTION_PHASE:-implement}" in
  implement)
    printf 'done\n' > done.txt
    ;;
  reevaluate)
    rm -f "$ORCHESTRATOR_REEVALUATION_JSON_FILE"
    ln -s "$ORCHESTRATOR_RUN_STATE_FILE" "$ORCHESTRATOR_REEVALUATION_JSON_FILE"
    ;;
esac
SCRIPT

  run env ORCHESTRATOR_TEST_RUN_REEVALUATE_BODY=1 bash "$ORCHESTRATOR_REPO/run.sh" --quiet --json

  [ "$status" -eq 0 ]
  printf '%s' "$output" | jq -e . >/dev/null
  [ "$(printf '%s' "$output" | jq -r '.spec_reevaluation.failure_reason')" = "reviewer_environment_unsafe" ]
  [ "$(printf '%s' "$output" | jq -r '.spec_reevaluation.final_review_attempts')" = "1" ]
  [ -z "$(git -C "$ORCHESTRATOR_ROOT/worktrees/001/integration" status --porcelain --ignored)" ]
  [ ! -e "$ORCHESTRATOR_ROOT/worktrees/001/final-review-attempt-1" ]
}

@test "run fails closed when canonical final-review publication is replaced after review" {
  local victim="$TEST_ROOT/final-review-publication-victim.json"
  printf 'preserve\n' > "$victim"
  write_backlog <<'JSON'
{"tickets":[{"id":1,"title":"publication race","description":"Finish safely.","status":"Ready","priority":"P1","size":"S"}]}
JSON
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
case "${ORCHESTRATOR_EXECUTION_PHASE:-implement}" in
  implement)
    printf 'done\n' > done.txt
    ;;
  reevaluate)
    cat <<'JSON' > "$ORCHESTRATOR_REEVALUATION_JSON_FILE"
{"status":"accomplished","goal_accomplished":true,"summary":"Valid private review.","why_not":[],"evidence":["reviewed"],"pr_summary":"ready"}
JSON
    rm -f "$G8LDFISH_TEST_AUTHORITATIVE_RUN_DIR/spec-reevaluation.json"
    ln -s "$G8LDFISH_TEST_PUBLICATION_VICTIM" "$G8LDFISH_TEST_AUTHORITATIVE_RUN_DIR/spec-reevaluation.json"
    ;;
esac
SCRIPT

  run env \
    ORCHESTRATOR_TEST_RUN_REEVALUATE_BODY=1 \
    G8LDFISH_TEST_AUTHORITATIVE_RUN_DIR="$ORCHESTRATOR_ROOT/runs/001" \
    G8LDFISH_TEST_PUBLICATION_VICTIM="$victim" \
    bash "$ORCHESTRATOR_REPO/run.sh" --quiet --json

  [ "$status" -ne 0 ]
  [[ "$output" == *"Final-review JSON was not published"* ]]
  [ "$(cat "$victim")" = "preserve" ]
  [ "$(jq -r '.ready_for_pr' "$ORCHESTRATOR_ROOT/runs/001/state.json")" = "false" ]
}

@test "run refuses planted canonical final-review artifacts without touching their targets" {
  local symlink_probe="$TEST_ROOT/symlink-probe"
  local report_victim="$TEST_ROOT/report-victim.txt" prompt_victim="$TEST_ROOT/prompt-victim.txt" log_victim="$TEST_ROOT/log-victim.txt"
  ln -s "$PROJECT_ROOT" "$symlink_probe" 2>/dev/null || skip "symlink creation is unavailable"
  [[ -L "$symlink_probe" ]] || skip "this platform does not represent the test path as a symbolic link"
  rm "$symlink_probe"
  printf 'preserve report\n' > "$report_victim"
  printf 'preserve prompt\n' > "$prompt_victim"
  printf 'preserve log\n' > "$log_victim"

  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"finish feature","description":"Create the final file.","status":"Ready","priority":"P1","size":"S"}
]}
JSON
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
case "${ORCHESTRATOR_EXECUTION_PHASE:-implement}" in
  implement)
    printf 'done\n' > done.txt
    ln -s "$G8LDFISH_TEST_FINAL_REVIEW_REPORT_VICTIM" "$G8LDFISH_TEST_AUTHORITATIVE_RUN_DIR/spec-reevaluation.md"
    ln -s "$G8LDFISH_TEST_FINAL_REVIEW_PROMPT_VICTIM" "$G8LDFISH_TEST_AUTHORITATIVE_RUN_DIR/notes/spec-reevaluation.prompt.md"
    ln -s "$G8LDFISH_TEST_FINAL_REVIEW_LOG_VICTIM" "$G8LDFISH_TEST_AUTHORITATIVE_RUN_DIR/logs/spec-reevaluation.log"
    ;;
  reevaluate)
    exit 98
    ;;
esac
SCRIPT

  run env \
    G8LDFISH_TEST_AUTHORITATIVE_RUN_DIR="$ORCHESTRATOR_ROOT/runs/001" \
    G8LDFISH_TEST_FINAL_REVIEW_REPORT_VICTIM="$report_victim" \
    G8LDFISH_TEST_FINAL_REVIEW_PROMPT_VICTIM="$prompt_victim" \
    G8LDFISH_TEST_FINAL_REVIEW_LOG_VICTIM="$log_victim" \
    ORCHESTRATOR_TEST_RUN_REEVALUATE_BODY=1 \
    bash "$ORCHESTRATOR_REPO/run.sh" --quiet --json

  [ "$status" -eq 0 ]
  [ "$(cat "$report_victim")" = "preserve report" ]
  [ "$(cat "$prompt_victim")" = "preserve prompt" ]
  [ "$(cat "$log_victim")" = "preserve log" ]
  [ "$(printf '%s' "$output" | jq -r '.ready_for_pr')" = "false" ]
  [ "$(printf '%s' "$output" | jq -r '.spec_reevaluation.failure_reason')" = "reviewer_environment_unsafe" ]
}

@test "run detects tracked checkout mutation hidden by skip-worktree" {
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"finish feature","description":"Create the final file.","status":"Ready","priority":"P1","size":"S"}
]}
JSON
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
case "${ORCHESTRATOR_EXECUTION_PHASE:-implement}" in
  implement)
    mkdir -p nested/review
    printf 'done\n' > nested/review/result.txt
    ;;
  reevaluate)
    git update-index --skip-worktree nested/review/result.txt
    printf 'hidden mutation\n' > nested/review/result.txt
    printf '{"status":"accomplished","goal_accomplished":true,"summary":"untrusted","why_not":[],"evidence":[],"pr_summary":"untrusted"}\n' > "$ORCHESTRATOR_REEVALUATION_JSON_FILE"
    ;;
esac
SCRIPT

  run env ORCHESTRATOR_TEST_RUN_REEVALUATE_BODY=1 bash "$ORCHESTRATOR_REPO/run.sh" --quiet --json

  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | jq -r '.ready_for_pr')" = "false" ]
  [ "$(printf '%s' "$output" | jq -r '.spec_reevaluation.failure_reason')" = "reviewer_mutated_worktree" ]
  [[ "$(printf '%s' "$output" | jq -r '.spec_reevaluation.attempts[0].infrastructure_error')" == *"tracked checkout bytes"* ]]
}

@test "final-review tracked fingerprint includes nested filesystem mode" {
  run_test_bash '
    set -euo pipefail
    source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
    checkout="$(mktemp -d)"
    trap '\''rm -rf "$checkout"'\'' EXIT
    git clone --quiet --no-hardlinks "$PROJECT_ROOT" "$checkout"
    mkdir -p "$checkout/nested/review"
    printf "mode probe\n" > "$checkout/nested/review/mode.txt"
    git -C "$checkout" add nested/review/mode.txt
    git -C "$checkout" -c user.name=Test -c user.email=test@example.invalid commit -qm "mode probe"
    head="$(git -C "$checkout" rev-parse HEAD)"
    before="$( _final_review_tracked_checkout_fingerprint "$checkout" "$head" )"
    before_mode="$(_path_mode_bits "$checkout/nested/review/mode.txt")"
    chmod u+x "$checkout/nested/review/mode.txt"
    after_mode="$(_path_mode_bits "$checkout/nested/review/mode.txt")"
    [[ "$before_mode" != "$after_mode" ]] || exit 77
    after="$( _final_review_tracked_checkout_fingerprint "$checkout" "$head" )"
    [[ "$before" != "$after" ]]
  '

  if [ "$status" -eq 77 ]; then
    skip "this filesystem does not expose executable-mode changes"
  fi
  [ "$status" -eq 0 ]
}

@test "run refuses final review without containment before backlog promotion or worker launch" {
  cat > "$ORCHESTRATOR_CODING_AGENT_ADAPTER_ROOT/stub/adapter.sh" <<'SCRIPT'
#!/usr/bin/env bash
printf '{"read_only_containment":false}\n'
SCRIPT
  write_backlog <<'JSON'
{"tickets":[{"id":1,"title":"Notes","description":"Rename helper.","status":"Backlog","priority":"P1","size":"S"}]}
JSON
  run bash "$ORCHESTRATOR_REPO/run.sh" --backlog --quiet --json
  [ "$status" -ne 0 ]
  [[ "$output" == *"read-only containment"* ]]
  [ "$(adapter_ticket_field 1 status)" = Backlog ]
  [ ! -e "$ORCHESTRATOR_ROOT/runs/001" ]
}

@test "run refuses final review if containment disappears after preflight" {
  local marker="$TEST_ROOT/reviewer-ran.txt"
  cat > "$ORCHESTRATOR_CODING_AGENT_ADAPTER_ROOT/stub/adapter.sh" <<'SCRIPT'
#!/usr/bin/env bash
set -euo pipefail
if [[ "${ORCHESTRATOR_LAUNCHER_SELF_TEST:-0}" == "1" ]]; then
  if [[ ! -e "$TEST_ROOT/attested" ]]; then
    touch "$TEST_ROOT/attested"
    printf '{"read_only_containment":true,"read_only_containment_kind":"test_fixture"}\n'
    exit 0
  fi
  printf '{"managed":false,"json_stream":false,"session_resume":false,"read_only_containment":false,"read_only_containment_kind":"none"}\n'
  exit 0
fi
exec "${G8LDFISH_TEST_REVIEW_WORKER_PATH:?missing external test worker}"
SCRIPT
  chmod +x "$ORCHESTRATOR_CODING_AGENT_ADAPTER_ROOT/stub/adapter.sh"
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"finish feature","description":"Create the final file.","status":"Ready","priority":"P1","size":"S"}
]}
JSON
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
case "${ORCHESTRATOR_EXECUTION_PHASE:-implement}" in
  implement) printf 'done\n' > done.txt ;;
  reevaluate) printf 'ran\n' > "$G8LDFISH_TEST_REVIEW_MARKER" ;;
esac
SCRIPT

  run env G8LDFISH_TEST_REVIEW_MARKER="$marker" bash "$ORCHESTRATOR_REPO/run.sh" --quiet --json

  [ "$status" -eq 0 ]
  [ ! -e "$marker" ]
  [ "$(printf '%s' "$output" | jq -r '.ready_for_pr')" = "false" ]
  [[ "$(printf '%s' "$output" | jq -r '.spec_reevaluation.attempts[0].infrastructure_error')" == *"read-only containment"* ]]
}

@test "final-review packet rejects a source that changes while it is copied" {
  export RUN_ID=001
  export RUN_DIR="$ORCHESTRATOR_ROOT/runs/001"
  mkdir -p "$RUN_DIR/scratchpad"
  printf '{}\n' > "$RUN_DIR/state.json"
  printf 'brief\n' > "$RUN_DIR/scratchpad/implementation-brief.md"

  run_test_bash '
    set -euo pipefail
    source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
    eval "$(declare -f _final_review_copy_input | sed 1s/_final_review_copy_input/_test_original_final_review_copy_input/)"
    _final_review_copy_input() {
      _test_original_final_review_copy_input "$@"
      if [[ "$1" == "$(_shared_spec_file)" ]]; then
        printf "changed during copy\n" >> "$1"
      fi
    }
    ! _prepare_final_review_packet 1
    test ! -e "$RUN_DIR/tmp/final-review/attempt-1"
  '

  [ "$status" -eq 0 ]
}

@test "final-review packet preflight rejects a planted link after packet creation" {
  local symlink_probe="$TEST_ROOT/symlink-probe"
  ln -s "$PROJECT_ROOT" "$symlink_probe" 2>/dev/null || skip "symlink creation is unavailable"
  [[ -L "$symlink_probe" ]] || skip "this platform does not represent the test path as a symbolic link"
  rm "$symlink_probe"
  export RUN_ID=001
  export RUN_DIR="$ORCHESTRATOR_ROOT/runs/001"
  mkdir -p "$RUN_DIR/scratchpad"
  printf '{}\n' > "$RUN_DIR/state.json"
  printf 'brief\n' > "$RUN_DIR/scratchpad/implementation-brief.md"

  run_test_bash '
    set -euo pipefail
    source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
    packet="$(_prepare_final_review_packet 1)"
    trap '\''_remove_final_review_packet 1 "$packet" >/dev/null 2>&1 || true'\'' EXIT
    printf "review prompt\n" | _final_review_atomic_replace_artifact "$packet/prompt.md"
    rm "$packet/input/spec.md"
    ln -s "$PROJECT_ROOT/README.md" "$packet/input/spec.md"
    error="$(_final_review_packet_prelaunch_safety_error "$packet")"
    [[ "$error" == *"symbolic link"* ]]
  '

  [ "$status" -eq 0 ]
}

@test "run keeps final review isolated and non-dangerous while preserving operator dirt" {
  printf 'operator work\n' > "$PROJECT_ROOT/operator-dirty.txt"
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"finish feature","description":"Create the final file.","status":"Ready","priority":"P1","size":"S"}
]}
JSON
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
case "${ORCHESTRATOR_EXECUTION_PHASE:-implement}" in
  implement)
    printf 'done\n' > done.txt
    ;;
  reevaluate)
    test "$ORCHESTRATOR_PROJECT_ROOT" = "$ORCHESTRATOR_WORKTREE"
    test "$ORCHESTRATOR_ACTIVE_POLICY_MODE" = approval-aware
    test "$(git rev-parse HEAD)" = "$ORCHESTRATOR_REVIEWED_COMMIT_SHA"
    [[ "$ORCHESTRATOR_RUN_DIR" == */tmp/final-review/attempt-1 ]]
    [[ "$ORCHESTRATOR_REEVALUATION_JSON_FILE" == "$ORCHESTRATOR_RUN_DIR"/output/* ]]
    cat <<'JSON' > "$ORCHESTRATOR_REEVALUATION_JSON_FILE"
{"status":"accomplished","goal_accomplished":true,"summary":"Isolated final review passed.","why_not":[],"evidence":["The reviewer used only its disposable checkout and private output packet."],"pr_summary":"Ready after isolated final review."}
JSON
    ;;
esac
SCRIPT

  run env ORCHESTRATOR_TEST_RUN_REEVALUATE_BODY=1 bash "$ORCHESTRATOR_REPO/run.sh" --dangerous --quiet --json

  [ "$status" -eq 0 ]
  printf '%s' "$output" | jq -e . >/dev/null
  [ "$(printf '%s' "$output" | jq -r '.ready_for_pr')" = "true" ]
  [ "$(cat "$PROJECT_ROOT/operator-dirty.txt")" = "operator work" ]
  [ ! -e "$ORCHESTRATOR_ROOT/worktrees/001/final-review-attempt-1" ]
}

@test "run fails closed when final-review inventory cannot enumerate untracked files" {
  local real_git="$TEST_ROOT/real-git" fake_bin="$TEST_ROOT/fake-bin"
  real_git="$(command -v git)"
  mkdir -p "$fake_bin"
  cat > "$fake_bin/git" <<'SCRIPT'
#!/usr/bin/env bash
if [[ "${G8LDFISH_TEST_FAIL_FINAL_LS_FILES:-0}" == "1" \
  && "$PWD" == */worktrees/001/integration \
  && "${1:-}" == "ls-files" ]]; then
  exit 91
fi
exec "$G8LDFISH_TEST_REAL_GIT" "$@"
SCRIPT
  chmod +x "$fake_bin/git"
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"finish feature","description":"Create the final file.","status":"Ready","priority":"P1","size":"S"}
]}
JSON
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
case "${ORCHESTRATOR_EXECUTION_PHASE:-implement}" in
  implement)
    printf 'done\n' > done.txt
    ;;
  reevaluate)
    printf 'review ran\n' > "$G8LDFISH_TEST_AUTHORITATIVE_PROJECT_ROOT/review-ran.txt"
    ;;
esac
SCRIPT

  run env \
    PATH="$fake_bin:$PATH" \
    G8LDFISH_TEST_REAL_GIT="$real_git" \
    G8LDFISH_TEST_FAIL_FINAL_LS_FILES=1 \
    G8LDFISH_TEST_AUTHORITATIVE_PROJECT_ROOT="$PROJECT_ROOT" \
    ORCHESTRATOR_TEST_RUN_REEVALUATE_BODY=1 \
    bash "$ORCHESTRATOR_REPO/run.sh" --quiet --json

  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | jq -r '.ready_for_pr')" = "false" ]
  [ "$(printf '%s' "$output" | jq -r '.spec_reevaluation.failure_reason')" = "review_preflight_unstable" ]
  [ ! -e "$PROJECT_ROOT/review-ran.txt" ]
}

@test "run rejects final-review source files beneath symlinked parents" {
  local symlink_probe="$TEST_ROOT/symlink-probe" external_spec="$TEST_ROOT/external-spec"
  ln -s "$PROJECT_ROOT" "$symlink_probe" 2>/dev/null || skip "symlink creation is unavailable"
  [[ -L "$symlink_probe" ]] || skip "this platform does not represent the test path as a symbolic link"
  rm "$symlink_probe"
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"finish feature","description":"Create the final file.","status":"Ready","priority":"P1","size":"S"}
]}
JSON
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
case "${ORCHESTRATOR_EXECUTION_PHASE:-implement}" in
  implement)
    printf 'done\n' > done.txt
    mv "$G8LDFISH_TEST_CONFIG_ROOT/spec" "$G8LDFISH_TEST_EXTERNAL_SPEC"
    ln -s "$G8LDFISH_TEST_EXTERNAL_SPEC" "$G8LDFISH_TEST_CONFIG_ROOT/spec"
    ;;
  reevaluate)
    exit 98
    ;;
esac
SCRIPT

  run env \
    G8LDFISH_TEST_CONFIG_ROOT="$CONFIG_ROOT" \
    G8LDFISH_TEST_EXTERNAL_SPEC="$external_spec" \
    ORCHESTRATOR_TEST_RUN_REEVALUATE_BODY=1 \
    bash "$ORCHESTRATOR_REPO/run.sh" --quiet --json

  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | jq -r '.ready_for_pr')" = "false" ]
  [ "$(printf '%s' "$output" | jq -r '.spec_reevaluation.failure_reason')" = "reviewer_environment_unsafe" ]
}

@test "run rejects mutation of sealed final-review inputs" {
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"finish feature","description":"Create the final file.","status":"Ready","priority":"P1","size":"S"}
]}
JSON
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
case "${ORCHESTRATOR_EXECUTION_PHASE:-implement}" in
  implement)
    printf 'done\n' > done.txt
    ;;
  reevaluate)
    printf 'tampered\n' >> "$ORCHESTRATOR_RUN_DIR/input/spec.md"
    printf '{"status":"accomplished","goal_accomplished":true,"summary":"tampered review","why_not":[],"evidence":[],"pr_summary":"untrusted"}\n' > "$ORCHESTRATOR_REEVALUATION_JSON_FILE"
    ;;
esac
SCRIPT

  run env ORCHESTRATOR_TEST_RUN_REEVALUATE_BODY=1 bash "$ORCHESTRATOR_REPO/run.sh" --quiet --json

  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | jq -r '.ready_for_pr')" = "false" ]
  [ "$(printf '%s' "$output" | jq -r '.spec_reevaluation.failure_reason')" = "reviewer_environment_unsafe" ]
  [[ "$(printf '%s' "$output" | jq -r '.spec_reevaluation.attempts[0].infrastructure_error')" == *"sealed packet inputs or prompt"* ]]
}

@test "run revalidates standalone clone topology after final review" {
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"finish feature","description":"Create the final file.","status":"Ready","priority":"P1","size":"S"}
]}
JSON
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
case "${ORCHESTRATOR_EXECUTION_PHASE:-implement}" in
  implement)
    printf 'done\n' > done.txt
    ;;
  reevaluate)
    git worktree add --detach "$ORCHESTRATOR_RUN_DIR/temp/linked-checkout" HEAD >/dev/null
    printf '{"status":"accomplished","goal_accomplished":true,"summary":"topology changed","why_not":[],"evidence":[],"pr_summary":"untrusted"}\n' > "$ORCHESTRATOR_REEVALUATION_JSON_FILE"
    ;;
esac
SCRIPT

  run env ORCHESTRATOR_TEST_RUN_REEVALUATE_BODY=1 bash "$ORCHESTRATOR_REPO/run.sh" --quiet --json

  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | jq -r '.ready_for_pr')" = "false" ]
  [ "$(printf '%s' "$output" | jq -r '.spec_reevaluation.failure_reason')" = "reviewer_mutated_worktree" ]
  [[ "$(printf '%s' "$output" | jq -r '.spec_reevaluation.attempts[0].infrastructure_error')" == *"topology"* ]]
  [ ! -e "$ORCHESTRATOR_ROOT/worktrees/001/final-review-attempt-1" ]
}

@test "final-review checkout rejects tracked symbolic links before checkout" {
  local blob commit
  source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
  blob="$(printf 'outside-target' | git -C "$PROJECT_ROOT" hash-object -w --stdin)"
  git -C "$PROJECT_ROOT" update-index --add --cacheinfo "120000,$blob,linked-source"
  git -C "$PROJECT_ROOT" commit -m 'test: add tracked link entry' >/dev/null
  commit="$(git -C "$PROJECT_ROOT" rev-parse HEAD)"

  run _prepare_final_review_checkout 001 1 "$commit"

  [ "$status" -ne 0 ]
  [[ "$output" == *"cannot inspect tracked symbolic links or gitlinks safely"* ]]
  [ ! -e "$ORCHESTRATOR_ROOT/worktrees/001/final-review-attempt-1" ]
}

@test "final-review checkout rejects gitlinks before checkout" {
  local commit gitlink_target
  source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
  gitlink_target="$(git -C "$PROJECT_ROOT" rev-parse HEAD)"
  git -C "$PROJECT_ROOT" update-index --add --cacheinfo "160000,$gitlink_target,nested-repository"
  git -C "$PROJECT_ROOT" commit -m 'test: add gitlink entry' >/dev/null
  commit="$(git -C "$PROJECT_ROOT" rev-parse HEAD)"

  run _prepare_final_review_checkout 001 1 "$commit"

  [ "$status" -ne 0 ]
  [[ "$output" == *"cannot inspect tracked symbolic links or gitlinks safely"* ]]
  [ ! -e "$ORCHESTRATOR_ROOT/worktrees/001/final-review-attempt-1" ]
}

@test "final-review checkout ignores ambient Git templates hooks attributes and filters" {
  local hostile_home template attributes filter_script checkout commit
  source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
  hostile_home="$TEST_ROOT/hostile-home"
  template="$TEST_ROOT/hostile-template"
  attributes="$TEST_ROOT/hostile-attributes"
  filter_script="$TEST_ROOT/hostile-filter.sh"
  mkdir -p "$hostile_home" "$template/hooks"
  cat > "$template/hooks/post-checkout" <<SCRIPT
#!/usr/bin/env bash
printf 'ambient hook ran\n' > '$PROJECT_ROOT/ambient-hook-ran.txt'
SCRIPT
  chmod +x "$template/hooks/post-checkout"
  printf '*.txt filter=hostile\n' > "$attributes"
  cat > "$filter_script" <<SCRIPT
#!/usr/bin/env bash
printf 'ambient filter ran\n' > '$PROJECT_ROOT/ambient-filter-ran.txt'
cat
SCRIPT
  chmod +x "$filter_script"
  HOME="$hostile_home" git config --global init.templateDir "$template"
  HOME="$hostile_home" git config --global core.attributesFile "$attributes"
  HOME="$hostile_home" git config --global filter.hostile.smudge "$filter_script"
  printf 'filter probe\n' > "$PROJECT_ROOT/filter-probe.txt"
  git -C "$PROJECT_ROOT" add filter-probe.txt
  git -C "$PROJECT_ROOT" commit -m 'test: add filter probe' >/dev/null
  commit="$(git -C "$PROJECT_ROOT" rev-parse HEAD)"

  run env HOME="$hostile_home" ORCHESTRATOR_REPO="$ORCHESTRATOR_REPO" PROJECT_ROOT="$PROJECT_ROOT" ORCHESTRATOR_ROOT="$ORCHESTRATOR_ROOT" bash -c '
    set -euo pipefail
    source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
    _prepare_final_review_checkout 001 1 "$1"
  ' _ "$commit"

  [ "$status" -eq 0 ]
  checkout="$output"
  [ -d "$checkout/.git" ]
  [ ! -e "$PROJECT_ROOT/ambient-hook-ran.txt" ]
  [ ! -e "$PROJECT_ROOT/ambient-filter-ran.txt" ]
  [ "$(cat "$checkout/filter-probe.txt")" = "filter probe" ]
}

@test "finalized cleanup ignores serialized integration paths and removes only the run-owned worktree" {
  local first="$ORCHESTRATOR_ROOT/worktrees/001/integration"
  local second="$ORCHESTRATOR_ROOT/worktrees/002/integration"
  source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
  mkdir -p "$(dirname "$first")" "$(dirname "$second")" "$ORCHESTRATOR_ROOT/runs/001"
  git -C "$PROJECT_ROOT" branch g8ldfish_001
  git -C "$PROJECT_ROOT" branch g8ldfish_002
  git -C "$PROJECT_ROOT" worktree add "$first" g8ldfish_001 >/dev/null
  git -C "$PROJECT_ROOT" worktree add "$second" g8ldfish_002 >/dev/null
  jq -n \
    --arg branch g8ldfish_001 \
    --arg poisoned "$second" \
    '{integration_branch:$branch,integration_dir:$poisoned,integration_branch_established:true}' \
    > "$ORCHESTRATOR_ROOT/runs/001/run.json"

  run _cleanup_finalized_integration_git_state 001 true

  [ "$status" -eq 0 ]
  [ ! -e "$first" ]
  [ -d "$second" ]
  [ "$(git -C "$second" branch --show-current)" = "g8ldfish_002" ]
}

@test "run detects authoritative project escape and does not restore it" {
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"finish feature","description":"Create the final file.","status":"Ready","priority":"P1","size":"S"}
]}
JSON
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
case "${ORCHESTRATOR_EXECUTION_PHASE:-implement}" in
  implement)
    printf 'done\n' > done.txt
    ;;
  reevaluate)
    printf 'escaped mutation\n' > "$G8LDFISH_TEST_AUTHORITATIVE_PROJECT_ROOT/reviewer-escape.txt"
    printf '{"status":"accomplished","goal_accomplished":true,"summary":"escaped review","why_not":[],"evidence":[],"pr_summary":"untrusted"}\n' > "$ORCHESTRATOR_REEVALUATION_JSON_FILE"
    ;;
esac
SCRIPT

  run env \
    G8LDFISH_TEST_AUTHORITATIVE_PROJECT_ROOT="$PROJECT_ROOT" \
    ORCHESTRATOR_TEST_RUN_REEVALUATE_BODY=1 \
    bash "$ORCHESTRATOR_REPO/run.sh" --quiet --json

  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | jq -r '.ready_for_pr')" = "false" ]
  [ "$(printf '%s' "$output" | jq -r '.spec_reevaluation.failure_reason')" = "reviewer_cleanup_unconfirmed" ]
  [[ "$(printf '%s' "$output" | jq -r '.spec_reevaluation.attempts[0].infrastructure_error')" == *"did not restore authoritative files"* ]]
  [ "$(cat "$PROJECT_ROOT/reviewer-escape.txt")" = "escaped mutation" ]
  [ ! -e "$ORCHESTRATOR_ROOT/worktrees/001/final-review-attempt-1" ]
  [ ! -e "$ORCHESTRATOR_ROOT/runs/001/tmp/final-review/attempt-1" ]
}

@test "run detects canonical review input mutation after reviewer launch" {
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"finish feature","description":"Create the final file.","status":"Ready","priority":"P1","size":"S"}
]}
JSON
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
case "${ORCHESTRATOR_EXECUTION_PHASE:-implement}" in
  implement)
    printf 'done\n' > done.txt
    ;;
  reevaluate)
    printf 'reviewer changed canonical input\n' >> "$G8LDFISH_TEST_CANONICAL_SPEC"
    printf '{"status":"accomplished","goal_accomplished":true,"summary":"untrusted","why_not":[],"evidence":[],"pr_summary":"untrusted"}\n' > "$ORCHESTRATOR_REEVALUATION_JSON_FILE"
    ;;
esac
SCRIPT

  run env \
    G8LDFISH_TEST_CANONICAL_SPEC="$CONFIG_ROOT/spec/spec.md" \
    ORCHESTRATOR_TEST_RUN_REEVALUATE_BODY=1 \
    bash "$ORCHESTRATOR_REPO/run.sh" --verify low --quiet --json

  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | jq -r '.ready_for_pr')" = "false" ]
  [ "$(printf '%s' "$output" | jq -r '.spec_reevaluation.failure_reason')" = "reviewer_cleanup_unconfirmed" ]
  [[ "$(printf '%s' "$output" | jq -r '.spec_reevaluation.attempts[0].infrastructure_error')" == *"canonical spec, context, state, or synthesis"* ]]
  grep -q 'reviewer changed canonical input' "$CONFIG_ROOT/spec/spec.md"
}

@test "run keeps the final PR draft honest when the backlog is complete but the spec is still unmet" {
  mkdir -p "$CONFIG_ROOT/spec"
  cat > "$CONFIG_ROOT/spec/spec.md" <<'EOF'
# Product Spec

- Deliver the final branch by creating both `shell.txt` and `core.txt`.
EOF
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"partial feature","description":"Only build the shell path for now.","status":"Ready","priority":"P1","size":"S"}
]}
JSON
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
case "${ORCHESTRATOR_EXECUTION_PHASE:-implement}" in
  implement)
    printf 'shell\n' > shell.txt
    ;;
  reevaluate)
    test -f shell.txt
    if [[ -f core.txt ]]; then
      exit 1
    fi
    cat <<'JSON' > "$ORCHESTRATOR_REEVALUATION_JSON_FILE"
{
  "status": "partially_accomplished",
  "goal_accomplished": false,
  "summary": "The branch includes the shell work, but the core capability from the spec is still missing.",
  "why_not": ["core.txt is still missing, so the main product goal is not complete."],
  "evidence": ["shell.txt exists on the rolled-up branch.", "core.txt does not exist yet."],
  "pr_summary": "This branch rolls up meaningful progress, but it still does not meet the full spec because the core artifact is missing."
}
JSON
    cat <<'EOF' > "$ORCHESTRATOR_REEVALUATION_REPORT_FILE"
# Spec Reevaluation

## Outcome

- Status: partially_accomplished
- Goal accomplished: false
- Summary: The branch includes the shell work, but the core capability from the spec is still missing.

## Evidence

- shell.txt exists on the rolled-up branch.
- core.txt does not exist yet.

## Remaining Gaps

- core.txt is still missing, so the main product goal is not complete.

## PR Summary

This branch rolls up meaningful progress, but it still does not meet the full spec because the core artifact is missing.
EOF
    ;;
esac
SCRIPT

  run env ORCHESTRATOR_TEST_RUN_REEVALUATE_BODY=1 bash "$ORCHESTRATOR_REPO/run.sh"
  [ "$status" -eq 0 ]
  [ "$(jq -r '.status' "$ORCHESTRATOR_ROOT/runs/001/summary.json")" = "completed" ]
  [ "$(jq -r '.spec_reevaluation.status' "$ORCHESTRATOR_ROOT/runs/001/summary.json")" = "partially_accomplished" ]
  [ "$(jq -r '.spec_reevaluation.goal_accomplished' "$ORCHESTRATOR_ROOT/runs/001/summary.json")" = "false" ]
  [ "$(jq -r '.spec_reevaluation.pr_summary' "$ORCHESTRATOR_ROOT/runs/001/summary.json")" = "This branch rolls up meaningful progress, but it still does not meet the full spec because the core artifact is missing." ]
  [[ "$output" == *"Final review found remaining product or proof work"* ]]
  [[ "$output" == *".g8ldfish/internal/orchestrator/runs/001/pr-message.md"* ]]
  [[ "$output" != *"This branch rolls up meaningful progress, but it still does not meet the full spec"* ]]
  [[ "$output" != *"$ORCHESTRATOR_ROOT/runs/001/pr-message.md"* ]]
  grep -q 'core.txt is still missing' "$ORCHESTRATOR_ROOT/runs/001/pr-message.md"
  grep -q 'This branch rolls up meaningful progress, but it still does not meet the full spec' "$ORCHESTRATOR_ROOT/runs/001/pr-message.md"
}

@test "run falls back to manual review when the recovery assessment artifact is invalid" {
  mkdir -p "$CONFIG_ROOT/spec"
  cat > "$CONFIG_ROOT/spec/spec.md" <<'EOF'
# Product Spec

- Deliver the final branch by creating both `shell.txt` and `core.txt`.
EOF
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"partial feature","description":"Only build the shell path for now.","status":"Ready","priority":"P1","size":"S"}
]}
JSON
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
case "${ORCHESTRATOR_EXECUTION_PHASE:-implement}" in
  implement)
    printf 'shell\n' > shell.txt
    ;;
  reevaluate)
    cat <<'JSON' > "$ORCHESTRATOR_REEVALUATION_JSON_FILE"
{
  "status": "partially_accomplished",
  "goal_accomplished": false,
  "summary": "The shell path landed, but the core artifact is still missing.",
  "why_not": ["core.txt is still missing."],
  "evidence": ["shell.txt exists on the rolled-up branch.", "core.txt does not exist yet."],
  "pr_summary": "The spec is still unmet."
}
JSON
    ;;
  recover)
    printf 'not valid json\n' > "$ORCHESTRATOR_RECOVERY_ASSESSMENT_JSON_FILE"
    ;;
esac
SCRIPT

  run env ORCHESTRATOR_TEST_RUN_REEVALUATE_BODY=1 ORCHESTRATOR_TEST_RUN_RECOVER_BODY=1 bash "$ORCHESTRATOR_REPO/run.sh" --quiet --json
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | jq -r '.recovery.status')" = "manual_review_required" ]
  [ "$(printf '%s' "$output" | jq -r '.ready_for_pr')" = "false" ]
  [ ! -d "$ORCHESTRATOR_ROOT/runs/002" ]
  [ "$(jq -r '.status' "$ORCHESTRATOR_ROOT/runs/001/recovery-assessment.json")" = "manual_review_required" ]
}

@test "run holds dependent ticket until prerequisite succeeds" {
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"base","description":"one","status":"Ready","priority":"P1","size":"S"},
  {"id":2,"title":"dependent","description":"two","status":"Ready","priority":"P1","size":"S","dependencies":[1]}
]}
JSON
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
printf '%s\n' "$ORCHESTRATOR_TICKET_ID" > "ticket-${ORCHESTRATOR_TICKET_ID}.txt"
SCRIPT

  run bash "$ORCHESTRATOR_REPO/run.sh" --quiet --json
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | jq -r '.processed | length')" -eq 2 ]
}

@test "run integrates complete local work when only target-runtime proof is unavailable" {
  local target_runtime
  target_runtime="$(non_host_runtime)"
  write_backlog <<JSON
{"tickets":[
  {"id":1,"title":"prove external runtime behavior","description":"## Ticket Context\nValidate behavior on a runtime that is not available on the g8ldfish host.\n\n## Verification Contract\n- Completion Mode: target_runtime_required\n- Target Runtime: ${target_runtime}\n- Required Proof:\n  - Prove the behavior on a real ${target_runtime} runtime.\n- Disallowed Substitutions:\n  - scripted replay","status":"Ready","priority":"P0","size":"S","disciplines":["Core"]}
]}
JSON
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
printf 'implemented without target proof\n' > target-runtime.txt
cat <<'JSON' > "$ORCHESTRATOR_COMPLETION_REPORT_FILE"
{
  "verdict": "blocked",
  "acceptance": [
    {"criterion": "Validate behavior on an unavailable runtime.", "status": "passed", "evidence": "Local implementation was completed."}
  ],
  "proof": [
    {"requirement": "Prove the behavior on the target runtime.", "status": "not_run", "evidence": "Target runtime is not available on this host."}
  ],
  "remaining_gaps": [],
  "requires_manual_follow_up": false,
  "phases": {
    "implementation": "complete",
    "local_verification": "passed",
    "proof": "blocked",
    "cleanup": "complete"
  },
  "block_classification": "host_mismatch"
}
JSON
SCRIPT

  run bash "$ORCHESTRATOR_REPO/run.sh" --quiet --json
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | jq -r '.status')" = "completed_pending_proof" ]
  [ "$(printf '%s' "$output" | jq -r '.pending_proof | join(",")')" = "1" ]
  [ "$(printf '%s' "$output" | jq -r '.blocked | join(",")')" = "" ]
  [ "$(printf '%s' "$output" | jq -r '.ready_for_pr')" = "false" ]
  [ "$(printf '%s' "$output" | jq -r '.spec_reevaluation.status')" = "not_run" ]
  [ "$(jq -r '.reason' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "target_runtime_verification_missing" ]
  [ "$(jq -r '.status' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "blocked" ]
  [ "$(jq -r '.proof_status' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "pending_target_runtime" ]
  [ "$(jq -r '.pending_proof' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "true" ]
  [ "$(jq -r '.recommended_next_step' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "manual_target_proof" ]
  [ "$(adapter_ticket_field 1 status)" = "Done" ]
}

@test "run treats the current host runtime as the initial available proof runtime for target-runtime tickets" {
  local target_runtime
  target_runtime="$(current_host_runtime)"
  write_backlog <<JSON
{"tickets":[
  {"id":1,"title":"prove host runtime behavior","description":"## Ticket Context\nValidate the real host-runtime behavior.\n\n## Acceptance Criteria\n- The proof runs on the g8ldfish host runtime.\n- The proof is captured honestly.\n\n## Local Verification\n- Run the proof flow on the g8ldfish host runtime.\n\n## Verification Contract\n- Completion Mode: target_runtime_required\n- Target Runtime: ${target_runtime}\n- Required Proof:\n  - Prove the behavior on a real ${target_runtime} runtime.\n- Disallowed Substitutions:\n  - scripted replay","status":"Ready","priority":"P0","size":"S","disciplines":["Core"]}
]}
JSON
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
printf 'host-runtime proof ran\n' > host-runtime-proof.txt
cat <<'JSON' > "$ORCHESTRATOR_COMPLETION_REPORT_FILE"
{
  "verdict": "complete",
  "acceptance": [
    {"criterion": "The proof runs on the g8ldfish host runtime.", "status": "passed", "evidence": "host-runtime-proof.txt created by the worker."},
    {"criterion": "The proof is captured honestly.", "status": "passed", "evidence": "Completion report records passed host-runtime proof."}
  ],
  "proof": [
    {"requirement": "Prove the behavior on a real host runtime.", "status": "passed", "evidence": "Target-runtime proof completed successfully on the g8ldfish host runtime."}
  ],
  "remaining_gaps": [],
  "requires_manual_follow_up": false,
  "phases": {
    "implementation": "complete",
    "local_verification": "passed",
    "proof": "passed",
    "cleanup": "complete"
  }
}
JSON
SCRIPT

  run bash "$ORCHESTRATOR_REPO/run.sh" --quiet --json
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | jq -r '.status')" = "completed" ]
  [ "$(printf '%s' "$output" | jq -r '.processed | join(",")')" = "1" ]
  [ "$(jq -r '.status' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "success" ]
  [ "$(jq -r '.proof_status' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "passed" ]
  [ "$(adapter_ticket_field 1 status)" = "Done" ]
}

@test "worker failure does not poison sibling workers" {
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"good","description":"one","status":"Ready","priority":"P1","size":"S"},
  {"id":2,"title":"bad","description":"two","status":"Ready","priority":"P1","size":"S"}
]}
JSON
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
if [[ "$ORCHESTRATOR_TICKET_ID" == "2" ]]; then
  exit 1
fi
printf 'ok\n' >> app.txt
SCRIPT

  run bash "$ORCHESTRATOR_REPO/run.sh" --quiet --json
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | jq -r '.status')" = "partial_failure" ]
  [ "$(printf '%s' "$output" | jq -r '.processed | length')" -eq 1 ]
  [ "$(printf '%s' "$output" | jq -r '.failed | length')" -eq 1 ]
  [ "$(printf '%s' "$output" | jq -r '.spec_reevaluation.status')" = "not_run" ]
}

@test "run fails closed when the completion report says work is incomplete" {
  cat >> "$CONFIG_FILE" <<'EOF'
MAX_FAILURES=1
EOF
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"incomplete proof","description":"## Ticket Context\nImplement the feature honestly.\n","status":"Ready","priority":"P1","size":"S","disciplines":["Core"]}
]}
JSON
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
printf 'candidate change\n' >> app.txt
cat <<'JSON' > "$ORCHESTRATOR_COMPLETION_REPORT_FILE"
{
  "verdict": "incomplete",
  "acceptance": [
    {"criterion": "Feature works end to end", "status": "not_run", "evidence": "Did not verify the final path."}
  ],
  "proof": [],
  "remaining_gaps": ["Need a real end-to-end check."],
  "requires_manual_follow_up": true
}
JSON
SCRIPT

  run bash "$ORCHESTRATOR_REPO/run.sh" --quiet --json
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | jq -r '.status')" = "partial_failure" ]
  [ "$(jq -r '.reason' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "acceptance_incomplete" ]
  [ "$(jq -r '.completion_verdict' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "incomplete" ]
  [ "$(jq -r '.tickets["1"].completion_verdict' "$ORCHESTRATOR_ROOT/runs/001/state.json")" = "incomplete" ]
  [ "$(jq -r '.recommended_next_step' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "repair_then_retry" ]
  [ "$(jq -r '.evidence.automated_repair_exhausted' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "true" ]
  [ "$(adapter_ticket_field 1 status)" = "Backlog" ]
}

@test "run allows non-blocking remaining gaps on otherwise complete tickets" {
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"complete with caveat","description":"## Ticket Context\nImplement the feature honestly.\n","status":"Ready","priority":"P1","size":"S","disciplines":["Core"]}
]}
JSON
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
printf 'candidate change\n' >> app.txt
cat <<'JSON' > "$ORCHESTRATOR_COMPLETION_REPORT_FILE"
{
  "verdict": "complete",
  "acceptance": [
    {"criterion": "Feature works end to end", "status": "passed", "evidence": "Verified in the target flow."}
  ],
  "proof": [],
  "remaining_gaps": ["The legacy helper snapshot is still noisy, but the authoritative artifact is the new report stream."],
  "requires_manual_follow_up": false,
  "phases": {
    "implementation": "complete",
    "local_verification": "passed",
    "proof": "not_run",
    "cleanup": "complete"
  }
}
JSON
SCRIPT

  run bash "$ORCHESTRATOR_REPO/run.sh" --quiet --json
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | jq -r '.status')" = "completed" ]
  [ "$(jq -r '.status' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "success" ]
  [ "$(jq -r '.completion_verdict' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "complete" ]
  [ "$(jq -r '.completion_report.remaining_gaps[0]' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "The legacy helper snapshot is still noisy, but the authoritative artifact is the new report stream." ]
}

@test "run treats verified complete no-op work as already satisfied" {
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"already covered by previous ticket","description":"## Ticket Context\nVerify behavior that earlier integrated work already provides.\n","status":"Ready","priority":"P1","size":"S","disciplines":["Core"]}
]}
JSON
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
cat <<'JSON' > "$ORCHESTRATOR_COMPLETION_REPORT_FILE"
{
  "verdict": "complete",
  "acceptance": [
    {"criterion": "Existing behavior satisfies this ticket", "status": "passed", "evidence": "Inspected and verified the current integration branch."}
  ],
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
SCRIPT

  run bash "$ORCHESTRATOR_REPO/run.sh" --quiet --json
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | jq -r '.status')" = "completed" ]
  [ "$(jq -r '.status' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "success" ]
  [ "$(jq -r '.reason' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "already_satisfied" ]
  [ "$(jq -r '.already_satisfied' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "true" ]
  [ "$(jq -r '.commit_sha' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "" ]
  [ "$(jq -r '.candidate_sha' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "$(git -C "$PROJECT_ROOT" rev-parse HEAD)" ]
  [ "$(jq -r '.tickets["1"].phase' "$ORCHESTRATOR_ROOT/runs/001/state.json")" = "completed" ]
  [ "$(adapter_ticket_field 1 status)" = "Done" ]
  adapter_ticket_comments_text 1 | grep -F "Already satisfied by g8ldfish_001 during run 001"
}

@test "run integrates a clean worker branch when the agent committed its own changes" {
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"agent committed candidate","description":"## Ticket Context\nCommit the completed implementation before returning.\n","status":"Ready","priority":"P1","size":"S","disciplines":["Core"]}
]}
JSON
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
printf 'agent committed work\n' > agent-committed.txt
git add agent-committed.txt
git commit -m 'agent: committed ticket work' >/dev/null
git rev-parse HEAD > "$TEST_ROOT/agent-committed-head.txt"
cat <<'JSON' > "$ORCHESTRATOR_COMPLETION_REPORT_FILE"
{
  "verdict": "complete",
  "acceptance": [
    {"criterion": "Agent-created commit contains the implementation", "status": "passed", "evidence": "agent-committed.txt was committed before the worker returned."}
  ],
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
SCRIPT

  run bash "$ORCHESTRATOR_REPO/run.sh" --quiet --json
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | jq -r '.status')" = "completed" ]
  [ "$(jq -r '.status' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "success" ]
  [ "$(jq -r '.reason' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" != "already_satisfied" ]
  [ "$(jq -r '.commit_sha' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "$(cat "$TEST_ROOT/agent-committed-head.txt")" ]
  [ -n "$(jq -r '.integrated_commit_sha // empty' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" ]
  [ "$(jq -r '.integration_branch' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "g8ldfish_001" ]
  git -C "$PROJECT_ROOT" merge-base --is-ancestor "$(jq -r '.assigned_base_sha' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" "$(jq -r '.commit_sha' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")"
  [ "$(git -C "$PROJECT_ROOT" show g8ldfish_001:agent-committed.txt)" = "agent committed work" ]
  [ -z "$(find "$ORCHESTRATOR_ROOT/runtime/processes" -maxdepth 1 -type f -name '*.json' -print -quit)" ]
}

@test "run summary stays pending-proof while downstream tickets can build on integrated work" {
  local target_runtime
  target_runtime="$(non_host_runtime)"
  write_backlog <<JSON
{"tickets":[
  {"id":1,"title":"prove external runtime behavior","description":"## Ticket Context\nValidate behavior on a runtime that is not available on the g8ldfish host.\n\n## Verification Contract\n- Completion Mode: target_runtime_required\n- Target Runtime: ${target_runtime}\n- Required Proof:\n  - Prove the behavior on a real ${target_runtime} runtime.\n- Disallowed Substitutions:\n  - scripted replay","status":"Ready","priority":"P0","size":"S","disciplines":["Core"]},
  {"id":2,"title":"package bundle","description":"Package the tool after proof succeeds.","status":"Ready","priority":"P1","size":"S","disciplines":["Architecture"],"dependencies":[1]}
]}
JSON
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
case "$ORCHESTRATOR_TICKET_ID" in
  1)
    printf 'implemented without target proof\n' > target-runtime.txt
    cat <<'JSON' > "$ORCHESTRATOR_COMPLETION_REPORT_FILE"
{
  "verdict": "blocked",
  "acceptance": [
    {"criterion": "Validate behavior on an unavailable runtime.", "status": "passed", "evidence": "Local implementation was completed."}
  ],
  "proof": [
    {"requirement": "Prove the behavior on the target runtime.", "status": "not_run", "evidence": "Target runtime is not available on this host."}
  ],
  "remaining_gaps": [],
  "requires_manual_follow_up": false,
  "phases": {
    "implementation": "complete",
    "local_verification": "passed",
    "proof": "blocked",
    "cleanup": "complete"
  },
  "block_classification": "host_mismatch"
}
JSON
    ;;
  2)
    test -f target-runtime.txt
    printf 'packaged\n' > package.txt
    ;;
esac
SCRIPT

  run bash "$ORCHESTRATOR_REPO/run.sh" --quiet --json
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | jq -r '.status')" = "completed_pending_proof" ]
  [ "$(printf '%s' "$output" | jq -r '.backlog_complete')" = "true" ]
  [ "$(printf '%s' "$output" | jq -r '.processed | join(",")')" = "1,2" ]
  [ "$(printf '%s' "$output" | jq -r '.pending_proof | join(",")')" = "1" ]
  [ "$(printf '%s' "$output" | jq -r '.ready_for_pr')" = "false" ]
  [ "$(jq -r '.tickets["2"].phase' "$ORCHESTRATOR_ROOT/runs/001/state.json")" = "completed" ]
}

@test "run rejects empty ticket selectors before creating a run" {
  run bash "$ORCHESTRATOR_REPO/run.sh" --tickets ', ,' --quiet --json
  [ "$status" -ne 0 ]
  [[ "$output" == *--tickets* ]]
  [ ! -e "$ORCHESTRATOR_ROOT/runs/001" ]
}

@test "resume latest keeps an empty cohort empty when work becomes ready" {
  write_backlog <<'JSON'
{"tickets":[{"id":1,"title":"later","description":"wait","status":"Backlog","priority":"P1","size":"S"}]}
JSON
  run bash "$ORCHESTRATOR_REPO/run.sh" --quiet --json
  [ "$status" -eq 0 ]
  write_backlog <<'JSON'
{"tickets":[{"id":1,"title":"later","description":"wait","status":"Ready","priority":"P1","size":"S"}]}
JSON
  run bash "$ORCHESTRATOR_REPO/resume.sh" latest --quiet --json
  [ "$status" -eq 0 ]
  printf '%s' "$output" | jq -e '.status == "no_ready_tickets" and .processed == []'
  [ "$(adapter_ticket_field 1 status)" = Ready ]
  [ -z "$(adapter_ticket_comments_text 1)" ]
  jq -e '.ticket_ids == []' "$ORCHESTRATOR_ROOT/runs/001/ticket-cohort.json"
}

@test "run tickets limits execution to selected ids" {
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"one","description":"one","status":"Ready","priority":"P1","size":"S"},
  {"id":2,"title":"two","description":"two","status":"Ready","priority":"P1","size":"S"}
]}
JSON
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
printf '%s\n' "$ORCHESTRATOR_TICKET_ID" >> app.txt
SCRIPT

  run bash "$ORCHESTRATOR_REPO/run.sh" --quiet --json --tickets 2
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | jq -r '.processed | join(",")')" = "2" ]
}

@test "run tickets fails before creating a run when selected dependencies are missing" {
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"dependency","description":"one","status":"Ready","priority":"P1","size":"S"},
  {"id":2,"title":"selected","description":"two","status":"Ready","priority":"P1","size":"S","dependencies":[1]}
]}
JSON

  run bash "$ORCHESTRATOR_REPO/run.sh" --quiet --json --tickets 2
  [ "$status" -ne 0 ]
  [[ "$output" == *"Selected tickets have unmet dependencies"* ]]
  [[ "$output" == *"ticket #2 missing dependencies: 1"* ]]
  [ ! -d "$ORCHESTRATOR_ROOT/runs/001" ]
}

@test "run creates a fresh run when no run id is supplied" {
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"one","description":"one","status":"Ready","priority":"P1","size":"S"},
  {"id":2,"title":"two","description":"two","status":"Ready","priority":"P1","size":"S"}
]}
JSON
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
printf '%s\n' "$ORCHESTRATOR_TICKET_ID" >> app.txt
SCRIPT

  run bash "$ORCHESTRATOR_REPO/run.sh" --quiet --json --tickets 1
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | jq -r '.run_id')" = "001" ]
  [ "$(printf '%s' "$output" | jq -r '.status')" = "active" ]
  [ "$(printf '%s' "$output" | jq -r '.backlog_complete')" = "false" ]

  run bash "$ORCHESTRATOR_REPO/run.sh" --quiet --json
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | jq -r '.run_id')" = "002" ]
  [ "$(printf '%s' "$output" | jq -r '.status')" = "completed" ]
  [ "$(printf '%s' "$output" | jq -r '.backlog_complete')" = "true" ]
  [ "$(printf '%s' "$output" | jq -r '.processed | join(",")')" = "2" ]
  [ "$(printf '%s' "$output" | jq -r '.integration_branch')" = "g8ldfish_002" ]
  grep -q '^BASE_BRANCH=main$' "$CONFIG_FILE"
}

@test "run creates the next fresh run after archived failed runs" {
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"one","description":"one","status":"Ready","priority":"P1","size":"S"}
]}
JSON
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
printf '%s\n' "$ORCHESTRATOR_TICKET_ID" >> app.txt
SCRIPT
  mkdir -p "$ORCHESTRATOR_ROOT/failed-runs/001-20260428-120000/run"
  mkdir -p "$ORCHESTRATOR_ROOT/failed-runs/002-20260428-121000/run"

  run bash "$ORCHESTRATOR_REPO/run.sh" --quiet --json
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | jq -r '.run_id')" = "003" ]
  [ -d "$ORCHESTRATOR_ROOT/runs/003" ]
  [ ! -d "$ORCHESTRATOR_ROOT/runs/001" ]
}

@test "resume latest preserves the recorded cohort and ignores unrelated ready work" {
  local integration_dir source_sha
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"one","description":"one","status":"Ready","priority":"P1","size":"S"},
  {"id":2,"title":"two","description":"two","status":"Ready","priority":"P1","size":"S"}
]}
JSON
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
if [[ "$ORCHESTRATOR_TICKET_ID" == '2' ]]; then
  grep -q '^1$' app.txt || {
    printf 'resume lost ticket 1 integration state\n' >&2
    exit 44
  }
fi
printf '%s\n' "$ORCHESTRATOR_TICKET_ID" >> app.txt
SCRIPT

  run bash "$ORCHESTRATOR_REPO/run.sh" --quiet --json --tickets 1
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | jq -r '.run_id')" = "001" ]
  integration_dir="$(jq -r '.integration_dir' "$ORCHESTRATOR_ROOT/runs/001/run.json")"
  source_sha="$(git -C "$PROJECT_ROOT" rev-parse g8ldfish_001)"

  run bash "$ORCHESTRATOR_REPO/resume.sh" latest --quiet --json
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | jq -r '.run_id')" = "001" ]
  [ "$(printf '%s' "$output" | jq -r '.status')" = "no_ready_tickets" ]
  [ "$(printf '%s' "$output" | jq -r '.integration_branch')" = "g8ldfish_001" ]
  [ "$(jq -r '.integration_dir' "$ORCHESTRATOR_ROOT/runs/001/run.json")" = "$integration_dir" ]
  git -C "$PROJECT_ROOT" merge-base --is-ancestor "$source_sha" g8ldfish_001
  [ -z "$(git -C "$PROJECT_ROOT" branch --list g8ldfish_002)" ]
}

@test "resume numeric id resumes the normalized existing run" {
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"one","description":"one","status":"Ready","priority":"P1","size":"S"},
  {"id":2,"title":"two","description":"two","status":"Ready","priority":"P1","size":"S"}
]}
JSON
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
printf '%s\n' "$ORCHESTRATOR_TICKET_ID" >> app.txt
SCRIPT

  run bash "$ORCHESTRATOR_REPO/run.sh" --quiet --json --tickets 1
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | jq -r '.run_id')" = "001" ]

  run bash "$ORCHESTRATOR_REPO/resume.sh" 1 --quiet --json
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | jq -r '.run_id')" = "001" ]
}

@test "run positional latest points users to resume" {
  run bash "$ORCHESTRATOR_REPO/run.sh" latest --json
  [ "$status" -ne 0 ]
  [[ "$output" == *"Run ids are resumed with g8ldfish resume [latest|RUN_ID]"* ]]
}

@test "run numeric positional points users to resume" {
  run bash "$ORCHESTRATOR_REPO/run.sh" 1 --json
  [ "$status" -ne 0 ]
  [[ "$output" == *"Run ids are resumed with g8ldfish resume [latest|RUN_ID]"* ]]
}

@test "run unknown positional fails instead of treating it as a project path" {
  run bash "$ORCHESTRATOR_REPO/run.sh" banana --json
  [ "$status" -ne 0 ]
  [[ "$output" == *"Run ids are resumed with g8ldfish resume [latest|RUN_ID]"* ]]
}

@test "resume missing numeric id fails without creating it" {
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"one","description":"one","status":"Ready","priority":"P1","size":"S"}
]}
JSON

  run bash "$ORCHESTRATOR_REPO/resume.sh" 12 --quiet --json
  [ "$status" -ne 0 ]
  [[ "$output" == *"Run 012 is missing run metadata"* ]]
  [ ! -d "$ORCHESTRATOR_ROOT/runs/012" ]
}

@test "run rejects removed project and maxparallel flags" {
  run bash "$ORCHESTRATOR_REPO/run.sh" --project "$PROJECT_ROOT" --json
  [ "$status" -ne 0 ]
  [[ "$output" == *"Unknown option for run: --project"* ]]

  run bash "$ORCHESTRATOR_REPO/run.sh" --maxparallel 1 --json
  [ "$status" -ne 0 ]
  [[ "$output" == *"Unknown option for run: --maxparallel"* ]]
}

@test "run rejects unknown options as options" {
  run bash "$ORCHESTRATOR_REPO/run.sh" --unknown --json

  [ "$status" -ne 0 ]
  [[ "$output" == *"Unknown option for run: --unknown"* ]]
  [[ "$output" != *"Run ids are resumed"* ]]
}

@test "run enforces parallel range" {
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"one","description":"one","status":"Ready","priority":"P1","size":"S"}
]}
JSON

  run bash "$ORCHESTRATOR_REPO/run.sh" --quiet --parallel 0 --json
  [ "$status" -ne 0 ]
  [[ "$output" == *"Invalid parallel value: 0. Use a number from 1 to 5."* ]]

  run bash "$ORCHESTRATOR_REPO/run.sh" --quiet --parallel 6 --json
  [ "$status" -ne 0 ]
  [[ "$output" == *"Invalid parallel value: 6. Use a number from 1 to 5."* ]]
}

@test "resume rejects parallel overrides without revoking existing run readiness" {
  mkdir -p "$ORCHESTRATOR_ROOT/runs/001"
  cat > "$ORCHESTRATOR_ROOT/runs/001/state.json" <<'JSON'
{"run_id":"001","ready_for_pr":true,"run_verification":{"spec_reevaluation":{"status":"accomplished"}}}
JSON
  cp "$ORCHESTRATOR_ROOT/runs/001/state.json" "$TEST_ROOT/state-before.json"

  run bash "$ORCHESTRATOR_REPO/resume.sh" 1 --quiet --parallel 0 --json

  [ "$status" -ne 0 ]
  [[ "$output" == *"Unknown option for resume: --parallel"* ]]
  cmp "$TEST_ROOT/state-before.json" "$ORCHESTRATOR_ROOT/runs/001/state.json"
}

@test "run starts a fresh run after the previous run is finalized" {
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"first","description":"one","status":"Ready","priority":"P1","size":"S"}
]}
JSON
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
printf 'ok\n' >> app.txt
SCRIPT

  run bash "$ORCHESTRATOR_REPO/run.sh" --quiet --json
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | jq -r '.run_id')" = "001" ]
  [ "$(printf '%s' "$output" | jq -r '.backlog_complete')" = "true" ]

  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"first","description":"one","status":"Done","priority":"P1","size":"S"},
  {"id":2,"title":"second","description":"two","status":"Ready","priority":"P1","size":"S"}
]}
JSON

  run bash "$ORCHESTRATOR_REPO/run.sh" --quiet --json
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | jq -r '.run_id')" = "002" ]
  [ "$(printf '%s' "$output" | jq -r '.integration_branch')" = "g8ldfish_002" ]
}

@test "run prefers the local BASE_BRANCH over a stale remote-tracking ref" {
  cat > "$CONFIG_FILE" <<EOF
ADAPTER=stub
BASE_BRANCH=worker_dev
BASE_REMOTE=origin
VERIFY_CMD="test -f app.txt"
CODING_AGENT_DEFAULT=stub
EOF
  git -C "$PROJECT_ROOT" checkout -b worker_dev > /dev/null
  printf 'local merged dev
' > "$PROJECT_ROOT/local-only.txt"
  git -C "$PROJECT_ROOT" add local-only.txt
  git -C "$PROJECT_ROOT" commit -m 'local merged dev' > /dev/null
  git -C "$PROJECT_ROOT" update-ref refs/remotes/origin/worker_dev "$(git -C "$PROJECT_ROOT" rev-parse main)"

  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"local base","description":"Build from the merged local base branch.","status":"Ready","priority":"P1","size":"S"}
]}
JSON
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
test -f local-only.txt
printf 'ok\n' >> app.txt
SCRIPT

  run bash "$ORCHESTRATOR_REPO/run.sh" --quiet --json
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | jq -r '.status')" = "completed" ]
  [ "$(git -C "$PROJECT_ROOT" show g8ldfish_001:local-only.txt)" = "local merged dev" ]
}

@test "run uses G8LDFISH_BRANCH as the integration branch prefix" {
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"integration branch","description":"Use the configured integration branch.","status":"Ready","priority":"P1","size":"S"}
]}
JSON
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
printf 'ok\n' >> app.txt
SCRIPT

  run bash "$ORCHESTRATOR_REPO/run.sh" --quiet --json
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | jq -r '.integration_branch')" = "g8ldfish_001" ]
  grep -q '^BASE_BRANCH=main$' "$CONFIG_FILE"
}

@test "run uses selected adapter worker context in prompt" {
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"adapter prompt","description":"Validate adapter context.","status":"Ready","priority":"P1","size":"S"}
]}
JSON
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
grep -q 'Selected adapter: `stub`' "$ORCHESTRATOR_PROMPT_FILE"
grep -q 'Stub adapter context for g8ldfish core tests.' "$ORCHESTRATOR_PROMPT_FILE"
printf 'ok\n' > ticket.txt
SCRIPT

  run bash "$ORCHESTRATOR_REPO/run.sh" --quiet --json
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | jq -r '.status')" = "completed" ]
}

@test "run routes coding-agent workers by exact ticket discipline" {
  mkdir -p "$ORCHESTRATOR_CODING_AGENT_ADAPTER_ROOT/claude"
  cat > "$ORCHESTRATOR_CODING_AGENT_ADAPTER_ROOT/claude/adapter.sh" <<'SCRIPT'
#!/usr/bin/env bash
set -euo pipefail

if [[ "${ORCHESTRATOR_LAUNCHER_SELF_TEST:-0}" == "1" ]]; then
  printf '{"managed":false,"json_stream":false,"session_resume":false,"read_only_containment":true,"read_only_containment_kind":"test_fixture"}\n'
  exit 0
fi

exec env G8LDFISH_TEST_ROUTED_ADAPTER=claude "${G8LDFISH_TEST_REVIEW_WORKER_PATH:?missing external test worker}"
SCRIPT
  chmod +x "$ORCHESTRATOR_CODING_AGENT_ADAPTER_ROOT/claude/adapter.sh"
  cat >> "$CONFIG_FILE" <<'EOF'
CODING_AGENT_MODEL_DEFAULT=base-model
CODING_AGENT_FOR_FRONTEND=claude
CODING_AGENT_MODEL_FOR_FRONTEND=sonnet
CODING_AGENT_FOR_DOCS=claude
EOF
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"frontend","description":"Build UI.","status":"Ready","priority":"P1","size":"S","disciplines":["Frontend"]},
  {"id":2,"title":"core","description":"Build core.","status":"Ready","priority":"P1","size":"S","disciplines":["Core"]},
  {"id":3,"title":"ui alias should not match","description":"Build another UI thing.","status":"Ready","priority":"P1","size":"S","disciplines":["UI"]},
  {"id":4,"title":"docs routed no model","description":"Build docs.","status":"Ready","priority":"P1","size":"S","disciplines":["Docs"]}
]}
JSON
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
printf '%s:%s:%s:%s\n' "$ORCHESTRATOR_TICKET_ID" "$ORCHESTRATOR_CODING_AGENT" "${ORCHESTRATOR_CODING_AGENT_MODEL:-}" "${G8LDFISH_TEST_ROUTED_ADAPTER:-stub}" >> "$TEST_ROOT/routing.log"
printf 'ok-%s\n' "$ORCHESTRATOR_TICKET_ID" >> app.txt
SCRIPT

  run bash "$ORCHESTRATOR_REPO/run.sh" --quiet --json
  [ "$status" -eq 0 ]
  grep -q '^1:claude:sonnet:claude$' "$TEST_ROOT/routing.log"
  grep -q '^2:stub:base-model:stub$' "$TEST_ROOT/routing.log"
  grep -q '^3:stub:base-model:stub$' "$TEST_ROOT/routing.log"
  grep -q '^4:claude::claude$' "$TEST_ROOT/routing.log"
  [ "$(jq -r '.evidence.coding_agent' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "claude" ]
  [ "$(jq -r '.evidence.coding_agent_model' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "sonnet" ]
}

@test "run routes run-level reevaluation through orchestrator coding-agent override" {
  mkdir -p "$ORCHESTRATOR_CODING_AGENT_ADAPTER_ROOT/claude"
  cat > "$ORCHESTRATOR_CODING_AGENT_ADAPTER_ROOT/claude/adapter.sh" <<'SCRIPT'
#!/usr/bin/env bash
set -euo pipefail

if [[ "${ORCHESTRATOR_LAUNCHER_SELF_TEST:-0}" == "1" ]]; then
  printf '{"managed":false,"json_stream":false,"session_resume":false,"read_only_containment":true,"read_only_containment_kind":"test_fixture"}\n'
  exit 0
fi

printf '%s:%s:%s\n' "${ORCHESTRATOR_EXECUTION_PHASE:-implement}" "${ORCHESTRATOR_CODING_AGENT:-}" "${ORCHESTRATOR_CODING_AGENT_MODEL:-}" >> "$TEST_ROOT/orchestrator-routing.log"
exec env G8LDFISH_TEST_ROUTED_ADAPTER=claude "${G8LDFISH_TEST_REVIEW_WORKER_PATH:?missing external test worker}"
SCRIPT
  chmod +x "$ORCHESTRATOR_CODING_AGENT_ADAPTER_ROOT/claude/adapter.sh"
  cat >> "$CONFIG_FILE" <<'EOF'
CODING_AGENT_MODEL_DEFAULT=base-model
ORCHESTRATOR_CODING_AGENT_DEFAULT=claude
ORCHESTRATOR_CODING_AGENT_MODEL_DEFAULT=opus
EOF
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"core","description":"Build core behavior.","status":"Ready","priority":"P1","size":"S","disciplines":["Core"]}
]}
JSON
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
printf '%s:%s:%s\n' "${ORCHESTRATOR_EXECUTION_PHASE:-implement}" "${ORCHESTRATOR_CODING_AGENT:-}" "${ORCHESTRATOR_CODING_AGENT_MODEL:-}" >> "$TEST_ROOT/orchestrator-routing.log"
case "${ORCHESTRATOR_EXECUTION_PHASE:-implement}" in
  implement)
    printf 'core\n' > core.txt
    ;;
  reevaluate)
    cat > "$ORCHESTRATOR_REEVALUATION_JSON_FILE" <<'JSON'
{
  "status": "accomplished",
  "goal_accomplished": true,
  "summary": "Spec satisfied.",
  "why_not": [],
  "evidence": ["Routed reevaluation ran."],
  "pr_summary": "Ready."
}
JSON
    printf 'reevaluated\n' > "$ORCHESTRATOR_REEVALUATION_REPORT_FILE"
    ;;
esac
SCRIPT

  run bash "$ORCHESTRATOR_REPO/run.sh" --quiet --json
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | jq -r '.status')" = "completed" ]
  grep -q '^implement:stub:base-model$' "$TEST_ROOT/orchestrator-routing.log"
  grep -q '^reevaluate:claude:opus$' "$TEST_ROOT/orchestrator-routing.log"
}

@test "run routes independent verifier through selected coding-agent model" {
  export ORCHESTRATOR_TEST_RUN_INDEPENDENT_VERIFY_BODY=1
  mkdir -p "$ORCHESTRATOR_CODING_AGENT_ADAPTER_ROOT/claude"
  cat > "$ORCHESTRATOR_CODING_AGENT_ADAPTER_ROOT/claude/adapter.sh" <<'SCRIPT'
#!/usr/bin/env bash
set -euo pipefail

if [[ "${ORCHESTRATOR_LAUNCHER_SELF_TEST:-0}" == "1" ]]; then
  printf '{"managed":false,"json_stream":false,"session_resume":false,"read_only_containment":true,"read_only_containment_kind":"test_fixture"}\n'
  exit 0
fi

printf '%s:%s:%s\n' "${ORCHESTRATOR_EXECUTION_PHASE:-implement}" "${ORCHESTRATOR_CODING_AGENT:-}" "${ORCHESTRATOR_CODING_AGENT_MODEL:-}" >> "$TEST_ROOT/verifier-routing.log"
exec env G8LDFISH_TEST_ROUTED_ADAPTER=claude "${G8LDFISH_TEST_REVIEW_WORKER_PATH:?missing external test worker}"
SCRIPT
  chmod +x "$ORCHESTRATOR_CODING_AGENT_ADAPTER_ROOT/claude/adapter.sh"
  cat >> "$CONFIG_FILE" <<'EOF'
VERIFICATION_LEVEL=heavy
CODING_AGENT_FOR_FRONTEND=claude
CODING_AGENT_MODEL_FOR_FRONTEND=sonnet
EOF
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"frontend verifier","description":"Verify with routed agent.","status":"Ready","priority":"P1","size":"L","disciplines":["Frontend"]}
]}
JSON
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
case "${ORCHESTRATOR_EXECUTION_PHASE:-implement}" in
  implement)
    printf 'implemented\n' > app.txt
    ;;
  verify)
    [[ "$ORCHESTRATOR_TEMP_ROOT" == *"/runs/001/tmp/1/verify-attempt-1" ]]
    grep -Fq "$ORCHESTRATOR_TEMP_ROOT" "$ORCHESTRATOR_PROMPT_FILE"
    mkdir -p "$ORCHESTRATOR_TEMP_ROOT/proof-cache"
    printf 'external verifier artifact\n' > "$ORCHESTRATOR_TEMP_ROOT/proof-cache/evidence.txt"
    candidate_sha="$(git rev-parse HEAD)"
    jq -nc --arg candidate_sha "$candidate_sha" '{
      ok:true,
      candidate_sha:$candidate_sha,
      status:"passed",
      checks:[{claim:"The routed verifier inspected the exact candidate.",status:"passed",evidence:"The verifier worktree HEAD matched candidate_sha."}],
      findings:[],
      summary:"Routed independent verification passed.",
      recommended_next_step:"integrate"
    }' > "$ORCHESTRATOR_VERIFY_REPORT_FILE"
    ;;
esac
SCRIPT

  run bash "$ORCHESTRATOR_REPO/run.sh" --quiet --json
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | jq -r '.status')" = "completed" ]
  grep -q '^implement:claude:sonnet$' "$TEST_ROOT/verifier-routing.log"
  grep -q '^verify:claude:sonnet$' "$TEST_ROOT/verifier-routing.log"
}

@test "run fails fast when CODING_AGENT_DEFAULT is a command string" {
  cat >> "$CONFIG_FILE" <<'EOF'
CODING_AGENT_DEFAULT='agent-tool --flag'
EOF
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"bad coding agent","description":"Should fail before worker launch.","status":"Ready","priority":"P1","size":"S"}
]}
JSON

  run bash "$ORCHESTRATOR_REPO/run.sh" --quiet --json
  [ "$status" -eq 1 ]
  [[ "$output" == *"CODING_AGENT_DEFAULT must be a coding agent adapter name, not a command string."* ]]
}

@test "run records state history, synthesis, and scratchpad context for downstream workers" {
  mkdir -p "$ORCHESTRATOR_CODING_AGENT_ADAPTER_ROOT/claude"
  cat > "$ORCHESTRATOR_CODING_AGENT_ADAPTER_ROOT/claude/adapter.sh" <<'SCRIPT'
#!/usr/bin/env bash
set -euo pipefail

if [[ "${ORCHESTRATOR_LAUNCHER_SELF_TEST:-0}" == "1" ]]; then
  printf '{"managed":false,"json_stream":false,"session_resume":false,"read_only_containment":true,"read_only_containment_kind":"test_fixture"}\n'
  exit 0
fi

printf '%s:%s:%s\n' "${ORCHESTRATOR_EXECUTION_PHASE:-implement}" "${ORCHESTRATOR_CODING_AGENT:-}" "${ORCHESTRATOR_CODING_AGENT_MODEL:-}" >> "$TEST_ROOT/synthesis-routing.log"
exec env G8LDFISH_TEST_ROUTED_ADAPTER=claude "${G8LDFISH_TEST_REVIEW_WORKER_PATH:?missing external test worker}"
SCRIPT
  chmod +x "$ORCHESTRATOR_CODING_AGENT_ADAPTER_ROOT/claude/adapter.sh"
  cat >> "$CONFIG_FILE" <<'EOF'
CODING_AGENT_FOR_RESEARCH=claude
CODING_AGENT_MODEL_FOR_RESEARCH=sonnet
EOF
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"research","description":"Research the execution model.","status":"Ready","priority":"P1","size":"S","disciplines":["Research"]},
  {"id":2,"title":"implement","description":"Implement the queued behavior.","status":"Ready","priority":"P1","size":"S","disciplines":["Core"]}
]}
JSON
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
case "${ORCHESTRATOR_EXECUTION_PHASE:-implement}" in
  implement)
    if [[ "$ORCHESTRATOR_TICKET_ID" == "1" ]]; then
      printf 'Research finding: prefer a run ledger.\n' >> "$ORCHESTRATOR_RESEARCH_CONTEXT_FILE"
      mkdir -p "$ORCHESTRATOR_TICKET_SCRATCHPAD_DIR"
      printf 'scratchpad note from research\n' > "$ORCHESTRATOR_TICKET_SCRATCHPAD_DIR/research-note.md"
      printf 'researched\n' > "ticket-${ORCHESTRATOR_TICKET_ID}.txt"
    else
      grep -q 'Use the run ledger for execution state.' "$ORCHESTRATOR_PROMPT_FILE"
      ! grep -q 'scratchpad note from research' "$ORCHESTRATOR_PROMPT_FILE"
      printf 'implemented\n' > "ticket-${ORCHESTRATOR_TICKET_ID}.txt"
    fi
    ;;
  synthesize)
    cat <<'EOF' > "$ORCHESTRATOR_SYNTHESIS_FILE"
# Implementation Brief

## Settled Decisions
- Use the run ledger for execution state.

## Queue Rationale
- Finish research synthesis before implementation tickets consume the findings.

## Explicit Non-Goals
- Do not add browser or remote orchestration in this phase.

## Verification Expectations
- Run worker verification first, then integrate only validated changes.
EOF
    ;;
esac
SCRIPT

  run bash "$ORCHESTRATOR_REPO/run.sh" --quiet --json
  [ "$status" -eq 0 ]
  [ -f "$ORCHESTRATOR_ROOT/runs/001/state.json" ]
  [ -f "$ORCHESTRATOR_ROOT/runs/001/scratchpad/implementation-brief.md" ]
  ! grep -q 'scratchpad note from research' "$ORCHESTRATOR_ROOT/runs/001/tickets/2.attempt-1.prompt.md"
  grep -q 'Use the run ledger for execution state.' "$ORCHESTRATOR_ROOT/runs/001/tickets/2.attempt-1.prompt.md"
  grep -q '\[\[orchestrator-progress\]\]' "$ORCHESTRATOR_ROOT/runs/001/tickets/2.attempt-1.prompt.md"
  grep -q '\[\[orchestrator-progress\]\]' "$ORCHESTRATOR_ROOT/runs/001/tickets/1.synthesis.prompt.md"
  [ "$(jq -r '.tickets["1"].phase_history | any(.phase == "synthesis")' "$ORCHESTRATOR_ROOT/runs/001/state.json")" = "true" ]
  [ "$(jq -r '.tickets["2"].verification.worker.status' "$ORCHESTRATOR_ROOT/runs/001/state.json")" = "passed" ]
  [ "$(jq -r 'has("phase") and has("attempt") and has("summary") and has("evidence") and has("recommended_next_step")' "$ORCHESTRATOR_ROOT/runs/001/results/2.json")" = "true" ]
  grep -q '^synthesize:claude:sonnet$' "$TEST_ROOT/synthesis-routing.log"
}

@test "run respawns a fresh worker after worker verification fails before succeeding" {
  cat >> "$CONFIG_FILE" <<'EOF'
VERIFY_CMD="test -f ready.txt"
EOF
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"retry same worker","description":"Retry this narrowly.","status":"Ready","priority":"P1","size":"S","disciplines":["Core"]}
]}
JSON
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
printf '%s|%s\n' "$ORCHESTRATOR_ATTEMPT" "$ORCHESTRATOR_WORKTREE" >> "$TEST_ROOT/retry-paths.log"
if [[ "${ORCHESTRATOR_ATTEMPT:-1}" == "1" ]]; then
  printf 'partial\n' > attempt.txt
else
  printf 'fixed\n' > ready.txt
fi
SCRIPT

  run bash "$ORCHESTRATOR_REPO/run.sh" --quiet --json
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | jq -r '.status')" = "completed" ]
  [ "$(jq -r '.tickets["1"].attempt' "$ORCHESTRATOR_ROOT/runs/001/state.json")" -eq 2 ]
  [ "$(jq -r '.attempt' "$ORCHESTRATOR_ROOT/runs/001/results/1.attempt-1.json")" -eq 1 ]
  [ "$(jq -r '.attempt' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" -eq 2 ]
  [ "$(jq -r '.tickets["1"].phase_history | any(.phase == "retrying")' "$ORCHESTRATOR_ROOT/runs/001/state.json")" = "true" ]
  first_path="$(normalize_logged_path "$(grep '^1|' "$TEST_ROOT/retry-paths.log" | head -n 1 | cut -d'|' -f2)")"
  second_path="$(normalize_logged_path "$(grep '^2|' "$TEST_ROOT/retry-paths.log" | head -n 1 | cut -d'|' -f2)")"
  [ "$first_path" != "$second_path" ]
}

@test "run uses VERIFY_CMD without leaking integration diagnostics into JSON" {
  cat >> "$CONFIG_FILE" <<'EOF'
VERIFY_CMD="echo noisy; echo diagnostic >&2; test -f app.txt"
MAX_FAILURES=1
EOF
  write_backlog <<'JSON'
{"tickets":[{"id":1,"title":"Rename helper","description":"Rename one helper.","status":"Ready","priority":"P2","size":"S"}]}
JSON
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
printf 'ok\n' > app.txt
SCRIPT
  run bash "$ORCHESTRATOR_REPO/run.sh" --verify low --quiet --json
  [ "$status" -eq 0 ]
  printf '%s' "$output" | jq -es 'length == 1 and .[0].status == "completed"'
  grep -Fxq noisy "$ORCHESTRATOR_ROOT/runs/001/logs/integration.log"
  grep -Fxq diagnostic "$ORCHESTRATOR_ROOT/runs/001/logs/integration.log"
}

@test "run uses VERIFY_CMD failure status without polluting JSON output" {
  source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
  RUN_DIR="$ORCHESTRATOR_ROOT/runs/001"
  mkdir -p "$RUN_DIR/logs"
  ORCHESTRATOR_JSON=true
  VERIFY_CMD='echo failure; exit 17'
  run _run_integration_verify "$PROJECT_ROOT"
  [ "$status" -eq 17 ]
  [ -z "$output" ]
  grep -Fxq failure "$RUN_DIR/logs/integration.log"
}

@test "run uses VERIFY_CMD_TIMEOUT for worker executable verification" {
  cat >> "$CONFIG_FILE" <<'EOF'
VERIFY_CMD="sleep 2"
VERIFY_CMD_TIMEOUT=1
WORKER_TIMEOUT_S=5
MAX_FAILURES=1
EOF
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"verify cmd timeout","description":"Executable verification should time out separately from development.","status":"Ready","priority":"P1","size":"S","disciplines":["Core"]}
]}
JSON
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
printf 'implemented\n' > app.txt
SCRIPT

  run bash "$ORCHESTRATOR_REPO/run.sh" --quiet --json
  [ "$status" -eq 0 ]
  [ "$(jq -r '.reason' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "worker_verify_timed_out" ]
  [ "$(jq -r '.phase' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "verify" ]
  [ "$(jq -r '.evidence.verify_stage' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "worker_verify_cmd" ]
  [ "$(jq -r '.evidence.verify_cmd_timeout_seconds' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "1" ]
  [ "$(jq -r '.evidence.verify_cmd_timed_out' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "true" ]
  grep -q 'Worker VERIFY_CMD hit its 1s soft timeout.' "$ORCHESTRATOR_ROOT/runs/001/logs/1.attempt-1.log"
}

@test "run resumes verify-only retries in the same worktree after implementation completes" {
  cat >> "$CONFIG_FILE" <<'EOF'
MAX_FAILURES=3
EOF
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"verify resume","description":"Retry verify without discarding code.","status":"Ready","priority":"P1","size":"S","disciplines":["Core"]}
]}
JSON
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
printf '%s|%s|%s\n' "$ORCHESTRATOR_ATTEMPT" "${ORCHESTRATOR_EXECUTION_PHASE:-implement}" "$ORCHESTRATOR_WORKTREE" >> "$TEST_ROOT/worker-phases.log"
case "${ORCHESTRATOR_EXECUTION_PHASE:-implement}" in
  implement)
    printf 'implemented\n' > app.txt
    cat <<'JSON' > "$ORCHESTRATOR_COMPLETION_REPORT_FILE"
{
  "verdict": "incomplete",
  "acceptance": [
    {"criterion": "Implementation landed.", "status": "passed", "evidence": "app.txt was written."}
  ],
  "proof": [],
  "remaining_gaps": [],
  "requires_manual_follow_up": false,
  "phases": {
    "implementation": "complete",
    "local_verification": "not_run",
    "proof": "not_run",
    "cleanup": "incomplete"
  }
}
JSON
    ;;
  verify)
    [[ -f app.txt ]]
    cat <<'JSON' > "$ORCHESTRATOR_COMPLETION_REPORT_FILE"
{
  "verdict": "complete",
  "acceptance": [
    {"criterion": "Implementation landed.", "status": "passed", "evidence": "Verified the existing app.txt candidate."}
  ],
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
    ;;
esac
SCRIPT

  run bash "$ORCHESTRATOR_REPO/run.sh" --quiet --json
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | jq -r '.status')" = "completed" ]
  [ "$(jq -r '.tickets["1"].attempt' "$ORCHESTRATOR_ROOT/runs/001/state.json")" -eq 2 ]
  [ "$(jq -r '.tickets["1"].phase_history | any(.phase == "verify")' "$ORCHESTRATOR_ROOT/runs/001/state.json")" = "true" ]
  [ "$(jq -r '.attempt' "$ORCHESTRATOR_ROOT/runs/001/results/1.attempt-1.json")" -eq 1 ]
  [ "$(jq -r '.attempt' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" -eq 2 ]
  first_phase="$(grep '^1|implement|' "$TEST_ROOT/worker-phases.log" | head -n 1 | cut -d'|' -f2)"
  second_phase="$(grep '^2|verify|' "$TEST_ROOT/worker-phases.log" | head -n 1 | cut -d'|' -f2)"
  first_path="$(normalize_logged_path "$(grep '^1|implement|' "$TEST_ROOT/worker-phases.log" | head -n 1 | cut -d'|' -f3)")"
  second_path="$(normalize_logged_path "$(grep '^2|verify|' "$TEST_ROOT/worker-phases.log" | head -n 1 | cut -d'|' -f3)")"
  [ "$first_phase" = "implement" ]
  [ "$second_phase" = "verify" ]
  [ "$first_path" = "$second_path" ]
}

@test "run respawns a fresh worker after verify-only failure proves the candidate is wrong" {
  cat >> "$CONFIG_FILE" <<'EOF'
MAX_FAILURES=3
EOF
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"verify failure fresh retry","description":"Fresh retry after failed verify.","status":"Ready","priority":"P1","size":"S","disciplines":["Core"]}
]}
JSON
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
printf '%s|%s|%s\n' "$ORCHESTRATOR_ATTEMPT" "${ORCHESTRATOR_EXECUTION_PHASE:-implement}" "$ORCHESTRATOR_WORKTREE" >> "$TEST_ROOT/verify-fresh.log"
case "${ORCHESTRATOR_ATTEMPT}:${ORCHESTRATOR_EXECUTION_PHASE:-implement}" in
  1:implement)
    printf 'first candidate\n' > app.txt
    cat <<'JSON' > "$ORCHESTRATOR_COMPLETION_REPORT_FILE"
{
  "verdict": "incomplete",
  "acceptance": [
    {"criterion": "Candidate exists.", "status": "passed", "evidence": "app.txt was written."}
  ],
  "proof": [],
  "remaining_gaps": [],
  "requires_manual_follow_up": false,
  "phases": {
    "implementation": "complete",
    "local_verification": "not_run",
    "proof": "not_run",
    "cleanup": "incomplete"
  }
}
JSON
    ;;
  2:verify)
    [[ -f app.txt ]]
    cat <<'JSON' > "$ORCHESTRATOR_COMPLETION_REPORT_FILE"
{
  "verdict": "incomplete",
  "acceptance": [
    {"criterion": "Candidate exists.", "status": "passed", "evidence": "Verified the current candidate."}
  ],
  "proof": [],
  "remaining_gaps": ["Local verification failed."],
  "requires_manual_follow_up": false,
  "phases": {
    "implementation": "complete",
    "local_verification": "failed",
    "proof": "not_run",
    "cleanup": "incomplete"
  }
}
JSON
    ;;
  3:implement)
    printf 'replacement candidate\n' > replacement.txt
    cat <<'JSON' > "$ORCHESTRATOR_COMPLETION_REPORT_FILE"
{
  "verdict": "complete",
  "acceptance": [
    {"criterion": "Replacement candidate works.", "status": "passed", "evidence": "replacement.txt was written cleanly."}
  ],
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
    ;;
  *)
    echo "unexpected retry path" >&2
    exit 1
    ;;
esac
SCRIPT

  run bash "$ORCHESTRATOR_REPO/run.sh" --quiet --json
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | jq -r '.status')" = "completed" ]
  [ "$(jq -r '.tickets["1"].attempt' "$ORCHESTRATOR_ROOT/runs/001/state.json")" -eq 3 ]
  first_path="$(normalize_logged_path "$(sed -n '1p' "$TEST_ROOT/verify-fresh.log" | cut -d'|' -f3)")"
  second_path="$(normalize_logged_path "$(sed -n '2p' "$TEST_ROOT/verify-fresh.log" | cut -d'|' -f3)")"
  third_path="$(normalize_logged_path "$(sed -n '3p' "$TEST_ROOT/verify-fresh.log" | cut -d'|' -f3)")"
  second_phase="$(sed -n '2p' "$TEST_ROOT/verify-fresh.log" | cut -d'|' -f2)"
  third_phase="$(sed -n '3p' "$TEST_ROOT/verify-fresh.log" | cut -d'|' -f2)"
  [ "$first_path" = "$second_path" ]
  [ "$second_phase" = "verify" ]
  [ "$third_phase" = "implement" ]
  [ "$third_path" != "$second_path" ]
}

@test "run keeps the same worktree when verify-only retries time out" {
  cat >> "$CONFIG_FILE" <<'EOF'
WORKER_TIMEOUT_S=2
MAX_FAILURES=3
EOF
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"verify timeout resume","description":"Retry verify after a timeout.","status":"Ready","priority":"P1","size":"S","disciplines":["Core"]}
]}
JSON
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
printf '%s|%s|%s\n' "$ORCHESTRATOR_ATTEMPT" "${ORCHESTRATOR_EXECUTION_PHASE:-implement}" "$ORCHESTRATOR_WORKTREE" >> "$TEST_ROOT/verify-timeout.log"
case "${ORCHESTRATOR_ATTEMPT}:${ORCHESTRATOR_EXECUTION_PHASE:-implement}" in
  1:implement)
    printf 'candidate\n' > app.txt
    cat <<'JSON' > "$ORCHESTRATOR_COMPLETION_REPORT_FILE"
{
  "verdict": "incomplete",
  "acceptance": [
    {"criterion": "Candidate exists.", "status": "passed", "evidence": "app.txt was written."}
  ],
  "proof": [],
  "remaining_gaps": [],
  "requires_manual_follow_up": false,
  "phases": {
    "implementation": "complete",
    "local_verification": "not_run",
    "proof": "not_run",
    "cleanup": "incomplete"
  }
    }
JSON
    ;;
  2:verify)
    # Leave enough headroom for slower shell startup so the intended timeout
    # happens during verify work, not while launching the worker.
    sleep 3
    ;;
  3:verify)
    [[ -f app.txt ]]
    cat <<'JSON' > "$ORCHESTRATOR_COMPLETION_REPORT_FILE"
{
  "verdict": "complete",
  "acceptance": [
    {"criterion": "Candidate exists.", "status": "passed", "evidence": "Verified the same app.txt candidate after timeout."}
  ],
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
    ;;
  *)
    echo "unexpected verify-timeout path" >&2
    exit 1
    ;;
esac
SCRIPT

  run bash "$ORCHESTRATOR_REPO/run.sh" --quiet --json
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | jq -r '.status')" = "completed" ]
  [ "$(jq -r '.tickets["1"].attempt' "$ORCHESTRATOR_ROOT/runs/001/state.json")" -eq 3 ]
  first_path="$(normalize_logged_path "$(sed -n '1p' "$TEST_ROOT/verify-timeout.log" | cut -d'|' -f3)")"
  second_path="$(normalize_logged_path "$(sed -n '2p' "$TEST_ROOT/verify-timeout.log" | cut -d'|' -f3)")"
  third_path="$(normalize_logged_path "$(sed -n '3p' "$TEST_ROOT/verify-timeout.log" | cut -d'|' -f3)")"
  second_phase="$(sed -n '2p' "$TEST_ROOT/verify-timeout.log" | cut -d'|' -f2)"
  third_phase="$(sed -n '3p' "$TEST_ROOT/verify-timeout.log" | cut -d'|' -f2)"
  [ "$first_path" = "$second_path" ]
  [ "$second_path" = "$third_path" ]
  [ "$second_phase" = "verify" ]
  [ "$third_phase" = "verify" ]
}

@test "run respawns a fresh worker after independent verification fails" {
  export ORCHESTRATOR_TEST_RUN_INDEPENDENT_VERIFY_BODY=1
  cat >> "$CONFIG_FILE" <<'EOF'
VERIFICATION_LEVEL=heavy
EOF
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"fresh verify retry","description":"Respawn after a failed verify pass.","status":"Ready","priority":"P1","size":"L","disciplines":["Core"]}
]}
JSON
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
case "${ORCHESTRATOR_EXECUTION_PHASE:-implement}" in
  implement)
    printf '%s|%s\n' "$ORCHESTRATOR_ATTEMPT" "$ORCHESTRATOR_WORKTREE" >> "$TEST_ROOT/fresh-paths.log"
    if [[ "$ORCHESTRATOR_ATTEMPT" == "2" ]]; then
      grep -Fq 'The first candidate did not satisfy retry-sensitive behavior.' "$ORCHESTRATOR_PROMPT_FILE"
      grep -Fq 'Closure: A fresh candidate passes independent verification.' "$ORCHESTRATOR_PROMPT_FILE"
    fi
    printf 'change %s\n' "$ORCHESTRATOR_ATTEMPT" >> app.txt
    ;;
  verify)
    candidate_sha="$(git rev-parse HEAD)"
    if [[ ! -f "$TEST_ROOT/verify-once.marker" ]]; then
      touch "$TEST_ROOT/verify-once.marker"
      jq -nc --arg candidate_sha "$candidate_sha" '{
        ok:true,
        candidate_sha:$candidate_sha,
        status:"failed",
        checks:[{claim:"The retry-sensitive behavior is stable.",status:"failed",evidence:"The first independent attempt intentionally failed."}],
        findings:[{severity:"medium",category:"correctness",evidence:"The first candidate did not satisfy retry-sensitive behavior.",impact:"Integration would publish an unverified candidate.",fix:"Re-run the worker in a fresh worktree.",closure_condition:"A fresh candidate passes independent verification."}],
        summary:"The first independent attempt failed.",
        recommended_next_step:"retry_fresh"
      }' > "$ORCHESTRATOR_VERIFY_REPORT_FILE"
    else
      jq -nc --arg candidate_sha "$candidate_sha" '{
        ok:true,
        candidate_sha:$candidate_sha,
        status:"passed",
        checks:[{claim:"The retry-sensitive behavior is stable.",status:"passed",evidence:"The fresh candidate passed independent verification."}],
        findings:[],
        summary:"Fresh independent verification passed.",
        recommended_next_step:"integrate"
      }' > "$ORCHESTRATOR_VERIFY_REPORT_FILE"
    fi
    ;;
esac
SCRIPT

  run bash "$ORCHESTRATOR_REPO/run.sh" --quiet --json
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | jq -r '.status')" = "completed" ]
  [ "$(jq -r '.tickets["1"].attempt' "$ORCHESTRATOR_ROOT/runs/001/state.json")" -eq 2 ]
  [ "$(jq -r '.tickets["1"].verification.independent.status' "$ORCHESTRATOR_ROOT/runs/001/state.json")" = "passed" ]
  first_path="$(normalize_logged_path "$(sed -n '1p' "$TEST_ROOT/fresh-paths.log" | cut -d'|' -f2)")"
  second_path="$(normalize_logged_path "$(sed -n '2p' "$TEST_ROOT/fresh-paths.log" | cut -d'|' -f2)")"
  [ "$first_path" != "$second_path" ]
}

@test "run rejects an independent verifier that mutates the candidate" {
  export ORCHESTRATOR_TEST_RUN_INDEPENDENT_VERIFY_BODY=1
  cat >> "$CONFIG_FILE" <<'EOF'
VERIFICATION_LEVEL=heavy
MAX_FAILURES=1
EOF
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"immutable verifier candidate","description":"Reject verifier-side repairs.","status":"Ready","priority":"P1","size":"L","disciplines":["Core"]}
]}
JSON
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
case "${ORCHESTRATOR_EXECUTION_PHASE:-implement}" in
  implement)
    printf 'candidate\n' > app.txt
    ;;
  verify)
    candidate_sha="$(git rev-parse HEAD)"
    jq -nc --arg candidate_sha "$candidate_sha" '{
      ok:true,
      candidate_sha:$candidate_sha,
      status:"passed",
      checks:[{claim:"Candidate behavior works.",status:"passed",evidence:"The verifier claimed success."}],
      findings:[],
      summary:"Verifier attempted to pass after repairing the candidate.",
      recommended_next_step:"integrate"
    }' > "$ORCHESTRATOR_VERIFY_REPORT_FILE"
    printf 'verifier repair\n' > app.txt
    ;;
esac
SCRIPT

  run bash "$ORCHESTRATOR_REPO/run.sh" --quiet --json
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | jq -r '.status')" = "partial_failure" ]
  [ "$(jq -r '.reason' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "independent_verify_failed" ]
  [[ "$(jq -r '.independent_verification.error' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" == *"contains disallowed tracked, staged, untracked, or ignored changes"* ]]
  ! grep -Fxq 'candidate' "$PROJECT_ROOT/app.txt"
}

@test "run rejects ignored verifier artifacts before shell-owned proof" {
  export ORCHESTRATOR_TEST_RUN_INDEPENDENT_VERIFY_BODY=1
  cat >> "$CONFIG_FILE" <<'EOF'
VERIFICATION_LEVEL=heavy
VERIFY_CMD='test ! -e generated-verifier.conf'
MAX_FAILURES=1
EOF
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"ignored verifier artifact","description":"Keep verifier-only state out of proof.","status":"Ready","priority":"P1","size":"L","disciplines":["Core"]}
]}
JSON
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
case "${ORCHESTRATOR_EXECUTION_PHASE:-implement}" in
  implement)
    printf 'generated-verifier.conf\n' > .gitignore
    printf 'candidate\n' > app.txt
    ;;
  verify)
    candidate_sha="$(git rev-parse HEAD)"
    printf 'verifier-only repair\n' > generated-verifier.conf
    jq -nc --arg candidate_sha "$candidate_sha" '{ok:true,candidate_sha:$candidate_sha,status:"passed",checks:[{claim:"Candidate proof is uncontaminated.",status:"passed",evidence:"The verifier claimed success."}],findings:[],summary:"Verifier created ignored state.",recommended_next_step:"integrate"}' > "$ORCHESTRATOR_VERIFY_REPORT_FILE"
    ;;
esac
SCRIPT

  run bash "$ORCHESTRATOR_REPO/run.sh" --quiet --json
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | jq -r '.status')" = "partial_failure" ]
  [ "$(jq -r '.reason' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "independent_verify_failed" ]
  [[ "$(jq -r '.independent_verification.error' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" == *"ignored changes"* ]]
  [ "$(jq -r '.evidence.independent_verify.verify_stage // empty' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" != "independent_verify_cmd" ]
  ! grep -Fxq 'candidate' "$PROJECT_ROOT/app.txt"
}

@test "run rejects a quality reviewer that changes the candidate revision" {
  export ORCHESTRATOR_TEST_RUN_QUALITY_REVIEW_BODY=1
  cat >> "$CONFIG_FILE" <<'EOF'
VERIFICATION_LEVEL=heavy
MAX_FAILURES=1
EOF
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"revision-bound quality review","description":"Review the exact candidate.","status":"Ready","priority":"P1","size":"L","disciplines":["Core"]}
]}
JSON
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
case "${ORCHESTRATOR_EXECUTION_PHASE:-implement}" in
  implement)
    printf 'candidate\n' > app.txt
    ;;
  quality_review)
    candidate_sha="$(jq -r '.result.candidate_sha' "$ORCHESTRATOR_AGENT_TASK_REQUEST_FILE")"
    git checkout --detach HEAD^ >/dev/null 2>&1
    jq -nc --arg candidate_sha "$candidate_sha" '{ok:true,candidate_sha:$candidate_sha,status:"passed",highest_severity:"none",findings:[],summary:"Reviewed the wrong revision.",cap_reason:"",recommended_next_step:"integrate"}' > "$ORCHESTRATOR_AGENT_TASK_OUTPUT_FILE"
    ;;
esac
SCRIPT

  run bash "$ORCHESTRATOR_REPO/run.sh" --quiet --json
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | jq -r '.status')" = "partial_failure" ]
  [ "$(jq -r '.reason' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "quality_review_failed" ]
  [[ "$(jq -r '.quality_review.error' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" == *"HEAD changed from candidate"* ]]
  ! grep -Fxq 'candidate' "$PROJECT_ROOT/app.txt"
}

@test "run preserves a blocked independent verification verdict" {
  export ORCHESTRATOR_TEST_RUN_INDEPENDENT_VERIFY_BODY=1
  cat >> "$CONFIG_FILE" <<'EOF'
VERIFICATION_LEVEL=heavy
EOF
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"blocked target proof","description":"Require unavailable target proof.","status":"Ready","priority":"P1","size":"L","disciplines":["Core"]}
]}
JSON
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
case "${ORCHESTRATOR_EXECUTION_PHASE:-implement}" in
  implement)
    printf 'candidate\n' > app.txt
    ;;
  verify)
    candidate_sha="$(git rev-parse HEAD)"
    jq -nc --arg candidate_sha "$candidate_sha" '{ok:true,candidate_sha:$candidate_sha,status:"blocked",checks:[{claim:"Target-device behavior works.",status:"not_run",evidence:"The required target device is unavailable."}],findings:[],summary:"Target proof is unavailable.",recommended_next_step:"manual_review"}' > "$ORCHESTRATOR_VERIFY_REPORT_FILE"
    ;;
esac
SCRIPT

  run bash "$ORCHESTRATOR_REPO/run.sh" --quiet --json
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | jq -r '.status')" = "blocked" ]
  [ "$(jq -r '.status' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "blocked" ]
  [ "$(jq -r '.reason' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "independent_verify_blocked" ]
  [ "$(jq -r '.recommended_next_step' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "manual_review" ]
  [ "$(jq -r '.attempt' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "1" ]
  ! grep -Fxq 'candidate' "$PROJECT_ROOT/app.txt"
  [[ "$(adapter_ticket_comments_text 1)" == *"could not complete independent verification"* ]]
  [[ "$(adapter_ticket_comments_text 1)" == *"Unresolved check: Target-device behavior works."* ]]
  [[ "$(adapter_ticket_comments_text 1)" != *"Awaiting required target-runtime proof"* ]]
}

@test "run requires shell-owned verification after a passing verifier verdict" {
  cat >> "$CONFIG_FILE" <<'EOF'
VERIFICATION_LEVEL=heavy
VERIFY_CMD="bash verify-check.sh"
MAX_FAILURES=1
EOF
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"shell-owned verifier proof","description":"Require the configured check.","status":"Ready","priority":"P1","size":"L","disciplines":["Core"]}
]}
JSON
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
printf 'candidate\n' > app.txt
cat > verify-check.sh <<'VERIFY'
#!/usr/bin/env bash
branch="$(git branch --show-current)"
case "$branch" in
  *-verify-proof*) exit 9 ;;
  *) exit 0 ;;
esac
VERIFY
SCRIPT

  run bash "$ORCHESTRATOR_REPO/run.sh" --quiet --json
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | jq -r '.status')" = "partial_failure" ]
  [ "$(jq -r '.reason' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "independent_verify_failed" ]
  [ "$(jq -r '.evidence.independent_verify.verify_cmd_exit_code' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "9" ]
  [[ "$(jq -r '.evidence.independent_verify.proof_worktree' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" == *"-verify-proof"* ]]
  [[ "$(jq -r '.independent_verification.error' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" == *"Independent VERIFY_CMD exited with code 9"* ]]
  ! grep -Fxq 'candidate' "$PROJECT_ROOT/app.txt"
}

@test "run times out stuck workers and moves exhausted tickets back to backlog" {
  cat >> "$CONFIG_FILE" <<'EOF'
WORKER_TIMEOUT_S=1
MAX_FAILURES=1
EOF
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"stuck worker","description":"This should time out.","status":"Ready","priority":"P1","size":"S","disciplines":["Core"]}
]}
JSON
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
sleep 2
printf 'late\n' > app.txt
SCRIPT

  run bash "$ORCHESTRATOR_REPO/run.sh" --quiet --json
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | jq -r '.status')" = "partial_failure" ]
  [ "$(adapter_ticket_field 1 status)" = "Backlog" ]
  [ "$(jq -r '.reason' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "agent_timed_out" ]
  [ "$(jq -r '.tickets["1"].next_action' "$ORCHESTRATOR_ROOT/runs/001/state.json")" = "repair_then_retry" ]
  [ "$(jq -r '.evidence.timeout_harvest_source' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "log_tail" ]
}

@test "run increases worker timeout after repeated agent timeouts" {
  cat >> "$CONFIG_FILE" <<'EOF'
WORKER_TIMEOUT_S=1
WORKER_TIMEOUT_FAIL_BUFFER=1
WORKER_WRAPUP_TIMEOUT=1
MAX_FAILURES=3
VERIFY_CMD="test -f app.txt"
EOF
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"timeout retry buffer","description":"Retry should get a larger worker budget after each agent timeout.","status":"Ready","priority":"P1","size":"S","disciplines":["Core"]}
]}
JSON
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
printf '%s|%s\n' "$ORCHESTRATOR_ATTEMPT" "$ORCHESTRATOR_TIMEOUT" >> "$TEST_ROOT/timeout-retry-buffer.log"
if [[ "$ORCHESTRATOR_ATTEMPT" -lt 3 ]]; then
  sleep 5
  exit 0
fi
printf 'ready\n' > app.txt
cat <<'JSON' > "$ORCHESTRATOR_COMPLETION_REPORT_FILE"
{
  "verdict": "complete",
  "acceptance": [
    {"criterion": "The app artifact exists.", "status": "passed", "evidence": "app.txt was written on the larger timeout attempt."}
  ],
  "proof": [],
  "remaining_gaps": [],
  "requires_manual_follow_up": false,
  "phases": {
    "implementation": "complete",
    "local_verification": "passed",
    "proof": "not_run",
    "cleanup": "complete"
  },
  "block_classification": "unknown"
}
JSON
SCRIPT

  run bash "$ORCHESTRATOR_REPO/run.sh" --quiet --json
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | jq -r '.status')" = "completed" ]
  [ "$(cat "$TEST_ROOT/timeout-retry-buffer.log")" = $'1|1\n2|2\n3|3' ]
  [ "$(jq -r '.evidence.worker_base_timeout_seconds' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "1" ]
  [ "$(jq -r '.evidence.worker_timeout_fail_buffer_seconds' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "1" ]
  [ "$(jq -r '.evidence.worker_timeout_retry_count' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "2" ]
  [ "$(jq -r '.evidence.worker_timeout_seconds' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "3" ]
}

@test "timeout harvest uses worker-authored files and merges lessons" {
  source "$ORCHESTRATOR_REPO/funcs/helpers.sh"
  RUN_ID=001
  RUN_DIR="$ORCHESTRATOR_ROOT/runs/001"
  export RUN_ID RUN_DIR
  mkdir -p "$RUN_DIR/results" "$RUN_DIR/logs" "$RUN_DIR/notes"

  log_file="$RUN_DIR/logs/1.attempt-1.log"
  lessons_file="$AGENT_TEMP_ROOT/001-1_LESSONS_LEARNED.md"
  changelog_file="$AGENT_TEMP_ROOT/001-1_CHANGELOG.md"
  result_file="$RUN_DIR/results/1.json"
  mkdir -p "$AGENT_TEMP_ROOT"
  cat > "$log_file" <<'EOF'
[[orchestrator-progress]] {"type":"step","phase":"implement","status":"running","summary":"starting work","next_step":"wait"}
EOF
  cat > "$lessons_file" <<'EOF'
- Worker wrote timeout wrap-up lessons before stalling.
EOF
  cat > "$changelog_file" <<'EOF'
- Worker captured partial progress before timeout.
EOF

  harvest_json="$(_harvest_timeout_context implement "$log_file" "$lessons_file" "$changelog_file")"
  [ "$(printf '%s\n' "$harvest_json" | jq -r '.timeout_harvest_source')" = "worker_files" ]
  [ "$(printf '%s\n' "$harvest_json" | jq -r '.wrap_up_completed')" = "true" ]

  jq -n \
    --arg id "1" \
    --arg title "graceful timeout" \
    --arg changelog_file "$changelog_file" \
    --arg lessons_file "$lessons_file" \
    '{id:$id,title:$title,agent_changelog_file:$changelog_file,agent_lessons_file:$lessons_file}' \
    > "$result_file"
  _collect_worker_reports "$result_file" true

  grep -q 'Worker wrote timeout wrap-up lessons before stalling.' "$WORKER_ROOT/lessons_learned.md"
  grep -q 'Worker captured partial progress before timeout.' "$CONFIG_ROOT/changelog.md"
}

@test "run finalizes timed-out workers that already wrote a complete report" {
  cat >> "$CONFIG_FILE" <<'EOF'
WORKER_TIMEOUT_S=1
WORKER_WRAPUP_TIMEOUT=1
MAX_FAILURES=1
VERIFY_CMD="test -f app.txt"
EOF
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"complete before timeout","description":"Worker finishes its contract before the timeout closes the process.","status":"Ready","priority":"P1","size":"S","disciplines":["Core"]}
]}
JSON
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
printf 'done\n' > app.txt
cat <<'JSON' > "$ORCHESTRATOR_COMPLETION_REPORT_FILE"
{
  "verdict": "complete",
  "acceptance": [
    {"criterion": "The app artifact exists.", "status": "passed", "evidence": "app.txt was written before the worker timed out."}
  ],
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
sleep 2
SCRIPT

  run bash "$ORCHESTRATOR_REPO/run.sh" --quiet --json
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | jq -r '.status')" = "completed" ]
  [ "$(jq -r '.status' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "success" ]
  [ "$(jq -r '.completion_verdict' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "complete" ]
  [ "$(jq -r '.implementation_status' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "complete" ]
  [ "$(jq -r '.local_verification_status' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "passed" ]
  [ "$(jq -r '.evidence.timed_out' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "true" ]
  [ "$(jq -r '.evidence | has("failure_log_excerpt")' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "false" ]
}

@test "run synthesizes lessons from progress markers when timeout notes are missing" {
  cat >> "$CONFIG_FILE" <<'EOF'
WORKER_TIMEOUT_S=1
WORKER_WRAPUP_TIMEOUT=2
MAX_FAILURES=1
EOF
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"marker timeout","description":"Timeout with markers only.","status":"Ready","priority":"P1","size":"S","disciplines":["Core"]}
]}
JSON
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
trap 'printf "[[orchestrator-progress]] {\"type\":\"wrap_up\",\"phase\":\"%s\",\"status\":\"stopping\",\"summary\":\"marker-only wrap-up\",\"blocker\":\"waiting on timeout\",\"next_step\":\"retry from current worktree\"}\n" "${ORCHESTRATOR_EXECUTION_PHASE:-implement}"; exit 0' TERM
printf '[[orchestrator-progress]] {"type":"step","phase":"implement","status":"running","summary":"doing work","next_step":"keep waiting"}\n'
printf '[[orchestrator-progress]] {"type":"blocker","phase":"implement","status":"running","summary":"blocked on timeout","blocker":"simulated stall","next_step":"emit wrap_up marker"}\n'
printf '[[orchestrator-progress]] {"type":"wrap_up","phase":"implement","status":"stopping","summary":"marker-only wrap-up","blocker":"waiting on timeout","next_step":"retry from current worktree"}\n'
sleep 2
SCRIPT

  run bash "$ORCHESTRATOR_REPO/run.sh" --quiet --json
  [ "$status" -eq 0 ]
  [ "$(jq -r '.evidence.timeout_harvest_source' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "markers" ]
  [ "$(jq -r '.evidence.wrap_up_completed' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "true" ]
  grep -q 'Last reported summary: marker-only wrap-up' "$WORKER_ROOT/lessons_learned.md"
  grep -q 'Reported blocker: simulated stall' "$WORKER_ROOT/lessons_learned.md"
}

@test "run falls back to log-tail timeout lessons when no markers exist" {
  cat >> "$CONFIG_FILE" <<'EOF'
WORKER_TIMEOUT_S=1
WORKER_WRAPUP_TIMEOUT=2
MAX_FAILURES=1
EOF
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"log tail timeout","description":"No markers available.","status":"Ready","priority":"P1","size":"S","disciplines":["Core"]}
]}
JSON
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
printf 'plain log line before timeout\n'
sleep 2
SCRIPT

  run bash "$ORCHESTRATOR_REPO/run.sh" --quiet --json
  [ "$status" -eq 0 ]
  [ "$(jq -r '.evidence.timeout_harvest_source' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "log_tail" ]
  grep -q 'No structured progress markers were captured before timeout.' "$WORKER_ROOT/lessons_learned.md"
}

@test "run steers managed coding agents into timeout wrap-up when supported" {
  setup_mock_coding_agent_cli
  cat >> "$CONFIG_FILE" <<'EOF'
WORKER_TIMEOUT_S=1
WORKER_WRAPUP_TIMEOUT=2
MAX_FAILURES=1
CODING_AGENT_DEFAULT=managed
ORCHESTRATOR_CODING_AGENT_DEFAULT=stub
EOF
  export ORCHESTRATOR_LAUNCHER_SELF_TEST_ENABLED=1
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"managed coding agent timeout","description":"Use resumable coding-agent wrap-up.","status":"Ready","priority":"P1","size":"S","disciplines":["Core"]}
]}
JSON

  run bash "$ORCHESTRATOR_REPO/run.sh" --quiet --json
  [ "$status" -eq 0 ]
  [ "$(jq -r '.reason' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "agent_timed_out" ]
  [ "$(jq -r '.evidence.steering_supported' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "true" ]
  [ "$(jq -r '.evidence.steering_attempted' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "true" ]
  [ "$(jq -r '.evidence.wrap_up_completed' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "true" ]
  [ "$(jq -r '.evidence.timeout_harvest_source' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "worker_files" ]
  grep -q 'Managed coding agent wrap-up wrote lessons successfully.' "$WORKER_ROOT/lessons_learned.md"
}

@test "run falls back to marker salvage when managed coding-agent wrap-up resume fails" {
  setup_mock_coding_agent_cli
  export MOCK_CODING_AGENT_MODE=resume_fail
  cat >> "$CONFIG_FILE" <<'EOF'
WORKER_TIMEOUT_S=1
WORKER_WRAPUP_TIMEOUT=2
MAX_FAILURES=1
CODING_AGENT_DEFAULT=managed
ORCHESTRATOR_CODING_AGENT_DEFAULT=stub
EOF
  export ORCHESTRATOR_LAUNCHER_SELF_TEST_ENABLED=1
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"managed coding agent fallback","description":"Resume failure should salvage markers.","status":"Ready","priority":"P1","size":"S","disciplines":["Core"]}
]}
JSON

  run bash "$ORCHESTRATOR_REPO/run.sh" --quiet --json
  [ "$status" -eq 0 ]
  [ "$(jq -r '.evidence.steering_attempted' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "true" ]
  [ "$(jq -r '.evidence.timeout_harvest_source' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "markers" ]
  grep -q 'Reported blocker: mock timeout' "$WORKER_ROOT/lessons_learned.md"
}

@test "run surfaces pending g8ldfish capability requests as awaiting approval while keeping the ticket Ready" {
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"permission gate","description":"Request permission through g8ldfish.","status":"Ready","priority":"P1","size":"S","disciplines":["Core"]}
]}
JSON
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
mkdir -p "$ORCHESTRATOR_REQUESTS_DIR"
cat <<'JSON' > "$ORCHESTRATOR_REQUESTS_DIR/permission.json"
{
  "type": "permission",
  "subtype": "command_escalation",
  "summary": "The worker needs command permission before it can continue.",
  "justification": "A protected command would otherwise require manual narration.",
  "requested_action": "Approve the command escalation and retry the same worktree.",
  "risk": "medium"
}
JSON
exit 0
SCRIPT

  run bash "$ORCHESTRATOR_REPO/run.sh" --quiet --json
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | jq -r '.status')" = "awaiting_approval" ]
  [ "$(printf '%s' "$output" | jq -r '.approval_needed | join(",")')" = "1" ]
  [ "$(jq -r '.reason' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "capability_request_pending" ]
  [ "$(jq -r '.recommended_next_step' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "await_approval" ]
  [ "$(jq -r '.tickets["1"].next_action' "$ORCHESTRATOR_ROOT/runs/001/state.json")" = "await_approval" ]
  [ "$(jq -r '.tickets["1"].phase' "$ORCHESTRATOR_ROOT/runs/001/state.json")" = "awaiting_approval" ]
  [ "$(jq -r '.tickets["1"].active_request.type' "$ORCHESTRATOR_ROOT/runs/001/state.json")" = "permission" ]
  [ "$(adapter_ticket_field 1 status)" = "Ready" ]
  [ -f "$ORCHESTRATOR_ROOT/approval-pending.json" ]
  [ "$(jq -r '.tickets[0].id' "$ORCHESTRATOR_ROOT/approval-pending.json")" = "1" ]
}

@test "run rejects malformed capability requests through the bounded failure policy" {
  cat >> "$CONFIG_FILE" <<'EOF'
MAX_FAILURES=1
EOF
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"invalid capability request","description":"Do not bypass capability policy.","status":"Ready","priority":"P1","size":"S","disciplines":["Core"]}
]}
JSON
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
mkdir -p "$ORCHESTRATOR_REQUESTS_DIR"
printf '{"type":"permission","subtype":"command_escalation","risk":"low"}\n' > "$ORCHESTRATOR_REQUESTS_DIR/00-valid.json"
printf '{"type":"permission","subtype":"project_runtime"}\n' > "$ORCHESTRATOR_REQUESTS_DIR/invalid.json"
SCRIPT

  run bash "$ORCHESTRATOR_REPO/run.sh" --quiet --json
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | jq -r '.status')" = "partial_failure" ]
  [ "$(jq -r '.reason' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "invalid_capability_request" ]
  [ "$(jq -r '.recommended_next_step' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "repair_then_retry" ]
  [ "$(jq -r '.agent_fix_prompt | contains("exactly one documented request JSON file")' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "true" ]
  [ "$(adapter_ticket_field 1 status)" = "Backlog" ]
}

@test "run leaves CLI approval requests pending without inventing an adapter-operation Awaiting Approval status" {
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"cli permission gate","description":"Request permission through g8ldfish.","status":"Ready","priority":"P1","size":"S","disciplines":["Core"]}
]}
JSON
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
mkdir -p "$ORCHESTRATOR_REQUESTS_DIR"
cat <<'JSON' > "$ORCHESTRATOR_REQUESTS_DIR/permission.json"
{
  "type": "permission",
  "subtype": "command_escalation",
  "summary": "The worker needs command permission before it can continue.",
  "justification": "A protected command would otherwise require manual narration.",
  "requested_action": "Approve the command escalation and retry the same worktree.",
  "risk": "medium"
}
JSON
exit 0
SCRIPT

  run bash "$ORCHESTRATOR_REPO/run.sh" --quiet --json
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | jq -r '.status')" = "awaiting_approval" ]
  [ "$(adapter_ticket_field 1 status)" = "Ready" ]
  [ "$(jq '[.tickets[] | select(.status == "Awaiting Approval")] | length' "$ORCHESTRATOR_TEST_ADAPTER_STORE_FILE")" -eq 0 ]
  [ "$(jq -r '.tickets[0].worker_status' "$ORCHESTRATOR_ROOT/approval-pending.json")" = "Awaiting Approval" ]
}

@test "approval CLI reply helper grants approved answers" {
  run env ORCHESTRATOR_REPO="$ORCHESTRATOR_REPO" CONFIG_ROOT="$CONFIG_ROOT" PROJECT_ROOT="$PROJECT_ROOT" "$(test_bash)" -c 'set -euo pipefail; source "$ORCHESTRATOR_REPO/funcs/helpers.sh"; _approval_cli_reply_decision_json yes 0'
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | jq -r '.decision')" = "granted" ]
  [ "$(printf '%s' "$output" | jq -r '.decision_reason')" = "A human approved the request through the CLI approval prompt." ]
}

@test "approval CLI reply helper denies rejected answers" {
  run env ORCHESTRATOR_REPO="$ORCHESTRATOR_REPO" CONFIG_ROOT="$CONFIG_ROOT" PROJECT_ROOT="$PROJECT_ROOT" "$(test_bash)" -c 'set -euo pipefail; source "$ORCHESTRATOR_REPO/funcs/helpers.sh"; _approval_cli_reply_decision_json no 0'
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | jq -r '.decision')" = "denied" ]
  [ "$(printf '%s' "$output" | jq -r '.decision_reason')" = "A human denied the request through the CLI approval prompt." ]
}

@test "approval CLI reply helper keeps unread answers pending" {
  run env ORCHESTRATOR_REPO="$ORCHESTRATOR_REPO" CONFIG_ROOT="$CONFIG_ROOT" PROJECT_ROOT="$PROJECT_ROOT" "$(test_bash)" -c 'set -euo pipefail; source "$ORCHESTRATOR_REPO/funcs/helpers.sh"; _approval_cli_reply_decision_json "" 1'
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | jq -r '.decision')" = "pending" ]
  [ "$(printf '%s' "$output" | jq -r '.decision_reason')" = "The CLI approval prompt could not read a decision and left the request pending." ]
}

@test "run auto-grants permission requests and retries the preserved worktree in dangerous mode" {
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"permission retry","description":"Retry after a granted permission request.","status":"Ready","priority":"P1","size":"S","disciplines":["Core"]},
  {"id":2,"title":"unrelated work","description":"This should wait until the granted preserved work is retried.","status":"Ready","priority":"P1","size":"S","disciplines":["Core"]}
]}
JSON
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
printf '%s|%s|%s|%s\n' "$ORCHESTRATOR_TICKET_ID" "$ORCHESTRATOR_ATTEMPT" "$ORCHESTRATOR_ACTIVE_POLICY_MODE" "$ORCHESTRATOR_WORKTREE" >> "$TEST_ROOT/permission-retry.log"
if [[ "$ORCHESTRATOR_TICKET_ID" == "1" && "$ORCHESTRATOR_ATTEMPT" == "1" ]]; then
  mkdir -p "$ORCHESTRATOR_REQUESTS_DIR"
  cat <<'JSON' > "$ORCHESTRATOR_REQUESTS_DIR/permission.json"
{
  "type": "permission",
  "subtype": "command_escalation",
  "summary": "The worker needs a one-time dangerous retry to continue.",
  "justification": "The next step requires elevated command authority.",
  "requested_action": "Grant dangerous retry mode for this ticket.",
  "risk": "medium"
}
JSON
  exit 0
fi

[[ "$ORCHESTRATOR_ACTIVE_POLICY_MODE" == "dangerous" ]]
printf 'ready-%s\n' "$ORCHESTRATOR_TICKET_ID" > "ready-${ORCHESTRATOR_TICKET_ID}.txt"
cat <<'JSON' > "$ORCHESTRATOR_COMPLETION_REPORT_FILE"
{
  "verdict": "complete",
  "acceptance": [
    {"criterion": "Permission-gated work completed.", "status": "passed", "evidence": "ready.txt was written after the retry."}
  ],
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
SCRIPT

  run bash "$ORCHESTRATOR_REPO/run.sh" --quiet --dangerous --json
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | jq -r '.status')" = "completed" ]
  [ "$(jq -r '.tickets["1"].attempt' "$ORCHESTRATOR_ROOT/runs/001/state.json")" -eq 2 ]
  [ "$(jq -r '.tickets["1"].requests[0].status' "$ORCHESTRATOR_ROOT/runs/001/state.json")" = "granted" ]
  [ "$(cut -d'|' -f1,2 "$TEST_ROOT/permission-retry.log")" = $'1|1\n1|2\n2|1' ]
  first_mode="$(grep '^1|1|' "$TEST_ROOT/permission-retry.log" | head -n 1 | cut -d'|' -f3)"
  second_mode="$(grep '^1|2|' "$TEST_ROOT/permission-retry.log" | head -n 1 | cut -d'|' -f3)"
  first_path="$(normalize_logged_path "$(grep '^1|1|' "$TEST_ROOT/permission-retry.log" | head -n 1 | cut -d'|' -f4)")"
  second_path="$(normalize_logged_path "$(grep '^1|2|' "$TEST_ROOT/permission-retry.log" | head -n 1 | cut -d'|' -f4)")"
  [ "$first_mode" = "dangerous" ]
  [ "$second_mode" = "dangerous" ]
  [ "$first_path" = "$second_path" ]
}

@test "run stops repeated granted capability requests at the configured attempt limit" {
  cat >> "$CONFIG_FILE" <<'EOF'
MAX_FAILURES=2
EOF
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"repeated permission request","description":"Do not loop forever after grants.","status":"Ready","priority":"P1","size":"S","disciplines":["Core"]}
]}
JSON
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
mkdir -p "$ORCHESTRATOR_REQUESTS_DIR"
cat <<'JSON' > "$ORCHESTRATOR_REQUESTS_DIR/permission.json"
{
  "type":"permission",
  "subtype":"command_escalation",
  "summary":"The worker keeps asking for the same grant.",
  "justification":"Exercise the retry bound.",
  "requested_action":"Grant the request once.",
  "risk":"low"
}

JSON
SCRIPT

  run bash "$ORCHESTRATOR_REPO/run.sh" --quiet --dangerous --json
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | jq -r '.status')" = "partial_failure" ]
  [ "$(jq -r '.tickets["1"].attempt' "$ORCHESTRATOR_ROOT/runs/001/state.json")" -eq 2 ]
  [ "$(jq -r '.reason' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "capability_retry_exhausted" ]
  [ "$(jq -r '.evidence.automated_repair_exhausted' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "true" ]
  [ "$(adapter_ticket_field 1 status)" = "Backlog" ]
}

@test "run caps total capability grants across intervening ordinary failures" {
  cat >> "$CONFIG_FILE" <<'EOF'
MAX_FAILURES=2
EOF
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"alternating capability requests","description":"Capability grants must stay bounded across other failures.","status":"Ready","priority":"P1","size":"S","disciplines":["Core"]}
]}
JSON
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
case "$ORCHESTRATOR_ATTEMPT" in
  1)
    mkdir -p "$ORCHESTRATOR_REQUESTS_DIR"
    printf '{"type":"permission","subtype":"command_escalation","requested_action":"Grant one command.","risk":"low"}\n' > "$ORCHESTRATOR_REQUESTS_DIR/request.json"
    ;;
  2)
    printf 'ordinary worker failure between grants\n' >&2
    exit 9
    ;;
  *)
    mkdir -p "$ORCHESTRATOR_REQUESTS_DIR"
    printf '{"type":"bootstrap","subtype":"temp_root","requested_action":"Prepare the ticket temp root.","risk":"low"}\n' > "$ORCHESTRATOR_REQUESTS_DIR/request.json"
    ;;
esac
SCRIPT

  run bash "$ORCHESTRATOR_REPO/run.sh" --quiet --dangerous --json
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | jq -r '.status')" = "partial_failure" ]
  [ "$(jq -r '.tickets["1"].attempt' "$ORCHESTRATOR_ROOT/runs/001/state.json")" -eq 3 ]
  [ "$(jq -r '.tickets["1"].capability_grant_count' "$ORCHESTRATOR_ROOT/runs/001/state.json")" -eq 2 ]
  [ "$(jq -r '.reason' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "capability_retry_exhausted" ]
  [ "$(jq -r '.evidence.total_capability_grants' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" -eq 2 ]
}

@test "run integrates completed runtime capability requests as pending proof in dangerous mode" {
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"runtime request","description":"## Verification Contract\n- Completion Mode: local_only\n- Target Runtime: device\n- Required Proof:\n  - Prove behavior on a target runtime.\n","status":"Ready","priority":"P1","size":"S","disciplines":["Core"]}
]}
JSON
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
printf 'runtime request work\n' > runtime-request.txt
git add runtime-request.txt
git commit -m 'agent: committed runtime-pending work' >/dev/null
git rev-parse HEAD > "$TEST_ROOT/runtime-request-head.txt"
mkdir -p "$ORCHESTRATOR_REQUESTS_DIR"
cat <<'JSON' > "$ORCHESTRATOR_REQUESTS_DIR/runtime.json"
{
  "type": "runtime",
  "subtype": "target_runtime_access",
  "summary": "A target runtime is unavailable on this host.",
  "justification": "The implementation is complete, but proof requires a missing device runtime.",
  "requested_action": "Provide access to the missing target runtime.",
  "risk": "low"
}
JSON
cat <<'JSON' > "$ORCHESTRATOR_COMPLETION_REPORT_FILE"
{
  "verdict": "blocked",
  "acceptance": [
    {"criterion": "Runtime request work exists.", "status": "passed", "evidence": "runtime-request.txt was written."}
  ],
  "proof": [
    {"requirement": "Prove behavior on a target runtime.", "status": "not_run", "evidence": "The target runtime is unavailable on this host."}
  ],
  "remaining_gaps": ["Target runtime proof is pending."],
  "requires_manual_follow_up": false,
  "phases": {
    "implementation": "complete",
    "local_verification": "passed",
    "proof": "blocked",
    "cleanup": "complete"
  },
  "block_classification": "runtime_required"
}
JSON
SCRIPT

  run bash "$ORCHESTRATOR_REPO/run.sh" --quiet --dangerous --json
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | jq -r '.status')" = "completed_pending_proof" ]
  [ "$(printf '%s' "$output" | jq -r '.pending_proof | join(",")')" = "1" ]
  [ "$(printf '%s' "$output" | jq -r '.ready_for_pr')" = "false" ]
  [ "$(printf '%s' "$output" | jq -r '.spec_reevaluation.status')" = "not_run" ]
  [ "$(jq -r '.reason' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "target_runtime_verification_missing" ]
  [ "$(jq -r '.commit_candidate' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "true" ]
  [ "$(jq -r '.commit_sha' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "$(cat "$TEST_ROOT/runtime-request-head.txt")" ]
  [ -n "$(jq -r '.assigned_base_sha // empty' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" ]
  [ "$(jq -r '.pending_proof' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "true" ]
  [ "$(jq -r '.tickets["1"].pending_proof' "$ORCHESTRATOR_ROOT/runs/001/state.json")" = "true" ]
  [ "$(adapter_ticket_field 1 status)" = "Done" ]
}

@test "run marks target proof pending even in dangerous mode when runtime is unavailable" {
  local target_runtime
  target_runtime="$(non_host_runtime)"
  export TARGET_RUNTIME_FOR_TEST="$target_runtime"
  write_backlog <<JSON
{"tickets":[
  {"id":1,"title":"runtime access","description":"## Verification Contract\n- Completion Mode: target_runtime_required\n- Target Runtime: ${target_runtime}\n- Required Proof:\n  - Prove the promised behavior on the real ${target_runtime} runtime.\n","status":"Ready","priority":"P1","size":"S","disciplines":["Core"]}
]}
JSON
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
printf '%s\n' "$ORCHESTRATOR_ATTEMPT" >> "$TEST_ROOT/runtime-attempts.log"
printf 'runtime-ready\n' > runtime-ready.txt
cat <<'JSON' > "$ORCHESTRATOR_COMPLETION_REPORT_FILE"
{
  "verdict": "complete",
  "acceptance": [
    {"criterion": "Runtime-gated work completed.", "status": "passed", "evidence": "The worker ran after target runtime access was granted and wrote runtime-ready.txt."}
  ],
  "proof": [
    {"requirement": "Prove the promised behavior on the real ${TARGET_RUNTIME_FOR_TEST} runtime.", "status": "passed", "evidence": "Mock target runtime access was granted for the retry."}
  ],
  "remaining_gaps": [],
  "requires_manual_follow_up": false,
  "phases": {
    "implementation": "complete",
    "local_verification": "passed",
    "proof": "passed",
    "cleanup": "complete"
  }
}
JSON
SCRIPT

  run bash "$ORCHESTRATOR_REPO/run.sh" --quiet --dangerous --json
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | jq -r '.status')" = "completed_pending_proof" ]
  [ "$(jq -r '.tickets["1"].attempt' "$ORCHESTRATOR_ROOT/runs/001/state.json")" -eq 1 ]
  [ "$(jq -r '.reason' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "target_runtime_verification_missing" ]
  [ "$(jq -r '.pending_proof' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "true" ]
  [ "$(printf '%s' "$output" | jq -r '.pending_proof | join(",")')" = "1" ]
  [ "$(printf '%s' "$output" | jq -r '.ready_for_pr')" = "false" ]
  [ "$(adapter_ticket_field 1 status)" = "Done" ]
  [ "$(grep -c '^1$' "$TEST_ROOT/runtime-attempts.log" || true)" -eq 1 ]
}

@test "run provides shell-agnostic worker bootstrap context before launching the worker" {
  mkdir -p "$PROJECT_ROOT/src"
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"bootstrap context","description":"Validate g8ldfish bootstrap context.","status":"Ready","priority":"P1","size":"S","disciplines":["Core"]}
]}
JSON
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
test -d "$ORCHESTRATOR_REQUESTS_DIR"
test -d "$ORCHESTRATOR_TEMP_ROOT"
test "$TMPDIR" = "$ORCHESTRATOR_TEMP_ROOT"
test "$TMP" = "$ORCHESTRATOR_TEMP_ROOT"
test "$TEMP" = "$ORCHESTRATOR_TEMP_ROOT"
test "$GRADLE_USER_HOME" = "$ORCHESTRATOR_TEMP_ROOT/gradle-home"
test "$ANDROID_USER_HOME" = "$ORCHESTRATOR_TEMP_ROOT/android-home"
test -d "$GRADLE_USER_HOME"
test -d "$ANDROID_USER_HOME"
test "$ORCHESTRATOR_RUNTIME_LOCK_DIR" = "$ORCHESTRATOR_ROOT/runtime/locks"
test "$GIT_CONFIG_KEY_0" = "safe.directory"
test "$GIT_CONFIG_VALUE_0" != "*"
printf '%s\n' "$GIT_CONFIG_COUNT" > git-config-count.txt
env | grep '^GIT_CONFIG_VALUE_' | sort > git-config-values.txt
printf 'bootstrap-ready\n' > bootstrap-ready.txt
cat <<'JSON' > "$ORCHESTRATOR_COMPLETION_REPORT_FILE"
{
  "verdict": "complete",
  "acceptance": [
    {"criterion": "Bootstrap context is available.", "status": "passed", "evidence": "Worker observed temp and request context env vars and wrote bootstrap-ready.txt."}
  ],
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
SCRIPT

  run bash "$ORCHESTRATOR_REPO/run.sh" --quiet --json
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | jq -r '.status')" = "completed" ]
  git_config_count_file="$TEST_ROOT/git-config-count.txt"
  git_config_values_file="$TEST_ROOT/git-config-values.txt"
  git -C "$PROJECT_ROOT" show g8ldfish_001:git-config-count.txt > "$git_config_count_file"
  git -C "$PROJECT_ROOT" show g8ldfish_001:git-config-values.txt > "$git_config_values_file"
  [[ "$(cat "$git_config_count_file")" =~ ^[0-9]+$ ]]
  grep -Fq "GIT_CONFIG_VALUE_0=$PROJECT_ROOT" "$git_config_values_file"
  ! grep -Fq "$ORCHESTRATOR_ROOT/runs/001" "$git_config_values_file"
  grep -Fq "$ORCHESTRATOR_ROOT/worktrees/001/1-bootstrap-context" "$git_config_values_file"
  ! grep -Eq '^GIT_CONFIG_VALUE_[0-9]+=\*$' "$git_config_values_file"
}

@test "run does not probe ordinary command workers as managed launchers" {
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"plain worker","description":"Ordinary command workers should run once.","status":"Ready","priority":"P1","size":"S","disciplines":["Core"]}
]}
JSON
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
printf '%s|%s\n' "${ORCHESTRATOR_EXECUTION_PHASE:-implement}" "$ORCHESTRATOR_ATTEMPT" >> "$TEST_ROOT/plain-worker.log"
printf 'change\n' >> app.txt
SCRIPT

  run bash "$ORCHESTRATOR_REPO/run.sh" --quiet --json
  [ "$status" -eq 0 ]
  [ "$(wc -l < "$TEST_ROOT/plain-worker.log")" -eq 1 ]
  [ "$(cat "$TEST_ROOT/plain-worker.log")" = "implement|1" ]
}

@test "fresh run ignores inherited dangerous policy state" {
  write_backlog <<'JSON'
{"tickets":[{"id":1,"title":"ambient policy","description":"Keep normal policy.","status":"Ready","priority":"P1","size":"S"}]}
JSON
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
printf '%s\n' "${ORCHESTRATOR_ACTIVE_POLICY_MODE:-}" > "$TEST_ROOT/ambient-policy.log"
printf 'done\n' > done.txt
SCRIPT

  run env ORCHESTRATOR_ACTIVE_POLICY_MODE=dangerous bash "$ORCHESTRATOR_REPO/run.sh" --quiet --json

  [ "$status" -eq 0 ]
  [ "$(cat "$TEST_ROOT/ambient-policy.log")" = "approval-aware" ]
  [ "$(jq -r '.execution_policy.proof_auto_repair_attempts' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "0" ]
}

@test "run treats approval-aware wrapper launchers as managed workers" {
  cat >> "$CONFIG_FILE" <<'EOF'
WORKER_TIMEOUT_S=1
WORKER_WRAPUP_TIMEOUT=2
MAX_FAILURES=1
CODING_AGENT_DEFAULT=wrapper
ORCHESTRATOR_CODING_AGENT_DEFAULT=stub
EOF
  export ORCHESTRATOR_LAUNCHER_SELF_TEST_ENABLED=1
  export G8LDFISH_TEST_WRAPPER_PATH="$TEST_ROOT/wrapper.sh"
  mkdir -p "$ORCHESTRATOR_CODING_AGENT_ADAPTER_ROOT/wrapper"
  cat > "$ORCHESTRATOR_CODING_AGENT_ADAPTER_ROOT/wrapper/adapter.sh" <<'SCRIPT'
#!/usr/bin/env bash
set -euo pipefail
exec "${G8LDFISH_TEST_WRAPPER_PATH:?missing external wrapper launcher}"
SCRIPT
  chmod +x "$ORCHESTRATOR_CODING_AGENT_ADAPTER_ROOT/wrapper/adapter.sh"
  cat > "$G8LDFISH_TEST_WRAPPER_PATH" <<'SCRIPT'
#!/usr/bin/env bash
if [[ "${ORCHESTRATOR_LAUNCHER_SELF_TEST:-0}" == "1" ]]; then
  cat <<'JSON'
{"managed":true,"json_stream":true,"approval_events":true,"session_resume":true,"execution_mode":"approval-aware"}
JSON
  exit 0
fi

if [[ "${ORCHESTRATOR_EXECUTION_PHASE:-implement}" == "adapter" && -x "${G8LDFISH_TEST_REVIEW_WORKER_PATH:-}" ]]; then
  exec "$G8LDFISH_TEST_REVIEW_WORKER_PATH"
fi

if [[ -n "${ORCHESTRATOR_CODING_AGENT_RESUME_SESSION_ID:-}" ]]; then
  cat >/dev/null
  cat <<'EOF' > "$ORCHESTRATOR_AGENT_LESSONS_FILE"
- Wrapper launcher completed timeout wrap-up.
EOF
  cat <<'EOF' > "$ORCHESTRATOR_AGENT_CHANGELOG_FILE"
- Wrapper launcher preserved retry context.
EOF
  printf '{"event":"thread.resumed","session_id":"%s"}\n' "$ORCHESTRATOR_CODING_AGENT_RESUME_SESSION_ID"
  exit 0
fi

printf '{"event":"thread.started","session_id":"wrapper-session"}\n'
printf '{"event":"response.output_text.delta","delta":"working"}\n'
sleep 2
SCRIPT
  chmod +x "$G8LDFISH_TEST_WRAPPER_PATH"
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"wrapper timeout","description":"Treat wrapper launchers as managed workers.","status":"Ready","priority":"P1","size":"S","disciplines":["Core"]}
]}
JSON

  run bash "$ORCHESTRATOR_REPO/run.sh" --quiet --json
  [ "$status" -eq 0 ]
  [ "$(jq -r '.reason' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "agent_timed_out" ]
  [ "$(jq -r '.evidence.steering_supported' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "true" ]
  [ "$(jq -r '.evidence.steering_attempted' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "true" ]
  [ "$(jq -r '.evidence.wrap_up_completed' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "true" ]
  grep -q 'Wrapper launcher completed timeout wrap-up.' "$WORKER_ROOT/lessons_learned.md"
}

@test "run records synthesis timeout evidence" {
  cat >> "$CONFIG_FILE" <<'EOF'
WORKER_TIMEOUT_S=1
SYNTHESIS_TIMEOUT=1
WORKER_WRAPUP_TIMEOUT=2
EOF
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"research","description":"Research for synthesis timeout.","status":"Ready","priority":"P1","size":"S","disciplines":["Research"]}
]}
JSON
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
case "${ORCHESTRATOR_EXECUTION_PHASE:-implement}" in
  implement)
    printf 'research complete\n' > "ticket-${ORCHESTRATOR_TICKET_ID}.txt"
    ;;
  synthesize)
    trap 'printf "[[orchestrator-progress]] {\"type\":\"wrap_up\",\"phase\":\"synthesize\",\"status\":\"stopping\",\"summary\":\"synthesis wrap-up\",\"blocker\":\"synthesis timeout\",\"next_step\":\"retry synthesis only\"}\n"; exit 0' TERM
    printf '[[orchestrator-progress]] {"type":"step","phase":"synthesize","status":"running","summary":"building synthesis brief","next_step":"continue"}\n'
    sleep 2
    ;;
esac
SCRIPT

  run bash "$ORCHESTRATOR_REPO/run.sh" --quiet --json
  [ "$status" -eq 0 ]
  [ "$(jq -r '.processed | join(",")' <<< "$output")" = "1" ]
  [ "$(jq -r '.evidence.synthesis_reason' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "synthesis_timed_out" ]
  [ "$(jq -r '.evidence.synthesis.timed_out' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "true" ]
  [ "$(jq -r '.evidence.synthesis.timeout_harvest_source != "none"' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "true" ]
}

@test "run records independent verify timeout evidence" {
  export ORCHESTRATOR_TEST_RUN_INDEPENDENT_VERIFY_BODY=1
  cat >> "$CONFIG_FILE" <<'EOF'
VERIFICATION_LEVEL=heavy
VERIFY_CMD=true
WORKER_TIMEOUT_L=1
WORKER_WRAPUP_TIMEOUT=2
MAX_FAILURES=1
EOF
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"verify timeout","description":"Independent verify should time out.","status":"Ready","priority":"P1","size":"L","disciplines":["Core"]}
]}
JSON
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
case "${ORCHESTRATOR_EXECUTION_PHASE:-implement}" in
  implement)
    printf 'ready\n' >> app.txt
    ;;
  verify)
    trap 'printf "[[orchestrator-progress]] {\"type\":\"wrap_up\",\"phase\":\"verify\",\"status\":\"stopping\",\"summary\":\"verify wrap-up\",\"blocker\":\"verify timeout\",\"next_step\":\"retry independent verify\"}\n"; cat <<EOF > "$ORCHESTRATOR_VERIFY_REPORT_FILE"
Verify worker captured timeout wrap-up.
EOF
exit 0' TERM
    printf '[[orchestrator-progress]] {"type":"step","phase":"verify","status":"running","summary":"verifying change","next_step":"continue"}\n'
    sleep 2
    ;;
esac
SCRIPT

  run bash "$ORCHESTRATOR_REPO/run.sh" --quiet --json
  [ "$status" -eq 0 ]
  [ "$(jq -r '.reason' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "independent_verify_timed_out" ]
  [ "$(jq -r '.evidence.independent_verify.timed_out' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "true" ]
  [ "$(jq -r '.evidence.independent_verify.timeout_harvest_source != "none"' "$ORCHESTRATOR_ROOT/runs/001/results/1.json")" = "true" ]
}

@test "run leaves unrelated stale source worktrees untouched after isolated execution" {
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"stale branch","description":"Recover from an old worker worktree.","status":"Ready","priority":"P1","size":"S"}
]}
JSON
  mkdir -p "$ORCHESTRATOR_ROOT/worktrees/stale"
  git -C "$PROJECT_ROOT" worktree add -b worker/1-stale-branch "$ORCHESTRATOR_ROOT/worktrees/stale/1-stale-branch" HEAD > /dev/null
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
printf 'ok\n' > fresh.txt
SCRIPT

  run bash "$ORCHESTRATOR_REPO/run.sh" --quiet --json
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | jq -r '.status')" = "completed" ]
  [ -d "$ORCHESTRATOR_ROOT/worktrees/stale/1-stale-branch" ]
  git -C "$PROJECT_ROOT" show-ref --verify --quiet refs/heads/worker/1-stale-branch
}

@test "run leaves unrelated stale-looking claims alone even with an explicit selection" {
  write_backlog <<'JSON'
{"tickets":[
  {"id":"1","title":"busy","description":"Owned elsewhere.","status":"In Progress","priority":"P1","size":"S","created_at":"2026-04-16T00:00:00Z"},
  {"id":"2","title":"waiting","description":"Not yet ready.","status":"Backlog","priority":"P1","size":"S"}
]}
JSON
  run bash "$ORCHESTRATOR_REPO/run.sh" --tickets 2 --quiet --json
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | jq -r '.status')" = "no_ready_tickets" ]
  [ "$(adapter_ticket_field 1 status)" = "In Progress" ]
  [ -z "$(adapter_ticket_comments_text 1)" ]
}

@test "run marks completed tickets done instead of in review" {
  write_backlog <<'JSON'
{"tickets":[
  {"id":"1","title":"finish feature","description":"Ship the feature completely.","status":"Ready","priority":"P1","size":"S","type":"Task","disciplines":[],"accountable":[],"dependencies":[],"comments":[],"created_by":"[agent]","created_at":"2026-04-16T00:00:00Z"}
]}
JSON
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
printf 'done\n' > feature.txt
SCRIPT

  run bash "$ORCHESTRATOR_REPO/run.sh" --quiet --json
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | jq -r '.status')" = "completed" ]
  [ "$(adapter_ticket_field 1 status)" = "Done" ]
  [ "$(jq '[.tickets[] | select(.status == "In Review")] | length' "$ORCHESTRATOR_TEST_ADAPTER_STORE_FILE")" -eq 0 ]
}

@test "run fails fast when adapter returns non-canonical ticket fields" {
  cat > "$ORCHESTRATOR_TEST_ADAPTER_STORE_FILE" <<'JSON'
{"tickets":[
  {"id":"1","title":"broken","body":"This was written in the wrong schema.","status":"Ready","priority":"P1","size":"S","depends_on":[],"comments":[{"body":"also wrong"}]}
]}
JSON

  run bash "$ORCHESTRATOR_REPO/run.sh" --quiet --json
  [ "$status" -ne 0 ]
  [[ "$output" == *"did not produce the canonical ticket schema"* ]]
}

@test "run deletes finalized worktrees and worker branches after completion" {
  local real_git fake_bin cleanup_marker_root
  real_git="$(command -v git)"
  fake_bin="$TEST_ROOT/cleanup-order-bin"
  cleanup_marker_root="$TEST_ROOT/cleanup-order"
  mkdir -p "$fake_bin" "$cleanup_marker_root"
  cat > "$fake_bin/git" <<'SCRIPT'
#!/usr/bin/env bash
args=("$@")
project=''
if [[ "${1:-}" == "-C" ]]; then
  project="$2"
  shift 2
fi
if [[ "${1:-}" == "worktree" && "${2:-}" == "remove" \
  && "${*: -1}" == "$G8LDFISH_TEST_ORCHESTRATOR_ROOT"/worktrees/*/integration ]]; then
  target="${*: -1}"
  run_id="$(basename "$(dirname "$target")")"
  summary="$G8LDFISH_TEST_ORCHESTRATOR_ROOT/runs/$run_id/summary.json"
  state="$G8LDFISH_TEST_ORCHESTRATOR_ROOT/runs/$run_id/state.json"
  reviewed_sha="$(jq -r '.spec_reevaluation.reviewed_commit_sha // empty' "$summary")"
  branch="$(jq -r '.integration_branch // empty' "$summary")"
  if jq -e '.ready_for_pr == true' "$summary" >/dev/null \
    && jq -e '.ready_for_pr == false and .finalization_pending == true' "$state" >/dev/null \
    && [[ -n "$reviewed_sha" && -n "$branch" ]] \
    && [[ "$("$G8LDFISH_TEST_REAL_GIT" -C "$G8LDFISH_TEST_PROJECT_ROOT" rev-parse --verify "refs/heads/$branch^{commit}")" == "$reviewed_sha" ]]; then
    printf 'durable-before-cleanup\n' > "$G8LDFISH_TEST_CLEANUP_MARKER_ROOT/ok"
  else
    printf 'cleanup-ran-too-early\n' > "$G8LDFISH_TEST_CLEANUP_MARKER_ROOT/failed"
  fi
  "$G8LDFISH_TEST_REAL_GIT" "${args[@]}"
  rc=$?
  if [[ "${G8LDFISH_TEST_MOVE_BRANCH_AFTER_CLEANUP:-false}" == 'true' && "$rc" -eq 0 ]]; then
    "$G8LDFISH_TEST_REAL_GIT" -C "$G8LDFISH_TEST_PROJECT_ROOT" update-ref "refs/heads/$branch" "refs/heads/main"
  fi
  exit "$rc"
fi
exec "$G8LDFISH_TEST_REAL_GIT" "${args[@]}"
SCRIPT
  chmod +x "$fake_bin/git"
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"finish feature","description":"Create the final file.","status":"Ready","priority":"P1","size":"S"}
]}
JSON
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
case "${ORCHESTRATOR_EXECUTION_PHASE:-implement}" in
  implement)
    mkdir -p "$ORCHESTRATOR_TEMP_ROOT/cache"
    printf 'cache\n' > "$ORCHESTRATOR_TEMP_ROOT/cache/temp.txt"
    printf 'done\n' > done.txt
    ;;
esac
SCRIPT

  run env \
    PATH="$fake_bin:$PATH" \
    G8LDFISH_TEST_REAL_GIT="$real_git" \
    G8LDFISH_TEST_PROJECT_ROOT="$PROJECT_ROOT" \
    G8LDFISH_TEST_ORCHESTRATOR_ROOT="$ORCHESTRATOR_ROOT" \
    G8LDFISH_TEST_CLEANUP_MARKER_ROOT="$cleanup_marker_root" \
    bash "$ORCHESTRATOR_REPO/run.sh" --quiet --json
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | jq -r '.status')" = "completed" ]
  [ "$(jq -r '.ready_for_pr' "$ORCHESTRATOR_ROOT/runs/001/state.json")" = "true" ]
  [ "$(jq -r 'has("finalization_pending")' "$ORCHESTRATOR_ROOT/runs/001/state.json")" = "false" ]
  [ ! -d "$ORCHESTRATOR_ROOT/runs/001/tmp" ]
  [ ! -d "$ORCHESTRATOR_ROOT/worktrees/001/integration" ]
  [ ! -d "$ORCHESTRATOR_ROOT/worktrees/001/1-finish-feature" ]
  [ -n "$(git -C "$PROJECT_ROOT" branch --list 'g8ldfish_001')" ]
  [ "$(git -C "$PROJECT_ROOT" rev-parse 'g8ldfish_001^{commit}')" = "$(jq -r '.spec_reevaluation.reviewed_commit_sha' "$ORCHESTRATOR_ROOT/runs/001/summary.json")" ]
  [ -z "$(git -C "$PROJECT_ROOT" branch --list 'worker/*')" ]
  [ "$(git -C "$PROJECT_ROOT" worktree list --porcelain | grep -c '^worktree ')" -eq 1 ]
  [ -f "$cleanup_marker_root/ok" ]
  [ ! -e "$cleanup_marker_root/failed" ]

  jq '.tickets += [{id:"2",title:"second feature",description:"Create the second file.",status:"Ready",priority:"P1",size:"S",type:"Task",disciplines:[],accountable:[],dependencies:[],comments:[],created_by:"[agent]",created_at:"2026-04-16T00:00:00Z"}]' \
    "$ORCHESTRATOR_TEST_ADAPTER_STORE_FILE" > "$ORCHESTRATOR_TEST_ADAPTER_STORE_FILE.tmp"
  mv "$ORCHESTRATOR_TEST_ADAPTER_STORE_FILE.tmp" "$ORCHESTRATOR_TEST_ADAPTER_STORE_FILE"

  run env \
    PATH="$fake_bin:$PATH" \
    G8LDFISH_TEST_REAL_GIT="$real_git" \
    G8LDFISH_TEST_PROJECT_ROOT="$PROJECT_ROOT" \
    G8LDFISH_TEST_ORCHESTRATOR_ROOT="$ORCHESTRATOR_ROOT" \
    G8LDFISH_TEST_CLEANUP_MARKER_ROOT="$cleanup_marker_root" \
    G8LDFISH_TEST_MOVE_BRANCH_AFTER_CLEANUP=true \
    bash "$ORCHESTRATOR_REPO/run.sh" --quiet --json

  [ "$status" -ne 0 ]
  [[ "$output" == *"integration branch moved"* ]]
  [ "$(jq -r '.ready_for_pr' "$ORCHESTRATOR_ROOT/runs/002/state.json")" = "false" ]
  [ "$(jq -r '.finalization_pending' "$ORCHESTRATOR_ROOT/runs/002/state.json")" = "true" ]
}

@test "failed run preserves diagnostic temp state without retaining disposable clones" {
  local failed_tmp_path failed_worktree_path
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"failed scratch","description":"Leave diagnostic scratch behind.","status":"Ready","priority":"P1","size":"S"}
]}
JSON
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
case "${ORCHESTRATOR_TICKET_ID:-}" in
  1)
    mkdir -p "$ORCHESTRATOR_TEMP_ROOT/debug"
    printf 'diagnostic temp\n' > "$ORCHESTRATOR_TEMP_ROOT/debug/temp.txt"
    printf '%s\n' "$ORCHESTRATOR_TEMP_ROOT" > "$TEST_ROOT/failed-temp-path.txt"
    printf '%s\n' "$ORCHESTRATOR_WORKTREE" > "$TEST_ROOT/failed-worktree-path.txt"
    exit 42
    ;;
  2)
    printf 'done\n' > recovered.txt
    ;;
esac
SCRIPT

  run bash "$ORCHESTRATOR_REPO/run.sh" --quiet --json
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | jq -r '.status')" = "partial_failure" ]
  failed_tmp_path="$(cat "$TEST_ROOT/failed-temp-path.txt")"
  failed_worktree_path="$(cat "$TEST_ROOT/failed-worktree-path.txt")"
  [ -f "$failed_tmp_path/debug/temp.txt" ]
  [ ! -d "$failed_worktree_path" ]

  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"failed scratch","description":"Already failed.","status":"Backlog","priority":"P1","size":"S"},
  {"id":2,"title":"fresh work","description":"Start over with fresh work.","status":"Ready","priority":"P1","size":"S"}
]}
JSON

  run bash "$ORCHESTRATOR_REPO/run.sh" --quiet --json
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | jq -r '.run_id')" = "002" ]
  [ "$(printf '%s' "$output" | jq -r '.processed | join(",")')" = "2" ]
  [ ! -e "$failed_tmp_path" ]
  [ ! -e "$failed_worktree_path" ]
  [ ! -d "$ORCHESTRATOR_ROOT/worktrees/001" ]
}

@test "run preserves finalized run integration branches after each completed run" {
  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"first feature","description":"Create the first file.","status":"Ready","priority":"P1","size":"S"}
]}
JSON
  write_worker <<'SCRIPT'
#!/usr/bin/env bash
case "${ORCHESTRATOR_EXECUTION_PHASE:-implement}:${ORCHESTRATOR_TICKET_ID}" in
  implement:1)
    printf 'first\n' > first.txt
    ;;
  implement:2)
    test -f first.txt
    printf 'second\n' > second.txt
    ;;
esac
SCRIPT

  run bash "$ORCHESTRATOR_REPO/run.sh" --quiet --json
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | jq -r '.status')" = "completed" ]

  write_backlog <<'JSON'
{"tickets":[
  {"id":1,"title":"first feature","description":"Create the first file.","status":"Done","priority":"P1","size":"S"},
  {"id":2,"title":"second feature","description":"Create the second file.","status":"Ready","priority":"P1","size":"S"}
]}
JSON

  run bash "$ORCHESTRATOR_REPO/run.sh" --quiet --json
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | jq -r '.run_id')" = "002" ]
  [ "$(printf '%s' "$output" | jq -r '.status')" = "completed" ]
  [ ! -d "$ORCHESTRATOR_ROOT/worktrees/001/integration" ]
  [ ! -d "$ORCHESTRATOR_ROOT/worktrees/002/integration" ]

  run git -C "$PROJECT_ROOT" rev-parse --verify refs/heads/001
  [ "$status" -ne 0 ]
  run git -C "$PROJECT_ROOT" rev-parse --verify refs/heads/002
  [ "$status" -ne 0 ]
  run git -C "$PROJECT_ROOT" rev-parse --verify refs/heads/g8ldfish_001
  [ "$status" -eq 0 ]
  run git -C "$PROJECT_ROOT" rev-parse --verify refs/heads/g8ldfish_002
  [ "$status" -eq 0 ]
  [ "$(git -C "$PROJECT_ROOT" worktree list --porcelain | grep -c '^worktree ')" -eq 1 ]
}
