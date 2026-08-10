#!/usr/bin/env bash
# engine.sh — orchestration scheduling and execution helpers for g8ldfish
#
# Worker execution, retry, blocking, and main run-loop helpers. This file is the
# coordinator's state machine: choose the next ticket phase, launch workers,
# classify results, integrate completed branches, and leave enough state for
# retry/cancel/check commands to explain what happened.

_pending_prioritize_scheduled_proof_repairs() {
  local pending_json="$1" scheduled_json="$2"
  jq -nc --argjson pending "$pending_json" --argjson scheduled "$scheduled_json" '
    ($scheduled | map(select(. as $id | $pending | index($id) != null))) as $selected
    | $selected + ($pending - $selected)
  '
}

_restore_recoverable_proof_blocked_tickets() {
  local state_file ticket_id ticket_file result_file execution_policy_json allowed used policy_source

  state_file="$(_run_state_file)"
  [[ -f "$state_file" ]] || return 0

  while IFS= read -r ticket_id; do
    [[ -n "$ticket_id" ]] || continue
    ticket_file="$RUN_DIR/tickets/${ticket_id}.json"
    result_file="$RUN_DIR/results/${ticket_id}.json"
    [[ -f "$ticket_file" && -f "$result_file" ]] || continue

    if ! execution_policy_json="$(jq -ce --arg id "$ticket_id" '.tickets[$id].execution_policy | select(type == "object")' "$state_file" 2>/dev/null)"; then
      if ! execution_policy_json="$(jq -ce '.execution_policy | select(type == "object")' "$result_file" 2>/dev/null)"; then
        _run_logf 'Ticket #%s has no immutable saved execution policy; proof-repair recovery remains disabled.' "$ticket_id"
        continue
      fi
    fi
    allowed="$(printf '%s\n' "$execution_policy_json" | jq -r '.proof_auto_repair_attempts // 0')"
    policy_source="$(printf '%s\n' "$execution_policy_json" | jq -r '.proof_auto_repair_attempts_source // "unknown"')"
    used="$(_state_get_ticket_proof_auto_repair_count "$ticket_id")"
    if [[ "$(_result_allows_auto_proof_repair "$result_file" "$allowed" "$used")" == 'true' ]]; then
      _result_update "$result_file" --argjson policy "$execution_policy_json" '.execution_policy = $policy'
      _state_sync_result_metadata "$ticket_id" "$result_file"
      _state_schedule_ticket_proof_auto_repair "$ticket_id" "$allowed" "$policy_source"
      _run_logf 'Ticket #%s has saved code and remaining proof-repair budget; scheduling verification-only recovery.' "$ticket_id"
    fi
  done < <(jq -r '
    .tickets // {} | to_entries[]
    | select(.value.phase == "blocked")
    | select(.value.next_action == "proof_blocked")
    | select(.value.provisional_integration == true)
    | select((.value.proof_auto_repair_scheduled // false) == false)
    | .key
  ' "$state_file")
}

# ── Retry Phase Policy ────────────────────────────────────────────────────────
_worker_retry_mode_for_reason() {
  local reason="$1" attempt="$2"
  case "$reason" in
    acceptance_incomplete|product_behavior_failed)
      if [[ "$attempt" -le 2 ]]; then
        printf 'continue'
      else
        printf 'fresh'
      fi
      ;;
    worker_verify_required|worker_verify_timed_out|proof_harness_failure|proof_inconclusive|capability_request_granted)
      printf 'continue'
      ;;
    worker_verify_failed)
      printf 'fresh'
      ;;
    coding_agent_unavailable)
      printf 'fresh'
      ;;
    agent_failed|agent_timed_out)
      if [[ "$attempt" -le 2 ]]; then
        printf 'continue'
      else
        printf 'fresh'
      fi
      ;;
    independent_verify_failed|independent_verify_timed_out|integration_verify_failed|integration_verify_timed_out|stale_integration_conflict|worker_commit_failed|worker_history_invalid|no_changes)
      printf 'fresh'
      ;;
    *)
      printf 'fresh'
      ;;
  esac
}

_worker_retry_mode_for_result() {
  local result_file="$1" attempt="$2"
  local reason implementation_status local_verification_status

  reason="$(jq -r '.reason // empty' "$result_file")"
  implementation_status="$(jq -r '.implementation_status // "incomplete"' "$result_file")"
  local_verification_status="$(jq -r '.local_verification_status // "not_run"' "$result_file")"

  # A completed implementation with no local verification result is a preserved
  # candidate. Retry only the verify phase in the same worktree before deciding
  # whether to discard that candidate and respawn fresh implementation work.
  if [[ "$implementation_status" == 'complete' && "$local_verification_status" != 'passed' && "$local_verification_status" != 'failed' ]]; then
    printf 'continue\n'
    return 0
  fi

  case "$reason" in
    worker_verify_required|worker_verify_timed_out)
      printf 'continue\n'
      ;;
    *)
      _worker_retry_mode_for_reason "$reason" "$attempt"
      ;;
  esac
}

_worker_execution_phase_for_result() {
  local result_file="${1:-}" retry_mode="${2:-fresh}"
  local reason proof_status unmet_proof_count implementation_status local_verification_status provisional_integration

  if [[ "$retry_mode" != 'continue' || -z "$result_file" || ! -f "$result_file" ]]; then
    printf 'implement\n'
    return 0
  fi

  reason="$(jq -r '.reason // empty' "$result_file")"
  proof_status="$(jq -r '.proof_status // empty' "$result_file")"
  unmet_proof_count="$(jq -r '(.unmet_proof // []) | length' "$result_file")"
  implementation_status="$(jq -r '.implementation_status // "incomplete"' "$result_file")"
  local_verification_status="$(jq -r '.local_verification_status // "not_run"' "$result_file")"
  provisional_integration="$(jq -r '.provisional_integration // false' "$result_file")"

  case "$reason" in
    worker_verify_failed|independent_verify_failed|independent_verify_timed_out|integration_verify_failed|integration_verify_timed_out|worker_commit_failed|worker_history_invalid|no_changes)
      printf 'implement\n'
      return 0
      ;;
  esac

  if [[ "$implementation_status" == 'complete' && "$local_verification_status" == 'passed' \
    && ( "$proof_status" == 'failed' || "$proof_status" == 'blocked' ) \
    && "$unmet_proof_count" -gt 0 ]]; then
    if [[ "$provisional_integration" == 'true' ]]; then
      printf 'proof_verify\n'
    else
      printf 'verify\n'
    fi
    return 0
  fi

  if [[ "$implementation_status" == 'complete' && "$local_verification_status" != 'passed' ]]; then
    printf 'verify\n'
  else
    printf 'implement\n'
  fi
}

_result_allows_auto_proof_repair() {
  local result_file="$1" auto_repair_attempts="$2" repair_count="${3:-0}"
  local status="" reason="" proof_status="" unmet_proof_count="" recommended_next_step=""
  local implementation_status="" local_verification_status="" provisional_integration=""
  local requires_manual_follow_up="" block_classification=""

  status="$(jq -r '.status // empty' "$result_file")"
  reason="$(jq -r '.reason // empty' "$result_file")"
  proof_status="$(jq -r '.proof_status // empty' "$result_file")"
  unmet_proof_count="$(jq -r '(.unmet_proof // []) | length' "$result_file")"
  recommended_next_step="$(jq -r '.recommended_next_step // empty' "$result_file")"
  implementation_status="$(jq -r '.implementation_status // "incomplete"' "$result_file")"
  local_verification_status="$(jq -r '.local_verification_status // "not_run"' "$result_file")"
  provisional_integration="$(jq -r '.provisional_integration // false' "$result_file")"
  requires_manual_follow_up="$(jq -r '.completion_report.requires_manual_follow_up // false' "$result_file")"
  block_classification="$(jq -r '.block_classification // .completion_report.block_classification // "unknown"' "$result_file")"

  if [[ "$status" != 'blocked' \
    || ( "$reason" != 'proof_harness_failure' && "$reason" != 'proof_inconclusive' ) \
    || ( "$proof_status" != 'failed' && "$proof_status" != 'blocked' ) \
    || "$unmet_proof_count" -eq 0 \
    || ( "$recommended_next_step" != 'retry_continue' && "$recommended_next_step" != 'proof_blocked' ) ]]; then
    printf 'false\n'
    return 0
  fi

  if [[ "$recommended_next_step" == 'proof_blocked' && "$provisional_integration" != 'true' ]]; then
    printf 'false\n'
    return 0
  fi

  if [[ "$requires_manual_follow_up" == 'true' ]]; then
    printf 'false\n'
    return 0
  fi
  case "$block_classification" in
    host_mismatch|product_behavior_failed|external_blocker|permission_required|bootstrap_required|runtime_required)
      printf 'false\n'
      return 0
      ;;
  esac

  if [[ "$implementation_status" != 'complete' || "$local_verification_status" != 'passed' ]]; then
    printf 'false\n'
    return 0
  fi

  if (( repair_count < auto_repair_attempts )); then
    printf 'true\n'
  else
    printf 'false\n'
  fi
}

_result_allows_provisional_integration() {
  local result_file="$1"
  local reason="" implementation_status="" local_verification_status="" commit_candidate=""

  reason="$(jq -r '.reason // empty' "$result_file")"
  implementation_status="$(jq -r '.implementation_status // "incomplete"' "$result_file")"
  local_verification_status="$(jq -r '.local_verification_status // "not_run"' "$result_file")"
  commit_candidate="$(jq -r '.commit_candidate // false' "$result_file")"

  if [[ "$reason" != 'proof_harness_failure' && "$reason" != 'proof_inconclusive' ]]; then
    printf 'false\n'
    return 0
  fi

  if [[ "$implementation_status" == 'complete' && "$local_verification_status" == 'passed' && "$commit_candidate" == 'true' ]]; then
    printf 'true\n'
  else
    printf 'false\n'
  fi
}

_result_allows_pending_proof_success() {
  local result_file="$1"
  local reason="" proof_status="" implementation_status="" local_verification_status="" commit_candidate=""

  reason="$(jq -r '.reason // empty' "$result_file")"
  proof_status="$(jq -r '.proof_status // empty' "$result_file")"
  implementation_status="$(jq -r '.implementation_status // "incomplete"' "$result_file")"
  local_verification_status="$(jq -r '.local_verification_status // "not_run"' "$result_file")"
  commit_candidate="$(jq -r '.commit_candidate // false' "$result_file")"

  if [[ "$reason" == 'target_runtime_verification_missing' \
    && "$proof_status" == 'pending_target_runtime' \
    && "$implementation_status" == 'complete' \
    && "$local_verification_status" == 'passed' \
    && "$commit_candidate" == 'true' ]]; then
    printf 'true\n'
  else
    printf 'false\n'
  fi
}

_worker_log_clean_failure_message() {
  local log_excerpt="$1" parsed=""

  parsed="$(printf '%s\n' "$log_excerpt" | jq -rR '
    fromjson?
    | select(type == "object")
    | [
        (.result? | select(type == "string")),
        (.error? | select(type == "string")),
        (if (.error? | type) == "object" then
           (.error.message? | select(type == "string"))
         else empty end),
        (.message? | select(type == "string")),
        (if ((.message? | type) == "object" and (.message.content? | type) == "array") then
           (.message.content[]? | select(type == "object") | .text? | select(type == "string"))
         else empty end)
      ]
    | map(select(. != ""))
    | .[0]? // empty
  ' 2>/dev/null | tail -n 1)"
  if [[ -n "$parsed" ]]; then
    _truncate_text_for_json_arg "$parsed" 500
    return 0
  fi

  _truncate_text_for_json_arg "$(printf '%s\n' "$log_excerpt" | tail -n 1)" 500
}

_coding_agent_failure_assessment_json() {
  local adapter="$1" log_excerpt="$2" classifier_file assessment_json
  classifier_file="$(_coding_agent_adapter_failure_classifier_path "$adapter")"

  if [[ -f "$classifier_file" ]]; then
    if assessment_json="$(printf '%s\n' "$log_excerpt" | bash "$classifier_file" 2>/dev/null)"; then
      if printf '%s\n' "$assessment_json" | jq -e '
        type == "object"
        and .reason == "coding_agent_unavailable"
        and (.message | type == "string" and length > 0)
      ' >/dev/null 2>&1; then
        printf '%s\n' "$assessment_json" | jq -c '{reason,message}'
        return 0
      fi
    fi
  fi

  jq -nc \
    --arg message "$(_worker_log_clean_failure_message "$log_excerpt")" \
    '{reason:"agent_failed",message:$message}'
}

_coding_agent_access_recommended_fix() {
  local adapter="$1" model="$2"
  if [[ -n "$model" ]]; then
    printf 'Restore access or quota for coding agent %s with model %s, or change the matching coding-agent route in .g8ldfish/config.env before retrying.' "$adapter" "$model"
  else
    printf 'Restore access or quota for coding agent %s, or change the matching coding-agent route in .g8ldfish/config.env before retrying.' "$adapter"
  fi
}

_coding_agent_access_fix_prompt() {
  local ticket_id="$1" adapter="$2" model="$3" log_file="$4"
  if [[ -n "$model" ]]; then
    printf 'Inspect %s and .g8ldfish/config.env. The configured coding agent route for ticket %s used %s with model %s, but the agent rejected the request before work started. Confirm access/quota or update the route to an available coding agent/model, then rerun the ticket intentionally.' "$log_file" "$ticket_id" "$adapter" "$model"
  else
    printf 'Inspect %s and .g8ldfish/config.env. The configured coding agent route for ticket %s used %s, but the agent rejected the request before work started. Confirm access/quota or update the route to an available coding agent/model, then rerun the ticket intentionally.' "$log_file" "$ticket_id" "$adapter"
  fi
}

# ── Result Recovery And Fallbacks ─────────────────────────────────────────────
# When a worker exits badly, g8ldfish still tries to preserve enough structured
# evidence to retry safely without pretending the ticket succeeded.
_ensure_worker_result_file() {
  local result_file="$1" ticket_file="$2"
  local ticket_id ticket_title attempt phase log_file completion_report_file verification_contract_json completion_report_json summary recommended_next_step result_tmp
  local failure_log_excerpt retry_mode
  local status='failed' reason='agent_failed'

  if [[ -s "$result_file" ]] && jq -e 'type == "object" and (.id // "") != ""' "$result_file" >/dev/null 2>&1; then
    return 0
  fi

  ticket_id="$(basename "$result_file" .json)"
  if [[ -f "$ticket_file" ]]; then
    ticket_id="$(_jq_text '.id' "$ticket_file")"
    ticket_title="$(_jq_text '.title' "$ticket_file")"
    verification_contract_json="$(_ticket_deterministic_verification_contract_json "$ticket_file")"
  else
    ticket_title="Ticket $ticket_id"
    verification_contract_json='{}'
  fi

  attempt="$(_state_get_ticket_attempt "$ticket_id" 2>/dev/null || printf '1')"
  [[ "$attempt" =~ ^[0-9]+$ && "$attempt" -gt 0 ]] || attempt=1
  phase="$(_state_get_ticket_field "$ticket_id" phase 2>/dev/null || true)"
  [[ -n "$phase" ]] || phase='implement'
  log_file="$RUN_DIR/logs/${ticket_id}.attempt-${attempt}.log"
  completion_report_file="$RUN_DIR/notes/${ticket_id}.attempt-${attempt}.completion.json"
  if [[ -f "$log_file" ]] && grep -E '\[orchestrator\].* hit its [0-9]+s soft timeout\.|agent finished with exit code 124|exit code 124' "$log_file" >/dev/null 2>&1; then
    reason='agent_timed_out'
  fi
  completion_report_json="$(_default_completion_report_json "Worker exited without producing a result file.")"
  if [[ "$reason" == 'agent_timed_out' ]]; then
    completion_report_json="$(_default_completion_report_json "Worker timed out without producing a result file.")"
  fi
  summary="$(_result_summary_for_reason "$reason" "$phase")"
  recommended_next_step="$(_recommended_next_step_for_reason "$reason")"
  retry_mode="$(_worker_retry_mode_for_reason "$reason" "$attempt")"
  failure_log_excerpt="$(_bounded_log_excerpt "$log_file" 12)"

  mkdir -p "$(dirname "$result_file")"
  result_tmp="$(_g8ldfish_temp_file worker-result)"
  jq -n \
    --arg id "$ticket_id" \
    --arg title "$ticket_title" \
    --arg status "$status" \
    --arg reason "$reason" \
    --arg log_file "$log_file" \
    --arg completion_report_file "$completion_report_file" \
    --arg phase "$phase" \
    --arg summary "$summary" \
    --arg recommended_next_step "$recommended_next_step" \
    --arg retry_mode "$retry_mode" \
    --arg failure_log_excerpt "$failure_log_excerpt" \
    --argjson attempt "$attempt" \
    --argjson verification_contract "$verification_contract_json" \
    --argjson completion_report "$completion_report_json" \
    '{
      id:$id,
      title:$title,
      status:$status,
      reason:$reason,
      agent_id:null,
      branch:"",
      worktree:"",
      commit_sha:"",
      log_file:$log_file,
      agent_changelog_file:"",
      agent_lessons_file:"",
      completion_report_file:$completion_report_file,
      phase:$phase,
      attempt:$attempt,
      summary:$summary,
      evidence: ({
        log_file:$log_file,
        completion_report_file:$completion_report_file,
        missing_result_file:true,
        synthetic_result:true
      } + (if $failure_log_excerpt == "" then {} else {failure_log_excerpt:$failure_log_excerpt} end)),
      recommended_next_step:$recommended_next_step,
      retry_mode:$retry_mode,
      completion_verdict:"incomplete",
      unmet_acceptance:[],
      unmet_proof:[],
      proof_status:"not_required",
      implementation_status:"incomplete",
      local_verification_status:"not_run",
      cleanup_status:"not_run",
      block_classification:null,
      commit_candidate:false,
      provisional_integration:false,
      verification_contract:$verification_contract,
      completion_report:$completion_report
    }' > "$result_tmp"
  mv "$result_tmp" "$result_file"
  if [[ "${_g8ldfish_activity_disabled:-false}" == 'true' ]]; then
    _run_verbose_logf 'Worker ticket #%s result recorded: %s%s.' \
      "$ticket_id" \
      "$status" \
      "$(if [[ -n "${reason:-}" ]]; then printf ' (%s)' "$reason"; fi)"
  elif [[ "$status" == 'success' ]]; then
    _run_verbose_logf 'Worker ticket #%s result recorded: %s.' "$ticket_id" "$status"
  else
    _run_logf 'Worker ticket #%s result recorded: %s%s.' \
      "$ticket_id" \
      "$status" \
      "$(if [[ -n "${reason:-}" ]]; then printf ' (%s)' "$reason"; fi)"
  fi
}

_write_worker_setup_failure_result() {
  local result_file="$1" ticket_file="$2" attempt="$3" branch="$4" assigned_base_sha="$5"
  local ticket_id ticket_title summary result_tmp

  ticket_id="$(_jq_text '.id' "$ticket_file")"
  ticket_title="$(_jq_text '.title' "$ticket_file")"
  summary="$(_result_summary_for_reason 'worker_history_invalid' 'implement')"
  result_tmp="$(_g8ldfish_temp_file worker-setup-failure)"
  jq -n \
    --arg id "$ticket_id" \
    --arg title "$ticket_title" \
    --arg branch "$branch" \
    --arg assigned_base_sha "$assigned_base_sha" \
    --arg summary "$summary" \
    --argjson attempt "$attempt" \
    '{
      id:$id,
      title:$title,
      status:"failed",
      reason:"worker_history_invalid",
      agent_id:null,
      branch:$branch,
      worktree:"",
      commit_sha:"",
      assigned_base_sha:$assigned_base_sha,
      log_file:"",
      agent_changelog_file:"",
      agent_lessons_file:"",
      completion_report_file:"",
      phase:"implement",
      attempt:$attempt,
      summary:$summary,
      evidence:{setup_validation_failed:true},
      recommended_next_step:"retry_fresh",
      retry_mode:"fresh",
      completion_verdict:"incomplete",
      unmet_acceptance:[],
      unmet_proof:[],
      proof_status:"not_required",
      implementation_status:"incomplete",
      local_verification_status:"not_run",
      cleanup_status:"not_run",
      block_classification:null,
      commit_candidate:false,
      provisional_integration:false,
      verification_contract:{},
      completion_report:{}
    }' > "$result_tmp"
  mv "$result_tmp" "$result_file"
  _run_logf 'Worker ticket #%s rejected unsafe continue state before launch.' "$ticket_id"
}

_latest_worker_result_snapshot() {
  local ticket_id="$1" candidate base candidate_attempt
  local latest_file='' latest_attempt=0

  for candidate in "$RUN_DIR/results/${ticket_id}.attempt-"*.json; do
    [[ -f "$candidate" ]] || continue
    base="$(basename "$candidate")"
    candidate_attempt="${base#${ticket_id}.attempt-}"
    candidate_attempt="${candidate_attempt%.json}"
    [[ "$candidate_attempt" =~ ^[0-9]+$ ]] || continue
    if ((candidate_attempt > latest_attempt)); then
      latest_attempt="$candidate_attempt"
      latest_file="$candidate"
    fi
  done
  [[ -n "$latest_file" ]] || return 1
  printf '%s\n' "$latest_file"
}

