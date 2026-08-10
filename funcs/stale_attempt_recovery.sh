#!/usr/bin/env bash
# stale_attempt_recovery.sh — recover completed worker attempts from stale process records

# ── Stale Process Record Discovery ────────────────────────────────────────────
_stale_attempt_record_for_file_json() {
  local record_file="$1"
  [[ -f "$record_file" ]] || return 1
  jq -c --arg record_path "$record_file" '. + {record_path:$record_path}' "$record_file"
}

_stale_attempt_records_for_runs_json() {
  local run_ids_json="$1" registry_root record_file record_json run_id pid process_status records_json='[]'

  registry_root="$(_process_registry_root)"
  [[ -d "$registry_root" ]] || {
    printf '[]\n'
    return 0
  }

  while IFS= read -r record_file; do
    [[ -n "$record_file" && -f "$record_file" ]] || continue
    record_json="$(_stale_attempt_record_for_file_json "$record_file" 2>/dev/null || true)"
    [[ -n "$record_json" ]] || continue
    run_id="$(printf '%s\n' "$record_json" | _jq_text '.run_id // empty')"
    [[ -n "$run_id" ]] || continue
    if ! jq -e --arg id "$run_id" 'index($id) != null' <<< "$run_ids_json" >/dev/null 2>&1; then
      continue
    fi
    pid="$(printf '%s\n' "$record_json" | _jq_text '.pid // empty')"
    process_status="$(printf '%s\n' "$record_json" | _jq_text '.process_status // empty')"
    [[ "$process_status" == 'agent_exited' ]] || {
      _pid_is_live "$pid" && continue
    }
    records_json="$(jq -nc --argjson existing "$records_json" --argjson record "$record_json" '$existing + [$record]')"
  done < <(find "$registry_root" -type f -name '*.json' | sort)

  printf '%s\n' "$records_json"
}

# ── Record-Derived Ticket Identity ────────────────────────────────────────────
_stale_attempt_ticket_id_from_record() {
  local record_json="$1" run_id output_file agent_id base

  output_file="$(printf '%s\n' "$record_json" | _jq_text '.output_file // empty')"
  if [[ -n "$output_file" ]]; then
    base="$(basename "$output_file")"
    case "$base" in
      *.attempt-*.log)
        printf '%s\n' "${base%%.attempt-*}"
        return 0
        ;;
    esac
  fi

  run_id="$(printf '%s\n' "$record_json" | _jq_text '.run_id // empty')"
  agent_id="$(printf '%s\n' "$record_json" | _jq_text '.agent_id // empty')"
  if [[ -n "$run_id" && "$agent_id" == "$run_id"-* ]]; then
    agent_id="${agent_id#"$run_id"-}"
    agent_id="${agent_id%-r[0-9]*}"
    printf '%s\n' "$agent_id"
  fi
}

# ── Completion Evidence Gates ─────────────────────────────────────────────────
# Recovery may rebuild missing result files, but it only promotes success when
# the worker report, commit, and integration evidence are all present.
_stale_attempt_attempt_from_record() {
  local record_json="$1" output_file agent_id base

  output_file="$(printf '%s\n' "$record_json" | _jq_text '.output_file // empty')"
  if [[ -n "$output_file" ]]; then
    base="$(basename "$output_file")"
    if [[ "$base" =~ \.attempt-([0-9]+)\.log$ ]]; then
      printf '%s\n' "${BASH_REMATCH[1]}"
      return 0
    fi
  fi

  agent_id="$(printf '%s\n' "$record_json" | _jq_text '.agent_id // empty')"
  if [[ "$agent_id" =~ -r([0-9]+)$ ]]; then
    printf '%s\n' "${BASH_REMATCH[1]}"
    return 0
  fi
  printf '1\n'
}

_stale_attempt_completion_report_file() {
  local run_dir="$1" ticket_id="$2" attempt="$3" report_file

  [[ "$attempt" =~ ^[0-9]+$ && "$attempt" -gt 0 ]] || return 1
  report_file="$run_dir/notes/${ticket_id}.attempt-${attempt}.completion.json"
  [[ -f "$report_file" ]] || return 1
  printf '%s\n' "$report_file"
}

_stale_attempt_worker_commit_sha() {
  local worktree="$1" ticket_id="$2" ticket_title="$3" base_sha="${4:-}"
  _finalize_worker_commit_sha "$worktree" "$ticket_id" "$ticket_title" "$base_sha" 'false'
}

