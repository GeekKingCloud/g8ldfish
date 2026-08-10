#!/usr/bin/env bash
# run_cleanup.sh — shared run-state prep helpers for clean, retry, and run commands
#
# The `_clean_*` prefix is intentional: clean owns the common prep domain that
# run and retry delegate to before launching or resuming work.

# ── Interactive Confirmation ──────────────────────────────────────────────────
_clean_prompt_allowed() {
  [[ -t 0 && -t 1 ]]
}

_clean_prompt_yes_no() {
  local prompt="$1" default="${2:-y}" answer=''
  local suffix='[y/N]'

  if [[ "$default" == "y" ]]; then
    suffix='[Y/n]'
  fi

  read -r -p "$prompt $suffix: " answer </dev/tty 2>/dev/null || answer=''
  answer="${answer:-$default}"
  case "${answer,,}" in
    y|yes) return 0 ;;
    *) return 1 ;;
  esac
}

_clean_interactive_run_selection_json() {
  local eligible_run_ids_json="$1" explicit_kept_run_ids_json="${2:-[]}"
  local candidate_run_id clean_run_ids_json='[]' declined_run_ids_json='[]'

  while IFS= read -r candidate_run_id; do
    [[ -n "$candidate_run_id" ]] || continue
    if printf '%s\n' "$explicit_kept_run_ids_json" | jq -e --arg id "$candidate_run_id" 'index($id) != null' >/dev/null; then
      continue
    fi
    if _clean_prompt_yes_no "Clean g8ldfish run $candidate_run_id for $PROJECT_ROOT?" 'n'; then
      clean_run_ids_json="$(printf '%s\n' "$clean_run_ids_json" | jq -c --arg id "$candidate_run_id" '. + [$id]')"
    else
      declined_run_ids_json="$(printf '%s\n' "$declined_run_ids_json" | jq -c --arg id "$candidate_run_id" '. + [$id]')"
    fi
  done < <(printf '%s\n' "$eligible_run_ids_json" | _jq_text '.[]')

  jq -nc --argjson clean "$clean_run_ids_json" --argjson declined "$declined_run_ids_json" \
    '{clean_run_ids:$clean,declined_run_ids:$declined}'
}

_clean_all_run_ids_json() {
  local root run_id ids_json='[]'

  for root in "$(_orchestrator_runs_root)" "$(_orchestrator_worktrees_root)"; do
    [[ -d "$root" ]] || continue
    while IFS= read -r run_id; do
      [[ -n "$run_id" ]] || continue
      ids_json="$(printf '%s\n' "$ids_json" | jq -c --arg id "$run_id" 'if index($id) then . else . + [$id] end')"
    done < <(find "$root" -mindepth 1 -maxdepth 1 -type d -exec basename {} \; | sort)
  done
  printf '%s\n' "$ids_json"
}

_clean_run_snapshot_json() {
  local run_ids_json run_id snapshot_json='[]' finalization_state

  run_ids_json="$(_clean_all_run_ids_json)"
  while IFS= read -r run_id; do
    [[ -n "$run_id" ]] || continue
    finalization_state="$(_run_finalization_state "$run_id")"
    snapshot_json="$(jq -nc --argjson snapshot "$snapshot_json" --arg id "$run_id" --arg state "$finalization_state" '$snapshot + [{id:$id,finalization_state:$state}]')"
  done < <(printf '%s\n' "$run_ids_json" | _jq_text '.[]')
  printf '%s\n' "$snapshot_json"
}

_clean_eligible_run_ids_json() {
  local snapshot_json="$1" include_completed="${2:-false}"
  jq -nc --argjson snapshot "$snapshot_json" --argjson include_completed "$include_completed" \
    '$snapshot | map(select(.finalization_state != "finalized" or $include_completed) | .id)'
}