# ── Worker Job Execution ──────────────────────────────────────────────────────
# This owns one ticket attempt: launch, local verification, completion gate,
# independent verification, and the result JSON consumed by orchestration.
_proof_verify_worktree_is_immutable() {
  local worktree="$1" expected_sha="$2" actual_sha status_text
  actual_sha="$(git -C "$worktree" rev-parse HEAD 2>/dev/null || true)"
  [[ -n "$actual_sha" && "$actual_sha" == "$expected_sha" ]] || return 1
  status_text="$(git -C "$worktree" status --porcelain --untracked-files=all 2>/dev/null || true)"
  [[ -z "$status_text" ]]
}

_reset_proof_verify_worktree() {
  local worktree="$1" expected_sha="$2"
  _abort_in_progress_git_operation "$worktree"
  git -C "$worktree" reset --hard "$expected_sha" > /dev/null 2>&1 || return $?
  git -C "$worktree" clean -fdx > /dev/null 2>&1
}

_execute_worker_job() {
  local ticket_file="$1" result_file="$2" base_sha="$3" attempt="${4:-1}" retry_mode="${5:-fresh}" previous_result_file="${6:-}" execution_phase="${7:-implement}" _g8ldfish_activity_disabled="${8:-false}"
  local ticket_id ticket_title branch worktree prompt_file log_file commit_sha candidate_sha status reason agent_id agent_changelog_file agent_lessons_file
  local evidence_json summary recommended_next_step worker_rc verify_rc worker_timeout_seconds worker_base_timeout_seconds worker_timeout_fail_buffer_seconds worker_timeout_retry_count
  local worker_start_epoch worker_started_at worker_forced_end
  local timeout_meta_file timeout_meta_json timeout_meta_input_file worker_log_excerpt worker_last_log_line worker_clean_log_message failure_assessment_json
  local failure_error failure_recommended_fix failure_agent_fix_prompt
  local verify_cmd_rc verify_cmd_timeout_seconds
  local completion_report_file verification_contract_json completion_report_json completion_verdict proof_status unmet_acceptance_json unmet_proof_json
  local completion_mode target_runtime host_runtime available_proof_runtimes contract_gate_json
  local implementation_status local_verification_status cleanup_status block_classification commit_candidate result_phase
  local worker_commit_rc worker_commit_failure_reason
  local previous_completion_report_json previous_implementation_status previous_local_verification_status previous_cleanup_status previous_block_classification
  local phase_meta_json bootstrap_context_json request_json decision_json request_inbox_dir request_lookup_rc result_tmp
  local explicit_implementation_status explicit_local_verification_status explicit_cleanup_status
  local coding_agent_selection_json selected_coding_agent selected_coding_agent_model
  local orchestrator_brief_json orchestrator_brief_file
  local reconstruct_proof_candidate='false' integrated_candidate_sha='' proof_target_sha='' proof_worktree_mutated='false'
  local result_provisional_integration='false' result_integrated_commit_sha='' result_integration_branch=''
  local worker_data=() line

  ticket_id=$(_jq_text '.id' "$ticket_file")
  ticket_title=$(_jq_text '.title' "$ticket_file")
  _run_logf 'Ticket #%s started: %s' "$ticket_id" "$ticket_title"
  _run_verbose_logf 'Worker ticket #%s attempt %s (%s, %s).' "$ticket_id" "$attempt" "$execution_phase" "$retry_mode"
  prompt_file="$RUN_DIR/tickets/${ticket_id}.attempt-${attempt}.prompt.md"
  log_file="$RUN_DIR/logs/${ticket_id}.attempt-${attempt}.log"
  completion_report_file="$RUN_DIR/notes/${ticket_id}.attempt-${attempt}.completion.json"
  if [[ -n "${G8LDFISH_SCHEDULED_VERIFICATION_CONTRACT_JSON:-}" ]]; then
    verification_contract_json="$(printf '%s\n' "$G8LDFISH_SCHEDULED_VERIFICATION_CONTRACT_JSON" | jq -ce 'select(type == "object")')" \
      || _error "Ticket #$ticket_id received an invalid frozen verification contract."
  else
    verification_contract_json="$(_ticket_verification_contract_json "$ticket_file")"
  fi
  if [[ -n "${G8LDFISH_SCHEDULED_TICKET_CONTRACT_OID:-}" ]] \
    && [[ "$(git -C "$PROJECT_ROOT" hash-object --no-filters "$ticket_file" 2>/dev/null || true)" != "$G8LDFISH_SCHEDULED_TICKET_CONTRACT_OID" ]]; then
    _error "Ticket #$ticket_id contract snapshot changed during coordinator-owned contract assessment."
  fi
  completion_report_json="$(_default_completion_report_json "Completion report missing.")"
  completion_verdict='incomplete'
  proof_status='not_required'
  unmet_acceptance_json='[]'
  unmet_proof_json='[]'
  implementation_status='incomplete'
  local_verification_status='not_run'
  cleanup_status='not_run'
  block_classification=''
  commit_candidate='false'
  worker_commit_failure_reason=''
  failure_error=''
  failure_recommended_fix=''
  failure_agent_fix_prompt=''
  result_phase="$execution_phase"
  previous_completion_report_json='{}'
  previous_implementation_status='incomplete'
  previous_local_verification_status='not_run'
  previous_cleanup_status='not_run'
  previous_block_classification=''
  verify_cmd_rc=''
  verify_cmd_timeout_seconds=''
  completion_mode="$(printf '%s\n' "$verification_contract_json" | jq -r '.completion_mode // "local_only"')"
  target_runtime="$(printf '%s\n' "$verification_contract_json" | jq -r '.target_runtime // empty')"
  host_runtime="$(_current_host_runtime)"
  available_proof_runtimes="$(_available_proof_runtimes_text)"

  if [[ -f "$previous_result_file" ]]; then
    previous_completion_report_json="$(jq -c '.completion_report // {}' "$previous_result_file")"
    previous_implementation_status="$(jq -r '.implementation_status // "incomplete"' "$previous_result_file")"
    previous_local_verification_status="$(jq -r '.local_verification_status // "not_run"' "$previous_result_file")"
    previous_cleanup_status="$(jq -r '.cleanup_status // "not_run"' "$previous_result_file")"
    previous_block_classification="$(jq -r '.block_classification // empty' "$previous_result_file")"
  fi

  if [[ "$retry_mode" == "continue" && -f "$previous_result_file" ]]; then
    branch=$(jq -r '.branch // empty' "$previous_result_file")
    worktree=$(jq -r '.worktree // empty' "$previous_result_file")
    agent_id=$(jq -r '.agent_id // empty' "$previous_result_file")
    if [[ "$execution_phase" == 'proof_verify' \
      && "$(jq -r '.provisional_integration // false' "$previous_result_file")" == 'true' \
    ]]; then
      integrated_candidate_sha="$(jq -r '.integrated_commit_sha // empty' "$previous_result_file")"
      if [[ ! "$integrated_candidate_sha" =~ ^[0-9a-fA-F]{40,64}$ ]] \
        || ! git -C "$INTEGRATION_DIR" cat-file -e "${integrated_candidate_sha}^{commit}" 2>/dev/null \
        || ! git -C "$INTEGRATION_DIR" merge-base --is-ancestor "$integrated_candidate_sha" HEAD 2>/dev/null; then
        _write_worker_setup_failure_result "$result_file" "$ticket_file" "$attempt" "$branch" "$integrated_candidate_sha"
        return 0
      fi
      # Proof recovery validates the authoritative current integration tree,
      # not merely the older ticket commit that first introduced the code.
      proof_target_sha="$(git -C "$INTEGRATION_DIR" rev-parse HEAD)"
      base_sha="$proof_target_sha"
      result_provisional_integration='true'
      result_integrated_commit_sha="$integrated_candidate_sha"
      result_integration_branch="$(jq -r '.integration_branch // empty' "$previous_result_file")"
      if [[ -n "$worktree" || -n "$branch" ]]; then
        _cleanup_worker_result_git_state "$previous_result_file" "$RUN_ID"
      fi
      branch=''
      worktree=''
      agent_id=''
      reconstruct_proof_candidate='true'
    elif [[ -n "$worktree" ]]; then
      base_sha="$(jq -r '.assigned_base_sha // empty' "$previous_result_file")"
      if [[ -z "$base_sha" ]] || ! _worktree_matches_assignment "$RUN_ID" "$worktree" "$branch"; then
        _write_worker_setup_failure_result "$result_file" "$ticket_file" "$attempt" "$branch" "$base_sha"
        return 0
      fi
    fi
  else
    branch=''
    worktree=''
    agent_id=''
  fi

  if [[ -z "$worktree" || ! -d "$worktree" ]]; then
    if [[ "$reconstruct_proof_candidate" == 'true' ]]; then
      _run_verbose_logf 'Worker ticket #%s rebuilding immutable proof verification from integration commit %s.' "$ticket_id" "$proof_target_sha"
    else
      _run_verbose_logf 'Worker ticket #%s preparing fresh worktree.' "$ticket_id"
    fi
    while IFS= read -r line || [[ -n "$line" ]]; do
      worker_data+=("$line")
    done < <(_prepare_worker_worktree "$RUN_ID" "$ticket_id" "$ticket_title" "$base_sha" "$attempt")
    [[ "${#worker_data[@]}" -ge 2 ]] || _error "Failed to prepare worker worktree for ticket $ticket_id."
    branch="${worker_data[0]}"
    worktree="${worker_data[1]}"
    agent_id="$(_worker_agent_id "$ticket_id" "$attempt")"
    if [[ "$reconstruct_proof_candidate" != 'true' ]]; then
      retry_mode='fresh'
      execution_phase='implement'
      result_phase='implement'
    fi
  elif [[ -z "$agent_id" ]]; then
    agent_id="$(_worker_agent_id "$ticket_id" "$attempt")"
  fi

  request_inbox_dir="$(_ticket_request_inbox_dir "$ticket_id" "$attempt")"
  rm -rf "$request_inbox_dir"
  mkdir -p "$request_inbox_dir"

  bootstrap_context_json="$(_bootstrap_worker_context_json "$worktree" "$ticket_id" "$attempt")"
  if [[ "$(printf '%s\n' "$bootstrap_context_json" | jq -r '.status // "ready"')" == 'request' ]]; then
    _run_logf 'Worker ticket #%s needs a bootstrap capability request before launch.' "$ticket_id"
    request_json="$(_capability_request_json \
      "$ticket_id" \
      "$attempt" \
      "$(printf '%s\n' "$bootstrap_context_json" | jq -r '.request_type')" \
      "$(printf '%s\n' "$bootstrap_context_json" | jq -r '.request_subtype')" \
      'orchestrator' \
      "$(printf '%s\n' "$bootstrap_context_json" | jq -r '.summary')" \
      "$(printf '%s\n' "$bootstrap_context_json" | jq -r '.justification')" \
      "$(printf '%s\n' "$bootstrap_context_json" | jq -r '.requested_action')" \
      "$(printf '%s\n' "$bootstrap_context_json" | jq -r '.risk // "medium"')" \
      '{}'
    )"
    decision_json="$(_capability_request_decision_json "$request_json")"
    request_json="$(printf '%s\n' "$request_json" | jq --arg status "$(printf '%s\n' "$decision_json" | jq -r '.decision // "pending"')" '.status = $status')"
    _persist_capability_request_json "$request_json" > /dev/null
    _persist_capability_decision_json "$decision_json" > /dev/null
    _write_capability_request_result \
      "$result_file" "$ticket_id" "$ticket_title" "$attempt" "$branch" "$worktree" "$agent_id" "$log_file" \
      '' '' "$completion_report_file" "$retry_mode" "$verification_contract_json" "$completion_report_json" \
      "$implementation_status" "$local_verification_status" "$cleanup_status" "$request_json" "$decision_json" '' '' "$base_sha"
    _run_logf 'Worker ticket #%s paused for capability decision.' "$ticket_id"
    return 0
  fi

  agent_changelog_file="$(_agent_temp_root)/${agent_id}_CHANGELOG.md"
  agent_lessons_file="$(_agent_temp_root)/${agent_id}_LESSONS_LEARNED.md"
  timeout_meta_file="$(_agent_timeout_meta_file "$agent_id")"
  worker_base_timeout_seconds="$(_ticket_worker_base_timeout_seconds "$ticket_file")"
  worker_timeout_fail_buffer_seconds="$(_worker_timeout_fail_buffer_seconds)"
  worker_timeout_retry_count="$(_ticket_worker_timeout_retry_count "$previous_result_file")"
  worker_timeout_seconds="$(_ticket_worker_timeout_seconds "$ticket_file" "$previous_result_file")"
  coding_agent_selection_json="$(_coding_agent_selection_for_ticket_json "$ticket_file")"
  selected_coding_agent="$(printf '%s\n' "$coding_agent_selection_json" | jq -r '.adapter')"
  selected_coding_agent_model="$(printf '%s\n' "$coding_agent_selection_json" | jq -r '.model // empty')"
  orchestrator_brief_json="$(_orchestrator_brief_json "$ticket_file" "$worktree" "$attempt" "$retry_mode" "$execution_phase" "$previous_result_file" "$verification_contract_json" "$coding_agent_selection_json")"
  if [[ -n "${G8LDFISH_SCHEDULED_TICKET_CONTRACT_OID:-}" ]] \
    && [[ "$(git -C "$PROJECT_ROOT" hash-object --no-filters "$ticket_file" 2>/dev/null || true)" != "$G8LDFISH_SCHEDULED_TICKET_CONTRACT_OID" ]]; then
    _error "Ticket #$ticket_id contract snapshot changed during coordinator-owned brief generation."
  fi
  orchestrator_brief_file="$(printf '%s\n' "$orchestrator_brief_json" | jq -r '.output_file // empty')"
  worker_start_epoch="$(date -u +%s)"
  worker_started_at="$(_timestamp_at_epoch "$worker_start_epoch")"
  worker_forced_end="$(_timestamp_at_epoch "$((worker_start_epoch + worker_timeout_seconds))")"
  : > "$agent_changelog_file"
  : > "$agent_lessons_file"
  rm -f "$completion_report_file"
  rm -f "$timeout_meta_file"
  _write_worker_prompt "$ticket_file" "$prompt_file" "$agent_changelog_file" "$agent_lessons_file" "$completion_report_file" "$attempt" "$retry_mode" "$previous_result_file" "$execution_phase" "$orchestrator_brief_file"
  _run_verbose_logf 'Worker ticket #%s launching %s agent %s (model=%s, started_at=%s, timeout_w_buffer=%ss, forced_end=%s, log=%s).' "$ticket_id" "$selected_coding_agent" "$agent_id" "${selected_coding_agent_model:-default}" "$worker_started_at" "$worker_timeout_seconds" "$worker_forced_end" "$log_file"

  commit_sha=''
  status='failed'
  reason='agent_failed'

  export ORCHESTRATOR_ASSIGNED_BASE_SHA="$base_sha"
  if _run_worker_agent "$worktree" "$ticket_file" "$prompt_file" "$log_file" "$agent_id" "$agent_changelog_file" "$agent_lessons_file" "$completion_report_file" "$attempt" "$retry_mode" "$execution_phase" "$previous_result_file"; then
    worker_rc=0
  else
    worker_rc=$?
  fi
  unset ORCHESTRATOR_ASSIGNED_BASE_SHA
  if [[ -n "${G8LDFISH_SCHEDULED_TICKET_CONTRACT_OID:-}" ]] \
    && [[ "$(git -C "$PROJECT_ROOT" hash-object --no-filters "$ticket_file" 2>/dev/null || true)" != "$G8LDFISH_SCHEDULED_TICKET_CONTRACT_OID" ]]; then
    worker_rc=65
    status='failed'
    reason='ticket_contract_changed'
    summary='The worker changed its coordinator-owned ticket contract snapshot, so Goldfish rejected the attempt.'
    failure_error='The worker changed its immutable ticket contract snapshot during execution.'
    failure_recommended_fix='Restore the ticket contract and rerun without changing coordinator-owned ticket metadata.'
    failure_agent_fix_prompt="Implement ticket $ticket_id without modifying its Goldfish ticket contract snapshot, then rerun the required verification."
  fi
  if [[ "$execution_phase" == 'proof_verify' ]] \
    && ! _proof_verify_worktree_is_immutable "$worktree" "$proof_target_sha"; then
    proof_worktree_mutated='true'
    worker_rc=65
    status='failed'
    reason='proof_candidate_modified'
    summary='Proof recovery changed the saved implementation, so Goldfish rejected the attempt.'
    recommended_next_step='retry_continue'
    failure_error='The proof-only worker changed tracked or untracked files in its immutable checkout.'
    failure_recommended_fix='Rerun proof recovery without changing product code, tests, fixtures, configuration, or proof harness files.'
    failure_agent_fix_prompt="Verify ticket $ticket_id in run $RUN_ID against the supplied checkout without modifying it. Put all disposable proof files under ORCHESTRATOR_TEMP_ROOT, then run: g8ldfish resume $RUN_ID"
    _reset_proof_verify_worktree "$worktree" "$proof_target_sha" || true
  fi
  if [[ "$worker_rc" -eq 0 ]]; then
    _run_verbose_logf 'Worker ticket #%s agent finished with exit code %s.' "$ticket_id" "$worker_rc"
  else
    _run_logf 'Worker ticket #%s agent finished with exit code %s.' "$ticket_id" "$worker_rc"
  fi
  if [[ "$worker_rc" -eq 124 && -f "$completion_report_file" ]]; then
    completion_report_json="$(_read_completion_report_json "$completion_report_file")"
    phase_meta_json="$(_completion_phase_metadata_json "$completion_report_json" "$verification_contract_json")"
    completion_verdict="$(printf '%s\n' "$completion_report_json" | jq -r '.verdict // "incomplete"')"
    explicit_implementation_status="$(printf '%s\n' "$completion_report_json" | jq -r '.phases.implementation // empty')"
    explicit_local_verification_status="$(printf '%s\n' "$completion_report_json" | jq -r '.phases.local_verification // empty')"
    explicit_cleanup_status="$(printf '%s\n' "$completion_report_json" | jq -r '.phases.cleanup // empty')"
    implementation_status="$(printf '%s\n' "$phase_meta_json" | jq -r '.implementation_status // "incomplete"')"
    local_verification_status="$(printf '%s\n' "$phase_meta_json" | jq -r '.local_verification_status // "not_run"')"
    cleanup_status="$(printf '%s\n' "$phase_meta_json" | jq -r '.cleanup_status // "not_run"')"
    if [[ "$completion_verdict" != 'incomplete' && "$explicit_implementation_status" == 'complete' && "$explicit_local_verification_status" == 'passed' && "$explicit_cleanup_status" == 'complete' ]]; then
      _run_logf 'Worker ticket #%s timed out after writing a completion report; continuing finalization from the report.' "$ticket_id"
      worker_rc=0
    fi
  fi
  request_lookup_rc=1
  if [[ "$proof_worktree_mutated" != 'true' ]]; then
    if request_json="$(_latest_capability_request_from_inbox "$ticket_id" "$attempt" 2>/dev/null)"; then
    local request_type="" request_decision="" capability_commit_sha=""
    _run_logf 'Worker ticket #%s submitted a capability request.' "$ticket_id"
    decision_json="$(_capability_request_decision_json "$request_json")"
    request_json="$(printf '%s\n' "$request_json" | jq --arg status "$(printf '%s\n' "$decision_json" | jq -r '.decision // "pending"')" '.status = $status')"
    _persist_capability_request_json "$request_json" > /dev/null
    _persist_capability_decision_json "$decision_json" > /dev/null
    if [[ -f "$completion_report_file" ]]; then
      completion_report_json="$(_read_completion_report_json "$completion_report_file")"
      phase_meta_json="$(_completion_phase_metadata_json "$completion_report_json" "$verification_contract_json")"
      implementation_status="$(printf '%s\n' "$phase_meta_json" | jq -r '.implementation_status // "incomplete"')"
      local_verification_status="$(printf '%s\n' "$phase_meta_json" | jq -r '.local_verification_status // "not_run"')"
      cleanup_status="$(printf '%s\n' "$phase_meta_json" | jq -r '.cleanup_status // "not_run"')"
    fi
    request_type="$(printf '%s\n' "$request_json" | jq -r '.type // empty')"
    request_decision="$(printf '%s\n' "$decision_json" | jq -r '.decision // "pending"')"
    if [[ "$request_type" == 'runtime' \
      && "$request_decision" == 'pending' \
      && "$implementation_status" == 'complete' \
      && "$local_verification_status" == 'passed' \
      && "$cleanup_status" == 'complete' ]]; then
      local allow_empty_commit='false'
      if _ticket_allows_empty_commit "$ticket_file"; then
        allow_empty_commit='true'
      fi
      worker_commit_failure_reason=''
      if capability_commit_sha="$(_finalize_worker_commit_sha "$worktree" "$ticket_id" "$ticket_title" "$base_sha" "$allow_empty_commit")"; then
        _run_logf 'Worker ticket #%s committed runtime-pending worker changes (%s).' "$ticket_id" "$capability_commit_sha"
      else
        worker_commit_rc=$?
        case "$worker_commit_rc" in
          2) capability_commit_sha='' ;;
          3) worker_commit_failure_reason='worker_history_invalid' ;;
          *) worker_commit_failure_reason='worker_commit_failed' ;;
        esac
      fi
    fi
    _write_capability_request_result \
      "$result_file" "$ticket_id" "$ticket_title" "$attempt" "$branch" "$worktree" "$agent_id" "$log_file" \
      "$agent_changelog_file" "$agent_lessons_file" "$completion_report_file" "$retry_mode" "$verification_contract_json" "$completion_report_json" \
      "$implementation_status" "$local_verification_status" "$cleanup_status" "$request_json" "$decision_json" "$capability_commit_sha" "$worker_commit_failure_reason" "$base_sha"
    _run_logf 'Worker ticket #%s paused after capability request.' "$ticket_id"
      return 0
    else
      request_lookup_rc=$?
    fi
  fi
  if [[ "$request_lookup_rc" -eq 2 ]]; then
    worker_rc=65
    status='failed'
    reason='invalid_capability_request'
    summary='The worker wrote a capability request that Goldfish could not safely understand.'
    recommended_next_step='retry_fresh'
    failure_error='The worker wrote more than one capability request file for this attempt.'
    failure_recommended_fix='Keep exactly one capability request JSON file for each ticket attempt, then retry the ticket.'
    failure_agent_fix_prompt="Inspect the capability request inbox for ticket $ticket_id in run $RUN_ID. Keep exactly one documented request JSON file; do not bypass the capability gate. Then run: g8ldfish retry $RUN_ID"
    _run_logf 'Worker ticket #%s submitted an invalid capability request; the ticket will follow the bounded failure policy.' "$ticket_id"
  elif [[ "$request_lookup_rc" -ge 3 && "$request_lookup_rc" -le 5 ]]; then
    worker_rc=65
    status='failed'
    reason='invalid_capability_request'
    summary='The worker wrote a capability request that Goldfish could not safely understand.'
    recommended_next_step='retry_fresh'
    case "$request_lookup_rc" in
      3)
        failure_error='The capability request was not a valid JSON object with string type and subtype fields.'
        failure_recommended_fix='Write one valid capability request JSON object, then retry the ticket.'
        ;;
      4)
        failure_error='The capability request used an unsupported type and subtype combination.'
        failure_recommended_fix='Use one documented capability request type/subtype pair, then retry the ticket.'
        ;;
      5)
        failure_error='The capability request risk must be low, medium, or high.'
        failure_recommended_fix='Set risk to low, medium, or high, then retry the ticket.'
        ;;
    esac
    failure_agent_fix_prompt="Inspect the capability request JSON for ticket $ticket_id in run $RUN_ID. Correct only the validation error reported by Goldfish; do not bypass the capability gate. Then run: g8ldfish retry $RUN_ID"
    _run_logf 'Worker ticket #%s submitted an invalid capability request; the ticket will follow the bounded failure policy.' "$ticket_id"
  fi
  if [[ "$worker_rc" -eq 0 ]]; then
    _run_verbose_logf 'Worker ticket #%s running local verification.' "$ticket_id"
    if [[ -n "$VERIFY_CMD" && "$VERIFY_CMD" != "true" ]]; then
      verify_cmd_timeout_seconds="$(_verify_cmd_timeout_seconds)"
    fi
    if _run_worker_verify "$worktree" "$log_file"; then
      verify_rc=0
    else
      verify_rc=$?
    fi
    if [[ "$execution_phase" == 'proof_verify' ]] \
      && ! _proof_verify_worktree_is_immutable "$worktree" "$proof_target_sha"; then
      proof_worktree_mutated='true'
      worker_rc=65
      verify_rc=65
      status='failed'
      reason='proof_candidate_modified'
      summary='Local proof verification changed the saved implementation, so Goldfish rejected the attempt.'
      recommended_next_step='retry_continue'
      failure_error='The proof-only verification command changed tracked or untracked files in its immutable checkout.'
      failure_recommended_fix='Run proof tools against a disposable copy under ORCHESTRATOR_TEMP_ROOT instead of writing into the saved implementation.'
      failure_agent_fix_prompt="Repair the proof command for ticket $ticket_id in run $RUN_ID so it writes only under ORCHESTRATOR_TEMP_ROOT, then run: g8ldfish resume $RUN_ID"
      _reset_proof_verify_worktree "$worktree" "$proof_target_sha" || true
    fi
    if [[ -n "$VERIFY_CMD" && "$VERIFY_CMD" != "true" ]]; then
      verify_cmd_rc="$verify_rc"
    fi
    if [[ "$verify_rc" -eq 0 ]]; then
      _run_verbose_logf 'Worker ticket #%s local verification finished with exit code %s.' "$ticket_id" "$verify_rc"
    else
      _run_logf 'Worker ticket #%s local verification finished with exit code %s.' "$ticket_id" "$verify_rc"
    fi
    if [[ "$verify_rc" -eq 0 ]]; then
      contract_gate_json="$(_completion_contract_gate_json "$ticket_file" "$completion_report_file" "$worktree" "$verification_contract_json")"
      status="$(printf '%s\n' "$contract_gate_json" | jq -r '.status')"
      reason="$(printf '%s\n' "$contract_gate_json" | jq -r '.reason // ""')"
      summary="$(printf '%s\n' "$contract_gate_json" | jq -r '.summary // ""')"
      failure_recommended_fix="$(printf '%s\n' "$contract_gate_json" | jq -r '.recommended_fix // empty')"
      failure_agent_fix_prompt="$(printf '%s\n' "$contract_gate_json" | jq -r '.agent_fix_prompt // empty')"
      recommended_next_step="$(printf '%s\n' "$contract_gate_json" | jq -r '.recommended_next_step // "manual_review"')"
      completion_report_json="$(printf '%s\n' "$contract_gate_json" | jq -c '.completion_report // {}')"
      completion_verdict="$(printf '%s\n' "$contract_gate_json" | jq -r '.completion_verdict // "incomplete"')"
      proof_status="$(printf '%s\n' "$contract_gate_json" | jq -r '.proof_status // "not_required"')"
      unmet_acceptance_json="$(printf '%s\n' "$contract_gate_json" | jq -c '.unmet_acceptance // []')"
      unmet_proof_json="$(printf '%s\n' "$contract_gate_json" | jq -c '.unmet_proof // []')"
      implementation_status="$(printf '%s\n' "$contract_gate_json" | jq -r '.implementation_status // "incomplete"')"
      local_verification_status="$(printf '%s\n' "$contract_gate_json" | jq -r '.local_verification_status // "not_run"')"
      cleanup_status="$(printf '%s\n' "$contract_gate_json" | jq -r '.cleanup_status // "not_run"')"
      block_classification="$(printf '%s\n' "$contract_gate_json" | jq -r '.block_classification // empty')"
      commit_candidate="$(printf '%s\n' "$contract_gate_json" | jq -r '.commit_candidate // false')"
      if [[ "$execution_phase" == 'proof_verify' && "$status" == 'success' ]]; then
        commit_sha=''
        reason='already_satisfied'
        summary="$(_result_summary_for_reason 'already_satisfied' 'verify')"
        recommended_next_step="$(_recommended_next_step_for_reason 'already_satisfied')"
        _run_verbose_logf 'Worker ticket #%s proved the current integration tree without changing it.' "$ticket_id"
      elif [[ "$status" == 'success' || "$commit_candidate" == 'true' ]]; then
        local allow_empty_commit='false'
        if _ticket_allows_empty_commit "$ticket_file"; then
          allow_empty_commit='true'
        fi
        if commit_sha="$(_finalize_worker_commit_sha "$worktree" "$ticket_id" "$ticket_title" "$base_sha" "$allow_empty_commit")"; then
          _run_verbose_logf 'Worker ticket #%s committed worker changes (%s).' "$ticket_id" "$commit_sha"
        else
          worker_commit_rc=$?
          case "$worker_commit_rc" in
            2)
              if [[ "$status" == 'success' \
                && "$completion_verdict" == 'complete' \
                && "$implementation_status" == 'complete' \
                && "$local_verification_status" == 'passed' \
                && ( "$proof_status" == 'passed' || "$proof_status" == 'not_required' ) ]]; then
                reason='already_satisfied'
                summary="$(_result_summary_for_reason 'already_satisfied' 'implement')"
                recommended_next_step="$(_recommended_next_step_for_reason 'already_satisfied')"
                _run_verbose_logf 'Worker ticket #%s produced no commit because the integration branch already satisfies the verified ticket contract.' "$ticket_id"
              elif [[ "$status" == 'success' ]]; then
                status='failed'
                reason='no_changes'
                summary="$(_result_summary_for_reason 'no_changes' 'implement')"
                recommended_next_step="$(_recommended_next_step_for_reason 'no_changes')"
              fi
              ;;
            3)
              status='failed'
              reason='worker_history_invalid'
              summary="$(_result_summary_for_reason "$reason" 'implement')"
              recommended_next_step="$(_recommended_next_step_for_reason "$reason")"
              ;;
            *)
              status='failed'
              reason='worker_commit_failed'
              summary="$(_result_summary_for_reason "$reason" 'implement')"
              recommended_next_step="$(_recommended_next_step_for_reason "$reason")"
              ;;
          esac
        fi
      else
        commit_sha=''
      fi
    elif [[ "$proof_worktree_mutated" != 'true' ]]; then
      if [[ "$verify_rc" -eq 124 ]]; then
        reason='worker_verify_timed_out'
      else
        reason='worker_verify_failed'
      fi
    fi
  elif [[ "$worker_rc" -eq 124 ]]; then
    if [[ "$execution_phase" == 'verify' || "$execution_phase" == 'proof_verify' ]]; then
      reason='worker_verify_timed_out'
    else
      reason='agent_timed_out'
    fi
  elif [[ "$execution_phase" == 'verify' || "$execution_phase" == 'proof_verify' ]]; then
    reason='worker_verify_failed'
  fi

  if [[ -z "${summary:-}" ]]; then
    summary="$(_result_summary_for_reason "$reason" "$execution_phase")"
  fi
  if [[ -z "${recommended_next_step:-}" ]]; then
    recommended_next_step="$(_recommended_next_step_for_reason "$reason")"
  fi
  if [[ -f "$completion_report_file" ]]; then
    completion_report_json="$(_read_completion_report_json "$completion_report_file")"
  elif [[ ( "$execution_phase" == 'verify' || "$execution_phase" == 'proof_verify' ) && -f "$previous_result_file" ]]; then
    completion_report_json="$previous_completion_report_json"
  fi
  phase_meta_json="$(_completion_phase_metadata_json "$completion_report_json" "$verification_contract_json")"
  implementation_status="$(printf '%s\n' "$phase_meta_json" | jq -r '.implementation_status // "incomplete"')"
  local_verification_status="$(printf '%s\n' "$phase_meta_json" | jq -r '.local_verification_status // "not_run"')"
  cleanup_status="$(printf '%s\n' "$phase_meta_json" | jq -r '.cleanup_status // "not_run"')"
  block_classification="$(printf '%s\n' "$phase_meta_json" | jq -r '.block_classification // empty')"

  if [[ ( "$execution_phase" == 'verify' || "$execution_phase" == 'proof_verify' ) && ! -f "$completion_report_file" && -f "$previous_result_file" ]]; then
    implementation_status="$previous_implementation_status"
    local_verification_status="$previous_local_verification_status"
    cleanup_status="$previous_cleanup_status"
    if [[ -z "$block_classification" ]]; then
      block_classification="$previous_block_classification"
    fi
  fi

  case "$reason" in
    agent_failed|agent_timed_out|acceptance_incomplete|'')
      if [[ "$implementation_status" == 'complete' && "$local_verification_status" != 'passed' ]]; then
        status='failed'
        if [[ "$local_verification_status" == 'failed' ]]; then
          reason='worker_verify_failed'
        elif [[ "$reason" == 'agent_timed_out' ]]; then
          reason='worker_verify_timed_out'
        else
          reason='worker_verify_required'
        fi
        summary="$(_result_summary_for_reason "$reason" 'verify')"
        recommended_next_step="$(_recommended_next_step_for_reason "$reason")"
      fi
      ;;
  esac

  if [[ "$reason" == worker_verify_* ]]; then
    result_phase='verify'
  fi

  # Every post-worker gate needs one immutable revision, including the
  # already-satisfied path where no new worker commit exists.
  candidate_sha="${commit_sha:-$base_sha}"

  timeout_meta_json="$(_read_timeout_meta_file "$timeout_meta_file")"
  worker_log_excerpt=''
  if [[ "$status" != 'success' ]]; then
    worker_log_excerpt="$(_bounded_log_excerpt "$log_file" 12)"
  fi
  if [[ "$reason" == 'agent_timed_out' ]]; then
    if [[ "$(printf '%s\n' "$timeout_meta_json" | jq -r '.wrap_up_completed')" == 'true' ]]; then
      summary='Agent execution hit its time budget, completed timeout wrap-up, and left retry context.'
    elif [[ "$(printf '%s\n' "$timeout_meta_json" | jq -r '.timeout_harvest_source')" != 'none' ]]; then
      summary="Agent execution hit its time budget; g8ldfish salvaged retry context from $(printf '%s\n' "$timeout_meta_json" | jq -r '.timeout_harvest_source')."
    fi
  elif [[ "$reason" == 'agent_failed' ]]; then
    if [[ -n "${worker_log_excerpt//[[:space:]]/}" ]]; then
      worker_last_log_line="$(_truncate_text_for_json_arg "$(printf '%s\n' "$worker_log_excerpt" | tail -n 1)" 500)"
      failure_assessment_json="$(_coding_agent_failure_assessment_json "$selected_coding_agent" "$worker_log_excerpt")"
      worker_clean_log_message="$(printf '%s\n' "$failure_assessment_json" | jq -r '.message')"
      if [[ "$(printf '%s\n' "$failure_assessment_json" | jq -r '.reason')" == 'coding_agent_unavailable' ]]; then
        reason='coding_agent_unavailable'
        recommended_next_step="$(_recommended_next_step_for_reason "$reason")"
        failure_error="$worker_clean_log_message"
        failure_recommended_fix="$(_coding_agent_access_recommended_fix "$selected_coding_agent" "$selected_coding_agent_model")"
        failure_agent_fix_prompt="$(_coding_agent_access_fix_prompt "$ticket_id" "$selected_coding_agent" "$selected_coding_agent_model" "$log_file")"
        summary="Configured coding agent $selected_coding_agent${selected_coding_agent_model:+ (model $selected_coding_agent_model)} rejected the request before ticket work could start."
      elif [[ "$worker_last_log_line" == \{* ]]; then
        summary="Agent execution failed with exit code $worker_rc before verification. Last log message: $worker_clean_log_message"
      else
        summary="Agent execution failed with exit code $worker_rc before verification. Last log line: $worker_last_log_line"
      fi
    else
      summary="Agent execution failed with exit code $worker_rc before verification. No worker log output was captured; inspect the configured coding agent command and $log_file."
    fi
  fi
  if [[ "$status" != 'success' && -z "$failure_recommended_fix" ]]; then
    case "$reason" in
      agent_timed_out) failure_recommended_fix='Retry the run from its preserved failure boundary; Goldfish carries the timeout context into the new attempt.' ;;
      worker_verify_failed|worker_verify_timed_out) failure_recommended_fix='Correct the verification failure or timeout, then rerun the ticket verification.' ;;
      *) failure_recommended_fix='Inspect the local ticket result and log, correct the recorded failure, then retry the run from its failure boundary.' ;;
    esac
  fi
  if [[ "$status" != 'success' && -z "$failure_agent_fix_prompt" ]]; then
    failure_agent_fix_prompt="Diagnose g8ldfish ticket $ticket_id in run $RUN_ID using its local result, completion report, and log artifacts. Preserve repository instructions and verification requirements, make the smallest valid repair, then run: g8ldfish retry $RUN_ID"
  fi
  timeout_meta_input_file="$(_g8ldfish_temp_file timeout-meta)"
  printf '%s\n' "$timeout_meta_json" > "$timeout_meta_input_file"
  evidence_json=$(jq -n \
    --arg log_file "$log_file" \
    --arg prompt_file "$prompt_file" \
    --arg agent_changelog_file "$agent_changelog_file" \
    --arg agent_lessons_file "$agent_lessons_file" \
    --arg completion_report_file "$completion_report_file" \
    --arg worker_log_excerpt "$worker_log_excerpt" \
    --arg failure_error "$failure_error" \
    --arg verify_cmd_exit_code "$verify_cmd_rc" \
    --arg verify_cmd_timeout_seconds "$verify_cmd_timeout_seconds" \
    --argjson worker_exit_code "$worker_rc" \
    --argjson coding_agent_selection "$coding_agent_selection_json" \
    --argjson orchestrator_brief "$orchestrator_brief_json" \
    --argjson worker_base_timeout_seconds "$worker_base_timeout_seconds" \
    --argjson worker_timeout_seconds "$worker_timeout_seconds" \
    --argjson worker_timeout_fail_buffer_seconds "$worker_timeout_fail_buffer_seconds" \
    --argjson worker_timeout_retry_count "$worker_timeout_retry_count" \
    --slurpfile timeout_meta "$timeout_meta_input_file" \
    '{
      log_file:$log_file,
      prompt_file:$prompt_file,
      agent_changelog_file:$agent_changelog_file,
      agent_lessons_file:$agent_lessons_file,
      completion_report_file:$completion_report_file,
      worker_exit_code:$worker_exit_code,
      worker_base_timeout_seconds:$worker_base_timeout_seconds,
      worker_timeout_fail_buffer_seconds:$worker_timeout_fail_buffer_seconds,
      worker_timeout_retry_count:$worker_timeout_retry_count,
      worker_timeout_seconds:$worker_timeout_seconds,
      coding_agent:$coding_agent_selection.adapter,
      coding_agent_model:$coding_agent_selection.model,
      coding_agent_route:$coding_agent_selection,
      orchestrator_brief:$orchestrator_brief
    }
    + (if $worker_log_excerpt == "" then {} else {failure_log_excerpt:$worker_log_excerpt} end)
    + (if $failure_error == "" then {} else {failure_error:$failure_error} end)
    + (if $verify_cmd_exit_code == "" then {} else {verify_stage:"worker_verify_cmd",verify_cmd_exit_code:($verify_cmd_exit_code|tonumber),verify_cmd_timeout_seconds:(if ($verify_cmd_timeout_seconds | test("^[0-9]+$")) then ($verify_cmd_timeout_seconds | tonumber) else null end),verify_cmd_timed_out:($verify_cmd_exit_code == "124")} end)
    + ($timeout_meta[0] // {})')
  rm -f "$timeout_meta_input_file"

  result_tmp="$(_g8ldfish_temp_file worker-result)"
  jq -n \
    --arg id "$ticket_id" \
    --arg status "$status" \
    --arg reason "$reason" \
    --arg title "$ticket_title" \
    --arg agent_id "$agent_id" \
    --arg branch "$branch" \
    --arg worktree "$worktree" \
    --arg commit_sha "$commit_sha" \
    --arg candidate_sha "$candidate_sha" \
    --arg assigned_base_sha "$base_sha" \
    --arg log_file "$log_file" \
    --arg agent_changelog_file "$agent_changelog_file" \
    --arg agent_lessons_file "$agent_lessons_file" \
    --arg completion_report_file "$completion_report_file" \
    --arg phase "$result_phase" \
    --arg summary "$summary" \
    --arg recommended_next_step "$recommended_next_step" \
    --arg failure_error "$failure_error" \
    --arg failure_recommended_fix "$failure_recommended_fix" \
    --arg failure_agent_fix_prompt "$failure_agent_fix_prompt" \
    --arg retry_mode "$retry_mode" \
    --arg completion_verdict "$completion_verdict" \
    --arg proof_status "$proof_status" \
    --arg implementation_status "$implementation_status" \
    --arg local_verification_status "$local_verification_status" \
    --arg cleanup_status "$cleanup_status" \
    --arg block_classification "$block_classification" \
    --arg integrated_commit_sha "$result_integrated_commit_sha" \
    --arg integration_branch "$result_integration_branch" \
    --arg proof_target_sha "$proof_target_sha" \
    --argjson commit_candidate "$(if [[ "$commit_candidate" == 'true' ]]; then printf 'true'; else printf 'false'; fi)" \
    --argjson provisional_integration "$result_provisional_integration" \
    --argjson attempt "$attempt" \
    --argjson evidence "$evidence_json" \
    --argjson verification_contract "$verification_contract_json" \
    --argjson completion_report "$completion_report_json" \
    --argjson unmet_acceptance "$unmet_acceptance_json" \
    --argjson unmet_proof "$unmet_proof_json" \
    '{
      id:$id,
      title:$title,
      status:$status,
      reason:$reason,
      agent_id:$agent_id,
      branch:$branch,
      worktree:$worktree,
      commit_sha:$commit_sha,
      candidate_sha:$candidate_sha,
      assigned_base_sha:$assigned_base_sha,
      log_file:$log_file,
      agent_changelog_file:$agent_changelog_file,
      agent_lessons_file:$agent_lessons_file,
      completion_report_file:$completion_report_file,
      phase:$phase,
      attempt:$attempt,
      summary:$summary,
      error:(if $failure_error == "" then null else $failure_error end),
      recommended_fix:(if $failure_recommended_fix == "" then null else $failure_recommended_fix end),
      agent_fix_prompt:(if $failure_agent_fix_prompt == "" then null else $failure_agent_fix_prompt end),
      evidence:$evidence,
      recommended_next_step:$recommended_next_step,
      retry_mode:$retry_mode,
      completion_verdict:$completion_verdict,
      unmet_acceptance:$unmet_acceptance,
      unmet_proof:$unmet_proof,
      proof_status:$proof_status,
      implementation_status:$implementation_status,
      local_verification_status:$local_verification_status,
      cleanup_status:$cleanup_status,
      block_classification:(if $block_classification == "" then null else $block_classification end),
      commit_candidate:$commit_candidate,
      provisional_integration:$provisional_integration,
      integrated_commit_sha:(if $integrated_commit_sha == "" then null else $integrated_commit_sha end),
      integration_branch:(if $integration_branch == "" then null else $integration_branch end),
      proof_target_sha:(if $proof_target_sha == "" then null else $proof_target_sha end),
      verification_contract:$verification_contract,
      completion_report:$completion_report
    }' > "$result_tmp"
  mv "$result_tmp" "$result_file"
}