_stale_attempt_result_is_success() {
  local result_file="$1"
  [[ -s "$result_file" ]] || return 1
  jq -e '
    type == "object"
    and (.status // "") == "success"
    and ((.id // .ticket_id // "") != "")
    and (((.phase // "") == "completed") or ((.recommended_next_step // "") == "done"))
    and ((((.already_satisfied // false) == true)) or ((.commit_sha // "") != ""))
    and (((.already_satisfied // false) == true) or ((.integrated_commit_sha // "") != ""))
    and ((.completion_verdict // "complete") == "complete")
    and ((.implementation_status // "complete") == "complete")
    and ((.local_verification_status // "passed") == "passed")
    and ((.cleanup_status // "complete") == "complete")
    and (((.proof_status // "not_required") == "passed") or ((.proof_status // "not_required") == "not_required"))
    and ((.provisional_integration // false) == false)
    and ((.pending_proof // false) == false)
    and ((.unmet_acceptance // []) | length == 0)
    and ((.unmet_proof // []) | length == 0)
  ' "$result_file" >/dev/null 2>&1 || return 1
  _stale_attempt_result_commits_are_proven "$result_file"
}

_result_is_pending_adapter_sync() {
  local result_file="$1"
  [[ -s "$result_file" ]] || return 1
  jq -e '
    type == "object"
    and (.status // "") == "success"
    and ((.id // .ticket_id // "") != "")
    and ((.phase // "") != "completed")
    and ((.integrated_commit_sha // "") != "")
    and ((.completion_verdict // "complete") == "complete")
    and ((.implementation_status // "complete") == "complete")
    and ((.local_verification_status // "passed") == "passed")
    and ((.cleanup_status // "complete") == "complete")
    and (((.proof_status // "not_required") == "passed") or ((.proof_status // "not_required") == "not_required"))
    and ((.provisional_integration // false) == false)
    and ((.pending_proof // false) == false)
    and ((.unmet_acceptance // []) | length == 0)
    and ((.unmet_proof // []) | length == 0)
  ' "$result_file" >/dev/null 2>&1 || return 1
  _stale_attempt_result_commits_are_proven "$result_file"
}

_stale_attempt_result_matches_frozen_values() {
  local result_file="$1" ticket_contract_oid="$2" verification_contract_json="$3" execution_policy_json="$4"
  [[ -f "$result_file" && ! -L "$result_file" ]] || return 1
  [[ "$(_jq_text '.ticket_contract_oid // empty' "$result_file")" == "$ticket_contract_oid" ]] || return 1
  [[ "$(jq -cS '.verification_contract // null' "$result_file" 2>/dev/null)" == "$(printf '%s\n' "$verification_contract_json" | jq -cS '.')" ]] || return 1
  [[ "$(jq -cS '.execution_policy // null' "$result_file" 2>/dev/null)" == "$(printf '%s\n' "$execution_policy_json" | jq -cS '.')" ]] || return 1
}

_stale_attempt_result_matches_frozen_snapshot() {
  local result_file="$1" run_dir="$2" ticket_id="$3" attempt="$4" snapshot_json
  snapshot_json="$(_stale_attempt_contract_snapshot_json "$run_dir" "$ticket_id" "$attempt")" || return 1
  _stale_attempt_result_matches_frozen_values \
    "$result_file" \
    "$(printf '%s\n' "$snapshot_json" | _jq_text '.ticket_contract_oid')" \
    "$(printf '%s\n' "$snapshot_json" | jq -c '.verification_contract')" \
    "$(printf '%s\n' "$snapshot_json" | jq -c '.execution_policy')"
}

_recover_pending_adapter_sync_results() {
  local result_file ticket_id attempt actor sync_output recovered_count=0
  local result_dir="${RUN_DIR:-}/results"

  [[ -d "$result_dir" ]] || { printf '0\n'; return 0; }

  while IFS= read -r result_file; do
    _result_is_pending_adapter_sync "$result_file" || continue
    ticket_id="$(_jq_text '.id // .ticket_id // empty' "$result_file")"
    [[ -n "$ticket_id" ]] || continue
    attempt="$(_jq_text '.attempt // 1' "$result_file")"
    [[ "$attempt" =~ ^[0-9]+$ ]] \
      || _error "Pending adapter synchronization for ticket #$ticket_id has an invalid attempt identity."
    _stale_attempt_result_matches_frozen_snapshot "$result_file" "$RUN_DIR" "$ticket_id" "$attempt" \
      || _error "Pending adapter synchronization for ticket #$ticket_id does not match its frozen attempt contract."
    actor="$(_adapter_operation_mutation_actor_from_result_file "$result_file")"

    _adapter_operation_clear_ticket_failures "$ticket_id"
    if ! sync_output="$(_adapter_operation_set_ticket_status "$ticket_id" "$(_adapter_operation_integrated_success_status)" "$actor" 2>&1)"; then
      [[ -z "$sync_output" ]] || printf '%s\n' "$sync_output" >&2
      return 1
    fi
    if ! sync_output="$(_adapter_operation_post_ticket_comment "$ticket_id" "Recovered the completed integration and synchronized ticket status during run $RUN_ID." "$actor" 2>&1)"; then
      _run_logf 'Ticket #%s status synchronized, but its recovery comment could not be posted.' "$ticket_id"
    fi

    _result_update "$result_file" \
      --arg phase 'completed' \
      --arg summary 'Recovered completed integration after ticket-manager synchronization failed.' \
      --arg recommended_next_step 'done' \
      '.phase = $phase
       | .summary = $summary
       | .recommended_next_step = $recommended_next_step
       | .error = null
       | .adapter_sync_recovered = true'
    _state_record_worker "$ticket_id" 'completed' 'done' "$result_file"
    _state_record_verification "$ticket_id" 'integration' 'passed' '' 'done'
    _state_mark_ticket_phase "$ticket_id" 'completed' 'done'
    _state_record_recovery "$ticket_id" 'success' 'adapter_status_sync_recovered' 'Recovered completed integration after ticket-manager synchronization failed.' "$(_jq_text '.commit_sha // empty' "$result_file")" "$(_jq_text '.integrated_commit_sha // empty' "$result_file")"
    _state_sync_result_metadata "$ticket_id" "$result_file"
    ((recovered_count += 1))
  done < <(find "$result_dir" -maxdepth 1 -type f -name '*.json' -print | sort)

  printf '%s\n' "$recovered_count"
}

_stale_attempt_result_has_post_worker_failure() {
  local result_file="$1" attempt="$2"
  [[ -s "$result_file" && "$attempt" =~ ^[0-9]+$ ]] || return 1
  jq -e --argjson attempt "$attempt" '
    type == "object"
    and ((.attempt // 1) == $attempt)
    and ((.status // "") == "failed" or (.status // "") == "blocked")
    and (
      ((.quality_review? // null) | type) == "object"
      or ((.evidence.quality_review? // null) | type) == "object"
      or ((.evidence.independent_verification? // null) | type) == "object"
      or ((.integrated_commit_sha? // "") != "")
      or ((.reason? // "") | test("^(quality_review|independent_verify|integration_verify|stale_integration)"))
    )
  ' "$result_file" >/dev/null 2>&1
}

_stale_attempt_commit_exists() {
  local commit_sha="$1"
  [[ -n "$commit_sha" ]] || return 1
  git -C "$PROJECT_ROOT" cat-file -e "${commit_sha}^{commit}" >/dev/null 2>&1
}

_stale_attempt_result_commits_are_proven() {
  local result_file="$1" commit_sha integrated_commit_sha already_satisfied integration_branch run_id

  commit_sha="$(_jq_text '.commit_sha // empty' "$result_file")"
  integrated_commit_sha="$(_jq_text '.integrated_commit_sha // empty' "$result_file")"
  already_satisfied="$(_jq_text '.already_satisfied // false' "$result_file")"
  integration_branch="$(_jq_text '.integration_branch // empty' "$result_file")"
  if [[ -z "$integration_branch" ]]; then
    run_id="$(_jq_text '.run_id // empty' "$result_file" 2>/dev/null || true)"
    if [[ -z "$run_id" && "$result_file" =~ /runs/([^/]+)/results/ ]]; then
      run_id="${BASH_REMATCH[1]}"
    fi
    if [[ -n "${INTEGRATION_BRANCH:-}" ]]; then
      integration_branch="$INTEGRATION_BRANCH"
    elif [[ -n "$run_id" ]]; then
      integration_branch="$(_integration_branch_name "$run_id")"
    else
      integration_branch="$(_integration_branch_name '')"
    fi
  fi

  if [[ "$already_satisfied" == 'true' && -z "$integrated_commit_sha" ]]; then
    git -C "$PROJECT_ROOT" rev-parse --verify "refs/heads/$integration_branch" >/dev/null 2>&1
    return $?
  fi
  _stale_attempt_commit_exists "$commit_sha" || return 1
  _stale_attempt_commit_exists "$integrated_commit_sha" || return 1
  git -C "$PROJECT_ROOT" rev-parse --verify "refs/heads/$integration_branch" >/dev/null 2>&1 || return 1
  git -C "$PROJECT_ROOT" merge-base --is-ancestor "$integrated_commit_sha" "$integration_branch" >/dev/null 2>&1
}

# ── Recovered Result Writes ───────────────────────────────────────────────────
_stale_attempt_contract_snapshot_json() {
  local run_dir="$1" ticket_id="$2" attempt="$3" state_file snapshot_file snapshot_oid recorded_oid verification_contract execution_policy
  state_file="$run_dir/state.json"
  snapshot_file="$run_dir/tmp/ticket-contracts/${ticket_id}.attempt-${attempt}.json"
  [[ -f "$state_file" && ! -L "$state_file" && -f "$snapshot_file" && ! -L "$snapshot_file" ]] || return 1
  recorded_oid="$(jq -re --arg id "$ticket_id" --arg attempt "$attempt" '.tickets[$id].attempt_contracts[$attempt].ticket_contract_oid | select(type == "string" and test("^[0-9a-fA-F]{40,64}$"))' "$state_file" 2>/dev/null)" || return 1
  verification_contract="$(jq -ce --arg id "$ticket_id" --arg attempt "$attempt" '.tickets[$id].attempt_contracts[$attempt].verification_contract | select(type == "object")' "$state_file" 2>/dev/null)" || return 1
  execution_policy="$(jq -ce --arg id "$ticket_id" --arg attempt "$attempt" '.tickets[$id].attempt_contracts[$attempt].execution_policy | select(type == "object")' "$state_file" 2>/dev/null)" || return 1
  snapshot_oid="$(git -C "$PROJECT_ROOT" hash-object --no-filters "$snapshot_file" 2>/dev/null || true)"
  [[ "$snapshot_oid" == "$recorded_oid" ]] || return 1
  jq -nc \
    --arg snapshot_file "$snapshot_file" \
    --arg ticket_contract_oid "$recorded_oid" \
    --argjson verification_contract "$verification_contract" \
    --argjson execution_policy "$execution_policy" \
    '{snapshot_file:$snapshot_file,ticket_contract_oid:$ticket_contract_oid,verification_contract:$verification_contract,execution_policy:$execution_policy}'
}

_stale_attempt_complete_gate_json() {
  local ticket_file="$1" report_file="$2" frozen_verification_contract="${3:-}" gate_json

  [[ -f "$ticket_file" && -f "$report_file" ]] || return 1
  gate_json="$(_completion_contract_gate_json "$ticket_file" "$report_file" "${INTEGRATION_DIR:-$PROJECT_ROOT}" "$frozen_verification_contract")"
  if ! printf '%s\n' "$gate_json" | jq -e '
    (.status == "success")
    and (.completion_verdict == "complete")
    and (.implementation_status == "complete")
    and (.local_verification_status == "passed")
    and (.cleanup_status == "complete")
    and (.proof_status == "passed" or .proof_status == "not_required")
    and ((.unmet_acceptance // []) | length == 0)
    and ((.unmet_proof // []) | length == 0)
  ' >/dev/null 2>&1; then
    return 1
  fi
  printf '%s\n' "$gate_json"
}

_stale_attempt_mark_recovered_success() {
  local result_file="$1" ticket_id="$2" recovery_source="$3" completion_report_file="${4:-}" commit_sha="${5:-}" integrated_commit_sha="${6:-}" record_json="${7:-}"
  local actor

  [[ -n "$record_json" ]] || record_json='{}'
  _result_update "$result_file" \
    --arg phase 'completed' \
    --arg summary 'Recovered completed worker attempt after stale g8ldfish process cleanup.' \
    --arg recommended_next_step 'done' \
    --arg recovery_source "$recovery_source" \
    --arg completion_report_file "$completion_report_file" \
    --arg commit_sha "$commit_sha" \
    --arg integrated_commit_sha "$integrated_commit_sha" \
    --argjson record "$record_json" \
    '.phase = $phase
     | .summary = $summary
     | .recommended_next_step = $recommended_next_step
     | .recovered_after_stale_process = true
     | .recovery_source = $recovery_source
     | .completion_report_file = (if $completion_report_file == "" then (.completion_report_file // null) else $completion_report_file end)
     | .commit_sha = (if $commit_sha == "" then (.commit_sha // "") else $commit_sha end)
     | .integrated_commit_sha = (if $integrated_commit_sha == "" then (.integrated_commit_sha // null) else $integrated_commit_sha end)
     | .stale_process_record_file = ($record.record_path // $record.record_file // null)
     | .stale_process_pid = ($record.pid // null)
     | .evidence.recovered_after_stale_process = true
     | .evidence.recovery_source = $recovery_source
     | .evidence.stale_process_record_file = ($record.record_path // $record.record_file // null)
     | .evidence.stale_process_pid = ($record.pid // null)'

  actor="$(_adapter_operation_mutation_actor_from_result_file "$result_file")"
  _adapter_operation_clear_ticket_failures "$ticket_id"
  _adapter_operation_set_ticket_status "$ticket_id" "$(_adapter_operation_integrated_success_status)" "$actor"
  _adapter_operation_post_ticket_comment "$ticket_id" "Recovered completed worker attempt from stale g8ldfish process state during run $RUN_ID." "$actor"
  _state_record_worker "$ticket_id" 'completed' 'done' "$result_file"
  _state_record_verification "$ticket_id" 'integration' 'passed' '' 'done'
  _state_mark_ticket_phase "$ticket_id" 'completed' 'done'
  _state_record_recovery "$ticket_id" 'success' 'stale_process_completed_attempt' 'Recovered completed worker attempt after stale g8ldfish process cleanup.' "$commit_sha" "$integrated_commit_sha"
  _state_sync_result_metadata "$ticket_id" "$result_file"
}

_stale_attempt_write_failure_result() {
  local result_file="$1" ticket_file="$2" reason="$3" summary="$4" record_json="$5"
  local ticket_id ticket_title attempt phase result_tmp

  ticket_id="$(basename "$result_file" .json)"
  ticket_title="Ticket $ticket_id"
  if [[ -f "$ticket_file" ]]; then
    ticket_id="$(_jq_text '.id' "$ticket_file")"
    ticket_title="$(_jq_text '.title' "$ticket_file")"
  fi
  attempt="$(_state_get_ticket_attempt "$ticket_id" 2>/dev/null || printf '1')"
  [[ "$attempt" =~ ^[0-9]+$ && "$attempt" -gt 0 ]] || attempt=1
  phase="$(_state_get_ticket_field "$ticket_id" phase 2>/dev/null || true)"
  [[ -n "$phase" ]] || phase='recover'
  mkdir -p "$(dirname "$result_file")"
  result_tmp="$(_g8ldfish_temp_file stale-result)"
  jq -n \
    --arg id "$ticket_id" \
    --arg title "$ticket_title" \
    --arg reason "$reason" \
    --arg summary "$summary" \
    --arg phase "$phase" \
    --argjson attempt "$attempt" \
    --argjson record "$record_json" \
    '{
      id: $id,
      title: $title,
      status: "failed",
      reason: $reason,
      phase: $phase,
      attempt: $attempt,
      summary: $summary,
      recommended_next_step: "manual_review",
      recovered_after_stale_process: false,
      stale_process_record_file: ($record.record_path // $record.record_file // null),
      stale_process_pid: ($record.pid // null),
      evidence: {
        stale_process_record_file: ($record.record_path // $record.record_file // null),
        stale_process_pid: ($record.pid // null)
      }
    }' > "$result_tmp"
  mv "$result_tmp" "$result_file"
  _state_record_worker "$ticket_id" "$phase" 'manual_review' "$result_file"
  _state_record_recovery "$ticket_id" 'failed' "$reason" "$summary" '' ''
}

# ── Record Recovery Flow ──────────────────────────────────────────────────────
_stale_attempt_recover_record_json() {
  local record_json="$1"
  local run_id run_dir previous_run_id previous_run_dir previous_integration_branch previous_integration_dir
  local ticket_id attempt ticket_file result_file report_file gate_json worktree worker_branch ticket_title base_sha commit_sha integration_head source_integration_branch source_integration_base
  local contract_snapshot_json contract_snapshot_file frozen_verification_contract frozen_execution_policy ticket_contract_oid
  local integration_rc integration_data integration_output commit_rc transaction_file transaction_status transaction_pre_sha transaction_candidate_sha transaction_worker_sha transaction_assigned_base_sha
  local transaction_run_id transaction_ticket_id transaction_attempt transaction_worker_branch transaction_worker_worktree result_worker_sha actor

  run_id="$(printf '%s\n' "$record_json" | _jq_text '.run_id // empty')"
  [[ -n "$run_id" ]] || return 1
  run_dir="$(_orchestrator_runs_root)/$run_id"
  [[ -d "$run_dir" ]] || return 1
  ticket_id="$(_stale_attempt_ticket_id_from_record "$record_json")"
  [[ -n "$ticket_id" ]] || return 1
  attempt="$(_stale_attempt_attempt_from_record "$record_json")"
  ticket_file="$run_dir/tickets/${ticket_id}.json"
  result_file="$run_dir/results/${ticket_id}.json"

  previous_run_id="${RUN_ID:-}"
  previous_run_dir="${RUN_DIR:-}"
  previous_integration_branch="${INTEGRATION_BRANCH:-}"
  previous_integration_dir="${INTEGRATION_DIR:-}"
  RUN_ID="$run_id"
  RUN_DIR="$run_dir"
  export RUN_ID RUN_DIR

  if ! contract_snapshot_json="$(_stale_attempt_contract_snapshot_json "$run_dir" "$ticket_id" "$attempt")"; then
    _stale_attempt_restore_context "$previous_run_id" "$previous_run_dir" "$previous_integration_branch" "$previous_integration_dir"
    return 1
  fi
  contract_snapshot_file="$(printf '%s\n' "$contract_snapshot_json" | _jq_text '.snapshot_file')"
  frozen_verification_contract="$(printf '%s\n' "$contract_snapshot_json" | jq -cS '.verification_contract')"
  frozen_execution_policy="$(printf '%s\n' "$contract_snapshot_json" | jq -cS '.execution_policy')"
  ticket_contract_oid="$(printf '%s\n' "$contract_snapshot_json" | _jq_text '.ticket_contract_oid')"

  if _stale_attempt_result_is_success "$result_file"; then
    if [[ "$(_jq_text '.ticket_contract_oid // empty' "$result_file")" != "$ticket_contract_oid" ]] \
      || [[ "$(jq -cS '.verification_contract // null' "$result_file")" != "$frozen_verification_contract" ]] \
      || [[ "$(jq -cS '.execution_policy // null' "$result_file")" != "$frozen_execution_policy" ]]; then
      _stale_attempt_restore_context "$previous_run_id" "$previous_run_dir" "$previous_integration_branch" "$previous_integration_dir"
      return 1
    fi
    commit_sha="$(_jq_text '.commit_sha // empty' "$result_file")"
    integrated_commit_sha="$(_jq_text '.integrated_commit_sha // empty' "$result_file")"
    _stale_attempt_mark_recovered_success "$result_file" "$ticket_id" 'result_file' "$(_jq_text '.completion_report_file // empty' "$result_file")" "$commit_sha" "$integrated_commit_sha" "$record_json"
    jq -nc --arg run_id "$run_id" --arg ticket_id "$ticket_id" --arg source 'result_file' '{status:"recovered",run_id:$run_id,ticket_id:$ticket_id,recovery_source:$source}'
    _stale_attempt_restore_context "$previous_run_id" "$previous_run_dir" "$previous_integration_branch" "$previous_integration_dir"
    return 0
  fi

  if _stale_attempt_result_has_post_worker_failure "$result_file" "$attempt"; then
    jq -nc --arg run_id "$run_id" --arg ticket_id "$ticket_id" --arg source 'post_worker_result' \
      '{status:"preserved",run_id:$run_id,ticket_id:$ticket_id,recovery_source:$source}'
    _stale_attempt_restore_context "$previous_run_id" "$previous_run_dir" "$previous_integration_branch" "$previous_integration_dir"
    return 0
  fi

  report_file="$(_stale_attempt_completion_report_file "$run_dir" "$ticket_id" "$attempt")"
  if [[ -z "$report_file" ]] || ! gate_json="$(_stale_attempt_complete_gate_json "$contract_snapshot_file" "$report_file" "$frozen_verification_contract")"; then
    _stale_attempt_restore_context "$previous_run_id" "$previous_run_dir" "$previous_integration_branch" "$previous_integration_dir"
    return 1
  fi

  source_integration_branch=''
  source_integration_base=''
  if [[ -f "$run_dir/run.json" ]] && jq -e 'type == "object"' "$run_dir/run.json" > /dev/null 2>&1; then
    source_integration_branch="$(_jq_text '.integration_branch // empty' "$run_dir/run.json")"
    source_integration_base="$(_jq_text '.retry.source_commit // empty' "$run_dir/run.json")"
  fi
  if ! integration_output="$(_prepare_integration_worktree "$run_id" "$source_integration_branch" "$source_integration_base")"; then
    [[ -z "$integration_output" ]] || printf '%s\n' "$integration_output"
    _stale_attempt_restore_context "$previous_run_id" "$previous_run_dir" "$previous_integration_branch" "$previous_integration_dir"
    return 1
  fi
  mapfile -t integration_data <<< "$integration_output"
  [[ "${#integration_data[@]}" -ge 2 ]] || {
    _stale_attempt_restore_context "$previous_run_id" "$previous_run_dir" "$previous_integration_branch" "$previous_integration_dir"
    return 1
  }
  INTEGRATION_BRANCH="${integration_data[0]}"
  INTEGRATION_DIR="${integration_data[1]}"
  export INTEGRATION_BRANCH INTEGRATION_DIR
  _state_init
  _write_run_metadata
  base_sha="$(printf '%s\n' "$record_json" | jq -r '.assigned_base_sha // empty')"
  worktree="$(printf '%s\n' "$record_json" | jq -r '.worktree // empty')"
  worker_branch="$(printf '%s\n' "$record_json" | jq -r '.worker_branch // empty')"
  transaction_file="$(_worker_integration_transaction_file "$run_dir" "$ticket_id" "$attempt")"
  if [[ -s "$transaction_file" ]] && jq -e 'type == "object"' "$transaction_file" >/dev/null 2>&1; then
    transaction_status="$(_jq_text '.status // empty' "$transaction_file")"
    transaction_pre_sha="$(_jq_text '.pre_integration_sha // empty' "$transaction_file")"
    transaction_candidate_sha="$(_jq_text '.candidate_sha // empty' "$transaction_file")"
    transaction_worker_sha="$(_jq_text '.worker_commit_sha // empty' "$transaction_file")"
    transaction_assigned_base_sha="$(_jq_text '.assigned_base_sha // empty' "$transaction_file")"
    transaction_run_id="$(_jq_text '.run_id // empty' "$transaction_file")"
    transaction_ticket_id="$(_jq_text '.ticket_id // empty' "$transaction_file")"
    transaction_attempt="$(_jq_text '.attempt // empty' "$transaction_file")"
    transaction_worker_branch="$(_jq_text '.worker_branch // empty' "$transaction_file")"
    transaction_worker_worktree="$(_jq_text '.worker_worktree // empty' "$transaction_file")"
    result_worker_sha="$(_jq_text '.commit_sha // empty' "$result_file" 2>/dev/null || true)"
    integration_head="$(git -C "$INTEGRATION_DIR" rev-parse HEAD)"
    if [[ -z "$base_sha" \
      || "$transaction_assigned_base_sha" != "$base_sha" \
      || "$transaction_run_id" != "$run_id" \
      || "$transaction_ticket_id" != "$ticket_id" \
      || "$transaction_attempt" != "$attempt" \
      || "$transaction_worker_branch" != "$worker_branch" \
      || "$transaction_worker_worktree" != "$worktree" \
      || ( -n "$result_worker_sha" && "$transaction_worker_sha" != "$result_worker_sha" ) ]]; then
      _stale_attempt_write_failure_result "$result_file" "$ticket_file" 'stale_attempt_integration_failed' 'Stale integration transaction does not match the exact process-record attempt.' "$record_json"
      jq -nc --arg run_id "$run_id" --arg ticket_id "$ticket_id" '{status:"failed",run_id:$run_id,ticket_id:$ticket_id,reason:"stale_attempt_integration_failed"}'
      _stale_attempt_restore_context "$previous_run_id" "$previous_run_dir" "$previous_integration_branch" "$previous_integration_dir"
      return 0
    elif [[ ( "$transaction_status" == 'prepared' || "$transaction_status" == 'published' ) \
      && -n "$transaction_candidate_sha" \
      && "$integration_head" == "$transaction_candidate_sha" ]]; then
      if ! _stale_attempt_result_matches_frozen_values "$result_file" "$ticket_contract_oid" "$frozen_verification_contract" "$frozen_execution_policy"; then
        _stale_attempt_restore_context "$previous_run_id" "$previous_run_dir" "$previous_integration_branch" "$previous_integration_dir"
        return 1
      fi
      if _run_integration_verify "$INTEGRATION_DIR"; then
        _stale_attempt_mark_recovered_success "$result_file" "$ticket_id" 'integration_transaction' "$report_file" "$transaction_worker_sha" "$transaction_candidate_sha" "$record_json"
        rm -f "$transaction_file"
        jq -nc --arg run_id "$run_id" --arg ticket_id "$ticket_id" --arg source 'integration_transaction' '{status:"recovered",run_id:$run_id,ticket_id:$ticket_id,recovery_source:$source}'
      elif _reset_integration_worktree "$INTEGRATION_DIR" "$transaction_pre_sha" \
        && [[ "$(git -C "$INTEGRATION_DIR" rev-parse HEAD 2>/dev/null)" == "$transaction_pre_sha" ]]; then
        rm -f "$transaction_file"
        _stale_attempt_write_failure_result "$result_file" "$ticket_file" 'stale_attempt_integration_failed' 'Published stale integration transaction failed integration verification and was rolled back.' "$record_json"
        jq -nc --arg run_id "$run_id" --arg ticket_id "$ticket_id" '{status:"failed",run_id:$run_id,ticket_id:$ticket_id,reason:"stale_attempt_integration_failed"}'
      else
        _stale_attempt_write_failure_result "$result_file" "$ticket_file" 'stale_attempt_integration_failed' 'Published stale integration transaction failed verification and could not be rolled back; transaction evidence was preserved.' "$record_json"
        jq -nc --arg run_id "$run_id" --arg ticket_id "$ticket_id" '{status:"failed",run_id:$run_id,ticket_id:$ticket_id,reason:"stale_attempt_integration_failed"}'
      fi
      _stale_attempt_restore_context "$previous_run_id" "$previous_run_dir" "$previous_integration_branch" "$previous_integration_dir"
      return 0
    elif [[ -n "$transaction_pre_sha" && "$integration_head" == "$transaction_pre_sha" ]]; then
      rm -f "$transaction_file"
    else
      _stale_attempt_write_failure_result "$result_file" "$ticket_file" 'stale_attempt_integration_failed' 'Stale integration transaction does not match the recorded pre-integration or published candidate commit.' "$record_json"
      jq -nc --arg run_id "$run_id" --arg ticket_id "$ticket_id" '{status:"failed",run_id:$run_id,ticket_id:$ticket_id,reason:"stale_attempt_integration_failed"}'
      _stale_attempt_restore_context "$previous_run_id" "$previous_run_dir" "$previous_integration_branch" "$previous_integration_dir"
      return 0
    fi
  fi

  if ! _worktree_matches_assignment "$run_id" "$worktree" "$worker_branch"; then
    _stale_attempt_write_failure_result "$result_file" "$ticket_file" 'stale_attempt_no_worker_worktree' 'Stale completed attempt could not be recovered because the worker worktree is missing.' "$record_json"
    jq -nc --arg run_id "$run_id" --arg ticket_id "$ticket_id" '{status:"failed",run_id:$run_id,ticket_id:$ticket_id,reason:"stale_attempt_no_worker_worktree"}'
    _stale_attempt_restore_context "$previous_run_id" "$previous_run_dir" "$previous_integration_branch" "$previous_integration_dir"
    return 0
  fi

  if [[ -z "$base_sha" ]] \
    || ! git -C "$worktree" rev-parse --verify "${base_sha}^{commit}" >/dev/null 2>&1 \
    || ! git -C "$INTEGRATION_DIR" merge-base --is-ancestor "$base_sha" HEAD >/dev/null 2>&1; then
    _stale_attempt_write_failure_result "$result_file" "$ticket_file" 'stale_attempt_invalid_worker_history' 'Stale completed attempt could not be recovered because its recorded worker base is missing or no longer belongs to the run integration history.' "$record_json"
    jq -nc --arg run_id "$run_id" --arg ticket_id "$ticket_id" '{status:"failed",run_id:$run_id,ticket_id:$ticket_id,reason:"stale_attempt_invalid_worker_history"}'
    _stale_attempt_restore_context "$previous_run_id" "$previous_run_dir" "$previous_integration_branch" "$previous_integration_dir"
    return 0
  fi

  ticket_title="$(_jq_text '.title' "$ticket_file")"
  if commit_sha="$(_stale_attempt_worker_commit_sha "$worktree" "$ticket_id" "$ticket_title" "$base_sha")"; then
    :
  else
    commit_rc=$?
    if [[ "$commit_rc" -eq 3 ]]; then
      _stale_attempt_write_failure_result "$result_file" "$ticket_file" 'stale_attempt_invalid_worker_history' 'Stale completed attempt could not be recovered because the worker branch does not descend safely from its assigned base.' "$record_json"
      jq -nc --arg run_id "$run_id" --arg ticket_id "$ticket_id" '{status:"failed",run_id:$run_id,ticket_id:$ticket_id,reason:"stale_attempt_invalid_worker_history"}'
    else
      _stale_attempt_write_failure_result "$result_file" "$ticket_file" 'stale_attempt_no_worker_commit' 'Stale completed attempt had a valid completion report but no recoverable worker commit.' "$record_json"
      jq -nc --arg run_id "$run_id" --arg ticket_id "$ticket_id" '{status:"failed",run_id:$run_id,ticket_id:$ticket_id,reason:"stale_attempt_no_worker_commit"}'
    fi
    _stale_attempt_restore_context "$previous_run_id" "$previous_run_dir" "$previous_integration_branch" "$previous_integration_dir"
    return 0
  fi

  mkdir -p "$(dirname "$result_file")"
  jq -n \
    --arg id "$ticket_id" \
    --arg title "$ticket_title" \
    --arg agent_id "$(printf '%s\n' "$record_json" | _jq_text '.agent_id // empty')" \
    --arg branch "$(git -C "$worktree" branch --show-current 2>/dev/null || true)" \
    --arg worktree "$worktree" \
    --arg commit_sha "$commit_sha" \
    --arg assigned_base_sha "$base_sha" \
    --arg log_file "$(printf '%s\n' "$record_json" | _jq_text '.output_file // empty')" \
    --arg completion_report_file "$report_file" \
    --arg ticket_contract_oid "$ticket_contract_oid" \
    --argjson attempt "$attempt" \
    --argjson gate "$gate_json" \
    --argjson execution_policy "$frozen_execution_policy" \
    '{
      id:$id,
      title:$title,
      status:"success",
      reason:"",
      agent_id:(if $agent_id == "" then null else $agent_id end),
      branch:$branch,
      worktree:$worktree,
      commit_sha:$commit_sha,
      candidate_sha:$commit_sha,
      assigned_base_sha:$assigned_base_sha,
      log_file:$log_file,
      agent_changelog_file:"",
      agent_lessons_file:"",
      completion_report_file:$completion_report_file,
      phase:"verify",
      attempt:$attempt,
      summary:($gate.summary // "Worker verification and completion-contract checks passed."),
      evidence:{
        log_file:$log_file,
        completion_report_file:$completion_report_file
      },
      recommended_next_step:"integrate",
      retry_mode:"fresh",
      completion_verdict:($gate.completion_verdict // "complete"),
      unmet_acceptance:($gate.unmet_acceptance // []),
      unmet_proof:($gate.unmet_proof // []),
      proof_status:($gate.proof_status // "not_required"),
      implementation_status:($gate.implementation_status // "complete"),
      local_verification_status:($gate.local_verification_status // "passed"),
      cleanup_status:($gate.cleanup_status // "complete"),
      block_classification:($gate.block_classification // null),
      commit_candidate:($gate.commit_candidate // true),
      recovered_candidate:true,
      recovery_source:"completion_report",
      provisional_integration:false,
      ticket_contract_oid:$ticket_contract_oid,
      execution_policy:$execution_policy,
      verification_contract:($gate.verification_contract // {}),
      completion_report:($gate.completion_report // {})
    }' > "$result_file"
  actor="$(_adapter_operation_mutation_actor_from_result_file "$result_file")"
  _adapter_operation_set_ticket_status "$ticket_id" "$(_adapter_operation_ready_status)" "$actor"
  _state_record_worker "$ticket_id" 'verify' 'verify' "$result_file"
  _state_mark_ticket_phase "$ticket_id" 'retrying' 'recovered_candidate'
  _state_sync_result_metadata "$ticket_id" "$result_file"
  jq -nc --arg run_id "$run_id" --arg ticket_id "$ticket_id" --arg source 'completion_report' '{status:"candidate_recovered",run_id:$run_id,ticket_id:$ticket_id,recovery_source:$source}'
  _stale_attempt_restore_context "$previous_run_id" "$previous_run_dir" "$previous_integration_branch" "$previous_integration_dir"
}

# ── Recovery Context Restoration ──────────────────────────────────────────────
_stale_attempt_restore_context() {
  local previous_run_id="$1" previous_run_dir="$2" previous_integration_branch="$3" previous_integration_dir="$4"

  if [[ -n "$previous_run_id" ]]; then
    RUN_ID="$previous_run_id"
    export RUN_ID
  else
    unset RUN_ID
  fi
  if [[ -n "$previous_run_dir" ]]; then
    RUN_DIR="$previous_run_dir"
    export RUN_DIR
  else
    unset RUN_DIR
  fi
  if [[ -n "$previous_integration_branch" ]]; then
    INTEGRATION_BRANCH="$previous_integration_branch"
    export INTEGRATION_BRANCH
  else
    unset INTEGRATION_BRANCH
  fi
  if [[ -n "$previous_integration_dir" ]]; then
    INTEGRATION_DIR="$previous_integration_dir"
    export INTEGRATION_DIR
  else
    unset INTEGRATION_DIR
  fi
}

_stale_attempt_recover_records_json() {
  local records_json="${1:-[]}" recovered_json='[]' record_json recovery_json
  local recovery_stderr recovery_rc error_text error_json run_id ticket_id record_file

  while IFS= read -r record_json; do
    [[ -n "$record_json" ]] || continue
    recovery_stderr="$(_g8ldfish_temp_file stale-recovery-stderr)"
    recovery_rc=0
    if recovery_json="$(_stale_attempt_recover_record_json "$record_json" 2>"$recovery_stderr")"; then
      recovered_json="$(jq -nc --argjson existing "$recovered_json" --argjson recovery "$recovery_json" '$existing + [$recovery]')"
      record_file="$(printf '%s\n' "$record_json" | _jq_text '.record_path // .record_file // empty')"
      case "$(printf '%s\n' "$recovery_json" | _jq_text '.status // empty')" in
        recovered|candidate_recovered|preserved|failed)
          [[ -z "$record_file" ]] || rm -f "$record_file"
          ;;
      esac
    else
      recovery_rc=$?
      error_text="$(tr '\r\n' '  ' < "$recovery_stderr" | sed -e 's/[[:space:]][[:space:]]*/ /g' -e 's/^ //' -e 's/ $//')"
      if [[ -n "$error_text" ]]; then
        run_id="$(printf '%s\n' "$record_json" | _jq_text '.run_id // empty')"
        ticket_id="$(_stale_attempt_ticket_id_from_record "$record_json" 2>/dev/null || true)"
        record_file="$(printf '%s\n' "$record_json" | _jq_text '.record_path // .record_file // empty')"
        error_json="$(jq -nc \
          --arg run_id "$run_id" \
          --arg ticket_id "$ticket_id" \
          --arg record_file "$record_file" \
          --arg error "$error_text" \
          --argjson rc "$recovery_rc" \
          '{
            status:"error",
            run_id:$run_id,
            ticket_id:(if $ticket_id == "" then null else $ticket_id end),
            record_file:(if $record_file == "" then null else $record_file end),
            reason:"stale_attempt_recovery_error",
            error:$error,
            exit_code:$rc
          }')"
        recovered_json="$(jq -nc --argjson existing "$recovered_json" --argjson recovery "$error_json" '$existing + [$recovery]')"
        _run_logf 'Stale attempt recovery error for run %s ticket %s: %s' "${run_id:-unknown}" "${ticket_id:-unknown}" "$error_text"
      fi
    fi
    rm -f "$recovery_stderr"
  done < <(printf '%s\n' "$records_json" | jq -c '.[]?')

  printf '%s\n' "$recovered_json"
}

_stale_attempt_recover_runs_json() {
  local run_ids_json="$1" excluded_ticket_ids_json="${2:-[]}" records_json filtered_json='[]' record_json ticket_id

  records_json="$(_stale_attempt_records_for_runs_json "$run_ids_json")"
  while IFS= read -r record_json; do
    [[ -n "$record_json" ]] || continue
    ticket_id="$(_stale_attempt_ticket_id_from_record "$record_json" 2>/dev/null || true)"
    if [[ -n "$ticket_id" ]] && printf '%s\n' "$excluded_ticket_ids_json" | jq -e --arg id "$ticket_id" 'index($id) != null' > /dev/null; then
      continue
    fi
    filtered_json="$(jq -nc --argjson existing "$filtered_json" --argjson record "$record_json" '$existing + [$record]')"
  done < <(printf '%s\n' "$records_json" | jq -c '.[]?')
  _stale_attempt_recover_records_json "$filtered_json"
}
