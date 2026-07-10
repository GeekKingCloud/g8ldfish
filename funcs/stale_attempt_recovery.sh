#!/usr/bin/env bash
# stale_attempt_recovery.sh — recover completed worker attempts from stale process records

# ── Stale Process Record Discovery ────────────────────────────────────────────
_stale_attempt_record_for_file_json() {
  local record_file="$1"
  [[ -f "$record_file" ]] || return 1
  jq -c --arg record_path "$record_file" '. + {record_path:$record_path}' "$record_file"
}

_stale_attempt_records_for_runs_json() {
  local run_ids_json="$1" registry_root record_file record_json run_id pid records_json='[]'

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
    _pid_is_live "$pid" && continue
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
  local run_dir="$1" ticket_id="$2" attempt="${3:-}" report_file

  if [[ -n "$attempt" ]]; then
    report_file="$run_dir/notes/${ticket_id}.attempt-${attempt}.completion.json"
    [[ -f "$report_file" ]] && {
      printf '%s\n' "$report_file"
      return 0
    }
  fi

  find "$run_dir/notes" -maxdepth 1 -type f -name "${ticket_id}.attempt-*.completion.json" 2>/dev/null | sort | tail -n 1
}

_stale_attempt_worktree_for_ticket() {
  local run_id="$1" ticket_id="$2" result_file="${3:-}" state_file
  local worktree

  state_file="$(_orchestrator_runs_root)/$run_id/state.json"
  if [[ -f "$result_file" ]]; then
    worktree="$(_jq_text '.worktree // empty' "$result_file" 2>/dev/null || true)"
    [[ -n "$worktree" && ( -d "$worktree/.git" || -f "$worktree/.git" ) ]] && {
      printf '%s\n' "$worktree"
      return 0
    }
  fi

  if [[ -f "$state_file" ]]; then
    worktree="$(_jq_text --arg id "$ticket_id" '.tickets[$id].worker.worktree // empty' "$state_file" 2>/dev/null || true)"
    [[ -n "$worktree" && ( -d "$worktree/.git" || -f "$worktree/.git" ) ]] && {
      printf '%s\n' "$worktree"
      return 0
    }
  fi

  find "$(_orchestrator_worktrees_root)/$run_id" -mindepth 1 -maxdepth 1 -type d \( -name "${ticket_id}-*" ! -name '*-verify*' \) 2>/dev/null \
    | sort \
    | tail -n 1
}

_stale_attempt_worker_commit_sha() {
  local worktree="$1" ticket_id="$2" ticket_title="$3" base_sha="${4:-}"
  local allow_empty_commit='false' head_sha

  if [[ -n "$(git -C "$worktree" status --short)" ]]; then
    if _commit_worker_changes "$worktree" "$ticket_id" "$ticket_title" "$allow_empty_commit"; then
      git -C "$worktree" rev-parse HEAD
      return 0
    fi
    return 1
  fi

  head_sha="$(git -C "$worktree" rev-parse HEAD 2>/dev/null || true)"
  [[ -n "$head_sha" ]] || return 1
  if [[ -n "$base_sha" && "$head_sha" == "$base_sha" ]]; then
    return 1
  fi
  printf '%s\n' "$head_sha"
}