_clean_resolve_kept_run_ids_json() {
  local selectors_json="${1:-[]}" all_run_ids_json="${2:-[]}" selector run_id resolved_json='[]'

  while IFS= read -r selector; do
    [[ -n "$selector" ]] || _error 'clean --keep contains an empty run selector.'
    if [[ "$selector" == 'latest' ]]; then
      run_id="$(printf '%s\n' "$all_run_ids_json" | jq -r '[.[] | select(test("^[0-9]+$")) | {raw:., number:(tonumber)}] | sort_by(.number) | last.raw // empty')"
      [[ -n "$run_id" ]] || _error 'No active g8ldfish run is available to keep.'
    elif [[ "$selector" =~ ^[0-9]+$ ]]; then
      run_id="$(printf '%03d' "$((10#$selector))")"
    else
      _error "Invalid clean --keep run selector: $selector. Use latest or a numeric run id."
    fi
    printf '%s\n' "$all_run_ids_json" | jq -e --arg id "$run_id" 'index($id) != null' > /dev/null \
      || _error "Run $run_id is not active and cannot be kept."
    [[ -d "$(_orchestrator_runs_root)/$run_id" ]] \
      || _error "Run $run_id has no active run artifacts and cannot be kept as a retry source."
    resolved_json="$(printf '%s\n' "$resolved_json" | jq -c --arg id "$run_id" 'if index($id) then . else . + [$id] end')"
  done < <(printf '%s\n' "$selectors_json" | _jq_text '.[]')
  printf '%s\n' "$resolved_json"
}

_clean_resolve_kept_run_id() {
  local selector="${1:-}" all_run_ids_json
  [[ -n "$selector" ]] || _error 'clean --keep requires latest or a run id.'
  all_run_ids_json="$(_clean_all_run_ids_json)"
  _clean_resolve_kept_run_ids_json "$(jq -nc --arg selector "$selector" '[$selector]')" "$all_run_ids_json" | _jq_text '.[0]'
}

_clean_assert_kept_run_is_quiescent() {
  local run_ids_arg="$1" run_ids_json run_id record_file record_run_id process_status pid process_identity identity_status

  if jq -e 'type == "array"' >/dev/null 2>&1 <<< "$run_ids_arg"; then
    run_ids_json="$run_ids_arg"
  else
    run_ids_json="$(jq -nc --arg id "$run_ids_arg" '[$id]')"
  fi

  for record_file in "$(_process_registry_root)"/*.json; do
    [[ -f "$record_file" ]] || continue
    record_run_id="$(_jq_text '.run_id // empty' "$record_file" 2>/dev/null || true)"
    printf '%s\n' "$run_ids_json" | jq -e --arg id "$record_run_id" 'index($id) != null' >/dev/null || continue
    run_id="$record_run_id"
    process_status="$(_jq_text '.process_status // empty' "$record_file" 2>/dev/null || true)"
    [[ "$process_status" == 'agent_exited' ]] && continue
    pid="$(_jq_text '.pid // empty' "$record_file" 2>/dev/null || true)"
    process_identity="$(_jq_text '.process_identity // empty' "$record_file" 2>/dev/null || true)"
    identity_status="$(_process_identity_status "$pid" "$process_identity")"
    case "$identity_status" in
      matched|missing_identity|unverified)
        _error "Run $run_id still has live or unverifiable worker process $pid. Cancel or resume it before using clean --keep."
        ;;
    esac
  done
}

_clean_assert_no_unregistered_kept_processes() {
  local run_ids_arg="$1" run_ids_json matches_json blocking_json run_list

  if jq -e 'type == "array"' >/dev/null 2>&1 <<< "$run_ids_arg"; then
    run_ids_json="$run_ids_arg"
  else
    run_ids_json="$(jq -nc --arg id "$run_ids_arg" '[$id]')"
  fi

  matches_json="$(_runtime_cleanup_unregistered_processes_json '[]' true)"
  blocking_json="$(printf '%s\n' "$matches_json" | jq -c --argjson run_ids "$run_ids_json" '[.[]? | . as $process | select(($process.run_id // "") == "" or (($run_ids | index($process.run_id)) != null))]')"
  run_list="$(printf '%s\n' "$run_ids_json" | jq -r 'join(", ")')"
  [[ "$(printf '%s\n' "$blocking_json" | jq 'length')" -eq 0 ]] \
    || _error "Protected run(s) $run_list have unregistered or unscoped live g8ldfish runtime processes. Cancel or resume them before cleaning."
}

# ── Retry Candidate Selection ─────────────────────────────────────────────────
_clean_ids_from_failure_counts_json() {
  printf '%s\n' "$(_adapter_operation_failure_counts)" | jq -c 'keys | map(tostring)'
}

_clean_summary_failed_ids_json() {
  local run_id="$1" summary_file
  summary_file="$(_run_summary_file_for_id "$run_id")"
  [[ -f "$summary_file" ]] || {
    printf '[]\n'
    return 0
  }
  jq -c '[.failed[]?, .blocked[]?] | map(tostring)' "$summary_file"
}

_clean_timeout_ids_json() {
  local run_ids_json="$1" result_file ids_json='[]'
  local -a run_ids=()
  mapfile -t run_ids < <(printf '%s\n' "$run_ids_json" | _jq_text '.[]')

  for run_id in "${run_ids[@]}"; do
    [[ -n "$run_id" ]] || continue
    for result_file in "$(_orchestrator_runs_root)/$run_id"/results/*.json; do
      [[ -f "$result_file" ]] || continue
      if jq -e '((.reason // "") | test("timeout|timed_out")) or ((.recommended_next_step // "") | test("timeout|timed_out"))' "$result_file" > /dev/null 2>&1; then
        ids_json="$(printf '%s\n' "$ids_json" | jq -c --arg id "$(jq -r '.ticket_id // .id // empty' "$result_file")" 'if $id == "" then . else . + [$id] end')"
      fi
    done
  done

  printf '%s\n' "$ids_json" | jq -c 'unique'
}

_clean_repair_missing_result_files() {
  local run_ids_json="$1" run_id state_file ticket_id result_file ticket_file repaired_json='[]'
  local previous_run_id="${RUN_ID:-}" previous_run_dir="${RUN_DIR:-}"
  local -a run_ids=()

  mapfile -t run_ids < <(printf '%s\n' "$run_ids_json" | _jq_text '.[]')

  for run_id in "${run_ids[@]}"; do
    [[ -n "$run_id" ]] || continue
    state_file="$(_orchestrator_runs_root)/$run_id/state.json"
    [[ -f "$state_file" ]] || continue

    while IFS= read -r ticket_id; do
      ticket_id="${ticket_id//$'\r'/}"
      [[ -n "$ticket_id" ]] || continue
      result_file="$(_orchestrator_runs_root)/$run_id/results/${ticket_id}.json"
      if [[ -s "$result_file" ]] && jq -e 'type == "object" and (.id // .ticket_id // "") != ""' "$result_file" >/dev/null 2>&1; then
        continue
      fi

      RUN_ID="$run_id"
      RUN_DIR="$(_orchestrator_runs_root)/$run_id"
      export RUN_ID RUN_DIR
      ticket_file="$RUN_DIR/tickets/${ticket_id}.json"
      _ensure_worker_result_file "$result_file" "$ticket_file"
      repaired_json="$(jq -nc \
        --argjson existing "$repaired_json" \
        --arg run_id "$run_id" \
        --arg ticket_id "$ticket_id" \
        --arg result_file "$result_file" \
        --arg reason "$(jq -r '.reason // empty' "$result_file")" \
        '$existing + [{run_id:$run_id,ticket_id:$ticket_id,result_file:$result_file,reason:$reason}]')"
    done < <(jq -r '
      (.tickets // {})
      | to_entries[]?
      | select((.value.next_action // "") == "running"
          or ((.value.phase // "") as $phase
            | ["research","synthesis","implement","retrying"] | index($phase)))
      | .key
    ' "$state_file")
  done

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

  printf '%s\n' "$repaired_json"
}

_clean_ticket_cohort_ids_json() {
  local run_id="$1" run_dir cohort_file run_file summary_file state_file capability_file ticket_file ticket_id
  local cohort_ids_json='[]' artifact_ids_json

  run_dir="$(_orchestrator_runs_root)/$run_id"
  cohort_file="$(_run_ticket_cohort_file_for_id "$run_id")"
  run_file="$run_dir/run.json"
  if [[ -f "$cohort_file" ]]; then
    _run_ticket_cohort_file_is_valid "$cohort_file" "$run_id" \
      || _error "Run $run_id has an invalid ticket cohort artifact: $cohort_file"
    jq -c '[.ticket_ids[]? | tostring] | reduce .[] as $id ([]; if index($id) then . else . + [$id] end)' "$cohort_file"
    return 0
  fi
  if { [[ -f "$run_file" ]] && jq -e '(.ticket_cohort_file // "") != ""' "$run_file" > /dev/null 2>&1; } \
    || { [[ -f "$(_run_summary_file_for_id "$run_id")" ]] && jq -e '(.ticket_cohort_file // "") != ""' "$(_run_summary_file_for_id "$run_id")" > /dev/null 2>&1; }; then
    _error "Run $run_id declares a ticket cohort artifact, but it is missing: $cohort_file"
  fi

  # Unmarked historical runs predate the cohort contract. Reconstruct only
  # those runs from their immutable evidence so existing recovery remains usable.
  summary_file="$(_run_summary_file_for_id "$run_id")"
  if [[ -f "$summary_file" ]] && jq -e 'type == "object"' "$summary_file" > /dev/null 2>&1; then
    artifact_ids_json="$(jq -c '[.processed[]?, .failed[]?, .blocked[]?, .pending_proof[]?, .approval_needed[]?] | map(tostring)' "$summary_file")"
    cohort_ids_json="$(jq -nc --argjson current "$cohort_ids_json" --argjson found "$artifact_ids_json" '$current + $found | unique')"
  fi
  state_file="$run_dir/state.json"
  if [[ -f "$state_file" ]] && jq -e 'type == "object"' "$state_file" > /dev/null 2>&1; then
    artifact_ids_json="$(jq -c '[(.tickets // {}) | keys[]? | tostring]' "$state_file")"
    cohort_ids_json="$(jq -nc --argjson current "$cohort_ids_json" --argjson found "$artifact_ids_json" '$current + $found | unique')"
  fi
  capability_file="$run_dir/capability-preflight.json"
  if [[ -f "$capability_file" ]] && jq -e 'type == "object"' "$capability_file" > /dev/null 2>&1; then
    artifact_ids_json="$(jq -c '[.pending_ticket_ids[]? | tostring]' "$capability_file")"
    cohort_ids_json="$(jq -nc --argjson current "$cohort_ids_json" --argjson found "$artifact_ids_json" '$current + $found | unique')"
  fi
  for ticket_file in "$run_dir"/tickets/*.json; do
    [[ -f "$ticket_file" ]] || continue
    ticket_id="$(_jq_text '.id // empty' "$ticket_file" 2>/dev/null || true)"
    [[ -n "$ticket_id" ]] || continue
    cohort_ids_json="$(printf '%s\n' "$cohort_ids_json" | jq -c --arg id "$ticket_id" 'if index($id) then . else . + [$id] end')"
  done
  printf '%s\n' "$cohort_ids_json"
}

_clean_ticket_evidence_ids_json() {
  local run_id="$1" run_dir cohort_file artifact_file ticket_file ticket_id artifact_ids_json ids_json='[]'
  run_dir="$(_orchestrator_runs_root)/$run_id"
  cohort_file="$(_run_ticket_cohort_file_for_id "$run_id")"

  if [[ -f "$cohort_file" && ! -L "$cohort_file" ]] \
    && _run_ticket_cohort_file_is_valid "$cohort_file" "$run_id" >/dev/null 2>&1; then
    ids_json="$(jq -c '[.ticket_ids[]? | tostring] | unique' "$cohort_file")"
  fi
  for artifact_file in "$run_dir/summary.json" "$run_dir/state.json" "$run_dir/capability-preflight.json"; do
    [[ -f "$artifact_file" && ! -L "$artifact_file" ]] || continue
    case "$(basename "$artifact_file")" in
      summary.json)
        artifact_ids_json="$(jq -c '[.processed[]?,.failed[]?,.blocked[]?,.pending_proof[]?,.approval_needed[]? | tostring]' "$artifact_file" 2>/dev/null || printf '[]\n')"
        ;;
      state.json)
        artifact_ids_json="$(jq -c '[(.tickets // {}) | keys[]? | tostring]' "$artifact_file" 2>/dev/null || printf '[]\n')"
        ;;
      *)
        artifact_ids_json="$(jq -c '[.pending_ticket_ids[]? | tostring]' "$artifact_file" 2>/dev/null || printf '[]\n')"
        ;;
    esac
    ids_json="$(jq -nc --argjson current "$ids_json" --argjson found "$artifact_ids_json" '$current + $found | unique')"
  done
  for ticket_file in "$run_dir"/tickets/*.json; do
    [[ -f "$ticket_file" && ! -L "$ticket_file" ]] || continue
    ticket_id="$(_jq_text '.id // empty' "$ticket_file" 2>/dev/null || true)"
    [[ -n "$ticket_id" ]] || continue
    ids_json="$(printf '%s\n' "$ids_json" | jq -c --arg id "$ticket_id" 'if index($id) then . else . + [$id] end')"
  done
  printf '%s\n' "$ids_json"
}

_clean_ticket_cohort_union_json() {
  local run_ids_json="$1" run_id run_cohort_ids_json cohort_ids_json='[]'

  while IFS= read -r run_id; do
    [[ -n "$run_id" ]] || continue
    if ! run_cohort_ids_json="$(_clean_ticket_cohort_ids_json "$run_id")"; then
      [[ -z "$run_cohort_ids_json" ]] || printf '%s\n' "$run_cohort_ids_json"
      return 1
    fi
    cohort_ids_json="$(jq -nc --argjson existing "$cohort_ids_json" --argjson cohort "$run_cohort_ids_json" '$existing + $cohort | unique')"
  done < <(printf '%s\n' "$run_ids_json" | _jq_text '.[]')
  printf '%s\n' "$cohort_ids_json"
}

_clean_unfinished_ticket_cohort_ids_json() {
  local run_id="$1" run_dir result_file result_id integrated_commit source_commit source_branch lineage_json
  local already_satisfied result_branch assigned_base_sha
  local cohort_ids_json completed_ids_json='[]'

  if ! cohort_ids_json="$(_clean_ticket_cohort_ids_json "$run_id")"; then
    [[ -z "$cohort_ids_json" ]] || printf '%s\n' "$cohort_ids_json"
    return 1
  fi
  run_dir="$(_orchestrator_runs_root)/$run_id"
  lineage_json="$(_retry_source_lineage_before_prep_json "$run_id")"
  source_commit="$(printf '%s\n' "$lineage_json" | _jq_text '.source_commit_before_prep')"
  source_branch="$(printf '%s\n' "$lineage_json" | _jq_text '.source_integration_branch // empty')"
  for result_file in "$run_dir"/results/*.json; do
    [[ -f "$result_file" ]] || continue
    _clean_result_is_completed_for_retry "$result_file" || continue
    already_satisfied="$(_jq_text '.already_satisfied // false' "$result_file" 2>/dev/null || true)"
    if [[ "$already_satisfied" == 'true' ]]; then
      result_branch="$(_jq_text '.integration_branch // empty' "$result_file" 2>/dev/null || true)"
      assigned_base_sha="$(_jq_text '.assigned_base_sha // empty' "$result_file" 2>/dev/null || true)"
      [[ -n "$source_branch" && "$result_branch" == "$source_branch" ]] || continue
      [[ "$assigned_base_sha" =~ ^[0-9a-fA-F]{40,64}$ ]] || continue
      git -C "$PROJECT_ROOT" merge-base --is-ancestor "$assigned_base_sha" "$source_commit" 2>/dev/null || continue
    else
      integrated_commit="$(_jq_text '.integrated_commit_sha // empty' "$result_file" 2>/dev/null || true)"
      [[ "$integrated_commit" =~ ^[0-9a-fA-F]{40,64}$ ]] || continue
      git -C "$PROJECT_ROOT" merge-base --is-ancestor "$integrated_commit" "$source_commit" 2>/dev/null || continue
    fi
    result_id="$(_jq_text '(.id // .ticket_id // empty) | tostring' "$result_file" 2>/dev/null || true)"
    [[ -n "$result_id" ]] || continue
    completed_ids_json="$(printf '%s\n' "$completed_ids_json" | jq -c --arg id "$result_id" 'if index($id) then . else . + [$id] end')"
  done
  jq -nc --argjson cohort "$cohort_ids_json" --argjson completed "$completed_ids_json" \
    '$cohort | map(. as $id | select(($completed | index($id)) == null))'
}

_clean_result_is_completed_for_retry() {
  local result_file="$1"

  jq -e '
    type == "object"
    and ((.id // .ticket_id // "") | tostring | length > 0)
    and .status == "success"
    and .phase == "completed"
    and .completion_verdict == "complete"
    and .implementation_status == "complete"
    and .local_verification_status == "passed"
    and .cleanup_status == "complete"
    and (.proof_status == "passed" or .proof_status == "not_required")
    and ((.provisional_integration // false) == false)
    and ((.pending_proof // false) == false)
    and (.unmet_acceptance | type == "array" and length == 0)
    and (.unmet_proof | type == "array" and length == 0)
    and (
      (.already_satisfied // false) == true
      or (
        (.commit_sha | type == "string" and test("^[0-9a-fA-F]{40,64}$"))
        and (.integrated_commit_sha | type == "string" and test("^[0-9a-fA-F]{40,64}$"))
      )
    )
    and (
      ((.already_satisfied // false) == false)
      or (
        (.integration_branch | type == "string" and length > 0)
        and (.assigned_base_sha | type == "string" and test("^[0-9a-fA-F]{40,64}$"))
      )
    )
  ' "$result_file" >/dev/null 2>&1
}

_clean_retry_handoff_state_matches_transaction() {
  local transaction_file="$1" all_tickets_json ticket_id expected_status expected_size current_ticket_json

  if ! all_tickets_json="$(_adapter_operation_load_all_tickets)"; then
    return 1
  fi
  while IFS= read -r ticket_id; do
    [[ -n "$ticket_id" ]] || continue
    expected_status="$(_jq_text --arg id "$ticket_id" '.applied_tickets | map(select(.id == $id))[0].after.status // empty' "$transaction_file")"
    expected_size="$(_jq_text --arg id "$ticket_id" '.applied_tickets | map(select(.id == $id))[0].after.size // empty' "$transaction_file")"
    current_ticket_json="$(printf '%s\n' "$all_tickets_json" | jq -c --arg id "$ticket_id" 'map(select((.id | tostring) == $id))[0] // null')"
    [[ "$current_ticket_json" != 'null' ]] || return 1
    [[ "$(printf '%s\n' "$current_ticket_json" | _jq_text '.status // empty')" == "$expected_status" ]] || return 1
    [[ "$(printf '%s\n' "$current_ticket_json" | _jq_text '.size // empty')" == "$expected_size" ]] || return 1
    [[ "$(_adapter_operation_get_ticket_failures "$ticket_id")" -eq 0 ]] || return 1
    [[ "$(_approval_pending_has_id "$ticket_id")" == 'false' ]] || return 1
  done < <(jq -r '.ticket_ids[]?' "$transaction_file")
}

_clean_discard_unclaimed_retry_target() {
  local target_run_id="$1" target_run_dir

  [[ "$target_run_id" =~ ^[0-9]{3}$ ]] || return 0
  target_run_dir="$(_orchestrator_runs_root)/$target_run_id"
  [[ -d "$target_run_dir" && ! -L "$target_run_dir" && ! -f "$target_run_dir/run.json" ]] || return 0
  _clean_path_is_within "$target_run_dir" "$(_orchestrator_runs_root)" \
    || _error 'Interrupted retry target escaped the canonical run root.'
  _remove_directory_with_retries "$target_run_dir" 'unclaimed retry run directory'
}

_clean_retry_handoff_exit_guard() {
  local exit_status=$? transaction_file transaction_status rollback_json target_run_id

  trap - EXIT
  transaction_file="$(_clean_ticket_prep_transaction_file)"
  if [[ "${G8LDFISH_RETRY_HANDOFF_GUARD_ARMED:-false}" == 'true' && -f "$transaction_file" ]]; then
    transaction_status="$(_jq_text '.status // empty' "$transaction_file" 2>/dev/null || true)"
    if [[ "$transaction_status" == 'committed' ]]; then
      rm -f "$transaction_file" || exit_status=1
      _release_project_command_lock
      exit "$exit_status"
    fi
    target_run_id="$(_jq_text '.target_run_id // empty' "$transaction_file" 2>/dev/null || true)"
    if rollback_json="$(_clean_rollback_ticket_prep_transaction_json "$transaction_file")" \
      && [[ "$(printf '%s\n' "$rollback_json" | _jq_text '.status')" == 'rolled_back' ]]; then
      rm -f "$transaction_file"
      _clean_discard_unclaimed_retry_target "$target_run_id"
      _run_log 'Retry stopped before the new run accepted its tickets; ticket state was restored.'
    else
      printf 'Error: Retry stopped before handoff and ticket state could not be restored exactly. Inspect %s.\n' "$transaction_file" >&2
      exit_status=1
    fi
  fi
  _release_project_command_lock
  exit "$exit_status"
}

_clean_arm_retry_handoff_exit_guard() {
  G8LDFISH_RETRY_HANDOFF_GUARD_ARMED='true'
  export G8LDFISH_RETRY_HANDOFF_GUARD_ARMED
  trap _clean_retry_handoff_exit_guard EXIT
}

_clean_disarm_retry_handoff_exit_guard() {
  G8LDFISH_RETRY_HANDOFF_GUARD_ARMED='false'
  export G8LDFISH_RETRY_HANDOFF_GUARD_ARMED
  trap _release_project_command_lock EXIT
}

_clean_ticket_candidates_json() {
  local run_id="$1"
  local summary_file state_file summary_ids_json state_ids_json in_progress_ids_json approval_ids_json cohort_ids_json
  local in_progress_status all_tickets_json

  if [[ -n "$run_id" ]]; then
    summary_file="$(_run_summary_file_for_id "$run_id")"
    state_file="$(_orchestrator_runs_root)/$run_id/state.json"
  else
    summary_file=''
    state_file=''
  fi

  if [[ -n "$summary_file" && -f "$summary_file" ]]; then
    summary_ids_json="$(jq -c '[.failed[]?, .blocked[]?, .approval_needed[]?] | map(tostring)' "$summary_file")"
  else
    summary_ids_json='[]'
  fi

  if [[ -n "$state_file" && -f "$state_file" ]]; then
    state_ids_json="$(jq -c '
      [
        (.tickets // {})
        | to_entries[]?
        | select((.value.phase // "") as $phase
          | ["research","synthesis","implement","retrying","blocked","awaiting_approval","failed"] | index($phase))
        | .key
      ]
      | map(tostring)
    ' "$state_file")"
  else
    state_ids_json='[]'
  fi

  if ! in_progress_status="$(_adapter_operation_in_progress_status)"; then
    [[ -z "$in_progress_status" ]] || printf '%s\n' "$in_progress_status"
    return 1
  fi
  if ! all_tickets_json="$(_adapter_operation_load_all_tickets)"; then
    [[ -z "$all_tickets_json" ]] || printf '%s\n' "$all_tickets_json"
    return 1
  fi
  in_progress_ids_json="$(printf '%s\n' "$all_tickets_json" | jq -c --arg status "$in_progress_status" '[.[]? | select((.status // "") == $status) | .id | tostring]')"
  approval_ids_json="$(_current_approval_pending_ids_json)"
  if ! cohort_ids_json="$(_clean_ticket_cohort_ids_json "$run_id")"; then
    [[ -z "$cohort_ids_json" ]] || printf '%s\n' "$cohort_ids_json"
    return 1
  fi

  jq -nc \
    --argjson summary "$summary_ids_json" \
    --argjson state "$state_ids_json" \
    --argjson in_progress "$in_progress_ids_json" \
    --argjson approval "$approval_ids_json" \
    --argjson cohort "$cohort_ids_json" \
    '($summary + $state + $in_progress + $approval)
     | reduce .[] as $id ([]; if index($id) then . else . + [$id] end)
     | map(. as $id | select(($cohort | index($id)) != null))'
}

_clean_all_backlog_ids_json() {
  local backlog_status all_tickets_json
  if ! backlog_status="$(_adapter_operation_backlog_status)"; then
    [[ -z "$backlog_status" ]] || printf '%s\n' "$backlog_status"
    return 1
  fi
  if ! all_tickets_json="$(_adapter_operation_load_all_tickets)"; then
    [[ -z "$all_tickets_json" ]] || printf '%s\n' "$all_tickets_json"
    return 1
  fi
  printf '%s\n' "$all_tickets_json" | jq -c --arg status "$backlog_status" '
    [.[]?
     | (.id | tostring) as $id
     | select((.status // "") == $status)
     | $id]
  '
}

_clean_without_backlog_ids_json() {
  local selected_ids_json="$1"
  local backlog_status all_tickets_json
  if ! backlog_status="$(_adapter_operation_backlog_status)"; then
    [[ -z "$backlog_status" ]] || printf '%s\n' "$backlog_status"
    return 1
  fi
  if ! all_tickets_json="$(_adapter_operation_load_all_tickets)"; then
    [[ -z "$all_tickets_json" ]] || printf '%s\n' "$all_tickets_json"
    return 1
  fi
  printf '%s\n' "$all_tickets_json" | jq -c --argjson selected "$selected_ids_json" --arg status "$backlog_status" '
    [.[]?
     | (.id | tostring) as $id
     | select(($selected | index($id)) != null)
     | select((.status // "") != $status)
     | $id]
  '
}

_clean_backlog_failed_ids_json() {
  local run_ids_json="$1" failed_ids_json='[]' cohort_ids_json run_id failure_ids_json
  local backlog_status all_tickets_json summary_failed_ids_json
  if ! cohort_ids_json="$(_clean_ticket_cohort_union_json "$run_ids_json")"; then
    [[ -z "$cohort_ids_json" ]] || printf '%s\n' "$cohort_ids_json"
    return 1
  fi
  while IFS= read -r run_id; do
    [[ -n "$run_id" ]] || continue
    if ! summary_failed_ids_json="$(_clean_summary_failed_ids_json "$run_id")"; then
      [[ -z "$summary_failed_ids_json" ]] || printf '%s\n' "$summary_failed_ids_json"
      return 1
    fi
    failed_ids_json="$(jq -nc --argjson a "$failed_ids_json" --argjson b "$summary_failed_ids_json" '$a + $b | unique')"
  done < <(printf '%s\n' "$run_ids_json" | _jq_text '.[]')
  failed_ids_json="$(jq -nc --argjson failed "$failed_ids_json" --argjson cohort "$cohort_ids_json" '$failed | map(. as $id | select(($cohort | index($id)) != null))')"
  if ! failure_ids_json="$(_clean_ids_from_failure_counts_json)"; then
    [[ -z "$failure_ids_json" ]] || printf '%s\n' "$failure_ids_json"
    return 1
  fi
  failure_ids_json="$(jq -nc --argjson failures "$failure_ids_json" --argjson cohort "$cohort_ids_json" '$failures | map(. as $id | select(($cohort | index($id)) != null))')"
  if ! backlog_status="$(_adapter_operation_backlog_status)"; then
    [[ -z "$backlog_status" ]] || printf '%s\n' "$backlog_status"
    return 1
  fi
  if ! all_tickets_json="$(_adapter_operation_load_all_tickets)"; then
    [[ -z "$all_tickets_json" ]] || printf '%s\n' "$all_tickets_json"
    return 1
  fi
  printf '%s\n' "$all_tickets_json" | jq -c --argjson failed "$failed_ids_json" --argjson failures "$failure_ids_json" --arg status "$backlog_status" '
    [.[]?
     | (.id | tostring) as $id
     | select((.status // "") == $status)
     | select(($failed | index($id)) != null or ($failures | index($id)) != null)
     | $id]
  '
}

_clean_load_ticket_json() {
  local ticket_id="$1"
  local tickets_json ticket_json

  if ! tickets_json="$(_adapter_operation_load_all_tickets)"; then
    [[ -z "$tickets_json" ]] || printf '%s\n' "$tickets_json"
    return 1
  fi
  ticket_json="$(printf '%s\n' "$tickets_json" | jq -c --arg id "$ticket_id" 'map(select((.id | tostring) == $id))[0] // empty')"
  [[ -n "$ticket_json" ]] || _error "Ticket $ticket_id was not found in the $(_adapter_operation_adapter_name) adapter."
  printf '%s\n' "$ticket_json"
}

_clean_validate_scale_targets() {
  local tickets_json="$1" scale_ids_json="$2" scale_enabled="${3:-false}" max_ids
  local all_tickets_json
  [[ "$scale_enabled" == 'true' ]] || return 0

  if ! all_tickets_json="$(_adapter_operation_load_all_tickets)"; then
    [[ -z "$all_tickets_json" ]] || printf '%s\n' "$all_tickets_json"
    return 1
  fi
  max_ids="$(printf '%s\n' "$all_tickets_json" | jq -r --argjson selected "$tickets_json" --argjson scale "$scale_ids_json" '
    [.[]?
     | (.id | tostring) as $id
     | select(($selected | index($id)) != null and ($scale | index($id)) != null)
     | select(((.size // "") | ascii_upcase) == "XL")
     | $id]
    | join(",")
  ')"

  [[ -z "$max_ids" ]] || _error "Cannot scale timeout-failed tickets beyond XL: $max_ids"
}

_clean_ticket_prep_transaction_file() {
  printf '%s/runtime/ticket-prep.json\n' "$ORCHESTRATOR_ROOT"
}

_clean_write_json_file() {
  local file json tmp_file
  file="$1"
  json="$2"
  tmp_file="${file}.tmp.$$"

  mkdir -p "$(dirname "$file")" || return 1
  if ! printf '%s\n' "$json" | jq '.' > "$tmp_file"; then
    rm -f "$tmp_file"
    return 1
  fi
  if ! mv "$tmp_file" "$file"; then
    rm -f "$tmp_file"
    return 1
  fi
}

_clean_begin_ticket_prep_transaction_json() {
  local run_ids_json="$1" ticket_ids_json="$2" label="$3"
  local all_tickets_json tickets_before_json failure_file approval_file
  local failure_counts_json approval_pending_json failure_counts_present='false' approval_pending_present='false'
  local transaction_json transaction_file

  if ! all_tickets_json="$(_adapter_operation_load_all_tickets)"; then
    [[ -z "$all_tickets_json" ]] || printf '%s\n' "$all_tickets_json"
    return 1
  fi
  tickets_before_json="$(printf '%s\n' "$all_tickets_json" | jq -c --argjson selected "$ticket_ids_json" '
    [.[]?
     | (.id | tostring) as $id
     | select(($selected | index($id)) != null)
     | {id:$id,status:(.status // ""),size:(.size // "")}]
  ')"
  [[ "$(printf '%s\n' "$tickets_before_json" | jq 'length')" -eq "$(printf '%s\n' "$ticket_ids_json" | jq 'length')" ]] \
    || _error 'Ticket preparation could not snapshot every selected ticket.'

  failure_file="$(_adapter_operation_failure_counts_file)"
  failure_counts_json='{}'
  if [[ -f "$failure_file" ]]; then
    failure_counts_present='true'
    failure_counts_json="$(cat "$failure_file")"
  fi
  approval_file="$(_approval_pending_file)"
  approval_pending_json='{"tickets":[]}'
  if [[ -f "$approval_file" ]]; then
    approval_pending_present='true'
    approval_pending_json="$(cat "$approval_file")"
  fi

  transaction_json="$(printf '%s\n%s\n%s\n%s\n%s\n' \
    "$run_ids_json" "$ticket_ids_json" "$tickets_before_json" "$failure_counts_json" "$approval_pending_json" \
    | jq -sc \
      --arg schema_version '1' \
      --arg label "$label" \
      --arg created_at "$(_timestamp)" \
      --argjson failure_counts_present "$failure_counts_present" \
      --argjson approval_pending_present "$approval_pending_present" '
      {
        schema_version:$schema_version,
        status:"preparing",
        label:$label,
        created_at:$created_at,
        run_ids:.[0],
        ticket_ids:.[1],
        tickets_before:.[2],
        failure_counts_before:.[3],
        approval_pending_before:.[4],
        failure_counts_present:$failure_counts_present,
        approval_pending_present:$approval_pending_present,
        applied_ticket_ids:[],
        applied_tickets:[],
        in_flight_ticket_id:null,
        unresolved_ticket_ids:[]
      }
    ')"
  transaction_file="$(_clean_ticket_prep_transaction_file)"
  _clean_write_json_file "$transaction_file" "$transaction_json" || _error "Could not write ticket-preparation transaction: $transaction_file"
  printf '%s\n' "$transaction_json"
}

_clean_update_ticket_prep_transaction() {
  local transaction_file="$1" filter="$2" ticket_id="${3:-}" value_json="${4:-null}" transaction_json

  transaction_json="$(jq -c --arg id "$ticket_id" --argjson value "$value_json" "$filter" "$transaction_file")" || return 1
  _clean_write_json_file "$transaction_file" "$transaction_json"
}

_clean_rollback_ticket_prep_transaction_json() {
  local transaction_file="$1" transaction_json ticket_id before_status before_size
  local failure_file approval_file local_state_ok='true' current_tickets_json unresolved_json='[]' rollback_status
  local mutated_ticket_ids_json current_failure_counts_json current_approval_pending_json
  local restorable_ticket_ids_json='[]' conflict_ticket_ids_json='[]' ledger_restore_ids_json='[]'
  local current_ticket_json current_status current_size expected_status expected_size failure_matches_before approval_matches_before

  [[ -f "$transaction_file" ]] || return 1
  transaction_json="$(cat "$transaction_file")"
  mutated_ticket_ids_json="$(printf '%s\n' "$transaction_json" | jq -c '
    [(.applied_ticket_ids // [])[], .in_flight_ticket_id]
    | map(select(. != null) | tostring)
    | reduce .[] as $id ([]; if index($id) == null then . + [$id] else . end)
  ')"
  _adapter_operation_clear_all_tickets_cache
  current_tickets_json="$(_adapter_operation_load_all_tickets 2>/dev/null || printf '[]\n')"
  while IFS= read -r ticket_id; do
    [[ -n "$ticket_id" ]] || continue
    before_status="$(printf '%s\n' "$transaction_json" | jq -r --arg id "$ticket_id" '.tickets_before[] | select(.id == $id) | .status')"
    before_size="$(printf '%s\n' "$transaction_json" | jq -r --arg id "$ticket_id" '.tickets_before[] | select(.id == $id) | .size')"
    current_status="$(printf '%s\n' "$current_tickets_json" | jq -r --arg id "$ticket_id" '[.[] | select((.id | tostring) == $id)][0].status // empty')"
    current_size="$(printf '%s\n' "$current_tickets_json" | jq -r --arg id "$ticket_id" '[.[] | select((.id | tostring) == $id)][0].size // empty')"
    if [[ "$current_status" == "$before_status" && "$current_size" == "$before_size" ]]; then
      continue
    fi
    expected_status="$(printf '%s\n' "$transaction_json" | jq -r --arg id "$ticket_id" '[.applied_tickets[]? | select((.id | tostring) == $id)][0].after.status // empty')"
    expected_size="$(printf '%s\n' "$transaction_json" | jq -r --arg id "$ticket_id" '[.applied_tickets[]? | select((.id | tostring) == $id)][0].after.size // empty')"
    if [[ -n "$expected_status" && "$current_status" == "$expected_status" && "$current_size" == "$expected_size" ]]; then
      restorable_ticket_ids_json="$(printf '%s\n' "$restorable_ticket_ids_json" | jq -c --arg id "$ticket_id" '. + [$id]')"
    else
      conflict_ticket_ids_json="$(printf '%s\n' "$conflict_ticket_ids_json" | jq -c --arg id "$ticket_id" '. + [$id]')"
    fi
  done < <(printf '%s\n' "$mutated_ticket_ids_json" | _jq_text '.[]')
  while IFS= read -r ticket_id; do
    [[ -n "$ticket_id" ]] || continue
    before_status="$(printf '%s\n' "$transaction_json" | jq -r --arg id "$ticket_id" '.tickets_before[] | select(.id == $id) | .status')"
    before_size="$(printf '%s\n' "$transaction_json" | jq -r --arg id "$ticket_id" '.tickets_before[] | select(.id == $id) | .size')"
    expected_status="$(printf '%s\n' "$transaction_json" | jq -r --arg id "$ticket_id" '[.applied_tickets[]? | select((.id | tostring) == $id)][0].after.status // empty')"
    expected_size="$(printf '%s\n' "$transaction_json" | jq -r --arg id "$ticket_id" '[.applied_tickets[]? | select((.id | tostring) == $id)][0].after.size // empty')"
    if ! current_ticket_json="$(_adapter_operation_get_ticket "$ticket_id" 2>/dev/null)"; then
      conflict_ticket_ids_json="$(printf '%s\n' "$conflict_ticket_ids_json" | jq -c --arg id "$ticket_id" 'if index($id) == null then . + [$id] else . end')"
      continue
    fi
    current_status="$(printf '%s\n' "$current_ticket_json" | jq -r '.status // empty')"
    current_size="$(printf '%s\n' "$current_ticket_json" | jq -r '.size // empty')"
    if [[ "$current_status" != "$expected_status" || "$current_size" != "$expected_size" ]]; then
      conflict_ticket_ids_json="$(printf '%s\n' "$conflict_ticket_ids_json" | jq -c --arg id "$ticket_id" 'if index($id) == null then . + [$id] else . end')"
      continue
    fi
    ( _adapter_operation_set_ticket_status "$ticket_id" "$before_status" ) >/dev/null 2>&1 || true
    ( _adapter_operation_set_ticket_size "$ticket_id" "$before_size" ) >/dev/null 2>&1 || true
  done < <(printf '%s\n' "$restorable_ticket_ids_json" | _jq_text 'reverse[]')

  failure_file="$(_adapter_operation_failure_counts_file)"
  current_failure_counts_json="$(_adapter_operation_failure_counts)"
  approval_file="$(_approval_pending_file)"
  current_approval_pending_json='{"tickets":[]}'
  [[ ! -f "$approval_file" ]] || current_approval_pending_json="$(cat "$approval_file")"
  while IFS= read -r ticket_id; do
    [[ -n "$ticket_id" ]] || continue
    failure_matches_before="$(printf '%s\n%s\n' "$transaction_json" "$current_failure_counts_json" | jq -sr --arg id "$ticket_id" '
      .[0] as $transaction | .[1] as $current
      | (($current | has($id)) == ($transaction.failure_counts_before | has($id)))
        and (($current[$id] // null) == ($transaction.failure_counts_before[$id] // null))
    ')"
    approval_matches_before="$(printf '%s\n%s\n' "$transaction_json" "$current_approval_pending_json" | jq -sr --arg id "$ticket_id" '
      .[0] as $transaction | .[1] as $current
      | [($current.tickets // [])[] | select((.id | tostring) == $id)]
        == [($transaction.approval_pending_before.tickets // [])[] | select((.id | tostring) == $id)]
    ')"
    if [[ "$failure_matches_before" == 'true' && "$approval_matches_before" == 'true' ]]; then
      continue
    fi
    if printf '%s\n%s\n' "$current_failure_counts_json" "$current_approval_pending_json" | jq -se --arg id "$ticket_id" '
      (.[0] | has($id) | not)
      and ([.[1].tickets[]? | select((.id | tostring) == $id)] | length == 0)
    ' >/dev/null 2>&1; then
      ledger_restore_ids_json="$(printf '%s\n' "$ledger_restore_ids_json" | jq -c --arg id "$ticket_id" '. + [$id]')"
    else
      conflict_ticket_ids_json="$(printf '%s\n' "$conflict_ticket_ids_json" | jq -c --arg id "$ticket_id" 'if index($id) == null then . + [$id] else . end')"
    fi
  done < <(printf '%s\n' "$mutated_ticket_ids_json" | _jq_text '.[]')
  [[ "$(printf '%s\n' "$conflict_ticket_ids_json" | jq 'length')" -eq 0 ]] || local_state_ok='false'

  current_failure_counts_json="$(printf '%s\n%s\n%s\n' "$current_failure_counts_json" "$transaction_json" "$ledger_restore_ids_json" | jq -sc '
    .[0] as $current
    | .[1].failure_counts_before as $before
    | .[2] as $ids
    | reduce $ids[] as $id ($current;
        if ($before | has($id)) then .[$id] = $before[$id] else del(.[$id]) end)
  ')"
  if [[ "$(printf '%s\n' "$transaction_json" | _jq_text '.failure_counts_present')" == 'true' || "$(printf '%s\n' "$current_failure_counts_json" | jq 'length')" -gt 0 ]]; then
    _clean_write_json_file "$failure_file" "$current_failure_counts_json" || local_state_ok='false'
  else
    rm -f "$failure_file" || local_state_ok='false'
  fi
  current_approval_pending_json="$(printf '%s\n%s\n%s\n' "$current_approval_pending_json" "$transaction_json" "$ledger_restore_ids_json" | jq -sc '
    .[0] as $current
    | .[1].approval_pending_before as $before
    | .[2] as $ids
    | {
        tickets:
          ([($current.tickets // [])[] | select((.id | tostring) as $id | ($ids | index($id)) == null)]
           + [($before.tickets // [])[] | select((.id | tostring) as $id | ($ids | index($id)) != null)])
      }
  ')"
  if [[ "$(printf '%s\n' "$transaction_json" | _jq_text '.approval_pending_present')" == 'true' || "$(printf '%s\n' "$current_approval_pending_json" | jq '.tickets | length')" -gt 0 ]]; then
    _clean_write_json_file "$approval_file" "$current_approval_pending_json" || local_state_ok='false'
  else
    rm -f "$approval_file" || local_state_ok='false'
  fi
  if [[ "$local_state_ok" == 'true' ]]; then
    current_failure_counts_json="$(_adapter_operation_failure_counts)"
    current_approval_pending_json='{"tickets":[]}'
    [[ ! -f "$approval_file" ]] || current_approval_pending_json="$(cat "$approval_file")"
    while IFS= read -r ticket_id; do
      [[ -n "$ticket_id" ]] || continue
      if ! printf '%s\n%s\n%s\n' "$transaction_json" "$current_failure_counts_json" "$current_approval_pending_json" \
        | jq -se --arg id "$ticket_id" '
            .[0] as $transaction
            | .[1] as $failure_current
            | .[2] as $approval_current
            | (($failure_current | has($id)) == ($transaction.failure_counts_before | has($id)))
              and (($failure_current[$id] // null) == ($transaction.failure_counts_before[$id] // null))
              and ([($approval_current.tickets // [])[] | select((.id | tostring) == $id)]
                   == [($transaction.approval_pending_before.tickets // [])[] | select((.id | tostring) == $id)])
          ' >/dev/null 2>&1; then
        local_state_ok='false'
        break
      fi
    done < <(printf '%s\n' "$mutated_ticket_ids_json" | _jq_text '.[]')
  fi

  _adapter_operation_clear_all_tickets_cache
  if current_tickets_json="$(_adapter_operation_load_all_tickets 2>/dev/null)"; then
    unresolved_json="$(printf '%s\n%s\n%s\n' "$transaction_json" "$current_tickets_json" "$mutated_ticket_ids_json" | jq -sc '
      .[0] as $transaction
      | .[1] as $current
      | .[2] as $mutated
      | [$transaction.tickets_before[] as $before
         | select(($mutated | index($before.id)) != null)
         | select(
             (($current | map(select((.id | tostring) == $before.id))[0].status // "") != $before.status)
             or (($current | map(select((.id | tostring) == $before.id))[0].size // "") != $before.size)
           )
         | $before.id]
    ')"
  else
    unresolved_json="$mutated_ticket_ids_json"
  fi
  if [[ "$local_state_ok" == 'true' && "$(printf '%s\n' "$unresolved_json" | jq 'length')" -eq 0 ]]; then
    rollback_status='rolled_back'
  else
    rollback_status='partial_failure'
  fi
  transaction_json="$(printf '%s\n' "$transaction_json" | jq -c \
    --arg status "$rollback_status" \
    --arg rolled_back_at "$(_timestamp)" \
    --argjson local_state_ok "$local_state_ok" \
    --argjson unresolved "$unresolved_json" '
    .status=$status
    | .rolled_back_at=$rolled_back_at
    | .local_state_rollback_ok=$local_state_ok
    | .unresolved_ticket_ids=$unresolved
    | .in_flight_ticket_id=null
  ')"
  _clean_write_json_file "$transaction_file" "$transaction_json" || return 1
  printf '%s\n' "$transaction_json"
}

_clean_recover_incomplete_ticket_prep() {
  local protected_run_ids_arg="${1:-[]}" protected_ticket_ids_json="${2:-[]}" protected_run_ids_json transaction_file status rollback_json transaction_run_ids_json transaction_ticket_ids_json overlap_count quiesced_json stop_failures
  local target_run_id target_run_dir

  if jq -e 'type == "array"' >/dev/null 2>&1 <<< "$protected_run_ids_arg"; then
    protected_run_ids_json="$protected_run_ids_arg"
  elif [[ -n "$protected_run_ids_arg" ]]; then
    protected_run_ids_json="$(jq -nc --arg id "$protected_run_ids_arg" '[$id]')"
  else
    protected_run_ids_json='[]'
  fi

  transaction_file="$(_clean_ticket_prep_transaction_file)"
  [[ -f "$transaction_file" ]] || return 0
  status="$(_jq_text '.status // empty' "$transaction_file" 2>/dev/null || true)"
  case "$status" in
    committed|rolled_back)
      rm -f "$transaction_file"
      return 0
      ;;
    preparing|prepared_pending_handoff|partial_failure)
      transaction_run_ids_json="$(jq -c '.run_ids // []' "$transaction_file" 2>/dev/null || printf '[]\n')"
      transaction_ticket_ids_json="$(jq -c '.ticket_ids // [] | map(tostring)' "$transaction_file" 2>/dev/null || printf '[]\n')"
      target_run_id="$(_jq_text '.target_run_id // empty' "$transaction_file" 2>/dev/null || true)"
      if [[ "$status" == 'prepared_pending_handoff' && "$target_run_id" =~ ^[0-9]{3}$ ]]; then
        target_run_dir="$(_orchestrator_runs_root)/$target_run_id"
        if [[ -f "$target_run_dir/run.json" && ! -L "$target_run_dir/run.json" ]] \
          && ( _run_execution_contract_json "$target_run_id" >/dev/null 2>&1 ) \
          && jq -e \
            --arg target "$target_run_id" \
            --argjson sources "$transaction_run_ids_json" \
            --argjson tickets "$transaction_ticket_ids_json" '
              .run_id == $target
              and (.retry.source_run_id as $source | ($sources | index($source)) != null)
              and .execution.ticket_ids == $tickets
            ' "$target_run_dir/run.json" >/dev/null 2>&1; then
          if _clean_retry_handoff_state_matches_transaction "$transaction_file"; then
            rm -f "$transaction_file"
            _run_logf 'Recovered completed retry handoff to run %s before continuing.' "$target_run_id"
            return 0
          fi
          _error "Retry handoff to run $target_run_id disagrees with current ticket or ledger state. Goldfish preserved the transaction for diagnosis: $transaction_file"
        fi
      fi
      if [[ "$(printf '%s\n' "$protected_run_ids_json" | jq 'length')" -gt 0 ]]; then
        overlap_count="$(jq -nc --argjson protected_runs "$protected_run_ids_json" --argjson runs "$transaction_run_ids_json" --argjson protected "$protected_ticket_ids_json" --argjson tickets "$transaction_ticket_ids_json" \
          'if (([$runs[] | . as $run | select(($protected_runs | index($run)) != null)] | length) > 0) or (($protected - ($protected - $tickets)) | length > 0) then 1 else 0 end')"
        [[ "$overlap_count" -eq 0 ]] \
          || _error "Interrupted ticket preparation overlaps protected clean state. Resume or retry the protected run before cleaning other run state."
      fi
      if ! quiesced_json="$(_clean_quiesce_run_processes_json "$transaction_run_ids_json")"; then
        stop_failures="$(printf '%s\n' "$quiesced_json" | jq -r '
          [.[]? | select(.action == "stop_failed")
            | ((.kind // "process") + " pid=" + ((.pid // "unknown") | tostring)
              + (if (.identity_error // "") != "" then " (" + .identity_error + ")"
                 elif (.match_reason // "") != "" then " (" + .match_reason + ")"
                 else "" end))]
          | join(", ")
        ' 2>/dev/null || true)"
        [[ -n "$stop_failures" ]] || stop_failures='unknown process'
        _error "Interrupted ticket preparation could not stop: $stop_failures. Inspect $transaction_file."
      fi
      rollback_json="$(_clean_rollback_ticket_prep_transaction_json "$transaction_file")" || _error "Could not recover interrupted ticket preparation. Inspect $transaction_file."
      if [[ "$(printf '%s\n' "$rollback_json" | _jq_text '.status')" == 'rolled_back' ]]; then
        rm -f "$transaction_file"
        _clean_discard_unclaimed_retry_target "$target_run_id"
        _run_log 'Recovered an interrupted ticket-preparation transaction before continuing.'
        return 0
      fi
      _error "Interrupted ticket preparation could not be rolled back exactly. Inspect $transaction_file."
      ;;
    *)
      _error "Ticket-preparation transaction is invalid. Inspect $transaction_file."
      ;;
  esac
}

_clean_finalize_retry_handoff() {
  local run_id="$1" cohort_ids_json="$2" transaction_file transaction_status target_run_id transaction_ids_json completed_at_json

  transaction_file="$(_clean_ticket_prep_transaction_file)"
  [[ -f "$transaction_file" ]] || _error 'Retry handoff transaction is missing before target-run finalization.'
  transaction_status="$(_jq_text '.status // empty' "$transaction_file")"
  target_run_id="$(_jq_text '.target_run_id // empty' "$transaction_file")"
  transaction_ids_json="$(jq -c '.ticket_ids // [] | map(tostring)' "$transaction_file")"
  [[ "$transaction_status" == 'prepared_pending_handoff' && "$target_run_id" == "$run_id" ]] \
    || _error 'Retry handoff transaction does not identify the active target run.'
  jq -en --argjson transaction "$transaction_ids_json" --argjson cohort "$cohort_ids_json" \
    '$transaction == $cohort' >/dev/null \
    || _error 'Retry handoff transaction disagrees with the target ticket cohort.'
  completed_at_json="$(jq -cn --arg timestamp "$(_timestamp)" '$timestamp')"
  _clean_update_ticket_prep_transaction "$transaction_file" \
    '.status="committed" | .handoff_completed_at=$value' '' "$completed_at_json" \
    || _error 'Retry handoff could not be committed after target metadata was written.'
  _clean_disarm_retry_handoff_exit_guard
  rm -f "$transaction_file" || _error 'Retry handoff transaction could not be cleared after commit.'
}

_clean_abort_ticket_prep() {
  local transaction_file="$1" message="$2" rollback_json

  rollback_json="$(_clean_rollback_ticket_prep_transaction_json "$transaction_file")" \
    || _error "$message Rollback evidence could not be written; inspect $transaction_file."
  if [[ "$(printf '%s\n' "$rollback_json" | _jq_text '.status')" == 'rolled_back' ]]; then
    rm -f "$transaction_file"
    _error "$message All ticket state was rolled back."
  fi
  _error "$message Rollback was incomplete; inspect $transaction_file."
}

_clean_prepare_ticket_json() {
  local label="$1" ticket_id="$2" scale_enabled="${3:-false}" scale_ids_json="${4:-[]}" ticket_before
  local title current_status current_size next_size scale_selected
  local after_status after_size
  local failure_count_before failure_action approval_pending_action
  local move_action size_action ready_status

  _run_verbose_logf 'Preparing ticket #%s for %s.' "$ticket_id" "$label"
  ticket_before="$(_clean_load_ticket_json "$ticket_id")"
  title="$(printf '%s\n' "$ticket_before" | jq -r '.title')"
  current_status="$(printf '%s\n' "$ticket_before" | jq -r '.status')"
  current_size="$(printf '%s\n' "$ticket_before" | jq -r '.size')"
  current_size="$(_ticket_normalize_size "$current_size" 2>/dev/null || printf '%s\n' "$current_size")"
  next_size="$(_ticket_next_size "$current_size" 2>/dev/null || true)"
  if ! ready_status="$(_adapter_operation_ready_status)"; then
    [[ -z "$ready_status" ]] || printf '%s\n' "$ready_status"
    return 1
  fi

  failure_count_before="$(_adapter_operation_get_ticket_failures "$ticket_id")"
  _adapter_operation_clear_ticket_failures "$ticket_id"
  if [[ "$failure_count_before" -gt 0 ]]; then
    failure_action='cleared'
    _run_verbose_logf 'Cleared failure counter for ticket #%s (was %s).' "$ticket_id" "$failure_count_before"
  else
    failure_action='already_clear'
  fi

  approval_pending_action='not_pending'
  if [[ "$(_approval_pending_has_id "$ticket_id")" == 'true' ]]; then
    _approval_pending_remove "$ticket_id"
    approval_pending_action='cleared'
    _run_verbose_logf 'Cleared approval hold for ticket #%s.' "$ticket_id"
  fi

  if [[ "$current_status" == "$ready_status" ]]; then
    move_action='already_ready'
    after_status="$current_status"
  else
    _adapter_operation_set_ticket_status "$ticket_id" "$ready_status"
    move_action='moved'
    after_status="$ready_status"
    _run_verbose_logf 'Moved ticket #%s from %s to %s.' "$ticket_id" "$current_status" "$ready_status"
  fi

  size_action='skipped'
  after_size="$current_size"
  if [[ "$scale_enabled" == 'true' ]]; then
    scale_selected="$(printf '%s\n' "$scale_ids_json" | jq -r --arg id "$ticket_id" 'index($id) != null')"
    if [[ "$scale_selected" == 'true' ]]; then
      [[ -n "$next_size" ]] || _error "Cannot scale ticket #$ticket_id beyond XL after timeout."
      _adapter_operation_set_ticket_size "$ticket_id" "$next_size"
      size_action='bumped'
      after_size="$next_size"
      _run_verbose_logf 'Scaled ticket #%s from %s to %s.' "$ticket_id" "$current_size" "$next_size"
    else
      size_action='not_timeout'
    fi
  fi

  jq -n \
    --arg ticket_id "$ticket_id" \
    --arg title "$title" \
    --arg failure_action "$failure_action" \
    --arg approval_pending_action "$approval_pending_action" \
    --argjson failure_count_before "$failure_count_before" \
    --arg move_action "$move_action" \
    --arg size_action "$size_action" \
    --arg before_status "$(printf '%s\n' "$ticket_before" | jq -r '.status')" \
    --arg after_status "$after_status" \
    --arg before_size "$(printf '%s\n' "$ticket_before" | jq -r '.size')" \
    --arg after_size "$after_size" \
    '{
      id: $ticket_id,
      title: $title,
      before: {
        status: $before_status,
        size: $before_size
      },
      after: {
        status: $after_status,
        size: $after_size
      },
      actions: {
        failure_count: {
          before: $failure_count_before,
          action: $failure_action
        },
        approval_pending: $approval_pending_action,
        move_ready: $move_action,
        size: $size_action
      }
    }'
}

_clean_log_ticket_prep_summary() {
  local label="$1" ticket_json="$2"
  local count moved already_ready failures_cleared approvals_cleared sizes_bumped

  count="$(printf '%s\n' "$ticket_json" | jq 'length')"
  moved="$(printf '%s\n' "$ticket_json" | jq '[.[]? | select(.actions.move_ready == "moved")] | length')"
  already_ready="$(printf '%s\n' "$ticket_json" | jq '[.[]? | select(.actions.move_ready == "already_ready")] | length')"
  failures_cleared="$(printf '%s\n' "$ticket_json" | jq '[.[]? | select(.actions.failure_count.action == "cleared")] | length')"
  approvals_cleared="$(printf '%s\n' "$ticket_json" | jq '[.[]? | select(.actions.approval_pending == "cleared")] | length')"
  sizes_bumped="$(printf '%s\n' "$ticket_json" | jq '[.[]? | select(.actions.size == "bumped")] | length')"

  _run_logf \
    '%s checked %s ticket(s): %s moved to Ready, %s already Ready, %s failure counter(s) cleared, %s approval hold(s) cleared, %s size bump(s).' \
    "$label" \
    "$count" \
    "$moved" \
    "$already_ready" \
    "$failures_cleared" \
    "$approvals_cleared" \
    "$sizes_bumped"
}

_clean_log_cleanup_summary() {
  local registered_count="$1" unregistered_count="$2" archived_count="$3" deleted_branches_count="$4"
  local archive_state="${5:-archived}" branch_state="${6:-deleted}"

  _run_logf \
    'Cleanup checked process/artifact state: %s registered process record(s), %s unregistered runtime process(es), run artifact archive: %s (%s), branch cleanup: %s (%s).' \
    "$registered_count" \
    "$unregistered_count" \
    "$archive_state" \
    "$archived_count" \
    "$branch_state" \
    "$deleted_branches_count"
}

# ── Startup And Process Cleanup ───────────────────────────────────────────────
_clean_safe_startup_cleanup() {
  local stale_process_records_count="${1:-0}" stale_command_locks_count="${2:-0}" protected_run_ids_arg="${3:-[]}"
  local runtime_cleanup_count

  git -C "$PROJECT_ROOT" worktree prune > /dev/null 2>&1 || true
  if [[ -n "$protected_run_ids_arg" && "$protected_run_ids_arg" != '[]' ]]; then
    runtime_cleanup_count=0
  else
    _cleanup_finalized_git_state
    runtime_cleanup_count="$(_cleanup_stale_project_runtime_servers)"
  fi

  _run_logf \
    'Startup cleanup checked: %s stale process record(s) removed, %s stale command lock(s) cleared, %s stale project runtime server process(es) stopped.' \
    "$stale_process_records_count" \
    "$stale_command_locks_count" \
    "$runtime_cleanup_count"
}

# ── Scratch And Git State Cleanup ─────────────────────────────────────────────
_clean_remove_run_tmp_json() {
  local run_id="$1" tmp_dir

  tmp_dir="$(_orchestrator_runs_root)/$run_id/tmp"
  if [[ ! -e "$tmp_dir" ]]; then
    jq -n --arg run_id "$run_id" '{run_id:$run_id,path:null,removed:false}'
    return 0
  fi
  if ! _clean_path_is_within "$tmp_dir" "$(_orchestrator_runs_root)"; then
    _error "Refusing to remove run tmp outside g8ldfish run state: $tmp_dir"
  fi

  _remove_directory_with_retries "$tmp_dir" 'run tmp directory'
  jq -n --arg run_id "$run_id" --arg path "$tmp_dir" '{run_id:$run_id,path:$path,removed:true}'
}

_clean_cleanup_run_git_state() {
  local run_id="$1" delete_abandoned_integration="${2:-false}" run_worktrees_dir worktree role branch expected_sha branch_deleted cleaned_json='[]'
  local integration_branch integration_owned='false' integration_owned_sha=''

  run_worktrees_dir="$(_orchestrator_worktrees_root)/$run_id"
  integration_branch="$(_integration_branch_name "$run_id")"
  if [[ "$delete_abandoned_integration" == 'true' ]] \
    && _run_integration_branch_ownership_is_valid "$run_id" "$integration_branch"; then
    integration_owned='true'
    integration_owned_sha="$_RUN_INTEGRATION_BRANCH_OWNED_SHA"
  fi
  if [[ -d "$run_worktrees_dir" ]]; then
    while IFS= read -r worktree; do
      [[ -n "$worktree" ]] || continue
      if [[ "$(basename "$worktree")" == integration* ]]; then
        role='integration'
      else
        role='worker'
      fi
      branch="$(_worktree_branch_from_path "$worktree" 2>/dev/null || true)"
      expected_sha="$(git -C "$worktree" rev-parse --verify 'HEAD^{commit}' 2>/dev/null || true)"
      _delete_worktree_directory "$worktree"
      _delete_branch_if_allowed "$branch" "$expected_sha"
      branch_deleted='false'
      [[ -z "$branch" ]] || { _branch_exists "$branch" || branch_deleted='true'; }
      cleaned_json="$(printf '%s\n' "$cleaned_json" | jq -c --arg path "$worktree" --arg role "$role" --arg branch "$branch" --argjson branch_deleted "$branch_deleted" '. + [{path:$path, role:$role, branch:(if $branch == "" then null else $branch end), branch_deleted:$branch_deleted}]')"
    done < <(find "$run_worktrees_dir" -mindepth 1 -maxdepth 1 -type d | sort)
    rmdir "$run_worktrees_dir" 2>/dev/null || true
  fi

  if [[ "$delete_abandoned_integration" == 'true' ]]; then
    _delete_abandoned_run_integration_branch "$run_id" "$integration_branch" "$integration_owned" "$integration_owned_sha" || true
  else
    _delete_branch_if_allowed "$integration_branch"
  fi
  git -C "$PROJECT_ROOT" worktree prune > /dev/null 2>&1 || true
  printf '%s\n' "$cleaned_json"
}

_clean_abandon_run_scratch_json() {
  local run_ids_json="$1" run_id tmp_json worktrees_json cleaned_json='[]'

  while IFS= read -r run_id; do
    run_id="${run_id//$'\r'/}"
    [[ -n "$run_id" ]] || continue
    [[ "$run_id" =~ ^[0-9]+$ ]] || continue
    tmp_json="$(_clean_remove_run_tmp_json "$run_id")"
    worktrees_json="$(_clean_cleanup_run_git_state "$run_id")"
    cleaned_json="$(jq -nc \
      --argjson existing "$cleaned_json" \
      --arg run_id "$run_id" \
      --argjson tmp "$tmp_json" \
      --argjson worktrees "$worktrees_json" \
      '$existing + [{run_id:$run_id,tmp:$tmp,worktrees:$worktrees}]')"
  done < <(printf '%s\n' "$run_ids_json" | _jq_text '.[]')

  printf '%s\n' "$cleaned_json"
}

_clean_stop_registered_process_file_json() {
  local record_file="$1" preserve_stale="${2:-false}" pid run_id agent_id phase process_status output_file command action live term_deadline
  local process_identity identity_error='' identity_status

  pid="$(jq -r '.pid // empty' "$record_file" 2>/dev/null || true)"
  run_id="$(jq -r '.run_id // empty' "$record_file" 2>/dev/null || true)"
  agent_id="$(jq -r '.agent_id // empty' "$record_file" 2>/dev/null || true)"
  phase="$(jq -r '.phase // empty' "$record_file" 2>/dev/null || true)"
  process_status="$(jq -r '.process_status // empty' "$record_file" 2>/dev/null || true)"
  output_file="$(jq -r '.output_file // empty' "$record_file" 2>/dev/null || true)"
  command="$(jq -r '.command // empty' "$record_file" 2>/dev/null || true)"
  process_identity="$(jq -r '.process_identity // empty' "$record_file" 2>/dev/null || true)"
  action='stale_record_removed'
  live='false'

  if [[ "$process_status" != 'agent_exited' && "$pid" =~ ^[0-9]+$ ]] && kill -0 "$pid" >/dev/null 2>&1; then
    live='true'
    identity_status="$(_process_identity_status "$pid" "$process_identity")"
    case "$identity_status" in
      mismatched)
        action='reused_record_removed'
        identity_error='process_identity_mismatch'
        ;;
      missing_identity|unverified)
        action='stop_failed'
        identity_error="$identity_status"
        ;;
      matched)
      action='terminated'
      _signal_pid_tree "$pid" TERM
      term_deadline=$(( $(date +%s) + 5 ))
      if ! _wait_for_background_command "$pid" "$term_deadline"; then
        identity_status="$(_process_identity_status "$pid" "$process_identity")"
        case "$identity_status" in
          matched)
            _signal_pid_tree "$pid" KILL
            term_deadline=$(( $(date +%s) + 2 ))
            if _wait_for_background_command "$pid" "$term_deadline"; then
              action='killed'
            else
              action='stop_failed'
            fi
            ;;
          not_live|mismatched)
            action='terminated'
            [[ "$identity_status" == 'mismatched' ]] && identity_error='post_term_pid_reuse'
            ;;
          *)
            action='stop_failed'
            identity_error="post_term_$identity_status"
            ;;
        esac
      fi
        ;;
      *)
        action='stale_record_removed'
        ;;
    esac
  fi

  if [[ "$action" == 'stale_record_removed' && "$preserve_stale" == 'true' ]]; then
    action='stale_record_preserved'
  elif [[ "$action" != 'stop_failed' ]]; then
    rm -f "$record_file" 2>/dev/null || true
  fi

  jq -n \
    --arg pid "$pid" \
    --arg run_id "$run_id" \
    --arg agent_id "$agent_id" \
    --arg phase "$phase" \
    --arg output_file "$output_file" \
    --arg command "$command" \
    --arg process_identity "$process_identity" \
    --arg identity_error "$identity_error" \
    --arg action "$action" \
    --argjson live "$live" \
    '{
      kind: "registry",
      pid: (if $pid == "" then null else ($pid | tonumber) end),
      parent_pid: null,
      run_id: $run_id,
      agent_id: (if $agent_id == "" then null else $agent_id end),
      phase: (if $phase == "" then null else $phase end),
      command: (if $command == "" then null else $command end),
      process_identity: (if $process_identity == "" then null else $process_identity end),
      identity_error: (if $identity_error == "" then null else $identity_error end),
      match_reason: null,
      output_file: (if $output_file == "" then null else $output_file end),
      live: $live,
      action: $action
    }'
}

_clean_stop_run_processes_json() {
  local run_ids_json="$1" preserve_stale="${2:-false}" registry_root stopped_json='[]' record_file run_id stopped_one_json

  registry_root="$(_process_registry_root)"
  [[ -d "$registry_root" ]] || {
    printf '[]\n'
    return 0
  }

  while IFS= read -r record_file; do
    [[ -n "$record_file" ]] || continue
    run_id="$(jq -r '.run_id // empty' "$record_file" 2>/dev/null || true)"
    [[ -n "$run_id" ]] || continue
    if ! jq -e --arg id "$run_id" 'index($id) != null' <<< "$run_ids_json" >/dev/null 2>&1; then
      continue
    fi
    stopped_one_json="$(_clean_stop_registered_process_file_json "$record_file" "$preserve_stale")"
    stopped_json="$(jq -nc --argjson existing "$stopped_json" --argjson stopped "$stopped_one_json" '$existing + [$stopped]')"
  done < <(find "$registry_root" -type f -name '*.json' | sort)

  printf '%s\n' "$stopped_json"
}

_clean_quiesce_run_processes_json() {
  local run_ids_json="$1" registered_json unregistered_json stopped_json failure_count

  registered_json="$(_clean_stop_run_processes_json "$run_ids_json")"
  unregistered_json="$(_runtime_cleanup_unregistered_processes_json "$run_ids_json")"
  stopped_json="$(printf '%s\n%s\n' "$registered_json" "$unregistered_json" | jq -sc '.[0] + .[1]')"
  failure_count="$(printf '%s\n' "$stopped_json" | jq '[.[]? | select(.action == "stop_failed")] | length')"
  if [[ "$failure_count" -gt 0 ]]; then
    printf '%s\n' "$stopped_json"
    return 1
  fi
  printf '%s\n' "$stopped_json"
}

# ── Archive Safety ────────────────────────────────────────────────────────────
_clean_remove_archive_source() {
  local source_path="$1" err_file="$2" attempt max_attempts=6

  if ! _clean_archive_source_allowed "$source_path"; then
    printf 'Refusing to remove path outside g8ldfish archive sources: %s\n' "$source_path" > "$err_file"
    return 1
  fi

  : > "$err_file"
  for ((attempt = 1; attempt <= max_attempts; attempt++)); do
    if rm -rf "$source_path" 2>"$err_file" && [[ ! -e "$source_path" ]]; then
      return 0
    fi
    [[ ! -e "$source_path" ]] && return 0
    if ((attempt < max_attempts)); then
      sleep 1
    fi
  done
  return 1
}

_clean_remove_archive_source_except_tmp() {
  local source_path="$1" err_file="$2" entry base

  if ! _clean_archive_source_allowed "$source_path"; then
    printf 'Refusing to remove path outside g8ldfish archive sources: %s\n' "$source_path" > "$err_file"
    return 1
  fi

  : > "$err_file"
  (
    shopt -s dotglob nullglob
    for entry in "$source_path"/*; do
      base="$(basename "$entry")"
      [[ "$base" == 'tmp' ]] && continue
      _clean_remove_archive_source "$entry" "$err_file"
    done
  ) 2>"$err_file" || return 1

  (
    shopt -s dotglob nullglob
    for entry in "$source_path"/*; do
      base="$(basename "$entry")"
      [[ "$base" == 'tmp' ]] && continue
      printf '%s\n' "$entry"
      return 1
    done
    return 0
  ) >> "$err_file" 2>&1
}

_clean_archive_source_allowed() {
  local source_path="$1"

  _clean_path_is_within "$source_path" "$(_orchestrator_runs_root)" && return 0
  _clean_path_is_within "$source_path" "$(_orchestrator_worktrees_root)" && return 0
  return 1
}

_clean_archive_dest_allowed() {
  local dest_path="$1"
  _clean_path_is_within "$dest_path" "$ORCHESTRATOR_ROOT/failed-runs"
}

_clean_path_is_within() {
  local path="$1" parent="$2"
  local resolved_path resolved_parent

  resolved_path="$(_path_normalize_abs "$path")"
  resolved_parent="$(_path_normalize_abs "$parent")"
  [[ "$resolved_path" == "$resolved_parent" || "$resolved_path" == "$resolved_parent"/* ]]
}

_clean_stage_archive_copy() {
  local source_path="$1" staged_dest_path="$2" artifact="$3" entry base omitted_tmp='false'

  (
    shopt -s dotglob nullglob
    for entry in "$source_path"/*; do
      base="$(basename "$entry")"
      if [[ "$artifact" == 'run' && "$base" == 'tmp' ]]; then
        omitted_tmp='true'
        continue
      fi
      cp -a "$entry" "$staged_dest_path/"
    done
    if [[ "$omitted_tmp" == 'true' ]]; then
      printf 'g8ldfish clean omitted disposable run tmp artifacts from this archive.\n' > "$staged_dest_path/tmp.omitted.txt"
    fi
  )
}

_clean_omit_archive_tmp_json() {
  local source_path="$1" dest_path="$2" artifact="$3" omitted_path err_file omitted_error

  if [[ "$artifact" != 'run' || ! -d "$source_path/tmp" ]]; then
    jq -n '{ok:true, omitted:false}'
    return 0
  fi

  err_file="$(_g8ldfish_temp_file clean-omit-err)"
  omitted_path="$source_path/tmp"
  if _clean_remove_archive_source "$omitted_path" "$err_file"; then
    rm -f "$err_file" 2>/dev/null || true
    jq -n \
      --arg path "$omitted_path" \
      '{ok:true, omitted:true, path:$path}'
    return 0
  fi

  omitted_error="$(tr '\r\n' ' ' < "$err_file" | sed 's/[[:space:]]\{1,\}/ /g; s/^ //; s/ $//')"
  rm -f "$err_file" 2>/dev/null || true
  jq -n \
    --arg path "$omitted_path" \
    --arg error "$omitted_error" \
    '{ok:false, omitted:true, path:$path, error:$error}'
}

_clean_archive_path_json() {
  local source_path="$1" dest_path="$2" artifact="$3" err_file copy_err_file remove_err_file move_error='' copy_error='' remove_error='' cleanup_count=0
  local staged_dest_path='' finalize_error='' omitted_tmp_json omitted_tmp_path='' tmp_was_omitted='false'

  err_file="$(_g8ldfish_temp_file clean-move-err)"
  copy_err_file="$(_g8ldfish_temp_file clean-copy-err)"
  remove_err_file="$(_g8ldfish_temp_file clean-remove-err)"

  if ! _clean_archive_source_allowed "$source_path" || ! _clean_archive_dest_allowed "$dest_path"; then
    rm -f "$err_file" "$copy_err_file" "$remove_err_file" 2>/dev/null || true
    jq -n \
      --arg artifact "$artifact" \
      --arg source "$source_path" \
      --arg dest "$dest_path" \
      '{ok:false, artifact:$artifact, source:$source, dest:$dest, action:"unsafe_archive_path", error:"Refusing to archive paths outside g8ldfish runtime archive boundaries."}'
    return 0
  fi

  omitted_tmp_json="$(_clean_omit_archive_tmp_json "$source_path" "$dest_path" "$artifact")"
  omitted_tmp_path="$(printf '%s\n' "$omitted_tmp_json" | jq -r '.path // empty')"
  if [[ "$(printf '%s\n' "$omitted_tmp_json" | jq -r '.omitted // false')" == 'true' && "$(printf '%s\n' "$omitted_tmp_json" | jq -r '.ok')" == 'true' ]]; then
    tmp_was_omitted='true'
  fi
  if [[ "$(printf '%s\n' "$omitted_tmp_json" | jq -r '.ok')" == 'true' ]]; then
    if mv "$source_path" "$dest_path" 2>"$err_file"; then
      if [[ "$(printf '%s\n' "$omitted_tmp_json" | jq -r '.omitted // false')" == 'true' ]]; then
        printf 'g8ldfish clean omitted disposable run tmp artifacts from this archive.\n' > "$dest_path/tmp.omitted.txt"
      fi
      rm -f "$err_file" "$copy_err_file" "$remove_err_file" 2>/dev/null || true
      jq -n \
        --arg artifact "$artifact" \
        --arg source "$source_path" \
        --arg dest "$dest_path" \
        --arg omitted_tmp_path "$omitted_tmp_path" \
        '{ok:true, artifact:$artifact, source:$source, dest:$dest, action:"moved", omitted_tmp_path:(if $omitted_tmp_path == "" then null else $omitted_tmp_path end)}'
      return 0
    fi
    move_error="$(tr '\r\n' ' ' < "$err_file" | sed 's/[[:space:]]\{1,\}/ /g; s/^ //; s/ $//')"
  else
    move_error="Could not remove disposable run tmp before archiving. $(printf '%s\n' "$omitted_tmp_json" | jq -r '.error // empty')"
  fi

  if declare -F _cleanup_stale_project_runtime_servers >/dev/null 2>&1; then
    cleanup_count="$(_cleanup_stale_project_runtime_servers)"
    omitted_tmp_json="$(_clean_omit_archive_tmp_json "$source_path" "$dest_path" "$artifact")"
    omitted_tmp_path="$(printf '%s\n' "$omitted_tmp_json" | jq -r '.path // empty')"
    if [[ "$(printf '%s\n' "$omitted_tmp_json" | jq -r '.omitted // false')" == 'true' && "$(printf '%s\n' "$omitted_tmp_json" | jq -r '.ok')" == 'true' ]]; then
      tmp_was_omitted='true'
    fi
    if [[ "$(printf '%s\n' "$omitted_tmp_json" | jq -r '.ok')" == 'true' ]]; then
      : > "$err_file"
      if mv "$source_path" "$dest_path" 2>"$err_file"; then
        if [[ "$(printf '%s\n' "$omitted_tmp_json" | jq -r '.omitted // false')" == 'true' ]]; then
          printf 'g8ldfish clean omitted disposable run tmp artifacts from this archive.\n' > "$dest_path/tmp.omitted.txt"
        fi
        rm -f "$err_file" "$copy_err_file" "$remove_err_file" 2>/dev/null || true
        jq -n \
          --arg artifact "$artifact" \
          --arg source "$source_path" \
          --arg dest "$dest_path" \
          --arg omitted_tmp_path "$omitted_tmp_path" \
          --argjson cleanup_count "$cleanup_count" \
          '{ok:true, artifact:$artifact, source:$source, dest:$dest, action:"moved_after_runtime_cleanup", runtime_cleanup_count:$cleanup_count, omitted_tmp_path:(if $omitted_tmp_path == "" then null else $omitted_tmp_path end)}'
        return 0
      fi
      move_error="$(tr '\r\n' ' ' < "$err_file" | sed 's/[[:space:]]\{1,\}/ /g; s/^ //; s/ $//')"
    else
      move_error="Could not remove disposable run tmp before archiving after runtime cleanup. $(printf '%s\n' "$omitted_tmp_json" | jq -r '.error // empty')"
    fi
  fi

  staged_dest_path="${dest_path}.copying.$$"
  rm -rf "$staged_dest_path" 2>/dev/null || true
  mkdir -p "$staged_dest_path"
  if _clean_stage_archive_copy "$source_path" "$staged_dest_path" "$artifact" 2>"$copy_err_file"; then
    if [[ "$tmp_was_omitted" == 'true' && "$artifact" == 'run' && ! -f "$staged_dest_path/tmp.omitted.txt" ]]; then
      printf 'g8ldfish clean omitted disposable run tmp artifacts from this archive.\n' > "$staged_dest_path/tmp.omitted.txt"
    fi
    omitted_tmp_json="$(_clean_omit_archive_tmp_json "$source_path" "$dest_path" "$artifact")"
    omitted_tmp_path="$(printf '%s\n' "$omitted_tmp_json" | jq -r '.path // empty')"
    if [[ "$(printf '%s\n' "$omitted_tmp_json" | jq -r '.omitted // false')" == 'true' && "$(printf '%s\n' "$omitted_tmp_json" | jq -r '.ok')" == 'true' ]]; then
      tmp_was_omitted='true'
    fi
    if [[ "$(printf '%s\n' "$omitted_tmp_json" | jq -r '.ok')" != 'true' ]]; then
      if mv "$staged_dest_path" "$dest_path" 2>"$err_file"; then
        if _clean_remove_archive_source_except_tmp "$source_path" "$remove_err_file"; then
          rm -f "$err_file" "$copy_err_file" "$remove_err_file" 2>/dev/null || true
          jq -n \
            --arg artifact "$artifact" \
            --arg source "$source_path" \
            --arg dest "$dest_path" \
            --arg move_error "$move_error" \
            --arg retained_tmp_path "$source_path/tmp" \
            --arg omitted_tmp_error "$(printf '%s\n' "$omitted_tmp_json" | jq -r '.error // empty')" \
            --argjson cleanup_count "$cleanup_count" \
            '{ok:true, artifact:$artifact, source:$source, dest:$dest, action:"copied_retained_tmp", move_error:$move_error, runtime_cleanup_count:$cleanup_count, retained_tmp_path:$retained_tmp_path, warning:("Archived non-temp run artifacts but retained disposable run tmp because it could not be moved. " + $omitted_tmp_error)}'
          return 0
        fi
        remove_error="$(tr '\r\n' ' ' < "$remove_err_file" | sed 's/[[:space:]]\{1,\}/ /g; s/^ //; s/ $//')"
        rm -f "$err_file" "$copy_err_file" "$remove_err_file" 2>/dev/null || true
        jq -n \
          --arg artifact "$artifact" \
          --arg source "$source_path" \
          --arg dest "$dest_path" \
          --arg move_error "$move_error" \
          --arg remove_error "$remove_error" \
          --arg retained_tmp_path "$source_path/tmp" \
          --arg omitted_tmp_error "$(printf '%s\n' "$omitted_tmp_json" | jq -r '.error // empty')" \
          --argjson cleanup_count "$cleanup_count" \
          '{ok:false, artifact:$artifact, source:$source, dest:$dest, action:"source_remove_failed", move_error:$move_error, runtime_cleanup_count:$cleanup_count, retained_tmp_path:$retained_tmp_path, error:("Archive copy was published, but source cleanup failed after tmp could not be removed. Tmp move failure: " + $omitted_tmp_error + " Source cleanup: " + $remove_error)}'
        return 0
      fi
      finalize_error="$(tr '\r\n' ' ' < "$err_file" | sed 's/[[:space:]]\{1,\}/ /g; s/^ //; s/ $//')"
      rm -f "$err_file" "$copy_err_file" "$remove_err_file" 2>/dev/null || true
      jq -n \
        --arg artifact "$artifact" \
        --arg source "$source_path" \
        --arg dest "$dest_path" \
        --arg staged_dest "$staged_dest_path" \
        --arg move_error "$move_error" \
        --arg finalize_error "$finalize_error" \
        --arg omitted_tmp_path "$omitted_tmp_path" \
        --arg omitted_tmp_error "$(printf '%s\n' "$omitted_tmp_json" | jq -r '.error // empty')" \
        --argjson cleanup_count "$cleanup_count" \
        '{ok:false, artifact:$artifact, source:$source, dest:$dest, staged_dest:$staged_dest, action:"retained_tmp_finalize_failed", move_error:$move_error, runtime_cleanup_count:$cleanup_count, omitted_tmp_path:$omitted_tmp_path, error:("Could not finalize staged archive copy after run tmp could not be removed. Tmp move failure: " + $omitted_tmp_error + " Finalize: " + $finalize_error)}'
      return 0
    fi
    if mv "$staged_dest_path" "$dest_path" 2>"$err_file"; then
      if _clean_remove_archive_source "$source_path" "$remove_err_file"; then
        rm -f "$err_file" "$copy_err_file" "$remove_err_file" 2>/dev/null || true
        jq -n \
          --arg artifact "$artifact" \
          --arg source "$source_path" \
          --arg dest "$dest_path" \
          --arg move_error "$move_error" \
          --arg omitted_tmp_path "$omitted_tmp_path" \
          --argjson cleanup_count "$cleanup_count" \
          '{ok:true, artifact:$artifact, source:$source, dest:$dest, action:"copied_removed", move_error:$move_error, runtime_cleanup_count:$cleanup_count, omitted_tmp_path:(if $omitted_tmp_path == "" then null else $omitted_tmp_path end)}'
        return 0
      fi
      remove_error="$(tr '\r\n' ' ' < "$remove_err_file" | sed 's/[[:space:]]\{1,\}/ /g; s/^ //; s/ $//')"
      rm -f "$err_file" "$copy_err_file" "$remove_err_file" 2>/dev/null || true
      jq -n \
        --arg artifact "$artifact" \
        --arg source "$source_path" \
        --arg dest "$dest_path" \
        --arg move_error "$move_error" \
        --arg remove_error "$remove_error" \
        --arg omitted_tmp_path "$omitted_tmp_path" \
        --argjson cleanup_count "$cleanup_count" \
        '{ok:false, artifact:$artifact, source:$source, dest:$dest, action:"source_remove_failed", move_error:$move_error, runtime_cleanup_count:$cleanup_count, omitted_tmp_path:(if $omitted_tmp_path == "" then null else $omitted_tmp_path end), error:("Archive copy was published, but source cleanup failed. " + $remove_error)}'
      return 0
    fi
    finalize_error="$(tr '\r\n' ' ' < "$err_file" | sed 's/[[:space:]]\{1,\}/ /g; s/^ //; s/ $//')"
    rm -f "$err_file" "$copy_err_file" "$remove_err_file" 2>/dev/null || true
    jq -n \
      --arg artifact "$artifact" \
      --arg source "$source_path" \
      --arg dest "$dest_path" \
      --arg staged_dest "$staged_dest_path" \
      --arg move_error "$move_error" \
      --arg finalize_error "$finalize_error" \
      --arg omitted_tmp_path "$omitted_tmp_path" \
      --argjson cleanup_count "$cleanup_count" \
      '{ok:false, artifact:$artifact, source:$source, dest:$dest, staged_dest:$staged_dest, action:"copy_finalize_failed", move_error:$move_error, runtime_cleanup_count:$cleanup_count, omitted_tmp_path:(if $omitted_tmp_path == "" then null else $omitted_tmp_path end), error:("Could not finalize staged archive copy. " + $finalize_error)}'
    return 0
  fi

  copy_error="$(tr '\r\n' ' ' < "$copy_err_file" | sed 's/[[:space:]]\{1,\}/ /g; s/^ //; s/ $//')"
  rm -rf "$staged_dest_path" 2>/dev/null || true
  rm -f "$err_file" "$copy_err_file" "$remove_err_file" 2>/dev/null || true
  jq -n \
    --arg artifact "$artifact" \
    --arg source "$source_path" \
    --arg dest "$dest_path" \
    --arg staged_dest "$staged_dest_path" \
    --arg move_error "$move_error" \
    --arg copy_error "$copy_error" \
    --argjson cleanup_count "$cleanup_count" \
    '{ok:false, artifact:$artifact, source:$source, dest:$dest, staged_dest:$staged_dest, action:"move_failed_copy_failed", move_error:$move_error, runtime_cleanup_count:$cleanup_count, error:("Could not move or stage archive path. " + $copy_error)}'
}

# ── Run Archive Assembly ──────────────────────────────────────────────────────
_clean_stage_run_evidence_json() {
  local run_ids_json="$1" archive_base archive_json='[]' run_id archive_dir run_dir staged_dir artifact_json artifacts_json run_ok finalization_state integration_branch integration_owned integration_owned_sha copy_error

  archive_base="$ORCHESTRATOR_ROOT/failed-runs"

  while IFS= read -r run_id; do
    run_id="${run_id//$'\r'/}"
    [[ -n "$run_id" ]] || continue
    run_dir="$(_orchestrator_runs_root)/$run_id"
    [[ -d "$run_dir" || -d "$(_orchestrator_worktrees_root)/$run_id" ]] || continue

    finalization_state="$(_run_finalization_state "$run_id")"
    if ! integration_branch="$(_run_integration_branch_for_id "$run_id")"; then
      [[ -z "$integration_branch" ]] || printf '%s\n' "$integration_branch"
      return 1
    fi
    integration_owned='false'
    integration_owned_sha=''
    if [[ -n "$integration_branch" ]] && _run_integration_branch_ownership_is_valid "$run_id" "$integration_branch"; then
      integration_owned='true'
      integration_owned_sha="$_RUN_INTEGRATION_BRANCH_OWNED_SHA"
    fi
    mkdir -p "$archive_base"
    archive_dir="$archive_base/${run_id}-$(date -u +%Y%m%d-%H%M%S)"
    while [[ -e "$archive_dir" ]]; do
      archive_dir="${archive_dir}x"
    done
    artifacts_json='[]'
    run_ok='true'
    if [[ -d "$run_dir" ]]; then
      staged_dir="${archive_dir}.staging.$$"
      mkdir -p "$staged_dir/run"
      copy_error="$(_g8ldfish_temp_file clean-stage-run)"
      if _clean_stage_archive_copy "$run_dir" "$staged_dir/run" run 2>"$copy_error" && mv "$staged_dir" "$archive_dir"; then
        artifact_json="$(jq -n --arg source "$run_dir" --arg dest "$archive_dir/run" '{ok:true,artifact:"run",source:$source,dest:$dest,action:"staged_copy"}')"
      else
        rm -rf "$staged_dir" 2>/dev/null || true
        artifact_json="$(jq -n --arg source "$run_dir" --arg dest "$archive_dir/run" --arg error "$(tr '\r\n' ' ' < "$copy_error")" '{ok:false,artifact:"run",source:$source,dest:$dest,action:"stage_copy_failed",error:$error}')"
        run_ok='false'
      fi
      rm -f "$copy_error"
      artifacts_json="$(jq -nc --argjson existing "$artifacts_json" --argjson artifact "$artifact_json" '$existing + [$artifact]')"
    else
      artifact_json="$(jq -n --arg source "$run_dir" '{ok:false,artifact:"run",source:$source,error:"Active worktrees exist without active run evidence."}')"
      artifacts_json="$(jq -nc --argjson existing "$artifacts_json" --argjson artifact "$artifact_json" '$existing + [$artifact]')"
      run_ok='false'
    fi
    archive_json="$(printf '%s\n' "$archive_json" | jq -c --arg run_id "$run_id" --arg run_dir "$run_dir" --arg archive_dir "$archive_dir" --arg finalization_state "$finalization_state" --arg integration_branch "$integration_branch" --arg integration_owned_sha "$integration_owned_sha" --argjson integration_owned "$integration_owned" --argjson artifacts "$artifacts_json" --argjson ok "$run_ok" '. + [{ok:$ok, run_id:$run_id, run_dir:$run_dir, archive_dir:$archive_dir, artifacts:$artifacts, cleaned_worktrees:[], finalization_state:$finalization_state, finalized_success:($finalization_state == "finalized"), integration_branch:(if $integration_branch == "" then null else $integration_branch end), integration_branch_owned:$integration_owned, integration_branch_owned_sha:(if $integration_owned_sha == "" then null else $integration_owned_sha end), integration_branch_deleted:false}]')"
  done < <(printf '%s\n' "$run_ids_json" | _jq_text '.[]')

  printf '%s\n' "$archive_json"
}

_clean_finalize_staged_run_artifacts_json() {
  local staged_json="$1" archive_json='[]' entry_json run_id run_dir archive_dir finalization_state integration_branch integration_owned integration_owned_sha integration_deleted cleaned_json artifact_json artifacts_json run_ok remove_error tmp_dir

  while IFS= read -r entry_json; do
    [[ -n "$entry_json" ]] || continue
    run_id="$(printf '%s\n' "$entry_json" | _jq_text '.run_id')"
    run_dir="$(printf '%s\n' "$entry_json" | _jq_text '.run_dir')"
    archive_dir="$(printf '%s\n' "$entry_json" | _jq_text '.archive_dir')"
    finalization_state="$(printf '%s\n' "$entry_json" | _jq_text '.finalization_state')"
    integration_branch="$(printf '%s\n' "$entry_json" | _jq_text '.integration_branch // empty')"
    integration_owned="$(printf '%s\n' "$entry_json" | _jq_text '.integration_branch_owned')"
    integration_owned_sha="$(printf '%s\n' "$entry_json" | _jq_text '.integration_branch_owned_sha // empty')"
    artifacts_json="$(printf '%s\n' "$entry_json" | jq -c '.artifacts')"
    run_ok="$(printf '%s\n' "$entry_json" | _jq_text '.ok')"
    cleaned_json='[]'
    integration_deleted='false'
    if [[ "$run_ok" == 'true' ]]; then
      remove_error="$(_g8ldfish_temp_file clean-finalize-run)"
      if ! _clean_remove_archive_source_except_tmp "$run_dir" "$remove_error"; then
        artifact_json="$(jq -n --arg source "$run_dir" --arg dest "$archive_dir/run" --arg error "$(tr '\r\n' ' ' < "$remove_error")" '{ok:false,artifact:"run_cleanup",source:$source,dest:$dest,action:"source_cleanup_failed",error:$error}')"
        artifacts_json="$(jq -nc --argjson existing "$artifacts_json" --argjson artifact "$artifact_json" '$existing + [$artifact]')"
        run_ok='false'
      fi
      tmp_dir="$run_dir/tmp"
      if [[ "$run_ok" == 'true' && -d "$tmp_dir" ]]; then
        _clean_remove_archive_source "$tmp_dir" "$remove_error" || true
      fi
      rmdir "$run_dir" 2>/dev/null || true
      rm -f "$remove_error"
    fi
    if [[ "$run_ok" == 'true' ]]; then
      cleaned_json="$(_clean_cleanup_run_git_state "$run_id" false)"
    fi
    if [[ "$run_ok" == 'true' && "$finalization_state" == 'unfinished' && "$integration_owned" == 'true' ]] && _branch_exists "$integration_branch"; then
      _delete_abandoned_run_integration_branch "$run_id" "$integration_branch" "$integration_owned" "$integration_owned_sha" || true
      if _branch_exists "$integration_branch"; then
        artifact_json="$(jq -n --arg source "$integration_branch" '{ok:false,artifact:"integration_branch",source:$source,error:"Archived run integration branch could not be deleted safely."}')"
        artifacts_json="$(jq -nc --argjson existing "$artifacts_json" --argjson artifact "$artifact_json" '$existing + [$artifact]')"
        run_ok='false'
      else
        integration_deleted='true'
      fi
    fi
    archive_json="$(printf '%s\n' "$archive_json" | jq -c --arg run_id "$run_id" --arg archive_dir "$archive_dir" --arg finalization_state "$finalization_state" --arg integration_branch "$integration_branch" --argjson integration_owned "$integration_owned" --argjson integration_deleted "$integration_deleted" --argjson cleaned "$cleaned_json" --argjson artifacts "$artifacts_json" --argjson ok "$run_ok" '. + [{ok:$ok, run_id:$run_id, archive_dir:$archive_dir, artifacts:$artifacts, cleaned_worktrees:$cleaned, finalization_state:$finalization_state, finalized_success:($finalization_state == "finalized"), integration_branch:(if $integration_branch == "" then null else $integration_branch end), integration_branch_owned:$integration_owned, integration_branch_deleted:$integration_deleted}]')"
  done < <(printf '%s\n' "$staged_json" | jq -c '.[]?')

  printf '%s\n' "$archive_json"
}

_clean_refresh_staged_run_evidence_json() {
  local staged_json="$1" refreshed_json='[]' entry_json run_dir archive_dir dest_dir refresh_dir previous_dir error_file artifact_json ok

  while IFS= read -r entry_json; do
    [[ -n "$entry_json" ]] || continue
    ok="$(printf '%s\n' "$entry_json" | _jq_text '.ok')"
    if [[ "$ok" == 'true' ]]; then
      run_dir="$(printf '%s\n' "$entry_json" | _jq_text '.run_dir')"
      archive_dir="$(printf '%s\n' "$entry_json" | _jq_text '.archive_dir')"
      dest_dir="$archive_dir/run"
      refresh_dir="$archive_dir/run.refresh.$$"
      previous_dir="$archive_dir/run.previous.$$"
      error_file="$(_g8ldfish_temp_file clean-refresh-run)"
      mkdir -p "$refresh_dir"
      if _clean_stage_archive_copy "$run_dir" "$refresh_dir" run 2>"$error_file" \
        && mv "$dest_dir" "$previous_dir" \
        && mv "$refresh_dir" "$dest_dir"; then
        rm -rf "$previous_dir" 2>/dev/null || true
        artifact_json="$(jq -n --arg source "$run_dir" --arg dest "$dest_dir" '{ok:true,artifact:"run",source:$source,dest:$dest,action:"refreshed_copy"}')"
        entry_json="$(printf '%s\n' "$entry_json" | jq -c --argjson artifact "$artifact_json" '.artifacts=[$artifact]')"
      else
        [[ -d "$dest_dir" ]] || { [[ -d "$previous_dir" ]] && mv "$previous_dir" "$dest_dir" 2>/dev/null || true; }
        rm -rf "$refresh_dir" "$previous_dir" 2>/dev/null || true
        artifact_json="$(jq -n --arg source "$run_dir" --arg dest "$dest_dir" --arg error "$(tr '\r\n' ' ' < "$error_file")" '{ok:false,artifact:"run",source:$source,dest:$dest,action:"refresh_copy_failed",error:$error}')"
        entry_json="$(printf '%s\n' "$entry_json" | jq -c --argjson artifact "$artifact_json" '.ok=false | .artifacts += [$artifact]')"
      fi
      rm -f "$error_file"
    fi
    refreshed_json="$(jq -nc --argjson existing "$refreshed_json" --argjson entry "$entry_json" '$existing + [$entry]')"
  done < <(printf '%s\n' "$staged_json" | jq -c '.[]?')
  printf '%s\n' "$refreshed_json"
}

_clean_archive_run_artifacts() {
  local run_ids_json="$1" staged_json
  staged_json="$(_clean_stage_run_evidence_json "$run_ids_json")" || return 1
  _clean_finalize_staged_run_artifacts_json "$staged_json"
}

_clean_archive_failure_message() {
  local archived_runs_json="$1"
  jq -r '
    [
      .[]?
      | select(.ok == false)
      | .run_id as $run_id
      | .archive_dir as $archive_dir
      | .artifacts[]?
      | select(.ok == false)
      | "run " + $run_id + " " + .artifact + " archive failed: " + (.error // .move_error // "unknown error") + " Source: " + .source + " Archive: " + $archive_dir
    ]
    | if length == 0 then
        "Clean could not archive selected run artifacts."
      else
        "Clean could not fully archive selected run artifacts. " + join(" ")
      end
  ' <<< "$archived_runs_json"
}

_clean_delete_disposable_branches_json() {
  local deleted_json='[]' branch current_branch
  current_branch="$(git -C "$PROJECT_ROOT" branch --show-current 2>/dev/null || true)"
  while IFS= read -r branch; do
    branch="${branch//$'\r'/}"
    [[ -n "$branch" ]] || continue
    [[ "$branch" == "$BASE_BRANCH" || "$branch" == "$current_branch" || "$branch" == "main" ]] && continue
    if [[ "$branch" =~ ^[0-9]+$ || "$branch" == worker/* ]]; then
      if git -C "$PROJECT_ROOT" branch -D "$branch" > /dev/null 2>&1; then
        deleted_json="$(printf '%s\n' "$deleted_json" | jq -c --arg branch "$branch" '. + [$branch]')"
      fi
    fi
  done < <(git -C "$PROJECT_ROOT" for-each-ref --format='%(refname:short)' refs/heads)
  printf '%s\n' "$deleted_json"
}

_clean_ticket_plan_json() {
  local run_ids_json="$1" selected_ticket_ids_json="$2" backlog_mode="$3" scale_enabled="$4"
  local include_scale_ids="$5" include_run_candidates="$6" recovered_ticket_ids_json="${7:-[]}" protected_ticket_ids_json="${8:-[]}"
  local ticket_ids_json="$selected_ticket_ids_json" scale_ids_json candidates_json backlog_ids_json clean_run_id cohort_ids_json scale_validation_output

  if ! cohort_ids_json="$(_clean_ticket_cohort_union_json "$run_ids_json")"; then
    [[ -z "$cohort_ids_json" ]] || printf '%s\n' "$cohort_ids_json"
    return 1
  fi

  if [[ "$include_run_candidates" == 'true' ]]; then
    while IFS= read -r clean_run_id; do
      clean_run_id="${clean_run_id//$'\r'/}"
      [[ -n "$clean_run_id" ]] || continue
      if ! candidates_json="$(_clean_ticket_candidates_json "$clean_run_id")"; then
        [[ -z "$candidates_json" ]] || printf '%s\n' "$candidates_json"
        return 1
      fi
      ticket_ids_json="$(jq -nc --argjson existing "$ticket_ids_json" --argjson candidates "$candidates_json" '$existing + $candidates | unique')"
    done < <(printf '%s\n' "$run_ids_json" | _jq_text '.[]')
  fi

  case "$backlog_mode" in
    all)
      if ! backlog_ids_json="$(_clean_all_backlog_ids_json)"; then
        [[ -z "$backlog_ids_json" ]] || printf '%s\n' "$backlog_ids_json"
        return 1
      fi
      ticket_ids_json="$(jq -nc --argjson existing "$ticket_ids_json" --argjson backlog "$backlog_ids_json" '$existing + $backlog | unique')"
      ;;
    failed|'')
      if ! backlog_ids_json="$(_clean_backlog_failed_ids_json "$run_ids_json")"; then
        [[ -z "$backlog_ids_json" ]] || printf '%s\n' "$backlog_ids_json"
        return 1
      fi
      ticket_ids_json="$(jq -nc --argjson existing "$ticket_ids_json" --argjson backlog "$backlog_ids_json" '$existing + $backlog | unique')"
      ;;
    leave)
      if ! ticket_ids_json="$(_clean_without_backlog_ids_json "$ticket_ids_json")"; then
        [[ -z "$ticket_ids_json" ]] || printf '%s\n' "$ticket_ids_json"
        return 1
      fi
      ;;
    selected)
      ;;
    *)
      _error "Invalid clean backlog mode: $backlog_mode"
      ;;
  esac

  scale_ids_json="$(_clean_timeout_ids_json "$run_ids_json")"
  scale_ids_json="$(jq -nc --argjson scale "$scale_ids_json" --argjson cohort "$cohort_ids_json" '$scale | map(. as $id | select(($cohort | index($id)) != null))')"
  if [[ "$scale_enabled" == 'true' && "$include_scale_ids" == 'true' ]]; then
    ticket_ids_json="$(jq -nc --argjson existing "$ticket_ids_json" --argjson scale "$scale_ids_json" '$existing + $scale | unique')"
  fi
  ticket_ids_json="$(jq -nc --argjson selected "$ticket_ids_json" --argjson recovered "$recovered_ticket_ids_json" '$selected | map(. as $id | select(($recovered | index($id)) == null))')"
  scale_ids_json="$(jq -nc --argjson selected "$scale_ids_json" --argjson recovered "$recovered_ticket_ids_json" '$selected | map(. as $id | select(($recovered | index($id)) == null))')"
  ticket_ids_json="$(jq -nc --argjson selected "$ticket_ids_json" --argjson protected "$protected_ticket_ids_json" '$selected | map(. as $id | select(($protected | index($id)) == null))')"
  scale_ids_json="$(jq -nc --argjson selected "$scale_ids_json" --argjson protected "$protected_ticket_ids_json" '$selected | map(. as $id | select(($protected | index($id)) == null))')"
  if ! scale_validation_output="$(_clean_validate_scale_targets "$ticket_ids_json" "$scale_ids_json" "$scale_enabled")"; then
    [[ -z "$scale_validation_output" ]] || printf '%s\n' "$scale_validation_output"
    return 1
  fi

  jq -nc --argjson ticket_ids "$ticket_ids_json" --argjson scale_ids "$scale_ids_json" '{ticket_ids:$ticket_ids,scale_ids:$scale_ids}'
}

# ── Prep Orchestration ────────────────────────────────────────────────────────
_clean_apply_ticket_plan_json() {
  local run_ids_json="$1" ticket_ids_json="$2" label="$3" scale_enabled="$4" scale_ids_json="$5"
  local ticket_json='[]' ticket_id prepared_ticket_json ticket_prep_error
  local ticket_prep_transaction_file ticket_prep_transaction_json

  ticket_prep_transaction_file="$(_clean_ticket_prep_transaction_file)"
  if [[ "$(printf '%s\n' "$ticket_ids_json" | jq 'length')" -gt 0 ]]; then
    ticket_prep_transaction_json="$(_clean_begin_ticket_prep_transaction_json "$run_ids_json" "$ticket_ids_json" "$label")"
  fi
  while IFS= read -r ticket_id; do
    ticket_id="${ticket_id//$'\r'/}"
    [[ -n "$ticket_id" ]] || continue
    _clean_update_ticket_prep_transaction "$ticket_prep_transaction_file" '.in_flight_ticket_id=$id' "$ticket_id" \
      || _error "Could not record ticket #$ticket_id as in-flight before preparation."
    if ! prepared_ticket_json="$(_clean_prepare_ticket_json "$label" "$ticket_id" "$scale_enabled" "$scale_ids_json")"; then
      ticket_prep_error="$(printf '%s\n' "$prepared_ticket_json" | tr '\r\n' '  ' | sed -e 's/[[:space:]][[:space:]]*/ /g' -e 's/^ //' -e 's/ $//')"
      _clean_abort_ticket_prep "$ticket_prep_transaction_file" \
        "Ticket #$ticket_id preparation failed.${ticket_prep_error:+ Original error: $ticket_prep_error}"
    fi
    ticket_json="$(jq -nc --argjson existing "$ticket_json" --argjson ticket "$prepared_ticket_json" '$existing + [$ticket]')"
    if ! _clean_update_ticket_prep_transaction "$ticket_prep_transaction_file" \
      '.applied_ticket_ids = ((.applied_ticket_ids // []) + [$id] | reduce .[] as $item ([]; if index($item) == null then . + [$item] else . end))
       | .applied_tickets = ((.applied_tickets // []) + [$value])
       | .in_flight_ticket_id=null' "$ticket_id" "$prepared_ticket_json"; then
      _clean_abort_ticket_prep "$ticket_prep_transaction_file" "Could not record ticket #$ticket_id preparation."
    fi
  done < <(printf '%s\n' "$ticket_ids_json" | _jq_text '.[]')
  if [[ -f "$ticket_prep_transaction_file" ]]; then
    if [[ "${G8LDFISH_RETRY_HANDOFF_PENDING:-false}" == 'true' ]]; then
      [[ "${G8LDFISH_RETRY_TARGET_RUN_ID:-}" =~ ^[0-9]{3}$ ]] \
        || _clean_abort_ticket_prep "$ticket_prep_transaction_file" 'Retry handoff is missing a valid target run id.'
      if ! _clean_update_ticket_prep_transaction "$ticket_prep_transaction_file" \
        '.status="prepared_pending_handoff" | .in_flight_ticket_id=null | .target_run_id=$id' \
        "${G8LDFISH_RETRY_TARGET_RUN_ID:-}"; then
        _clean_abort_ticket_prep "$ticket_prep_transaction_file" 'Could not record pending retry handoff.'
      fi
    elif ! _clean_update_ticket_prep_transaction "$ticket_prep_transaction_file" '.status="committed" | .in_flight_ticket_id=null'; then
      _clean_abort_ticket_prep "$ticket_prep_transaction_file" 'Could not commit ticket-preparation transaction.'
    else
      rm -f "$ticket_prep_transaction_file"
    fi
  fi
  while IFS= read -r ticket_id; do
    [[ -n "$ticket_id" ]] || continue
    if ! ( _adapter_operation_post_ticket_comment "$ticket_id" "Approval acknowledged; g8ldfish cleared the awaiting-approval worker hold before rerun." ) >/dev/null 2>&1; then
      _run_verbose_logf 'Ticket #%s was prepared, but its approval-clear comment could not be posted.' "$ticket_id"
    fi
  done < <(printf '%s\n' "$ticket_json" | jq -r '.[]? | select(.actions.approval_pending == "cleared") | .id')
  _clean_log_ticket_prep_summary "$label" "$ticket_json"
  printf '%s\n' "$ticket_json"
}

_clean_prepare_runs_json() {
  local run_ids_json="$1" selected_ticket_ids_json="${2:-[]}" backlog_mode="${3:-failed}" scale_enabled="${4:-false}" delete_branches="${5:-true}" label="${6:-clean}" include_scale_ids="${7:-false}" include_run_candidates="${8:-true}" archive_runs="${9:-true}"
  local protected_ticket_ids_json="${10:-[]}" history_only="${11:-false}" recovered_attempts_json recovered_attempts_count recovered_ticket_ids_json repaired_results_json repaired_results_count ticket_ids_json scale_ids_json stopped_processes_json
  local registered_processes_json registered_processes_count stale_processes_json unregistered_processes_json unregistered_processes_count total_stopped_processes_count
  local staged_runs_json='[]' archived_runs_json archive_failure_count archived_run_count deleted_branches_json ticket_json='[]' clean_run_id
  local archived_worktrees_json archived_worktrees_count runtime_stop_failed_count deleted_branches_count archive_summary_label branch_summary_label
  local preflight_plan_json final_plan_json

  # Retry validates ticket preparation before stopping live work. Public clean
  # selects history-only mode and bypasses every ticket mutation path.
  if [[ "$history_only" == 'true' ]]; then
    preflight_plan_json='{"ticket_ids":[],"scale_ids":[]}'
  else
    if ! preflight_plan_json="$(_clean_ticket_plan_json "$run_ids_json" "$selected_ticket_ids_json" "$backlog_mode" "$scale_enabled" "$include_scale_ids" "$include_run_candidates" '[]' "$protected_ticket_ids_json")"; then
      [[ -z "$preflight_plan_json" ]] || printf '%s\n' "$preflight_plan_json"
      return 1
    fi
  fi

  # Stop live work first, but preserve stale process records until recovery has
  # consumed their exact worker-repository identity. This keeps quiescence
  # failures non-mutating while still allowing completed stale work to survive.
  registered_processes_json="$(_clean_stop_run_processes_json "$run_ids_json" true)"
  unregistered_processes_json="$(_runtime_cleanup_unregistered_processes_json "$run_ids_json")"
  stopped_processes_json="$(jq -nc \
    --argjson registered "$registered_processes_json" \
    --argjson unregistered "$unregistered_processes_json" \
    '$registered + $unregistered')"
  runtime_stop_failed_count="$(printf '%s\n' "$stopped_processes_json" | jq '[.[]? | select(.action == "stop_failed")] | length')"
  [[ "$runtime_stop_failed_count" -eq 0 ]] \
    || _error "Cleanup could not stop $runtime_stop_failed_count g8ldfish runtime process(es); ticket state was not changed."

  if [[ "$history_only" == 'true' ]]; then
    recovered_attempts_json='[]'
  elif ! recovered_attempts_json="$(_stale_attempt_recover_runs_json "$run_ids_json" "$protected_ticket_ids_json")"; then
    [[ -z "$recovered_attempts_json" ]] || printf '%s\n' "$recovered_attempts_json"
    return 1
  fi

  if [[ "$(printf '%s\n' "$recovered_attempts_json" | jq '[.[]? | select(.status == "error")] | length')" -gt 0 ]]; then
    printf '%s\n' "$recovered_attempts_json"
    return 1
  fi

  stale_processes_json="$(_clean_stop_run_processes_json "$run_ids_json")"
  registered_processes_json="$(jq -nc \
    --argjson initial "$registered_processes_json" \
    --argjson stale "$stale_processes_json" \
    '$initial + $stale')"
  registered_processes_count="$(printf '%s\n' "$registered_processes_json" | jq '[.[]? | select(.action == "terminated" or .action == "killed" or .action == "stale_record_removed" or .action == "reused_record_removed" or .action == "not_live")] | length')"
  unregistered_processes_count="$(printf '%s\n' "$unregistered_processes_json" | jq '[.[]? | select(.action == "terminated" or .action == "killed")] | length')"
  _run_verbose_logf 'Stopped %s registered process record(s).' "$registered_processes_count"
  _run_verbose_logf 'Stopped %s unregistered g8ldfish runtime process(es).' "$unregistered_processes_count"
  stopped_processes_json="$(jq -nc \
    --argjson registered "$registered_processes_json" \
    --argjson unregistered "$unregistered_processes_json" \
    '$registered + $unregistered')"
  total_stopped_processes_count=$((registered_processes_count + unregistered_processes_count))

  if [[ "$archive_runs" == 'true' ]]; then
    if ! staged_runs_json="$(_clean_stage_run_evidence_json "$run_ids_json")"; then
      [[ -z "$staged_runs_json" ]] || printf '%s\n' "$staged_runs_json"
      return 1
    fi
    archive_failure_count="$(printf '%s\n' "$staged_runs_json" | jq '[.[]? | select(.ok == false)] | length')"
    if [[ "$archive_failure_count" -gt 0 ]]; then
      _error "$(_clean_archive_failure_message "$staged_runs_json")"
    fi
  fi

  if [[ "$history_only" == 'true' ]]; then
    recovered_ticket_ids_json='[]'
    repaired_results_json='[]'
    recovered_attempts_count=0
    repaired_results_count=0
  fi
  recovered_attempts_count="$(printf '%s\n' "$recovered_attempts_json" | jq '[.[]? | select(.status == "recovered")] | length')"
  recovered_ticket_ids_json="$(printf '%s\n' "$recovered_attempts_json" | jq -c '[.[]? | select(.status == "recovered") | .ticket_id] | unique')"
  if [[ "$recovered_attempts_count" -gt 0 ]]; then
    _run_logf 'Recovered %s stale completed worker attempt(s) before prep.' "$recovered_attempts_count"
  fi

  if [[ "$history_only" != 'true' ]] && ! repaired_results_json="$(_clean_repair_missing_result_files "$run_ids_json")"; then
    [[ -z "$repaired_results_json" ]] || printf '%s\n' "$repaired_results_json"
    return 1
  fi
  repaired_results_count="$(printf '%s\n' "$repaired_results_json" | jq 'length')"
  if [[ "$repaired_results_count" -gt 0 ]]; then
    _run_logf 'Repaired %s missing worker result file(s) before prep.' "$repaired_results_count"
  fi

  if [[ "$archive_runs" == 'true' ]]; then
    staged_runs_json="$(_clean_refresh_staged_run_evidence_json "$staged_runs_json")"
    archive_failure_count="$(printf '%s\n' "$staged_runs_json" | jq '[.[]? | select(.ok == false)] | length')"
    if [[ "$archive_failure_count" -gt 0 ]]; then
      _error "$(_clean_archive_failure_message "$staged_runs_json")"
    fi
  fi

  if [[ "$history_only" == 'true' ]]; then
    final_plan_json='{"ticket_ids":[],"scale_ids":[]}'
  else
    final_plan_json="$(_clean_ticket_plan_json "$run_ids_json" "$selected_ticket_ids_json" "$backlog_mode" "$scale_enabled" "$include_scale_ids" "$include_run_candidates" "$recovered_ticket_ids_json" "$protected_ticket_ids_json")" || return 1
  fi
  ticket_ids_json="$(printf '%s\n' "$final_plan_json" | jq -c '.ticket_ids')"
  scale_ids_json="$(printf '%s\n' "$final_plan_json" | jq -c '.scale_ids')"

  if [[ "$archive_runs" == 'true' ]]; then
    archived_runs_json="$(_clean_finalize_staged_run_artifacts_json "$staged_runs_json")"
    archive_failure_count="$(printf '%s\n' "$archived_runs_json" | jq '[.[]? | select(.ok == false)] | length')"
    if [[ "$archive_failure_count" -gt 0 ]]; then
      _error "$(_clean_archive_failure_message "$archived_runs_json")"
    fi
    archived_run_count="$(printf '%s\n' "$archived_runs_json" | jq '[.[]? | select(.ok == true)] | length')"
    archive_summary_label='archived'
  else
    archived_runs_json='[]'
    archived_run_count=0
    archive_summary_label='skipped'
  fi
  _run_verbose_logf 'Archived %s run artifact set(s).' "$archived_run_count"

  # Retry changes ticket state only after its selected evidence is durable.
  if [[ "$history_only" != 'true' ]] && ! ticket_json="$(_clean_apply_ticket_plan_json "$run_ids_json" "$ticket_ids_json" "$label" "$scale_enabled" "$scale_ids_json")"; then
    [[ -z "$ticket_json" ]] || printf '%s\n' "$ticket_json"
    return 1
  fi

  if [[ "$delete_branches" == 'true' ]]; then
    deleted_branches_json="$(jq -nc --argjson archived "$archived_runs_json" '[($archived[]? | select(.integration_branch_deleted == true) | .integration_branch), ($archived[]?.cleaned_worktrees[]? | select(.branch_deleted == true) | .branch)] | map(select(. != null and . != "")) | unique')"
    deleted_branches_count="$(printf '%s\n' "$deleted_branches_json" | jq 'length')"
    branch_summary_label='deleted'
    _run_verbose_logf 'Deleted %s disposable branch(es).' "$deleted_branches_count"
  else
    deleted_branches_json='[]'
    deleted_branches_count=0
    branch_summary_label='skipped'
  fi
  _clean_log_cleanup_summary "$registered_processes_count" "$unregistered_processes_count" "$archived_run_count" "$deleted_branches_count" "$archive_summary_label" "$branch_summary_label"

  archived_worktrees_json="$(printf '%s\n' "$archived_runs_json" | jq -c '[.[]?.cleaned_worktrees[]?]')"
  archived_worktrees_count="$(printf '%s\n' "$archived_worktrees_json" | jq 'length')"
  jq -n \
    --argjson run_ids "$run_ids_json" \
    --argjson tickets "$ticket_json" \
    --argjson recovered_attempts "$recovered_attempts_json" \
    --argjson repaired_results "$repaired_results_json" \
    --argjson stopped_processes "$stopped_processes_json" \
    --argjson total_stopped_processes_count "$total_stopped_processes_count" \
    --argjson registered_processes_count "$registered_processes_count" \
    --argjson unregistered_processes_count "$unregistered_processes_count" \
    --argjson runtime_stop_failed_count "$runtime_stop_failed_count" \
    --argjson archived_runs "$archived_runs_json" \
    --argjson archived_worktrees "$archived_worktrees_json" \
    --argjson archived_worktrees_count "$archived_worktrees_count" \
    --argjson deleted_branches "$deleted_branches_json" \
    --argjson timeout_scale_ticket_ids "$scale_ids_json" \
    '{
      run_ids: $run_ids,
      tickets: $tickets,
      actions: {
        recovered_attempts: $recovered_attempts,
        recovered_attempts_count: ([ $recovered_attempts[]? | select(.status == "recovered") ] | length),
        repaired_results: $repaired_results,
        repaired_results_count: ($repaired_results | length),
        stopped_processes: $stopped_processes,
        stopped_processes_count: $total_stopped_processes_count,
        registered_processes_count: $registered_processes_count,
        unregistered_processes_count: $unregistered_processes_count,
        runtime_stop_failed_count: $runtime_stop_failed_count,
        archived_runs: $archived_runs,
        archived_runs_count: ([ $archived_runs[]? | select(.ok == true) ] | length),
        archived_worktrees: $archived_worktrees,
        archived_worktrees_count: $archived_worktrees_count,
        deleted_branches: $deleted_branches,
        timeout_scale_ticket_ids: $timeout_scale_ticket_ids
      }
    }'
}

_clean_prepare_all_runs_json() {
  local backlog_mode="${1:-failed}" scale_enabled="${2:-false}" run_ids_json="${3:-$(_clean_all_run_ids_json)}" protected_ticket_ids_json="${4:-[]}"
  _clean_prepare_runs_json "$run_ids_json" '[]' "$backlog_mode" "$scale_enabled" true clean true true true "$protected_ticket_ids_json"
}

_clean_prepare_retry_runs_json() {
  local run_ids_json="$1" ticket_ids_json="$2" backlog_mode="${3:-failed}" scale_enabled="${4:-false}" label="${5:-retry}"
  _clean_prepare_runs_json "$run_ids_json" "$ticket_ids_json" "$backlog_mode" "$scale_enabled" false "$label" false false false
}