# ── Success Handling ──────────────────────────────────────────────────────────
_handle_worker_success() {
  local ticket_id="$1"
  _adapter_operation_clear_ticket_failures "$ticket_id"
}

# ── Follow-Up Comment Text ────────────────────────────────────────────────────
_result_manual_follow_up_guidance() {
  local reason="${1:-}" block_classification="${2:-}" next_step="${3:-}"
  case "$block_classification:$reason:$next_step" in
    host_mismatch:*|*:target_runtime_verification_missing:*|*:*:await_target_runtime)
      printf '%s' 'This ticket needs the required target runtime before g8ldfish can continue honestly.'
      ;;
    proof_harness_failure:*|proof_inconclusive:*)
      printf '%s' 'Automated proof is inconclusive or blocked by the proof harness, so human confirmation or investigation is needed before retrying.'
      ;;
    product_behavior_failed:*|*:product_behavior_failed:*)
      printf '%s' 'Goldfish found a real product defect and could not finish the repair within its automatic attempt limit.'
      ;;
    *:coding_agent_unavailable:*|*:*:fix_coding_agent_access)
      printf '%s' 'The configured coding agent could not start work. Fix the selected coding-agent access, quota, or route before retrying this ticket.'
      ;;
    *:acceptance_incomplete:*|*:*:manual_review|*:*:repair_then_retry)
      printf '%s' 'Goldfish could not finish every required behavior or proof obligation within its automatic attempt limit.'
      ;;
    *)
      printf '%s' 'This ticket needs an external repair before Goldfish should retry it.'
      ;;
  esac
}