_stale_attempt_result_is_success() {
  local result_file="$1"
  [[ -s "$result_file" ]] || return 1
  jq -e '
    type == "object"
    and (.status // "") == "success"
    and ((.id // .ticket_id // "") != "")
    and (((.phase // "") == "completed") or ((.recommended_next_step // "") == "done"))
    and ((.commit_sha // "") != "")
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

  _stale_attempt_commit_exists "$commit_sha" || return 1
  if [[ "$already_satisfied" == 'true' && -z "$integrated_commit_sha" ]]; then
    return 0
  fi
  _stale_attempt_commit_exists "$integrated_commit_sha" || return 1
  git -C "$PROJECT_ROOT" rev-parse --verify "refs/heads/$integration_branch" >/dev/null 2>&1 || return 1
  git -C "$PROJECT_ROOT" merge-base --is-ancestor "$integrated_commit_sha" "$integration_branch" >/dev/null 2>&1
}

# ── Recovered Result Writes ───────────────────────────────────────────────────
_stale_attempt_complete_gate_json() {
  local ticket_file="$1" report_file="$2" gate_json

  [[ -f "$ticket_file" && -f "$report_file" ]] || return 1
  gate_json="$(_completion_contract_gate_json "$ticket_file" "$report_file")"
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
  local ticket_id attempt ticket_file result_file report_file gate_json worktree ticket_title base_sha commit_sha integration_head source_integration_branch source_integration_base
  local integration_rc integration_data integration_output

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

  if _stale_attempt_result_is_success "$result_file"; then
    commit_sha="$(_jq_text '.commit_sha // empty' "$result_file")"
    integrated_commit_sha="$(_jq_text '.integrated_commit_sha // empty' "$result_file")"
    _stale_attempt_mark_recovered_success "$result_file" "$ticket_id" 'result_file' "$(_jq_text '.completion_report_file // empty' "$result_file")" "$commit_sha" "$integrated_commit_sha" "$record_json"
    jq -nc --arg run_id "$run_id" --arg ticket_id "$ticket_id" --arg source 'result_file' '{status:"recovered",run_id:$run_id,ticket_id:$ticket_id,recovery_source:$source}'
    _stale_attempt_restore_context "$previous_run_id" "$previous_run_dir" "$previous_integration_branch" "$previous_integration_dir"
    return 0
  fi

  report_file="$(_stale_attempt_completion_report_file "$run_dir" "$ticket_id" "$attempt")"
  if [[ -z "$report_file" ]] || ! gate_json="$(_stale_attempt_complete_gate_json "$ticket_file" "$report_file")"; then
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
  base_sha="$(git -C "$INTEGRATION_DIR" rev-parse HEAD)"

  worktree="$(_stale_attempt_worktree_for_ticket "$run_id" "$ticket_id" "$result_file")"
  if [[ -z "$worktree" || ! ( -d "$worktree/.git" || -f "$worktree/.git" ) ]]; then
    _stale_attempt_write_failure_result "$result_file" "$ticket_file" 'stale_attempt_no_worker_worktree' 'Stale completed attempt could not be recovered because the worker worktree is missing.' "$record_json"
    jq -nc --arg run_id "$run_id" --arg ticket_id "$ticket_id" '{status:"failed",run_id:$run_id,ticket_id:$ticket_id,reason:"stale_attempt_no_worker_worktree"}'
    _stale_attempt_restore_context "$previous_run_id" "$previous_run_dir" "$previous_integration_branch" "$previous_integration_dir"
    return 0
  fi

  ticket_title="$(_jq_text '.title' "$ticket_file")"
  if ! commit_sha="$(_stale_attempt_worker_commit_sha "$worktree" "$ticket_id" "$ticket_title" "$base_sha")"; then
    _stale_attempt_write_failure_result "$result_file" "$ticket_file" 'stale_attempt_no_worker_commit' 'Stale completed attempt had a valid completion report but no worker commit or dirty worktree to recover.' "$record_json"
    jq -nc --arg run_id "$run_id" --arg ticket_id "$ticket_id" '{status:"failed",run_id:$run_id,ticket_id:$ticket_id,reason:"stale_attempt_no_worker_commit"}'
    _stale_attempt_restore_context "$previous_run_id" "$previous_run_dir" "$previous_integration_branch" "$previous_integration_dir"
    return 0
  fi

  integration_head="$(git -C "$INTEGRATION_DIR" rev-parse HEAD)"
  integration_rc=0
  if _integrate_worker_commit "$INTEGRATION_DIR" "$commit_sha"; then
    if _run_integration_verify "$INTEGRATION_DIR"; then
      integration_rc=0
    else
      integration_rc=$?
    fi
  else
    integration_rc=$?
  fi

  if [[ "$integration_rc" -ne 0 ]]; then
    git -C "$INTEGRATION_DIR" cherry-pick --abort >/dev/null 2>&1 || true
    _reset_integration_worktree "$INTEGRATION_DIR" "$integration_head"
    _stale_attempt_write_failure_result "$result_file" "$ticket_file" 'stale_attempt_integration_failed' 'Stale completed attempt could not be recovered because integration apply or verification failed.' "$record_json"
    jq -nc --arg run_id "$run_id" --arg ticket_id "$ticket_id" '{status:"failed",run_id:$run_id,ticket_id:$ticket_id,reason:"stale_attempt_integration_failed"}'
    _stale_attempt_restore_context "$previous_run_id" "$previous_run_dir" "$previous_integration_branch" "$previous_integration_dir"
    return 0
  fi

  integrated_commit_sha="$(git -C "$INTEGRATION_DIR" rev-parse HEAD)"
  mkdir -p "$(dirname "$result_file")"
  jq -n \
    --arg id "$ticket_id" \
    --arg title "$ticket_title" \
    --arg agent_id "$(printf '%s\n' "$record_json" | _jq_text '.agent_id // empty')" \
    --arg branch "$(git -C "$worktree" branch --show-current 2>/dev/null || true)" \
    --arg worktree "$worktree" \
    --arg commit_sha "$commit_sha" \
    --arg log_file "$(printf '%s\n' "$record_json" | _jq_text '.output_file // empty')" \
    --arg completion_report_file "$report_file" \
    --argjson attempt "$attempt" \
    --argjson gate "$gate_json" \
    '{
      id:$id,
      title:$title,
      status:"success",
      reason:"",
      agent_id:(if $agent_id == "" then null else $agent_id end),
      branch:$branch,
      worktree:$worktree,
      commit_sha:$commit_sha,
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
      provisional_integration:false,
      verification_contract:($gate.verification_contract // {}),
      completion_report:($gate.completion_report // {})
    }' > "$result_file"
  _stale_attempt_mark_recovered_success "$result_file" "$ticket_id" 'completion_report' "$report_file" "$commit_sha" "$integrated_commit_sha" "$record_json"
  jq -nc --arg run_id "$run_id" --arg ticket_id "$ticket_id" --arg source 'completion_report' '{status:"recovered",run_id:$run_id,ticket_id:$ticket_id,recovery_source:$source}'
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
  local run_ids_json="$1"
  _stale_attempt_recover_records_json "$(_stale_attempt_records_for_runs_json "$run_ids_json")"
}