_result_manual_follow_up_comment() {
  local result_file="$1"
  local requires_manual next_step reason block_classification guidance

  [[ -f "$result_file" ]] || return 1
  requires_manual="$(jq -r '.completion_report.requires_manual_follow_up // false' "$result_file")"
  next_step="$(jq -r '.recommended_next_step // empty' "$result_file")"
  reason="$(jq -r '.reason // empty' "$result_file")"
  block_classification="$(jq -r '.block_classification // .completion_report.block_classification // empty' "$result_file")"
  if [[ "$requires_manual" != 'true' && "$next_step" != 'manual_review' && "$next_step" != 'repair_then_retry' && "$next_step" != 'proof_blocked' && "$reason" != 'target_runtime_verification_missing' ]]; then
    return 1
  fi

  guidance="$(_result_manual_follow_up_guidance "$reason" "$block_classification" "$next_step")"
  jq -nr --arg run "$RUN_ID" --arg guidance "$guidance" --slurpfile result "$result_file" '
    $result[0] as $r |
    [
      "Run \($run) could not complete ticket \($r.id // "unknown") after \($r.evidence.automated_repair_attempts // $r.attempt // 1) automatic attempt(s).",
      "Reason code: \($r.reason // "unknown")",
      $guidance,
      "Repair details remain in local run artifacts. Inspect them with: g8ldfish check \($run) --ticket \($r.id // "unknown")",
      (if (($r.id // "") != "") then "Next command after repair: g8ldfish retry \($run)" else empty end)
    ]
    | map(select(. != "" and . != null))
    | join("\n")
  '
}

_result_capability_request_comment() {
  local result_file="$1"
  local request_json="" decision_json="" ready_status=""

  [[ -f "$result_file" ]] || return 1
  request_json="$(jq -c '.active_request // null' "$result_file")"
  [[ "$request_json" != 'null' ]] || return 1
  decision_json="$(jq -c '.request_decision // {}' "$result_file")"
  if ! ready_status="$(_adapter_operation_ready_status)"; then
    [[ -z "$ready_status" ]] || printf '%s\n' "$ready_status"
    return 1
  fi

  jq -nr \
    --arg run "$RUN_ID" \
    --arg ready_status "$ready_status" \
    --argjson request "$request_json" \
    --argjson decision "$decision_json" \
    --slurpfile result "$result_file" '
    $result[0] as $r |
    [
      (
        if (($request.status // "pending") == "granted") then
          "Run \($run) attempt \($r.attempt // 1) granted a g8ldfish capability request and will retry this ticket."
        elif (($request.status // "pending") == "pending") then
          "Run \($run) attempt \($r.attempt // 1) is waiting on a g8ldfish capability request for this ticket."
        else
          "Run \($run) attempt \($r.attempt // 1) could not resolve a g8ldfish capability request for this ticket."
        end
      ),
      (if (($request.status // "pending") == "pending") then "Ticket status: \($ready_status)" else empty end),
      (if (($request.status // "pending") == "pending") then "Worker status: Awaiting Approval" else empty end),
      "Request: \($request.type // "unknown")/\($request.subtype // "unknown")",
      (if (($request.risk // "") != "") then "Risk: \($request.risk)" else empty end),
      (if (($decision.decision // "") != "") then "Decision: \($decision.decision)" else empty end),
      (if (($decision.decision_reason // "") != "") then "Decision reason: \($decision.decision_reason)" else empty end),
      (if (($r.recommended_next_step // "") != "") then "Recommended next step: \($r.recommended_next_step)" else empty end)
    ]
    | map(select(. != "" and . != null))
    | join("\n")
  '
}

_ticket_elapsed_suffix() {
  local ticket_id="$1" elapsed_text
  elapsed_text="$(_state_ticket_elapsed_text "$ticket_id" 2>/dev/null || true)"
  [[ -n "$elapsed_text" ]] || return 0
  printf ' after %s' "$elapsed_text"
}

_ticket_success_gate_suffix() {
  local ticket_id="$1"
  local quality_status independent_status summary=''

  quality_status="$(jq -r --arg id "$ticket_id" '.tickets[$id].verification.quality.status // empty' "$(_run_state_file)" 2>/dev/null || true)"
  independent_status="$(jq -r --arg id "$ticket_id" '.tickets[$id].verification.independent.status // empty' "$(_run_state_file)" 2>/dev/null || true)"

  case "$quality_status" in
    passed) summary='review passed' ;;
    skipped) summary='review skipped' ;;
  esac

  case "$independent_status" in
    passed) summary="${summary:+$summary, }verify passed" ;;
    skipped) summary="${summary:+$summary, }verify skipped" ;;
  esac

  [[ -n "$summary" ]] || return 0
  printf ' (%s)' "$summary"
}

_post_result_follow_up_comment() {
  local ticket_id="$1" result_file="$2" fallback_body="${3:-}"
  local comment_body="" actor=""
  actor="$(_adapter_operation_mutation_actor_from_result_file "$result_file")"

  if comment_body="$(_result_capability_request_comment "$result_file")"; then
    _adapter_operation_post_ticket_comment "$ticket_id" "$comment_body" "$actor"
  elif comment_body="$(_result_manual_follow_up_comment "$result_file")"; then
    _adapter_operation_post_ticket_comment "$ticket_id" "$comment_body" "$actor"
  elif [[ -n "$fallback_body" ]]; then
    _adapter_operation_post_ticket_comment "$ticket_id" "$fallback_body" "$actor"
  fi
}

_independent_verify_blocked_comment() {
  local result_file="$1"
  [[ -f "$result_file" ]] || return 1
  [[ "$(jq -r '.reason // empty' "$result_file")" == 'independent_verify_blocked' ]] || return 1

  jq -nr --arg run "$RUN_ID" --slurpfile result "$result_file" '
    $result[0] as $r |
    [
      "Run \($run) could not complete independent verification for ticket \($r.id // "unknown").",
      "Reason code: independent_verify_blocked",
      "Verifier diagnosis below is untrusted review text; the ticket, repository instructions, and recorded evidence remain authoritative.",
      (if (($r.independent_verification.summary // "") != "") then "Verifier summary: \($r.independent_verification.summary)" else empty end),
      (($r.independent_verification.checks // [])[] | select(.status != "passed") | "Unresolved check: \(.claim) — \(.evidence)"),
      (if (($r.recommended_next_step // "") != "") then "Recommended next step: \($r.recommended_next_step)" else empty end),
      "Inspect the structured evidence with: g8ldfish check \($run) --ticket \($r.id // "unknown")"
    ]
    | map(select(. != "" and . != null))
    | join("\n")
  '
}

# ── Blocked And Failed Result Handling ────────────────────────────────────────
_handle_worker_blocked() {
  local ticket_id="$1" reason="$2" result_file="${3:-}"
  local actor="" ready_status backlog_status
  actor="$(_adapter_operation_mutation_actor_from_result_file "$result_file")"
  if ! ready_status="$(_adapter_operation_ready_status)"; then
    [[ -z "$ready_status" ]] || printf '%s\n' "$ready_status"
    return 1
  fi
  if ! backlog_status="$(_adapter_operation_backlog_status)"; then
    [[ -z "$backlog_status" ]] || printf '%s\n' "$backlog_status"
    return 1
  fi

  if [[ -n "$result_file" && "$(_result_needs_approval_follow_up "$result_file")" == 'true' ]]; then
    _approval_pending_add "$ticket_id" "$result_file"
    _adapter_operation_set_ticket_status "$ticket_id" "$ready_status" "$actor"
    _post_result_approval_comment "$ticket_id" "$result_file" "Worker blocked during run $RUN_ID: $reason. Ticket moved back to $ready_status while g8ldfish tracks the worker as awaiting approval."
    printf 'awaiting_approval\n'
  else
    _adapter_operation_set_ticket_status "$ticket_id" "$backlog_status" "$actor"
    if [[ "$reason" == 'independent_verify_blocked' ]]; then
      _adapter_operation_post_ticket_comment "$ticket_id" "$(_independent_verify_blocked_comment "$result_file")" "$actor"
    else
      _post_result_follow_up_comment "$ticket_id" "$result_file" "Worker blocked during run $RUN_ID: $reason. Awaiting required target-runtime proof."
    fi
    printf 'blocked\n'
  fi
}

_handle_worker_failure() {
  local ticket_id="$1" reason="$2" result_file="${3:-}"
  local fail_count actor="" attempt="" ready_status backlog_status
  actor="$(_adapter_operation_mutation_actor_from_result_file "$result_file")"
  if ! ready_status="$(_adapter_operation_ready_status)"; then
    [[ -z "$ready_status" ]] || printf '%s\n' "$ready_status"
    return 1
  fi
  if ! backlog_status="$(_adapter_operation_backlog_status)"; then
    [[ -z "$backlog_status" ]] || printf '%s\n' "$backlog_status"
    return 1
  fi
  if [[ "$reason" == 'worker_verify_required' ]]; then
    _adapter_operation_set_ticket_status "$ticket_id" "$ready_status" "$actor"
    _adapter_operation_post_ticket_comment "$ticket_id" "Worker completed implementation during run $RUN_ID. Retrying local verification on the current worktree." "$actor"
    printf 'retry\n'
    return 0
  fi
  if [[ "$reason" == 'capability_request_denied' || "$reason" == 'capability_request_resolution_failed' ]]; then
    _adapter_operation_set_ticket_status "$ticket_id" "$backlog_status" "$actor"
    _post_result_follow_up_comment "$ticket_id" "$result_file" "Worker could not resolve a required g8ldfish capability during run $RUN_ID. Moved to $backlog_status until the requested capability is resolved."
    printf 'terminal\n'
    return 0
  fi
  if [[ "$reason" == 'coding_agent_unavailable' ]]; then
    _adapter_operation_set_ticket_status "$ticket_id" "$backlog_status" "$actor"
    _post_result_follow_up_comment "$ticket_id" "$result_file" "Worker could not start during run $RUN_ID because the configured coding agent was unavailable. Fix the coding-agent access or route before retrying."
    printf 'terminal\n'
    return 0
  fi
  if [[ "$reason" == 'stale_integration_conflict' ]]; then
    attempt="$(jq -r '.attempt // 1' "$result_file" 2>/dev/null || printf '1')"
    if [[ "$attempt" =~ ^[0-9]+$ && "$attempt" -le 1 ]]; then
      _adapter_operation_set_ticket_status "$ticket_id" "$ready_status" "$actor"
      _adapter_operation_post_ticket_comment "$ticket_id" "Worker commit conflicted during parallel integration in run $RUN_ID. Retrying once from the updated integration branch." "$actor"
      printf 'retry\n'
    else
      _adapter_operation_set_ticket_status "$ticket_id" "$backlog_status" "$actor"
      _adapter_operation_post_ticket_comment "$ticket_id" "Worker commit still conflicted after retrying from the updated integration branch in run $RUN_ID. Apply the recorded recovery guidance before retrying this ticket." "$actor"
      printf 'terminal\n'
    fi
    return 0
  fi
  if [[ "$reason" == 'acceptance_incomplete' || "$reason" == 'product_behavior_failed' ]]; then
    local repair_next_step
    repair_next_step="$(jq -r '.recommended_next_step // empty' "$result_file" 2>/dev/null || true)"
    if [[ "$repair_next_step" == 'retry_continue' || "$repair_next_step" == 'retry_fresh' ]]; then
      :
    else
      _adapter_operation_set_ticket_status "$ticket_id" "$backlog_status" "$actor"
      _post_result_follow_up_comment "$ticket_id" "$result_file" "Goldfish could not derive a safe automatic repair for this ticket."
      printf 'terminal\n'
      return 0
    fi
  fi
  fail_count=$(_adapter_operation_increment_ticket_failures "$ticket_id")
  if (( fail_count >= MAX_FAILURES )); then
    if [[ -n "$result_file" && -f "$result_file" ]]; then
      _result_update "$result_file" \
        --arg recommended_next_step 'repair_then_retry' \
        --argjson automated_attempts "$fail_count" \
        '.recommended_next_step = $recommended_next_step
         | .evidence.automated_repair_attempts = $automated_attempts
         | .evidence.automated_repair_exhausted = true'
    fi
    _adapter_operation_set_ticket_status "$ticket_id" "$backlog_status" "$actor"
    _post_result_follow_up_comment "$ticket_id" "$result_file" "Goldfish used all $fail_count automatic attempts for this ticket. Apply the recorded repair guidance, then retry only this ticket."
    printf 'terminal\n'
  else
    _adapter_operation_set_ticket_status "$ticket_id" "$ready_status" "$actor"
    _adapter_operation_post_ticket_comment "$ticket_id" "Worker failed during run $RUN_ID: $reason (failure $fail_count/$MAX_FAILURES). Retrying during this run." "$actor"
    printf 'retry\n'
  fi
}

# ── Batch Runtime Locks ───────────────────────────────────────────────────────
# Runtime/proof tickets are deliberately serialized so workers do not contend
# for device, browser, server, or other target-runtime proof resources.
_ticket_requires_runtime_lock() {
  local ticket_file="$1" contract_json completion_mode target_runtime required_count
  [[ -f "$ticket_file" ]] || return 1

  contract_json="$(_ticket_deterministic_verification_contract_json "$ticket_file")"
  completion_mode="$(printf '%s\n' "$contract_json" | jq -r '.completion_mode // "local_only"')"
  target_runtime="$(printf '%s\n' "$contract_json" | jq -r '.target_runtime // empty')"
  required_count="$(printf '%s\n' "$contract_json" | jq '.required_proof | length')"

  [[ "$completion_mode" == 'target_runtime_required' || -n "$target_runtime" || "$required_count" -gt 0 ]]
}

_select_runtime_locked_batch_json() {
  local ready_json="$1" max_parallel="$2" selected_json='[]' candidate="" ticket_file="" runtime_lock_taken='false' selected_count=0

  while IFS= read -r candidate; do
    candidate="${candidate//$'\r'/}"
    [[ -n "$candidate" ]] || continue
    [[ "$selected_count" -lt "$max_parallel" ]] || break

    ticket_file="$RUN_DIR/tickets/${candidate}.json"
    if _ticket_requires_runtime_lock "$ticket_file"; then
      if [[ "$runtime_lock_taken" == 'true' ]]; then
        continue
      fi
      runtime_lock_taken='true'
    fi

    selected_json="$(printf '%s\n' "$selected_json" | jq --arg id "$candidate" '. + [$id]')"
    selected_count=$((selected_count + 1))
  done < <(printf '%s\n' "$ready_json" | jq -r '.[]' | tr -d '\r')

  printf '%s\n' "$selected_json"
}

# ── Conflict Lane Assessment ──────────────────────────────────────────────────
# Agent assessment can narrow parallel batches, but shell validates the JSON and
# falls back to deterministic runtime-lock selection if assessment is unusable.
_batch_candidate_snapshot_json() {
  local ready_json="$1" candidate="" ticket_file="" snapshot_json='[]'

  while IFS= read -r candidate; do
    candidate="${candidate//$'\r'/}"
    [[ -n "$candidate" ]] || continue
    ticket_file="$RUN_DIR/tickets/${candidate}.json"
    [[ -f "$ticket_file" ]] || continue
    snapshot_json="$(jq -nc \
      --argjson existing "$snapshot_json" \
      --argjson ticket "$(jq -c '.' "$ticket_file")" \
      '$existing + [{
        id:($ticket.id | tostring),
        title:($ticket.title // ""),
        type:($ticket.type // ""),
        priority:($ticket.priority // ""),
        size:($ticket.size // ""),
        disciplines:($ticket.disciplines // []),
        dependencies:(($ticket.dependencies // []) | map(tostring)),
        description:($ticket.description // "")
      }]')"
  done < <(printf '%s\n' "$ready_json" | jq -r '.[]' | tr -d '\r')

  jq -nc --argjson tickets "$snapshot_json" '{tickets:$tickets}'
}

_normalize_batch_assessment_json() {
  local assessment_file="$1"

  if [[ ! -s "$assessment_file" ]]; then
    printf '{"tickets":[]}\n'
    return 1
  fi

  if ! jq -e '
    type == "object"
    and ((.tickets // []) | type == "array")
    and all((.tickets // [])[]?;
      type == "object"
      and ((.id // "") | tostring | length > 0)
      and ((.lanes // []) | type == "array")
      and all((.lanes // [])[]?; type == "string" and length > 0)
      and ((.risk // "unknown") | IN("low","medium","high","unknown"))
      and (((.confidence // 0) | type) == "number")
    )
  ' "$assessment_file" >/dev/null 2>&1; then
    printf '{"tickets":[]}\n'
    return 1
  fi

  jq -c '
    {
      tickets: [
        (.tickets // [])[]
        | {
            id:(.id | tostring),
            lanes:((.lanes // []) | map(tostring) | unique),
            risk:(.risk // "unknown"),
            confidence:(.confidence // 0),
            summary:(.summary // "")
          }
      ]
    }
  ' "$assessment_file"
}

_run_batch_conflict_assessment() {
  local ready_json="$1" batch_number="$2" max_parallel="$3"
  local candidates_file prompt_file log_file assessment_file agent_id rc assessment_json

  if [[ "$max_parallel" -le 1 ]]; then
    printf '{"tickets":[]}\n'
    return 0
  fi

  mkdir -p "$RUN_DIR/notes" "$RUN_DIR/logs"
  candidates_file="$RUN_DIR/notes/batch-${batch_number}.candidates.json"
  prompt_file="$RUN_DIR/notes/batch-${batch_number}.conflict-assessment.prompt.md"
  log_file="$RUN_DIR/logs/batch-${batch_number}.conflict-assessment.log"
  assessment_file="$RUN_DIR/notes/batch-${batch_number}.conflict-assessment.json"
  agent_id="${RUN_ID}-batch-${batch_number}-assess"

  _batch_candidate_snapshot_json "$ready_json" > "$candidates_file"

  if [[ -n "${ORCHESTRATOR_TEST_BATCH_ASSESSMENT_JSON:-}" ]]; then
    printf '%s\n' "$ORCHESTRATOR_TEST_BATCH_ASSESSMENT_JSON" > "$assessment_file"
    _normalize_batch_assessment_json "$assessment_file" || true
    return 0
  fi

  rm -f "$assessment_file"
  _write_batch_assessment_prompt "$prompt_file" "$candidates_file" "$assessment_file"
  if _run_batch_assessment_agent "$INTEGRATION_DIR" "$prompt_file" "$log_file" "$agent_id" "$candidates_file" "$assessment_file"; then
    rc=0
  else
    rc=$?
  fi

  if [[ "$rc" -ne 0 ]]; then
    _run_logf 'Batch %s conflict assessment failed with exit code %s; scheduler will serialize uncertain work.' "$batch_number" "$rc"
    printf '{"tickets":[]}\n'
    return 0
  fi

  assessment_json="$(_normalize_batch_assessment_json "$assessment_file" || true)"
  if [[ "$(printf '%s\n' "$assessment_json" | jq '.tickets | length')" -eq 0 ]]; then
    _run_logf 'Batch %s conflict assessment was missing or uncertain; scheduler will serialize uncertain work.' "$batch_number"
  fi
  printf '%s\n' "$assessment_json"
}

_select_conflict_locked_batch_json() {
  local ready_json="$1" max_parallel="$2" assessment_json="$3"
  local selected_json='[]' selected_lanes_json='[]' candidate="" ticket_file="" runtime_lock_taken='false'
  local selected_count=0 candidate_assessment lanes_json risk confidence confident overlaps uncertain

  while IFS= read -r candidate; do
    candidate="${candidate//$'\r'/}"
    [[ -n "$candidate" ]] || continue
    [[ "$selected_count" -lt "$max_parallel" ]] || break

    ticket_file="$RUN_DIR/tickets/${candidate}.json"
    if _ticket_requires_runtime_lock "$ticket_file"; then
      if [[ "$runtime_lock_taken" == 'true' ]]; then
        continue
      fi
      runtime_lock_taken='true'
    fi

    candidate_assessment="$(printf '%s\n' "$assessment_json" | jq -c --arg id "$candidate" '[.tickets[]? | select((.id | tostring) == $id)][0] // {}')"
    lanes_json="$(printf '%s\n' "$candidate_assessment" | jq -c '(.lanes // []) | map(tostring) | map(select(length > 0)) | unique')"
    risk="$(printf '%s\n' "$candidate_assessment" | jq -r '.risk // "unknown"')"
    confidence="$(printf '%s\n' "$candidate_assessment" | jq -r '.confidence // 0')"
    confident="$(printf '%s\n' "$candidate_assessment" | jq -r '((.confidence // 0) >= 0.5)')"
    uncertain='false'
    if [[ "$risk" != 'low' && "$risk" != 'medium' ]] || [[ "$confident" != 'true' ]] || [[ "$(printf '%s\n' "$lanes_json" | jq 'length')" -eq 0 ]]; then
      uncertain='true'
    fi

    if [[ "$uncertain" == 'true' ]]; then
      if [[ "$selected_count" -eq 0 ]]; then
        selected_json="$(printf '%s\n' "$selected_json" | jq --arg id "$candidate" '. + [$id]')"
        selected_count=$((selected_count + 1))
        break
      fi
      continue
    fi

    overlaps="$(jq -nc --argjson lanes "$lanes_json" --argjson selected "$selected_lanes_json" '[ $lanes[] as $lane | select(($selected | index($lane)) != null) ] | length > 0')"
    if [[ "$overlaps" == 'true' ]]; then
      continue
    fi

    selected_json="$(printf '%s\n' "$selected_json" | jq --arg id "$candidate" '. + [$id]')"
    selected_lanes_json="$(jq -nc --argjson current "$selected_lanes_json" --argjson lanes "$lanes_json" '($current + $lanes) | unique')"
    selected_count=$((selected_count + 1))
  done < <(printf '%s\n' "$ready_json" | jq -r '.[]' | tr -d '\r')

  if [[ "$selected_count" -eq 0 && "$(printf '%s\n' "$ready_json" | jq 'length')" -gt 0 ]]; then
    printf '%s\n' "$ready_json" | jq -c '.[0:1]'
  else
    printf '%s\n' "$selected_json"
  fi
}

_log_runtime_locked_batch_selection() {
  local ready_json="$1" batch_json="$2" max_parallel="$3"
  local candidate="" ticket_file="" selected_runtime_id="" skipped_runtime_json='[]' skipped_runtime_count=0 selected_count=0 log_key

  while IFS= read -r candidate; do
    candidate="${candidate//$'\r'/}"
    [[ -n "$candidate" ]] || continue
    ticket_file="$RUN_DIR/tickets/${candidate}.json"
    if printf '%s\n' "$batch_json" | jq -e --arg id "$candidate" 'index($id) != null' >/dev/null; then
      if [[ -z "$selected_runtime_id" ]] && _ticket_requires_runtime_lock "$ticket_file"; then
        selected_runtime_id="$candidate"
      fi
      continue
    fi
    if _ticket_requires_runtime_lock "$ticket_file"; then
      skipped_runtime_json="$(printf '%s\n' "$skipped_runtime_json" | jq --arg id "$candidate" '. + [$id]')"
    fi
  done < <(printf '%s\n' "$ready_json" | jq -r '.[]' | tr -d '\r')

  skipped_runtime_count="$(printf '%s\n' "$skipped_runtime_json" | jq 'length')"
  [[ "$skipped_runtime_count" -gt 0 && -n "$selected_runtime_id" ]] || return 0

  log_key="${selected_runtime_id}:$(printf '%s\n' "$skipped_runtime_json" | jq -r 'join(",")')"
  if [[ "${ORCHESTRATOR_LAST_RUNTIME_DEFER_LOG_KEY:-}" == "$log_key" ]]; then
    return 0
  fi
  ORCHESTRATOR_LAST_RUNTIME_DEFER_LOG_KEY="$log_key"

  _run_logf 'Scheduler serialized target-runtime/proof work: ticket #%s reserved the runtime-proof slot; deferred %s ticket(s): %s.' \
    "$selected_runtime_id" \
    "$skipped_runtime_count" \
    "$(printf '%s\n' "$skipped_runtime_json" | jq -r 'join(", ")')"

  selected_count="$(printf '%s\n' "$batch_json" | jq 'length')"
  if [[ "$selected_count" -lt "$max_parallel" ]]; then
    _run_logf 'Batch using %s/%s worker slot(s): target-runtime/proof work is serialized to avoid device or runtime contention.' \
      "$selected_count" \
      "$max_parallel"
  fi
}

_worker_batch_activity_start() {
  local ticket_label="$1" ticket_count="$2"

  [[ "$ticket_count" -gt 0 ]] || return 0
  if [[ "$ticket_count" -eq 1 ]]; then
    _activity_start "Worker ticket $ticket_label is thinking..."
  else
    _activity_start "Worker tickets $ticket_label are thinking..."
  fi
  _activity_install_traps
}

_worker_batch_ticket_label() {
  local label="" ticket_id

  for ticket_id in "$@"; do
    label="${label:+$label, }$ticket_id"
  done
  printf '%s' "$label"
}

_worker_batch_activity_stop() {
  _activity_restore_traps
}

# ── Main Orchestration Loop ───────────────────────────────────────────────────
_run_orchestration() {
  local tickets_csv="$1" max_parallel="$2"
  local tickets_json pending_json completed_json implementation_ready_json failed_json blocked_json summary_status recovered_count
  local scheduled_proof_repair_ids scheduled_proof_repair_id scheduled_proof_repair_actor unscheduled_proof_blocked_ids
  local capability_preflight_json capability_preflight_status
  local base_sha ready_now_json research_now_json batch_json assessment_json
  local ticket_id ticket_file result_file worker_done_file attempt state_attempt previous_attempt retry_mode previous_result_file execution_phase retry_context_file
  local recovered_execution_policy_json recovered_ticket_contract_oid scheduled_ticket_snapshot scheduled_ticket_snapshot_dir
  local scheduled_execution_policy_json scheduled_verification_contract_json scheduled_ticket_contract_oid
  local backlog_complete rolled_up_branch summary_processed_json summary_failed_json summary_blocked_json adapter_sync_recovered_count
  local pending_count batch_number in_progress_status ready_status backlog_status integrated_success_status
  local integration_data=() integration_output batch_ids=() pids=() result_files=() worker_ticket_ids=() worker_done_files=() line

  # Refresh adapter state and build the pending queue before touching
  # integration worktrees. Stale ticket repair is adapter-owned, but the queue
  # shape from this point forward is g8ldfish's canonical ticket schema.
  if ! in_progress_status="$(_adapter_operation_in_progress_status)"; then
    [[ -z "$in_progress_status" ]] || printf '%s\n' "$in_progress_status"
    return 1
  fi
  [[ -n "$in_progress_status" ]] || _error "Adapter operation 'ticket_policy' did not provide an in-progress status."
  if ! ready_status="$(_adapter_operation_ready_status)"; then
    [[ -z "$ready_status" ]] || printf '%s\n' "$ready_status"
    return 1
  fi
  if ! backlog_status="$(_adapter_operation_backlog_status)"; then
    [[ -z "$backlog_status" ]] || printf '%s\n' "$backlog_status"
    return 1
  fi
  if ! integrated_success_status="$(_adapter_operation_integrated_success_status)"; then
    [[ -z "$integrated_success_status" ]] || printf '%s\n' "$integrated_success_status"
    return 1
  fi
  if ! adapter_sync_recovered_count="$(_recover_pending_adapter_sync_results)"; then
    [[ -z "$adapter_sync_recovered_count" ]] || printf '%s\n' "$adapter_sync_recovered_count"
    return 1
  fi
  if [[ "$adapter_sync_recovered_count" -gt 0 ]]; then
    _run_logf 'Recovered %s completed ticket-manager status synchronization(s).' "$adapter_sync_recovered_count"
  fi
  _run_logf 'Checking adapter for stale %s tickets...' "$in_progress_status"
  if ! recovered_count="$(_adapter_operation_recover_stale_in_progress_tickets)"; then
    [[ -z "$recovered_count" ]] || printf '%s\n' "$recovered_count"
    return 1
  fi
  _run_logf 'Recovered %s stale ticket(s).' "$recovered_count"
  _restore_recoverable_proof_blocked_tickets
  scheduled_proof_repair_ids="$(_state_scheduled_ticket_proof_auto_repair_ids)"
  if [[ "$(printf '%s\n' "$scheduled_proof_repair_ids" | jq 'length')" -gt 0 ]]; then
    while IFS= read -r scheduled_proof_repair_id; do
      scheduled_proof_repair_actor="$(_adapter_operation_mutation_actor_from_ticket_id "$scheduled_proof_repair_id")"
      _adapter_operation_set_ticket_status "$scheduled_proof_repair_id" "$ready_status" "$scheduled_proof_repair_actor"
      _run_logf 'Restored scheduled proof retry for ticket #%s.' "$scheduled_proof_repair_id"
    done < <(printf '%s\n' "$scheduled_proof_repair_ids" | jq -r '.[]')
  fi
  _run_log 'Loading current ticket queue...'
  if ! tickets_json="$(_adapter_operation_load_all_tickets)"; then
    [[ -z "$tickets_json" ]] || printf '%s\n' "$tickets_json"
    return 1
  fi
  pending_json="$(_ready_ticket_ids "$tickets_json" "$tickets_csv")"
  pending_json="$(_pending_prioritize_scheduled_proof_repairs "$pending_json" "$scheduled_proof_repair_ids")"
  unscheduled_proof_blocked_ids='[]'
  if [[ -f "$(_run_state_file)" ]]; then
    unscheduled_proof_blocked_ids="$(jq -c '[
      .tickets // {} | to_entries[]
      | select(.value.phase == "blocked")
      | select(.value.next_action == "proof_blocked")
      | select(.value.provisional_integration == true)
      | select((.value.proof_auto_repair_scheduled // false) == false)
      | .key
    ]' "$(_run_state_file)")"
    pending_json="$(jq -nc --argjson pending "$pending_json" --argjson blocked "$unscheduled_proof_blocked_ids" '[$pending[] as $id | select($blocked | index($id) == null) | $id]')"
  fi
  pending_count="$(printf '%s\n' "$pending_json" | jq 'length')"
  _write_run_ticket_cohort "$tickets_json" "$pending_json"
  # Run identity must survive capability preflight and no-ready exits. Those
  # paths intentionally avoid creating a worktree, but they remain resumable.
  _write_run_metadata
  if [[ "${G8LDFISH_INTERNAL_RETRY_LAUNCH:-false}" == 'true' ]]; then
    jq -en \
      --argjson pending "$pending_json" \
      --argjson cohort "$(jq -c '.ticket_ids | map(tostring)' "$(_run_ticket_cohort_file_for_id "$RUN_ID")")" \
      '$pending == $cohort' >/dev/null \
      || _error "Retry run $RUN_ID no longer has its complete prepared ticket cohort in Ready state. Resume the run after restoring the reported ticket state."
  fi
  _run_logf 'Found %s ready ticket(s) to schedule.' "$pending_count"
  completed_json='[]'
  implementation_ready_json='[]'
  failed_json='[]'
  blocked_json='[]'
  batch_number=0

  _load_existing_run_metadata

  # A no-ready run is still useful as a summary/repair pass. It must not create
  # integration worktrees or mutate ticket queues beyond stale-state recovery.
  if [[ "$(printf '%s\n' "$pending_json" | jq 'length')" -eq 0 ]]; then
    _run_log 'No ready tickets are available; writing run summary.'
    _state_init
    backlog_complete="$(_tickets_backlog_complete "$tickets_json")"
    rolled_up_branch=''
    if [[ "$backlog_complete" == 'true' && -n "${INTEGRATION_BRANCH:-}" ]] && _branch_exists "$INTEGRATION_BRANCH"; then
      rolled_up_branch="$INTEGRATION_BRANCH"
    fi
    summary_processed_json="$(_summary_processed_ids)"
    summary_failed_json="$(_summary_ids_for_phase 'failed')"
    summary_blocked_json="$(_summary_ids_for_phase 'blocked')"
    _write_run_summary \
      "$(if [[ "$backlog_complete" == 'true' ]]; then printf 'completed'; else printf 'no_ready_tickets'; fi)" \
      "$backlog_complete" \
      "$rolled_up_branch" \
      "$summary_processed_json" \
      "$summary_failed_json" \
      "$summary_blocked_json"
    return 0
  fi

  _run_log 'Checking runtime capabilities before workers start...'
  capability_preflight_json="$(_run_capability_preflight_json "$tickets_json" "$pending_json")"
  capability_preflight_status="$(printf '%s\n' "$capability_preflight_json" | jq -r '.decision.status')"
  _run_logf 'Runtime capability preflight: %s.' "$capability_preflight_status"
  if [[ "$capability_preflight_status" == 'blocked' || "$capability_preflight_status" == 'needs_user_input' ]]; then
    local capability_blocked_ids_json capability_blocked_id
    _state_init
    capability_blocked_ids_json="$(_capability_preflight_blocked_ticket_ids_json "$capability_preflight_json")"
    _capability_preflight_write_blocked_results "$capability_preflight_json" "$capability_blocked_ids_json"
    while IFS= read -r capability_blocked_id; do
      [[ -n "$capability_blocked_id" ]] || continue
      _state_register_ticket "$RUN_DIR/tickets/${capability_blocked_id}.json" 'blocked' 'resolve_runtime_capabilities'
      _state_mark_ticket_phase "$capability_blocked_id" 'blocked' 'resolve_runtime_capabilities'
    done < <(printf '%s\n' "$capability_blocked_ids_json" | jq -r '.[]' | tr -d '\r')
    blocked_json="$(jq -nc --argjson existing "$blocked_json" --argjson blocked "$capability_blocked_ids_json" '($existing + $blocked) | unique')"
    pending_json="$(jq -nc --argjson pending "$pending_json" --argjson blocked "$capability_blocked_ids_json" '[$pending[] | select(. as $id | $blocked | index($id) == null)]')"
    pending_count="$(printf '%s\n' "$pending_json" | jq 'length')"
    if [[ "$(printf '%s\n' "$pending_json" | jq 'length')" -eq 0 ]]; then
      backlog_complete='false'
      _write_run_summary \
        'blocked' \
        "$backlog_complete" \
        '' \
        '[]' \
        '[]' \
        "$blocked_json"
      SUMMARY_JSON="$(jq -c --argjson preflight "$capability_preflight_json" '. + {capability_preflight:$preflight}' <<< "$SUMMARY_JSON")"
      printf '%s\n' "$SUMMARY_JSON" > "$RUN_DIR/summary.json"
      return 0
    fi
    _run_logf 'Capability preflight blocked %s ticket(s); continuing with %s unaffected ticket(s).' \
      "$(printf '%s\n' "$capability_blocked_ids_json" | jq 'length')" \
      "$(printf '%s\n' "$pending_json" | jq 'length')"
  fi

  # From here on, every worker result is judged against this run's integration
  # worktree. Worker branches can come and go; this branch is the PR source.
  if ! integration_output="$(_prepare_integration_worktree "$RUN_ID" "${INTEGRATION_BRANCH_OVERRIDE:-${INTEGRATION_BRANCH:-}}" "${INTEGRATION_BASE_COMMIT:-}")"; then
    [[ -z "$integration_output" ]] || printf '%s\n' "$integration_output"
    return 1
  fi
  while IFS= read -r line || [[ -n "$line" ]]; do
    integration_data+=("$line")
  done <<< "$integration_output"
  [[ "${#integration_data[@]}" -ge 2 ]] || _error "Failed to prepare integration worktree for run $RUN_ID."
  INTEGRATION_BRANCH="${integration_data[0]}"
  INTEGRATION_DIR="${integration_data[1]}"
  export INTEGRATION_BRANCH INTEGRATION_DIR
  _run_logf 'Integration worktree ready: %s (%s).' "$INTEGRATION_BRANCH" "$INTEGRATION_DIR"
  _state_init
  _run_logf 'Loading %s ticket detail(s) for this run.' "$pending_count"
  while IFS= read -r ticket_id; do
    [[ -n "$ticket_id" ]] || continue
    ticket_file="$RUN_DIR/tickets/${ticket_id}.json"
    if [[ ! -f "$ticket_file" ]]; then
      _adapter_operation_write_ticket_file "$ticket_id" "$ticket_file"
    fi
    _state_register_ticket "$ticket_file" 'queued' 'await_ready' 0 "$(_ticket_execution_policy_json "$ticket_file")"
    _run_verbose_logf 'Queued ticket #%s.' "$ticket_id"
  done < <(printf '%s\n' "$pending_json" | jq -r '.[]' | tr -d '\r')
  _write_run_metadata

  # Scheduling loop: repeatedly select dependency-ready tickets, narrow them to
  # a conflict-safe batch, launch workers, then fold results back into state.
  while [[ "$(printf '%s\n' "$pending_json" | jq 'length')" -gt 0 ]]; do
    _run_logf 'Scheduling pass: %s ticket(s) still pending.' "$(printf '%s\n' "$pending_json" | jq 'length')"
    ready_now_json='[]'
    # Dependency gates may be fully-complete or implementation-complete,
    # depending on the canonical ticket contract. Unsatisfied tickets stay
    # pending until the next pass or become blocked when no progress is possible.
    while IFS= read -r candidate; do
      [[ -n "$candidate" ]] || continue
      ticket_file="$RUN_DIR/tickets/${candidate}.json"
      if [[ "$(_ticket_deps_satisfied "$tickets_json" "$ticket_file" "$completed_json" "$implementation_ready_json")" == "true" ]]; then
        ready_now_json=$(printf '%s\n' "$ready_now_json" | jq --arg id "$candidate" '. + [$id]')
        _state_mark_ticket_phase "$candidate" 'ready' 'await_worker'
      fi
    done < <(printf '%s\n' "$pending_json" | jq -r '.[]' | tr -d '\r')

    if [[ "$(printf '%s\n' "$ready_now_json" | jq 'length')" -eq 0 ]]; then
      _run_log 'No pending tickets have satisfied dependencies; marking the remaining tickets blocked.'
      blocked_json="$(jq -nc --argjson current "$blocked_json" --argjson pending "$pending_json" '($current + $pending) | unique')"
      summary_status='blocked'
      while IFS= read -r candidate; do
        [[ -n "$candidate" ]] || continue
        _state_mark_ticket_phase "$candidate" 'blocked' 'await_dependencies'
      done < <(printf '%s\n' "$pending_json" | jq -r '.[]' | tr -d '\r')
      break
    fi

    base_sha=$(git -C "$INTEGRATION_DIR" rev-parse HEAD)
    research_now_json='[]'
    while IFS= read -r candidate; do
      [[ -n "$candidate" ]] || continue
      if [[ "$(_is_research_ticket "$tickets_json" "$candidate")" == "true" ]]; then
        research_now_json=$(printf '%s\n' "$research_now_json" | jq --arg id "$candidate" '. + [$id]')
      fi
    done < <(printf '%s\n' "$ready_now_json" | jq -r '.[]' | tr -d '\r')

    # Conflict assessment can reduce the parallel set, but shell still enforces
    # runtime/proof serialization and deterministic batch selection.
    local scheduled_proof_ready_json
    scheduled_proof_ready_json="$(jq -nc \
      --argjson ready "$ready_now_json" \
      --argjson scheduled "$(_state_scheduled_ticket_proof_auto_repair_ids)" \
      '[$ready[] as $id | select($scheduled | index($id)) | $id]')"
    if [[ "$(printf '%s\n' "$scheduled_proof_ready_json" | jq 'length')" -gt 0 ]]; then
      # Proof-only recovery validates one immutable integration revision at a
      # time so parallel workers cannot advance the authoritative proof target.
      batch_json="$(printf '%s\n' "$scheduled_proof_ready_json" | jq '.[0:1]')"
    elif [[ "$(printf '%s\n' "$research_now_json" | jq 'length')" -gt 0 ]]; then
      assessment_json="$(_run_batch_conflict_assessment "$research_now_json" "$((batch_number + 1))" "$max_parallel")"
      batch_json="$(_select_conflict_locked_batch_json "$research_now_json" "$max_parallel" "$assessment_json")"
      _log_runtime_locked_batch_selection "$research_now_json" "$batch_json" "$max_parallel"
    else
      assessment_json="$(_run_batch_conflict_assessment "$ready_now_json" "$((batch_number + 1))" "$max_parallel")"
      batch_json="$(_select_conflict_locked_batch_json "$ready_now_json" "$max_parallel" "$assessment_json")"
      _log_runtime_locked_batch_selection "$ready_now_json" "$batch_json" "$max_parallel"
    fi
    batch_ids=()
    while IFS= read -r line || [[ -n "$line" ]]; do
      batch_ids+=("$line")
    done < <(printf '%s\n' "$batch_json" | jq -r '.[]' | tr -d '\r')
    batch_number=$((batch_number + 1))
    local batch_worker_count activity_disabled_for_batch batch_ticket_label
    batch_worker_count="${#batch_ids[@]}"
    activity_disabled_for_batch='false'
    batch_ticket_label="$(printf '%s\n' "$batch_json" | jq -r 'join(", ")')"
    if [[ "$batch_worker_count" -gt 1 ]]; then
      # Background workers share one terminal; multiple cursor animations
      # corrupt each other, so parallel batches use one parent-owned indicator.
      activity_disabled_for_batch='true'
    fi
    _run_logf 'Starting batch %s with ticket(s): %s.' "$batch_number" "$batch_ticket_label"

    pids=()
    result_files=()
    worker_ticket_ids=()
    worker_done_files=()
    mkdir -p "$RUN_DIR/tmp/worker-status"
    # Each worker is marked in-progress before launch. Result files are
    # reconciled after the whole batch exits.
    for ticket_id in "${batch_ids[@]}"; do
      ticket_file="$RUN_DIR/tickets/${ticket_id}.json"
      result_file="$RUN_DIR/results/${ticket_id}.json"
      if [[ -f "$result_file" && "$(jq -r '.recovered_candidate // false' "$result_file")" == 'true' ]]; then
        attempt="$(jq -r '.attempt // 1' "$result_file")"
        recovered_execution_policy_json="$(jq -ce --arg id "$ticket_id" --arg attempt "$attempt" '.tickets[$id].attempt_contracts[$attempt].execution_policy | select(type == "object")' "$(_run_state_file)" 2>/dev/null)" \
          || _error "Recovered ticket #$ticket_id is missing its frozen execution policy for attempt $attempt."
        recovered_ticket_contract_oid="$(jq -re --arg id "$ticket_id" --arg attempt "$attempt" '.tickets[$id].attempt_contracts[$attempt].ticket_contract_oid | select(type == "string" and test("^[0-9a-fA-F]{40,64}$"))' "$(_run_state_file)" 2>/dev/null)" \
          || _error "Recovered ticket #$ticket_id is missing its frozen contract identity for attempt $attempt."
        _result_update "$result_file" \
          --argjson policy "$recovered_execution_policy_json" \
          --arg ticket_contract_oid "$recovered_ticket_contract_oid" \
          '.execution_policy = $policy | .ticket_contract_oid = $ticket_contract_oid'
        worker_actor="$(_adapter_operation_mutation_actor_from_ticket_id "$ticket_id")"
        _adapter_operation_set_ticket_status "$ticket_id" "$in_progress_status" "$worker_actor"
        worker_done_file="$RUN_DIR/tmp/worker-status/${ticket_id}.attempt-${attempt}.done"
        rm -f "$worker_done_file"
        (
          printf '0\n' > "$worker_done_file"
        ) &
        pids+=("$!")
        result_files+=("$result_file")
        worker_ticket_ids+=("$ticket_id")
        worker_done_files+=("$worker_done_file")
        _run_logf 'Ticket #%s recovered candidate is ready for normal review and integration gates.' "$ticket_id"
        continue
      fi
      state_attempt="$(_state_get_ticket_attempt "$ticket_id")"
      attempt=$((state_attempt + 1))
      previous_result_file=''
      retry_context_file="$RUN_DIR/retry-context/${ticket_id}.json"
      if [[ -f "$result_file" ]]; then
        previous_result_file="$RUN_DIR/results/${ticket_id}.attempt-$((attempt - 1)).json"
        mv "$result_file" "$previous_result_file"
      elif previous_result_file="$(_latest_worker_result_snapshot "$ticket_id" 2>/dev/null)"; then
        previous_attempt="$(jq -r '.attempt // 0' "$previous_result_file")"
        if [[ "$previous_attempt" =~ ^[0-9]+$ ]] && ((state_attempt > previous_attempt)); then
          attempt="$state_attempt"
        fi
      elif [[ -f "$retry_context_file" ]] && jq -e 'type == "object" and .schema_version == "1"' "$retry_context_file" >/dev/null 2>&1; then
        previous_result_file="$retry_context_file"
      fi
      if [[ -n "$previous_result_file" ]]; then
        retry_mode="$(_worker_retry_mode_for_result "$previous_result_file" "$attempt")"
        execution_phase="$(_worker_execution_phase_for_result "$previous_result_file" "$retry_mode")"
      else
        retry_mode='fresh'
        execution_phase='implement'
      fi
      _state_record_ticket_attempt "$ticket_id" "$attempt" "$execution_phase" 'running'
      _state_mark_ticket_proof_auto_repair_started "$ticket_id" "$attempt"
      worker_actor="$(_adapter_operation_mutation_actor_from_ticket_id "$ticket_id")"
      _run_verbose_logf 'Assigning ticket #%s attempt %s (%s, %s).' "$ticket_id" "$attempt" "$execution_phase" "$retry_mode"
      _adapter_operation_set_ticket_status "$ticket_id" "$in_progress_status" "$worker_actor"
      worker_done_file="$RUN_DIR/tmp/worker-status/${ticket_id}.attempt-${attempt}.done"
      rm -f "$worker_done_file"
      scheduled_ticket_snapshot_dir="$RUN_DIR/tmp/ticket-contracts"
      _path_has_symlink_component_below_project "$scheduled_ticket_snapshot_dir" \
        && _error "Refusing to create the authoritative ticket-contract snapshot through a symbolic-link path: $scheduled_ticket_snapshot_dir"
      [[ ! -L "$scheduled_ticket_snapshot_dir" ]] \
        || _error "Refusing to create the authoritative ticket-contract snapshot in a symbolic-link directory: $scheduled_ticket_snapshot_dir"
      mkdir -p "$scheduled_ticket_snapshot_dir"
      _path_has_symlink_component_below_project "$scheduled_ticket_snapshot_dir" \
        && _error "The authoritative ticket-contract snapshot directory became linked during creation: $scheduled_ticket_snapshot_dir"
      scheduled_ticket_snapshot="$scheduled_ticket_snapshot_dir/${ticket_id}.attempt-${attempt}.json"
      [[ ! -e "$scheduled_ticket_snapshot" && ! -L "$scheduled_ticket_snapshot" ]] \
        || _error "Ticket #$ticket_id contract snapshot path is already occupied."
      (umask 077; cp "$ticket_file" "$scheduled_ticket_snapshot") \
        || _error "Could not snapshot the authoritative contract for ticket #$ticket_id."
      chmod 400 "$scheduled_ticket_snapshot" \
        || _error "Could not seal the authoritative contract snapshot for ticket #$ticket_id."
      scheduled_ticket_contract_oid="$(git -C "$PROJECT_ROOT" hash-object --no-filters "$scheduled_ticket_snapshot")"
      if jq -e --arg id "$ticket_id" '.tickets[$id].ticket_contract_oid | type == "string" and length > 0' "$(_run_state_file)" >/dev/null 2>&1; then
        [[ "$(jq -r --arg id "$ticket_id" '.tickets[$id].ticket_contract_oid' "$(_run_state_file)")" == "$scheduled_ticket_contract_oid" ]] \
          || _error "Ticket #$ticket_id contract changed between attempts; refusing to reopen its verification or execution policy."
        scheduled_execution_policy_json="$(jq -ce --arg id "$ticket_id" '.tickets[$id].execution_policy | select(type == "object")' "$(_run_state_file)")" \
          || _error "Ticket #$ticket_id is missing its frozen execution policy."
        scheduled_verification_contract_json="$(jq -ce --arg id "$ticket_id" '.tickets[$id].verification_contract | select(type == "object")' "$(_run_state_file)")" \
          || _error "Ticket #$ticket_id is missing its frozen verification contract."
      else
        if jq -e --arg id "$ticket_id" '.tickets[$id].execution_policy | type == "object"' "$(_run_state_file)" >/dev/null 2>&1; then
          scheduled_execution_policy_json="$(jq -c --arg id "$ticket_id" '.tickets[$id].execution_policy' "$(_run_state_file)")"
        elif [[ -n "$previous_result_file" && -f "$previous_result_file" ]] \
          && jq -e '.execution_policy | type == "object"' "$previous_result_file" >/dev/null 2>&1; then
          scheduled_execution_policy_json="$(jq -c '.execution_policy' "$previous_result_file")"
        else
          scheduled_execution_policy_json="$(_ticket_execution_policy_json "$scheduled_ticket_snapshot")"
        fi
        scheduled_verification_contract_json="$(_ticket_verification_contract_json "$scheduled_ticket_snapshot")"
      fi
      [[ "$(git -C "$PROJECT_ROOT" hash-object --no-filters "$scheduled_ticket_snapshot" 2>/dev/null || true)" == "$scheduled_ticket_contract_oid" ]] \
        || _error "Ticket #$ticket_id contract snapshot changed during coordinator-owned contract assessment."
      _state_record_ticket_contract_snapshot "$ticket_id" "$attempt" "$scheduled_ticket_contract_oid" "$scheduled_verification_contract_json" "$scheduled_execution_policy_json"
      (
        worker_rc=0
        export G8LDFISH_SCHEDULED_TICKET_CONTRACT_OID="$scheduled_ticket_contract_oid"
        export G8LDFISH_SCHEDULED_VERIFICATION_CONTRACT_JSON="$scheduled_verification_contract_json"
        _execute_worker_job "$scheduled_ticket_snapshot" "$result_file" "$base_sha" "$attempt" "$retry_mode" "$previous_result_file" "$execution_phase" "$activity_disabled_for_batch" || worker_rc=$?
        if [[ -f "$result_file" ]]; then
          _result_update "$result_file" \
            --argjson policy "$scheduled_execution_policy_json" \
            --arg ticket_contract_oid "$scheduled_ticket_contract_oid" \
            '.execution_policy = $policy | .ticket_contract_oid = $ticket_contract_oid'
          if [[ "$(git -C "$PROJECT_ROOT" hash-object --no-filters "$ticket_file" 2>/dev/null || true)" != "$scheduled_ticket_contract_oid" \
            || "$(git -C "$PROJECT_ROOT" hash-object --no-filters "$scheduled_ticket_snapshot" 2>/dev/null || true)" != "$scheduled_ticket_contract_oid" ]]; then
            _result_update "$result_file" \
              --arg status 'failed' \
              --arg reason 'ticket_contract_changed' \
              --arg summary 'The authoritative ticket contract changed while its worker was running; Goldfish refused post-worker policy decisions.' \
              --arg recommended_next_step 'retry_fresh' \
              --arg recommended_fix 'Restore the recorded ticket contract, then retry from a fresh worker.' \
              '.status = $status
               | .reason = $reason
               | .summary = $summary
               | .error = $summary
               | .recommended_next_step = $recommended_next_step
               | .recommended_fix = $recommended_fix
               | .commit_candidate = false'
          fi
        fi
        printf '%s\n' "$worker_rc" > "$worker_done_file"
        exit "$worker_rc"
      ) &
      pids+=("$!")
      result_files+=("$result_file")
      worker_ticket_ids+=("$ticket_id")
      worker_done_files+=("$worker_done_file")
    done

    if [[ "$batch_worker_count" -gt 1 ]]; then
      local remaining_pids=("${pids[@]}") remaining_result_files=("${result_files[@]}") remaining_ticket_ids=("${worker_ticket_ids[@]}") remaining_done_files=("${worker_done_files[@]}")
      local next_pids=() next_result_files=() next_ticket_ids=() next_done_files=()
      local finished_any remaining_label remaining_count index pid worker_result_status worker_result_reason

      remaining_count="${#remaining_pids[@]}"
      remaining_label="$(_worker_batch_ticket_label "${remaining_ticket_ids[@]}")"
      _worker_batch_activity_start "$remaining_label" "$remaining_count"
      while [[ "${#remaining_pids[@]}" -gt 0 ]]; do
        finished_any='false'
        next_pids=()
        next_result_files=()
        next_ticket_ids=()
        next_done_files=()
        for index in "${!remaining_pids[@]}"; do
          pid="${remaining_pids[$index]}"
          if [[ ! -f "${remaining_done_files[$index]}" ]]; then
            next_pids+=("$pid")
            next_result_files+=("${remaining_result_files[$index]}")
            next_ticket_ids+=("${remaining_ticket_ids[$index]}")
            next_done_files+=("${remaining_done_files[$index]}")
            continue
          fi

          wait "$pid" 2>/dev/null || true
          _worker_batch_activity_stop
          if [[ -f "${remaining_result_files[$index]}" ]]; then
            worker_result_status="$(jq -r '.status // "unknown"' "${remaining_result_files[$index]}" 2>/dev/null || printf 'unknown')"
            worker_result_reason="$(jq -r '.reason // empty' "${remaining_result_files[$index]}" 2>/dev/null || true)"
            if [[ "$worker_result_status" == 'success' ]]; then
              _run_logf 'Worker ticket #%s succeeded.' "${remaining_ticket_ids[$index]}"
            else
              _run_logf 'Worker ticket #%s finished: %s%s.' \
                "${remaining_ticket_ids[$index]}" \
                "$worker_result_status" \
                "$(if [[ -n "$worker_result_reason" ]]; then printf ' (%s)' "$worker_result_reason"; fi)"
            fi
          else
            _run_logf 'Worker ticket #%s finished without a result file yet.' "${remaining_ticket_ids[$index]}"
          fi
          finished_any='true'
        done

        remaining_pids=("${next_pids[@]}")
        remaining_result_files=("${next_result_files[@]}")
        remaining_ticket_ids=("${next_ticket_ids[@]}")
        remaining_done_files=("${next_done_files[@]}")
        remaining_count="${#remaining_pids[@]}"
        if [[ "$remaining_count" -gt 0 && "$finished_any" == 'true' ]]; then
          remaining_label="$(_worker_batch_ticket_label "${remaining_ticket_ids[@]}")"
          _worker_batch_activity_start "$remaining_label" "$remaining_count"
        elif [[ "$remaining_count" -gt 0 ]]; then
          sleep 0.2
        fi
      done
      _worker_batch_activity_stop
    else
      for pid in "${pids[@]}"; do
        wait "$pid"
      done
    fi
    _run_logf 'Batch %s workers finished; processing results.' "$batch_number"

    # Result fold-in is deliberately serialized: verification records, adapter
    # status mutations, and integration branch changes must happen in order.
    for result_file in "${result_files[@]}"; do
      local good_sha commit_sha failure_action failure_reason verify_json verify_status verify_report_file verify_rc worker_result_status result_attempt result_branch result_worktree
      ticket_id="$(basename "$result_file" .json)"
      ticket_file="$RUN_DIR/tickets/${ticket_id}.json"
      _ensure_worker_result_file "$result_file" "$ticket_file"
      ticket_id=$(_jq_text '.id' "$result_file")
      ticket_file="$RUN_DIR/tickets/${ticket_id}.json"
      worker_actor="$(_adapter_operation_mutation_actor_from_result_file "$result_file")"
      worker_result_status="$(jq -r '.status' "$result_file")"
      result_attempt="$(jq -r '.attempt // 1' "$result_file")"
      result_branch="$(jq -r '.branch // empty' "$result_file")"
      result_worktree="$(jq -r '.worktree // empty' "$result_file")"
      if [[ "$(jq -r '.recovered_candidate // false' "$result_file")" == 'true' ]]; then
        _result_update "$result_file" '.recovered_candidate = false'
      fi
      if [[ "$worker_result_status" == 'success' ]]; then
        _run_verbose_logf 'Processing ticket #%s worker result: %s.' "$ticket_id" "$worker_result_status"
      else
        _run_logf 'Processing ticket #%s worker result: %s%s.' \
          "$ticket_id" \
          "$worker_result_status" \
          "$(if [[ "$(jq -r '.reason // empty' "$result_file")" != '' ]]; then printf ' (%s)' "$(jq -r '.reason // empty' "$result_file")"; fi)"
      fi
      pending_json="$(_pending_remove_id "$pending_json" "$ticket_id")"
      _state_record_worker "$ticket_id" "$(jq -r '.phase // "implement"' "$result_file")" "$(jq -r '.recommended_next_step // "manual_review"' "$result_file")" "$result_file"
      _state_record_request_from_result "$ticket_id" "$result_file"
      _apply_result_capability_decision "$result_file"

      if [[ "$worker_result_status" == 'success' ]]; then
        # Worker success is only a candidate. One post-worker decision keeps the
        # QA Lead and Verification Engineer gates aligned before integration.
        _state_record_verification "$ticket_id" 'worker' 'passed' "$(jq -r '.log_file' "$result_file")" 'verify'
        local quality_json quality_status quality_rc quality_report_file quality_reason quality_result_status quality_summary quality_next_step quality_evidence quality_recommended_fix quality_agent_fix_prompt quality_unmet_json post_worker_gate_decision_json
        post_worker_gate_decision_json="$(_post_worker_gate_decision_json "$ticket_file" "$result_file")"
        _run_verbose_logf 'Ticket #%s worker passed; starting quality review.' "$ticket_id"
        _state_mark_ticket_phase "$ticket_id" 'verify' 'running' "$((${QUALITY_REVIEW_TIMEOUT:-600} + 10))"
        if quality_json="$(_run_quality_review "$ticket_file" "$result_file" "$post_worker_gate_decision_json")"; then
          quality_rc=0
        else
          quality_rc=$?
        fi
        quality_status="$(printf '%s\n' "$quality_json" | jq -r '.status // "failed"')"
        quality_report_file="$(printf '%s\n' "$quality_json" | jq -r '.report_file // .json_file // empty')"
        quality_evidence="$(printf '%s\n' "$quality_json" | jq -c '{
          profile:(.profile // null),
          required:(.required // false),
          reasons:(.reasons // []),
          status:(.status // "failed"),
          highest_severity:(.highest_severity // null),
          findings:(.findings // []),
          summary:(.summary // ""),
          cap_reason:(.cap_reason // ""),
          error:(.error // ""),
          report_file:(.report_file // null),
          json_file:(.json_file // null),
          prompt_file:(.prompt_file // null),
          log_file:(.log_file // null)
        }')"
        if [[ "$quality_status" == 'failed' || "$quality_status" == 'blocked' || "$quality_rc" -ne 0 ]]; then
          _run_logf 'Ticket #%s quality review finished: %s.' "$ticket_id" "$quality_status"
        else
          _run_verbose_logf 'Ticket #%s quality review finished: %s.' "$ticket_id" "$quality_status"
        fi
        if [[ "$quality_status" == 'failed' || "$quality_status" == 'blocked' || "$quality_rc" -ne 0 ]]; then
          quality_reason="$(printf '%s\n' "$quality_json" | jq -r '.reason // empty')"
          if [[ -z "$quality_reason" ]]; then
            if [[ "$quality_rc" -eq 124 ]]; then
              quality_reason='quality_review_timed_out'
            elif [[ "$quality_status" == 'blocked' ]]; then
              quality_reason='quality_review_blocked'
            else
              quality_reason='quality_review_failed'
            fi
          fi
          quality_result_status="$quality_status"
          if [[ "$quality_result_status" != 'failed' && "$quality_result_status" != 'blocked' ]]; then
            quality_result_status='failed'
          fi
          if [[ "$quality_rc" -ne 0 && "$quality_status" == 'passed' ]]; then
            quality_summary="$(_result_summary_for_reason "$quality_reason" 'quality')"
          else
            quality_summary="$(printf '%s\n' "$quality_json" | jq -r '.summary // empty')"
            [[ -n "$quality_summary" ]] || quality_summary="$(_result_summary_for_reason "$quality_reason" 'quality')"
          fi
          quality_next_step="$(printf '%s\n' "$quality_json" | jq -r '.recommended_next_step // empty')"
          [[ -n "$quality_next_step" ]] || quality_next_step="$(_recommended_next_step_for_reason "$quality_reason")"
          quality_recommended_fix="$(printf '%s\n' "$quality_json" | jq -r '[.findings[]?.fix // empty] | map(select(. != "")) | unique | join(" ")')"
          [[ -n "$quality_recommended_fix" ]] || quality_recommended_fix='Resolve the quality-review findings and provide the missing verification evidence before retrying.'
          quality_agent_fix_prompt="$(printf '%s\n' "$quality_json" | jq -r --arg id "$ticket_id" '
            "Repair ticket " + $id + " using the quality-review evidence below. Keep repository instructions, ticket scope, and verification requirements authoritative.\n" +
            (if ((.findings // []) | length) > 0 then
              ((.findings // []) | map("- " + (.evidence // .impact // "Unresolved review finding.") + (if (.fix // "") == "" then "" else " Suggested repair: " + .fix end) + (if (.closure_condition // "") == "" then "" else " Closure: " + .closure_condition end)) | join("\n"))
             else "- " + (.summary // .error // "Quality review did not produce a usable result.") end)')"
          quality_unmet_json="$(printf '%s\n' "$quality_json" | jq -c '
            if ((.findings // []) | length) > 0 then [.findings[] | (.evidence // .impact // "Unresolved quality-review finding.")] | unique
            else [(.summary // .error // "Quality review did not produce a usable result.")] end')"
          _state_record_verification "$ticket_id" 'quality' "$quality_result_status" "$quality_report_file" "$quality_next_step"
          _result_update "$result_file" \
            --arg status "$quality_result_status" \
            --arg reason "$quality_reason" \
            --arg phase "$(if [[ "$quality_result_status" == 'blocked' ]]; then printf 'blocked'; else printf 'verify'; fi)" \
            --arg summary "$quality_summary" \
            --arg recommended_fix "$quality_recommended_fix" \
            --arg agent_fix_prompt "$quality_agent_fix_prompt" \
            --arg recommended_next_step "$quality_next_step" \
            --arg verification_level "$(printf '%s\n' "$quality_json" | jq -r '.profile // "'"${VERIFICATION_LEVEL:-medium}"'"')" \
            --argjson post_worker_gate_decision "$post_worker_gate_decision_json" \
            --argjson quality_review "$quality_json" \
            --argjson quality_unmet "$quality_unmet_json" \
            --argjson quality_evidence "$quality_evidence" \
            '.status = $status
             | .reason = $reason
             | .phase = $phase
             | .summary = $summary
             | .recommended_fix = $recommended_fix
             | .agent_fix_prompt = $agent_fix_prompt
             | .recommended_next_step = $recommended_next_step
             | .unmet_acceptance = (((.unmet_acceptance // []) + $quality_unmet) | unique)
             | .verification_level = $verification_level
             | .post_worker_gate_decision = $post_worker_gate_decision
             | .quality_review = $quality_review
             | .evidence.quality_review = $quality_evidence'
        elif [[ "$quality_status" == 'passed' ]]; then
          _state_record_verification "$ticket_id" 'quality' 'passed' "$quality_report_file" 'verify'
          _result_update "$result_file" \
            --arg verification_level "$(printf '%s\n' "$quality_json" | jq -r '.profile // "'"${VERIFICATION_LEVEL:-medium}"'"')" \
            --argjson post_worker_gate_decision "$post_worker_gate_decision_json" \
            --argjson quality_review "$quality_json" \
            --argjson quality_evidence "$quality_evidence" \
            '.verification_level = $verification_level
             | .post_worker_gate_decision = $post_worker_gate_decision
             | .quality_review = $quality_review
             | .evidence.quality_review = $quality_evidence'
        else
          _state_record_verification "$ticket_id" 'quality' 'skipped' '' 'verify'
          _result_update "$result_file" \
            --arg verification_level "$(printf '%s\n' "$quality_json" | jq -r '.profile // "'"${VERIFICATION_LEVEL:-medium}"'"')" \
            --argjson post_worker_gate_decision "$post_worker_gate_decision_json" \
            --argjson quality_review "$quality_json" \
            --argjson quality_evidence "$quality_evidence" \
            '.verification_level = $verification_level
             | .post_worker_gate_decision = $post_worker_gate_decision
             | .quality_review = $quality_review
             | .evidence.quality_review = $quality_evidence'
        fi
      fi

      if [[ "$(jq -r '.status' "$result_file")" == 'success' ]]; then
        _run_verbose_logf 'Ticket #%s quality gate passed; starting independent verification.' "$ticket_id"
        post_worker_gate_decision_json="$(jq -c '.post_worker_gate_decision // {}' "$result_file")"
        if verify_json="$(_run_independent_verify "$ticket_file" "$result_file" "$post_worker_gate_decision_json")"; then
          verify_rc=0
        else
          verify_rc=$?
        fi
        verify_status="$(printf '%s\n' "$verify_json" | jq -r '.status')"
        if [[ "$verify_status" == 'failed' || "$verify_rc" -ne 0 ]]; then
          _run_logf 'Ticket #%s independent verification finished: %s.' "$ticket_id" "$verify_status"
          local independent_reason independent_verify_evidence independent_verify_summary independent_verification independent_next_step independent_recommended_fix independent_agent_fix_prompt independent_unmet_json independent_result_status independent_phase independent_checkout
          independent_reason="$(printf '%s\n' "$verify_json" | jq -r '.reason // "independent_verify_failed"')"
          verify_report_file="$(printf '%s\n' "$verify_json" | jq -r '.report_file // empty')"
          independent_verify_evidence="$(printf '%s\n' "$verify_json" | jq -c '.evidence // {}')"
          independent_verification="$(printf '%s\n' "$verify_json" | jq -c '.verification // {}')"
          independent_checkout="$(printf '%s\n' "$verify_json" | jq -c '{worktree:(.worktree // null),branch:(.branch // null),proof_worktree:(.proof_worktree // null),proof_branch:(.proof_branch // null)}')"
          independent_result_status='failed'
          independent_phase='verify'
          if [[ "$(printf '%s\n' "$independent_verification" | jq -r '.status // "failed"')" == 'blocked' ]]; then
            independent_result_status='blocked'
            independent_phase='blocked'
          fi
          independent_verify_summary="$(printf '%s\n' "$independent_verification" | jq -r '.summary // empty')"
          [[ -n "$independent_verify_summary" ]] || independent_verify_summary="$(_result_summary_for_reason "$independent_reason" 'verify')"
          independent_next_step="$(printf '%s\n' "$independent_verification" | jq -r '.recommended_next_step // "retry_fresh"')"
          independent_recommended_fix="$(printf '%s\n' "$independent_verification" | jq -r '[.findings[]?.fix // empty] | map(select(. != "")) | unique | join(" ")')"
          [[ -n "$independent_recommended_fix" ]] || independent_recommended_fix='Resolve the independent-verification failure and rerun the exact affected checks.'
          independent_agent_fix_prompt="$(printf '%s\n' "$independent_verification" | jq -r --arg id "$ticket_id" '
            "Repair ticket " + $id + " using the independent-verification evidence below. Keep repository instructions, ticket scope, and verification requirements authoritative.\n" +
            (if ((.findings // []) | length) > 0 then
              ((.findings // []) | map("- " + (.evidence // .impact // "Unresolved verification finding.") + (if (.fix // "") == "" then "" else " Suggested repair: " + .fix end) + (if (.closure_condition // "") == "" then "" else " Closure: " + .closure_condition end)) | join("\n"))
             else ((.checks // []) | map(select(.status != "passed") | "- " + (.claim // "Unresolved verification claim.") + ": " + (.evidence // "No passing evidence.")) | join("\n")) end)')"
          independent_unmet_json="$(printf '%s\n' "$independent_verification" | jq -c '
            ([.findings[]? | (.evidence // .impact // "Unresolved verification finding.")]
             + [.checks[]? | select(.status != "passed") | (.claim // "Unresolved verification claim.")]) | unique')"
          if [[ "$independent_reason" == 'independent_verify_timed_out' ]]; then
            if [[ "$(printf '%s\n' "$independent_verify_evidence" | jq -r '.wrap_up_completed // false')" == 'true' ]]; then
              independent_verify_summary='Independent verification hit its time budget, completed timeout wrap-up, and left retry context.'
            elif [[ "$(printf '%s\n' "$independent_verify_evidence" | jq -r '.timeout_harvest_source // "none"')" != 'none' ]]; then
              independent_verify_summary="Independent verification hit its time budget; g8ldfish salvaged retry context from $(printf '%s\n' "$independent_verify_evidence" | jq -r '.timeout_harvest_source')."
            fi
          fi
          _state_record_verification "$ticket_id" 'independent' "$independent_result_status" "$verify_report_file" "$independent_next_step"
          _result_update "$result_file" \
            --arg status "$independent_result_status" \
            --arg reason "$independent_reason" \
            --arg phase "$independent_phase" \
            --arg summary "$independent_verify_summary" \
            --arg recommended_next_step "$independent_next_step" \
            --arg recommended_fix "$independent_recommended_fix" \
            --arg agent_fix_prompt "$independent_agent_fix_prompt" \
            --arg report_file "$verify_report_file" \
            --argjson independent_verification "$independent_verification" \
            --argjson independent_unmet "$independent_unmet_json" \
            --argjson verify_evidence "$independent_verify_evidence" \
            --argjson verify_checkout "$independent_checkout" \
            '.status = $status
             | .reason = $reason
             | .phase = $phase
             | .summary = $summary
             | .recommended_fix = $recommended_fix
             | .agent_fix_prompt = $agent_fix_prompt
             | .recommended_next_step = $recommended_next_step
             | .unmet_proof = (((.unmet_proof // []) + $independent_unmet) | unique)
              | .independent_verification = $independent_verification
              | .evidence.independent_verify_report = (if $report_file == "" then (.evidence.independent_verify_report // null) else $report_file end)
              | .evidence.independent_verify = $verify_evidence
              | .evidence.independent_verify_checkout = $verify_checkout'
        elif [[ "$verify_status" == 'passed' ]]; then
          _run_verbose_logf 'Ticket #%s independent verification finished: %s.' "$ticket_id" "$verify_status"
          local independent_verify_evidence independent_verification independent_checkout
          verify_report_file="$(printf '%s\n' "$verify_json" | jq -r '.report_file // empty')"
          independent_verify_evidence="$(printf '%s\n' "$verify_json" | jq -c '.evidence // {}')"
          independent_verification="$(printf '%s\n' "$verify_json" | jq -c '.verification // {}')"
          independent_checkout="$(printf '%s\n' "$verify_json" | jq -c '{worktree:(.worktree // null),branch:(.branch // null),proof_worktree:(.proof_worktree // null),proof_branch:(.proof_branch // null)}')"
          _state_record_verification "$ticket_id" 'independent' 'passed' "$verify_report_file" 'integrate'
          _result_update "$result_file" \
            --arg phase 'verify' \
            --arg summary 'Passed worker verification and fresh independent verification.' \
            --arg report_file "$verify_report_file" \
            --argjson independent_verification "$independent_verification" \
            --argjson verify_evidence "$independent_verify_evidence" \
            --argjson verify_checkout "$independent_checkout" \
            '.phase = $phase
             | .summary = $summary
              | .independent_verification = $independent_verification
              | .evidence.independent_verify_report = (if $report_file == "" then (.evidence.independent_verify_report // null) else $report_file end)
              | .evidence.independent_verify = $verify_evidence
              | .evidence.independent_verify_checkout = $verify_checkout'
        else
          _run_verbose_logf 'Ticket #%s independent verification finished: %s.' "$ticket_id" "$verify_status"
          _state_record_verification "$ticket_id" 'independent' 'skipped' '' 'integrate'
        fi
      fi

      if [[ "$worker_result_status" == 'blocked' ]]; then
        _state_record_verification "$ticket_id" 'worker' 'skipped' "$(jq -r '.completion_report_file // empty' "$result_file")" "$(jq -r '.recommended_next_step // "await_target_runtime"' "$result_file")"
      elif [[ "$worker_result_status" != 'success' ]]; then
        _state_record_verification "$ticket_id" 'worker' 'failed' "$(jq -r '.log_file' "$result_file")" "$(jq -r '.recommended_next_step' "$result_file")"
      fi

      if [[ "$(jq -r '.status' "$result_file")" == 'success' ]]; then
        # Integration is the safety boundary: apply one worker commit, verify
        # the integrated branch, then either publish success or reset exactly
        # back to the known-good integration SHA.
        local integration_rc integration_reason integration_stage synthesis_rc synthesis_reason assigned_base_sha integration_transaction_file integrated_commit_sha
        good_sha=$(git -C "$INTEGRATION_DIR" rev-parse HEAD)
        commit_sha=$(jq -r '.commit_sha' "$result_file")
        assigned_base_sha=$(jq -r '.assigned_base_sha // empty' "$result_file")
        integration_transaction_file="$(_worker_integration_transaction_file "$RUN_DIR" "$ticket_id" "$result_attempt")"
        if [[ -z "$commit_sha" && "$(jq -r '.reason // empty' "$result_file")" == 'already_satisfied' ]]; then
          _run_verbose_logf 'Ticket #%s already satisfied by %s; skipping worker commit integration.' "$ticket_id" "$INTEGRATION_BRANCH"
          _handle_worker_success "$ticket_id"
          _collect_worker_reports "$result_file" true
          completed_json=$(printf '%s\n' "$completed_json" | jq --arg id "$ticket_id" '. + [$id]')
          implementation_ready_json=$(printf '%s\n' "$implementation_ready_json" | jq --arg id "$ticket_id" 'if index($id) == null then . + [$id] else . end')
          _adapter_operation_set_ticket_status "$ticket_id" "$integrated_success_status" "$worker_actor"
          _adapter_operation_post_ticket_comment "$ticket_id" "Already satisfied by $INTEGRATION_BRANCH during run $RUN_ID; worker verification passed without a new commit." "$worker_actor"
          _state_record_verification "$ticket_id" 'integration' 'skipped' '' 'done'
          _state_mark_ticket_phase "$ticket_id" 'completed' 'done'
          _result_update "$result_file" \
            --arg phase 'completed' \
            --arg summary "$(_result_summary_for_reason 'already_satisfied' 'completed')" \
            --arg recommended_next_step 'done' \
            --arg integration_branch "$INTEGRATION_BRANCH" \
            '.phase = $phase
             | .summary = $summary
             | .recommended_next_step = $recommended_next_step
             | .integration_branch = $integration_branch
             | .already_satisfied = true'
          _state_sync_result_metadata "$ticket_id" "$result_file"
          _cleanup_worker_result_git_state "$result_file" "$RUN_ID"
          _run_logf 'Ticket #%s completed%s%s.' "$ticket_id" "$(_ticket_elapsed_suffix "$ticket_id")" "$(_ticket_success_gate_suffix "$ticket_id")"
          continue
        fi
        _run_verbose_logf 'Ticket #%s integrating worker commit %s.' "$ticket_id" "$commit_sha"
        integration_stage='apply'
        if [[ -n "$assigned_base_sha" ]] && _integrate_worker_commit \
          "$INTEGRATION_DIR" "$commit_sha" "$assigned_base_sha" "$integration_transaction_file" \
          "$RUN_ID" "$ticket_id" "$result_attempt" "$result_branch" "$result_worktree"; then
          _run_verbose_logf 'Ticket #%s integration cherry-pick applied; running integration verification.' "$ticket_id"
          integration_stage='verify'
          if _run_integration_verify "$INTEGRATION_DIR"; then
            integration_rc=0
          else
            integration_rc=$?
          fi
        else
          integration_rc=$?
        fi
        if [[ "$integration_rc" -eq 0 ]]; then
          integrated_commit_sha="$(git -C "$INTEGRATION_DIR" rev-parse HEAD)"
          _result_update "$result_file" \
            --arg integrated_commit_sha "$integrated_commit_sha" \
            --arg integration_branch "$INTEGRATION_BRANCH" \
            '.integrated_commit_sha = $integrated_commit_sha | .integration_branch = $integration_branch'
          _run_verbose_logf 'Ticket #%s integration verification passed.' "$ticket_id"
          _handle_worker_success "$ticket_id"
          _collect_worker_reports "$result_file" true
          local adapter_sync_error
          if ! adapter_sync_error="$(_adapter_operation_set_ticket_status "$ticket_id" "$integrated_success_status" "$worker_actor" 2>&1)"; then
            _result_update "$result_file" \
              --arg phase 'adapter_sync' \
              --arg reason 'adapter_status_sync_failed' \
              --arg summary 'Implementation and integration passed, but the ticket manager could not record completion.' \
              --arg error "$adapter_sync_error" \
              --arg recommended_fix 'Restore the selected ticket-manager adapter, then resume this run. Goldfish will synchronize the completed ticket without rerunning implementation.' \
              --arg agent_fix_prompt "Inspect the adapter operation artifacts for run $RUN_ID ticket $ticket_id, repair the selected ticket-manager command or state failure, then run g8ldfish resume $RUN_ID." \
              --arg recommended_next_step 'resume_adapter_sync' \
              '.phase = $phase
               | .reason = $reason
               | .summary = $summary
               | .error = $error
               | .recommended_fix = $recommended_fix
               | .agent_fix_prompt = $agent_fix_prompt
               | .recommended_next_step = $recommended_next_step'
            _state_record_worker "$ticket_id" 'adapter_sync' 'resume_adapter_sync' "$result_file"
            _state_record_verification "$ticket_id" 'integration' 'passed' '' 'resume_adapter_sync'
            _state_mark_ticket_phase "$ticket_id" 'blocked' 'resume_adapter_sync'
            blocked_json=$(printf '%s\n' "$blocked_json" | jq --arg id "$ticket_id" 'if index($id) == null then . + [$id] else . end')
            _run_logf 'Ticket #%s integrated successfully, but ticket-manager status synchronization failed. Resume run %s after repairing the adapter.' "$ticket_id" "$RUN_ID"
            _cleanup_worker_result_git_state "$result_file" "$RUN_ID"
            continue
          fi
          completed_json=$(printf '%s\n' "$completed_json" | jq --arg id "$ticket_id" '. + [$id]')
          implementation_ready_json=$(printf '%s\n' "$implementation_ready_json" | jq --arg id "$ticket_id" 'if index($id) == null then . + [$id] else . end')
          if ! adapter_sync_error="$(_adapter_operation_post_ticket_comment "$ticket_id" "Integrated into $INTEGRATION_BRANCH during run $RUN_ID." "$worker_actor" 2>&1)"; then
            _run_logf 'Ticket #%s completed, but its integration comment could not be posted.' "$ticket_id"
          fi
          _state_mark_ticket_phase "$ticket_id" 'completed' 'done'
          _result_update "$result_file" \
            --arg phase 'completed' \
            --arg summary 'Integrated successfully after implementation and verification.' \
            --arg recommended_next_step 'done' \
            '.phase = $phase
             | .summary = $summary
             | .recommended_next_step = $recommended_next_step'
          _state_sync_result_metadata "$ticket_id" "$result_file"
          _cleanup_worker_result_git_state "$result_file" "$RUN_ID"
          if _run_synthesis_step "$ticket_file" "$INTEGRATION_DIR"; then
            synthesis_rc=0
          else
            synthesis_rc=$?
          fi
          if [[ "$synthesis_rc" -eq 0 ]]; then
            _run_verbose_logf 'Ticket #%s synthesis finished with exit code %s.' "$ticket_id" "$synthesis_rc"
          else
            _run_logf 'Ticket #%s synthesis finished with exit code %s.' "$ticket_id" "$synthesis_rc"
          fi
          if [[ "$synthesis_rc" -ne 0 ]]; then
            local synthesis_meta_file synthesis_meta_json synthesis_summary
            synthesis_reason='synthesis_failed'
            if [[ "$synthesis_rc" -eq 124 ]]; then
              synthesis_reason='synthesis_timed_out'
            fi
            synthesis_meta_file="$(_agent_timeout_meta_file "$(_worker_agent_id "$ticket_id" 1 "synthesis")")"
            synthesis_meta_json="$(_read_timeout_meta_file "$synthesis_meta_file")"
            synthesis_summary="$(_result_summary_for_reason "$synthesis_reason" 'synthesis')"
            if [[ "$synthesis_reason" == 'synthesis_timed_out' ]]; then
              if [[ "$(printf '%s\n' "$synthesis_meta_json" | jq -r '.wrap_up_completed // false')" == 'true' ]]; then
                synthesis_summary='Research integrated, synthesis hit its time budget, and the worker completed timeout wrap-up context.'
              elif [[ "$(printf '%s\n' "$synthesis_meta_json" | jq -r '.timeout_harvest_source // "none"')" != 'none' ]]; then
                synthesis_summary="Research integrated, synthesis hit its time budget, and g8ldfish salvaged retry context from $(printf '%s\n' "$synthesis_meta_json" | jq -r '.timeout_harvest_source')."
              fi
            fi
            _result_update "$result_file" \
              --arg summary "$synthesis_summary" \
              --arg reason "$synthesis_reason" \
              --argjson synthesis_evidence "$synthesis_meta_json" \
              '.summary = $summary
               | .evidence.synthesis_reason = $reason
               | .evidence.synthesis_log = "'"$RUN_DIR"'/logs/'"$ticket_id"'.synthesis.log"
               | .evidence.synthesis = $synthesis_evidence'
          fi
        else
          if [[ "$integration_stage" == 'apply' ]]; then
            _run_logf 'Ticket #%s integration cherry-pick failed with exit code %s.' "$ticket_id" "$integration_rc"
          else
            _run_logf 'Ticket #%s integration verification failed with exit code %s.' "$ticket_id" "$integration_rc"
          fi
          _collect_worker_reports "$result_file" false
          if _reset_integration_worktree "$INTEGRATION_DIR" "$good_sha" \
            && [[ "$(git -C "$INTEGRATION_DIR" rev-parse HEAD 2>/dev/null)" == "$good_sha" ]]; then
            rm -f "$integration_transaction_file"
          fi
          integration_reason='integration_verify_failed'
          if [[ "$integration_stage" == 'apply' ]]; then
            integration_reason='stale_integration_conflict'
          elif [[ "$integration_rc" -eq 124 ]]; then
            integration_reason='integration_verify_timed_out'
          elif [[ "${#batch_ids[@]}" -gt 1 ]]; then
            integration_reason='stale_integration_conflict'
          fi
          _result_update "$result_file" \
            --arg status 'failed' \
            --arg reason "$integration_reason" \
            --arg phase 'verify' \
            --arg summary "$(_result_summary_for_reason "$integration_reason" 'verify')" \
            --arg recommended_next_step 'retry_fresh' \
            --arg integration_stage "$integration_stage" \
            --arg verify_cmd_timeout_seconds "$(_verify_cmd_timeout_seconds)" \
            --argjson integration_rc "$integration_rc" \
            '.status = $status
             | .reason = $reason
             | .phase = $phase
             | .summary = $summary
             | .recommended_next_step = $recommended_next_step
             | if $reason == "stale_integration_conflict" then
                 .summary = (if $integration_stage == "apply" then
                   "Worker commit could not be applied to the current integration branch; retry this ticket from the updated integration branch."
                 else
                   "Parallel integration conflicted with earlier batch work; retry this ticket from the updated integration branch."
                 end)
               else . end
             | .evidence.integration_stage = $integration_stage
             | .evidence.integration_exit_code = $integration_rc
             | if $reason == "integration_verify_timed_out" then
                 .evidence.verify_stage = "integration_verify_cmd"
                 | .evidence.verify_cmd_exit_code = $integration_rc
                 | .evidence.verify_cmd_timeout_seconds = (if ($verify_cmd_timeout_seconds | test("^[0-9]+$")) then ($verify_cmd_timeout_seconds | tonumber) else null end)
                 | .evidence.verify_cmd_timed_out = true
               else . end'
          _state_record_verification "$ticket_id" 'integration' 'failed' '' 'retry_fresh'
        fi
      fi

      jq -e '.execution_policy | type == "object"' "$result_file" >/dev/null 2>&1 \
        || _error "Ticket #$ticket_id result is missing its immutable execution policy."
      _state_sync_result_metadata "$ticket_id" "$result_file"

      if [[ "$(jq -r '.status' "$result_file")" == 'blocked' && "$(jq -r '.reason // empty' "$result_file")" == 'quality_review_blocked' ]]; then
        _collect_worker_reports "$result_file" false
        failure_action="$(_handle_worker_failure "$ticket_id" 'quality_review_blocked' "$result_file")"
        _cleanup_worker_result_unless_continuing "$result_file" "$RUN_ID"
        if [[ "$failure_action" == 'retry' ]]; then
          pending_json="$(_pending_prepend_id "$pending_json" "$ticket_id")"
          _state_mark_ticket_phase "$ticket_id" 'retrying' 'retry_fresh'
          _run_logf 'Ticket #%s quality review was inconclusive; queued for an automatic fresh retry.' "$ticket_id"
        else
          failed_json=$(printf '%s\n' "$failed_json" | jq --arg id "$ticket_id" '. + [$id]')
          _state_mark_ticket_phase "$ticket_id" 'failed' 'repair_then_retry'
          _run_logf 'Ticket #%s quality review remained inconclusive after automatic retries%s.' "$ticket_id" "$(_ticket_elapsed_suffix "$ticket_id")"
        fi
      elif [[ "$(jq -r '.status' "$result_file")" == 'blocked' ]]; then
        # Blocked tickets can still carry useful implementation commits. Only
        # policy-approved proof/runtime blockers are allowed through as
        # provisional or pending-proof integration.
        local execution_policy_json auto_repair_attempts proof_auto_repair_count proof_auto_repair_policy_source provisional_commit_sha provisional_summary provisional_assigned_base_sha provisional_transaction_file consecutive_capability_grants total_capability_grants previous_capability_result_file auto_proof_repair_eligible
        if [[ "$(jq -r '.reason // empty' "$result_file")" == 'capability_request_granted' ]]; then
          _collect_worker_reports "$result_file" false
          previous_capability_result_file="$RUN_DIR/results/${ticket_id}.attempt-$((result_attempt - 1)).json"
          consecutive_capability_grants="$(_capability_consecutive_grant_count "$result_file" "$previous_capability_result_file")"
          total_capability_grants="$(_state_increment_ticket_capability_grants "$ticket_id")"
          _result_update "$result_file" \
            --argjson consecutive "$consecutive_capability_grants" \
            --argjson total "$total_capability_grants" \
            '.evidence.consecutive_capability_grants = $consecutive
             | .evidence.total_capability_grants = $total'
          if (( consecutive_capability_grants >= MAX_FAILURES || total_capability_grants >= MAX_FAILURES )); then
            _result_update "$result_file" \
              --arg status 'failed' \
              --arg reason 'capability_retry_exhausted' \
              --arg summary "Goldfish reached its capability-grant limit after $total_capability_grants total grant(s); the latest request repeated $consecutive_capability_grants time(s)." \
              --arg recommended_next_step 'repair_then_retry' \
              --argjson automated_attempts "$total_capability_grants" \
              '.status = $status
               | .reason = $reason
               | .summary = $summary
               | .recommended_next_step = $recommended_next_step
               | .evidence.automated_repair_attempts = $automated_attempts
               | .evidence.automated_repair_exhausted = true'
            _adapter_operation_set_ticket_status "$ticket_id" "$backlog_status" "$worker_actor"
            _post_result_follow_up_comment "$ticket_id" "$result_file" "Goldfish stopped capability retries after $total_capability_grants total grant(s)."
            failed_json=$(printf '%s\n' "$failed_json" | jq --arg id "$ticket_id" '. + [$id]')
            _state_mark_ticket_phase "$ticket_id" 'failed' 'repair_then_retry'
            _run_logf 'Ticket #%s reached the capability-grant limit after %s total grant(s); automatic retry stopped.' "$ticket_id" "$total_capability_grants"
            _cleanup_worker_result_unless_continuing "$result_file" "$RUN_ID"
            continue
          fi
          _adapter_operation_set_ticket_status "$ticket_id" "$ready_status" "$worker_actor"
          _adapter_operation_post_ticket_comment "$ticket_id" "Run $RUN_ID granted a g8ldfish capability request for this ticket. Retrying the preserved worktree before starting unrelated tickets." "$worker_actor"
          pending_json="$(_pending_prepend_id "$pending_json" "$ticket_id")"
          _state_mark_ticket_phase "$ticket_id" 'retrying' 'retry_continue'
          _run_logf 'Ticket #%s capability request was granted; retrying preserved work before starting unrelated tickets.' "$ticket_id"
          _cleanup_worker_result_unless_continuing "$result_file" "$RUN_ID"
          continue
        fi
        execution_policy_json="$(jq -ce '.execution_policy | select(type == "object")' "$result_file" 2>/dev/null)" \
          || _error "Ticket #$ticket_id result is missing its immutable execution policy."
        auto_repair_attempts="$(printf '%s\n' "$execution_policy_json" | jq -r '.proof_auto_repair_attempts // 0')"
        proof_auto_repair_policy_source="$(printf '%s\n' "$execution_policy_json" | jq -r '.proof_auto_repair_attempts_source // "unknown"')"
        proof_auto_repair_count="$(_state_get_ticket_proof_auto_repair_count "$ticket_id")"
        _result_update "$result_file" --argjson policy "$execution_policy_json" '.execution_policy = $policy'
        _state_sync_result_metadata "$ticket_id" "$result_file"
        auto_proof_repair_eligible='false'
        if [[ "$(_result_allows_auto_proof_repair "$result_file" "$auto_repair_attempts" "$proof_auto_repair_count")" == 'true' ]]; then
          _collect_worker_reports "$result_file" false
          auto_proof_repair_eligible='true'
        fi
        if [[ "$auto_proof_repair_eligible" == 'true' || "$(_result_allows_pending_proof_success "$result_file")" == 'true' || "$(_result_allows_provisional_integration "$result_file")" == 'true' ]]; then
          local integration_rc integration_reason integration_stage pending_proof_success provisional_integrated_commit_sha
          pending_proof_success="$(_result_allows_pending_proof_success "$result_file")"
          good_sha=$(git -C "$INTEGRATION_DIR" rev-parse HEAD)
          provisional_commit_sha="$(jq -r '.commit_sha // empty' "$result_file")"
          provisional_assigned_base_sha="$(jq -r '.assigned_base_sha // empty' "$result_file")"
          provisional_transaction_file="$(_worker_integration_transaction_file "$RUN_DIR" "$ticket_id" "$result_attempt")"
          integration_stage='apply'
          if [[ -n "$provisional_commit_sha" && -n "$provisional_assigned_base_sha" ]] \
            && _integrate_worker_commit \
              "$INTEGRATION_DIR" "$provisional_commit_sha" "$provisional_assigned_base_sha" "$provisional_transaction_file" \
              "$RUN_ID" "$ticket_id" "$result_attempt" "$result_branch" "$result_worktree"; then
            _run_verbose_logf 'Ticket #%s provisional integration cherry-pick applied; running integration verification.' "$ticket_id"
            integration_stage='verify'
            if _run_integration_verify "$INTEGRATION_DIR"; then
              integration_rc=0
            else
              integration_rc=$?
            fi
          else
            integration_rc=$?
          fi
          if [[ "$integration_rc" -eq 0 ]]; then
            provisional_integrated_commit_sha="$(git -C "$INTEGRATION_DIR" rev-parse HEAD)"
            _result_update "$result_file" \
              --arg integrated_commit_sha "$provisional_integrated_commit_sha" \
              --arg integration_branch "$INTEGRATION_BRANCH" \
              '.integrated_commit_sha = $integrated_commit_sha | .integration_branch = $integration_branch'
            _collect_worker_reports "$result_file" true
            implementation_ready_json=$(printf '%s\n' "$implementation_ready_json" | jq --arg id "$ticket_id" 'if index($id) == null then . + [$id] else . end')
            if [[ "$pending_proof_success" == 'true' ]]; then
              completed_json=$(printf '%s\n' "$completed_json" | jq --arg id "$ticket_id" 'if index($id) == null then . + [$id] else . end')
              provisional_summary='Integrated successfully after implementation and verification; target-runtime proof is pending.'
              _handle_worker_success "$ticket_id"
              _adapter_operation_set_ticket_status "$ticket_id" "$integrated_success_status" "$worker_actor"
              _adapter_operation_post_ticket_comment "$ticket_id" "Integrated into $INTEGRATION_BRANCH during run $RUN_ID. Target-runtime proof is still pending and must be completed before PR readiness." "$worker_actor"
              _state_record_verification "$ticket_id" 'integration' 'passed' '' 'manual_target_proof'
              _state_mark_ticket_phase "$ticket_id" 'completed' 'manual_target_proof'
              _run_logf 'Ticket #%s implementation integrated; target-runtime proof remains pending%s.' "$ticket_id" "$(_ticket_elapsed_suffix "$ticket_id")"
              _result_update "$result_file" \
                --arg phase 'completed' \
                --arg summary "$provisional_summary" \
                --arg recommended_next_step 'manual_target_proof' \
                '.phase = $phase
                 | .summary = $summary
                 | .recommended_next_step = $recommended_next_step
                 | .provisional_integration = true
                 | .pending_proof = true'
              _state_sync_result_metadata "$ticket_id" "$result_file"
              _cleanup_worker_result_git_state "$result_file" "$RUN_ID"
            elif [[ "$auto_proof_repair_eligible" == 'true' ]]; then
              provisional_summary='Implementation integrated provisionally; Goldfish will retry only the remaining proof against this immutable integration state.'
              _result_update "$result_file" \
                --arg phase 'blocked' \
                --arg summary "$provisional_summary" \
                --arg recommended_next_step 'proof_blocked' \
                '.phase = $phase
                 | .summary = $summary
                 | .recommended_next_step = $recommended_next_step
                 | .provisional_integration = true'
              _state_sync_result_metadata "$ticket_id" "$result_file"
              _cleanup_worker_result_git_state "$result_file" "$RUN_ID"
              _state_schedule_ticket_proof_auto_repair "$ticket_id" "$auto_repair_attempts" "$proof_auto_repair_policy_source"
              _adapter_operation_set_ticket_status "$ticket_id" "$ready_status" "$worker_actor"
              if ! _adapter_operation_post_ticket_comment "$ticket_id" "Goldfish saved the implementation on $INTEGRATION_BRANCH during run $RUN_ID. Retrying only the remaining proof against that immutable state before starting unrelated tickets." "$worker_actor"; then
                _run_logf 'Ticket #%s proof retry was scheduled, but its progress comment could not be posted.' "$ticket_id"
              fi
              pending_json="$(_pending_prepend_id "$pending_json" "$ticket_id")"
              _state_mark_ticket_phase "$ticket_id" 'retrying' 'retry_continue'
              _run_logf 'Ticket #%s implementation is saved; retrying only the remaining proof before starting unrelated tickets.' "$ticket_id"
            else
              blocked_json=$(printf '%s\n' "$blocked_json" | jq --arg id "$ticket_id" 'if index($id) == null then . + [$id] else . end')
              provisional_summary='Implementation integrated provisionally; ticket remains proof-blocked until target-runtime proof and cleanup finish.'
              _adapter_operation_set_ticket_status "$ticket_id" "$in_progress_status" "$worker_actor"
              _adapter_operation_post_ticket_comment "$ticket_id" "Integrated implementation work provisionally into $INTEGRATION_BRANCH during run $RUN_ID, but the ticket remains proof-blocked." "$worker_actor"
              _post_result_follow_up_comment "$ticket_id" "$result_file"
              _state_record_verification "$ticket_id" 'integration' 'passed' '' 'proof_blocked'
              _state_mark_ticket_phase "$ticket_id" 'blocked' 'proof_blocked'
              _run_logf 'Ticket #%s implementation integrated provisionally; proof remains blocked%s.' "$ticket_id" "$(_ticket_elapsed_suffix "$ticket_id")"
              _result_update "$result_file" \
                --arg phase 'blocked' \
                --arg summary "$provisional_summary" \
                --arg recommended_next_step 'proof_blocked' \
                '.phase = $phase
                 | .summary = $summary
                 | .recommended_next_step = $recommended_next_step
                 | .provisional_integration = true'
              _state_sync_result_metadata "$ticket_id" "$result_file"
              _cleanup_worker_result_git_state "$result_file" "$RUN_ID"
            fi
            _state_sync_result_metadata "$ticket_id" "$result_file"
          else
            if [[ "$integration_stage" == 'apply' ]]; then
              _run_logf 'Ticket #%s provisional integration cherry-pick failed with exit code %s.' "$ticket_id" "$integration_rc"
            else
              _run_logf 'Ticket #%s provisional integration verification failed with exit code %s.' "$ticket_id" "$integration_rc"
            fi
            _collect_worker_reports "$result_file" false
            if _reset_integration_worktree "$INTEGRATION_DIR" "$good_sha" \
              && [[ "$(git -C "$INTEGRATION_DIR" rev-parse HEAD 2>/dev/null)" == "$good_sha" ]]; then
              rm -f "$provisional_transaction_file"
            fi
            integration_reason='integration_verify_failed'
            if [[ "$integration_stage" == 'apply' ]]; then
              integration_reason='stale_integration_conflict'
            elif [[ "$integration_rc" -eq 124 ]]; then
              integration_reason='integration_verify_timed_out'
            elif [[ "${#batch_ids[@]}" -gt 1 ]]; then
              integration_reason='stale_integration_conflict'
            fi
            _result_update "$result_file" \
              --arg status 'failed' \
              --arg reason "$integration_reason" \
              --arg phase 'verify' \
              --arg summary "$(_result_summary_for_reason "$integration_reason" 'verify')" \
              --arg recommended_next_step 'retry_fresh' \
              --arg integration_stage "$integration_stage" \
              --arg verify_cmd_timeout_seconds "$(_verify_cmd_timeout_seconds)" \
              --argjson integration_rc "$integration_rc" \
               '.status = $status
                | .reason = $reason
                | .phase = $phase
                | .summary = $summary
                | .recommended_next_step = $recommended_next_step
                | .provisional_integration = false
                | if $reason == "stale_integration_conflict" then
                    .summary = (if $integration_stage == "apply" then
                      "Worker commit could not be applied to the current integration branch; retry this ticket from the updated integration branch."
                    else
                      "Parallel integration conflicted with earlier batch work; retry this ticket from the updated integration branch."
                    end)
                  else . end
                | .evidence.integration_stage = $integration_stage
                | .evidence.integration_exit_code = $integration_rc
                | if $reason == "integration_verify_timed_out" then
                   .evidence.verify_stage = "integration_verify_cmd"
                   | .evidence.verify_cmd_exit_code = $integration_rc
                   | .evidence.verify_cmd_timeout_seconds = (if ($verify_cmd_timeout_seconds | test("^[0-9]+$")) then ($verify_cmd_timeout_seconds | tonumber) else null end)
                   | .evidence.verify_cmd_timed_out = true
                 else . end'
            _state_record_verification "$ticket_id" 'integration' 'failed' '' 'retry_fresh'
            _state_sync_result_metadata "$ticket_id" "$result_file"
            failure_reason="$integration_reason"
            failure_action="$(_handle_worker_failure "$ticket_id" "$failure_reason" "$result_file")"
            _cleanup_worker_result_unless_continuing "$result_file" "$RUN_ID"
            if [[ "$failure_action" == 'retry' ]]; then
              pending_json="$(_pending_prepend_id "$pending_json" "$ticket_id")"
              _state_mark_ticket_phase "$ticket_id" 'retrying' 'retry_fresh'
              _run_logf 'Ticket #%s integration failure queued for immediate retry.' "$ticket_id"
            else
              failed_json=$(printf '%s\n' "$failed_json" | jq --arg id "$ticket_id" '. + [$id]')
              _state_mark_ticket_phase "$ticket_id" 'failed' "$(jq -r '.recommended_next_step // "repair_then_retry"' "$result_file")"
              _run_logf 'Ticket #%s integration failure exhausted automatic repair%s.' "$ticket_id" "$(_ticket_elapsed_suffix "$ticket_id")"
            fi
          fi
        else
          local block_action
          _collect_worker_reports "$result_file" false
          block_action="$(_handle_worker_blocked "$ticket_id" "$(jq -r '.reason' "$result_file")" "$result_file")"
          if [[ "$block_action" == 'awaiting_approval' ]]; then
            _state_mark_ticket_phase "$ticket_id" 'awaiting_approval' 'await_approval'
            _run_logf 'Ticket #%s is awaiting human approval%s.' "$ticket_id" "$(_ticket_elapsed_suffix "$ticket_id")"
          else
            blocked_json=$(printf '%s\n' "$blocked_json" | jq --arg id "$ticket_id" '. + [$id]')
            _state_mark_ticket_phase "$ticket_id" 'blocked' "$(jq -r '.recommended_next_step // "await_target_runtime"' "$result_file")"
            _run_logf 'Ticket #%s moved to blocked state%s.' "$ticket_id" "$(_ticket_elapsed_suffix "$ticket_id")"
          fi
          _cleanup_worker_result_unless_continuing "$result_file" "$RUN_ID"
        fi
      elif [[ "$(jq -r '.status' "$result_file")" != 'success' ]]; then
        failure_reason="$(jq -r '.reason' "$result_file")"
        _collect_worker_reports "$result_file" false
        failure_action="$(_handle_worker_failure "$ticket_id" "$failure_reason" "$result_file")"
        _cleanup_worker_result_unless_continuing "$result_file" "$RUN_ID"
        if [[ "$failure_action" == 'retry' ]]; then
          pending_json="$(_pending_prepend_id "$pending_json" "$ticket_id")"
          _state_mark_ticket_phase "$ticket_id" 'retrying' "$(jq -r '.recommended_next_step // "retry_fresh"' "$result_file")"
          _run_logf 'Ticket #%s failed with %s; queued for immediate retry.' "$ticket_id" "$failure_reason"
        else
          failed_json=$(printf '%s\n' "$failed_json" | jq --arg id "$ticket_id" '. + [$id]')
          _state_mark_ticket_phase "$ticket_id" 'failed' "$(jq -r '.recommended_next_step // "repair_then_retry"' "$result_file")"
          _run_logf 'Ticket #%s failed with %s%s after automatic repair was exhausted.' "$ticket_id" "$failure_reason" "$(_ticket_elapsed_suffix "$ticket_id")"
        fi
      else
        _state_record_verification "$ticket_id" 'integration' 'passed' '' 'done'
        _run_logf 'Ticket #%s completed%s%s.' "$ticket_id" "$(_ticket_elapsed_suffix "$ticket_id")" "$(_ticket_success_gate_suffix "$ticket_id")"
      fi
    done
  done

  # The final summary is derived from state after every batch mutation settles;
  # ticket queues are reloaded so external adapter status changes are reflected.
  backlog_complete="$(_tickets_backlog_complete "$(_adapter_operation_load_all_tickets)")"
  rolled_up_branch=''
  if [[ "$backlog_complete" == 'true' && -n "${INTEGRATION_BRANCH:-}" ]]; then
    rolled_up_branch="$INTEGRATION_BRANCH"
  fi
  summary_processed_json="$(_summary_processed_ids)"
  summary_failed_json="$(_summary_ids_for_phase 'failed')"
  summary_blocked_json="$(jq -nc \
    --argjson state_blocked "$(_summary_ids_for_phase 'blocked')" \
    --argjson run_blocked "$blocked_json" \
    '($state_blocked + $run_blocked) | unique')"

  if [[ -z "${summary_status:-}" ]]; then
    if [[ "$(printf '%s\n' "$summary_blocked_json" | jq 'length')" -gt 0 ]]; then
      summary_status='blocked'
    elif [[ "$(printf '%s\n' "$summary_failed_json" | jq 'length')" -gt 0 ]]; then
      summary_status='partial_failure'
    elif [[ "$backlog_complete" == 'true' ]]; then
      summary_status='completed'
    else
      summary_status='active'
    fi
  fi

  _write_run_summary \
    "$summary_status" \
    "$backlog_complete" \
    "$rolled_up_branch" \
    "$summary_processed_json" \
    "$summary_failed_json" \
    "$summary_blocked_json"
  _run_logf 'Run summary written: status=%s processed=%s failed=%s blocked=%s.' \
    "$summary_status" \
    "$(printf '%s\n' "$summary_processed_json" | jq -r 'join(",")')" \
    "$(printf '%s\n' "$summary_failed_json" | jq -r 'join(",")')" \
    "$(printf '%s\n' "$summary_blocked_json" | jq -r 'join(",")')"
  _cleanup_completed_worker_process_records "$RUN_ID"
  rm -rf "$RUN_DIR/tmp/integration-transactions"
}
