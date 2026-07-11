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
    jq -c '[.ticket_ids[]? | tostring] | unique' "$cohort_file"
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

_clean_unfinished_ticket_cohort_ids_json() {
  local run_id="$1" run_dir summary_file state_file result_file result_id
  local cohort_ids_json completed_ids_json='[]' found_ids_json

  if ! cohort_ids_json="$(_clean_ticket_cohort_ids_json "$run_id")"; then
    [[ -z "$cohort_ids_json" ]] || printf '%s\n' "$cohort_ids_json"
    return 1
  fi
  run_dir="$(_orchestrator_runs_root)/$run_id"
  summary_file="$(_run_summary_file_for_id "$run_id")"
  if [[ -f "$summary_file" ]] && jq -e 'type == "object"' "$summary_file" > /dev/null 2>&1; then
    found_ids_json="$(jq -c '[.processed[]? | tostring]' "$summary_file")"
    completed_ids_json="$(jq -nc --argjson current "$completed_ids_json" --argjson found "$found_ids_json" '$current + $found | unique')"
  fi
  state_file="$run_dir/state.json"
  if [[ -f "$state_file" ]] && jq -e 'type == "object"' "$state_file" > /dev/null 2>&1; then
    found_ids_json="$(jq -c '[(.tickets // {}) | to_entries[]? | select(.value.phase == "completed" or .value.next_action == "integrated") | .key | tostring]' "$state_file")"
    completed_ids_json="$(jq -nc --argjson current "$completed_ids_json" --argjson found "$found_ids_json" '$current + $found | unique')"
  fi
  for result_file in "$run_dir"/results/*.json; do
    [[ -f "$result_file" ]] || continue
    [[ -n "$(_jq_text '.integrated_commit_sha // empty' "$result_file" 2>/dev/null || true)" ]] || continue
    result_id="$(_jq_text '(.id // .ticket_id // empty) | tostring' "$result_file" 2>/dev/null || true)"
    [[ -n "$result_id" ]] || continue
    completed_ids_json="$(printf '%s\n' "$completed_ids_json" | jq -c --arg id "$result_id" 'if index($id) then . else . + [$id] end')"
  done
  jq -nc --argjson cohort "$cohort_ids_json" --argjson completed "$completed_ids_json" \
    '$cohort | map(. as $id | select(($completed | index($id)) == null))'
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
    '$summary + $state + $in_progress + $approval | unique | map(. as $id | select(($cohort | index($id)) != null))'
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
  local run_ids_json="$1" failed_ids_json='[]' run_id failure_ids_json
  local backlog_status all_tickets_json summary_failed_ids_json
  while IFS= read -r run_id; do
    [[ -n "$run_id" ]] || continue
    summary_failed_ids_json="$(_clean_summary_failed_ids_json "$run_id")"
    failed_ids_json="$(jq -nc --argjson a "$failed_ids_json" --argjson b "$summary_failed_ids_json" '$a + $b | unique')"
  done < <(printf '%s\n' "$run_ids_json" | _jq_text '.[]')
  failure_ids_json="$(_clean_ids_from_failure_counts_json)"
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
    _adapter_operation_post_ticket_comment "$ticket_id" "Approval acknowledged; g8ldfish cleared the awaiting-approval worker hold before rerun."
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
    'Cleanup checked process/artifact state: %s registered process record(s), %s unregistered runtime process(es), run artifact archive: %s (%s), reset branch cleanup: %s (%s).' \
    "$registered_count" \
    "$unregistered_count" \
    "$archive_state" \
    "$archived_count" \
    "$branch_state" \
    "$deleted_branches_count"
}

# ── Startup And Process Cleanup ───────────────────────────────────────────────
_clean_safe_startup_cleanup() {
  local stale_process_records_count="${1:-0}" stale_command_locks_count="${2:-0}"
  local runtime_cleanup_count

  git -C "$PROJECT_ROOT" worktree prune > /dev/null 2>&1 || true
  _cleanup_finalized_git_state
  runtime_cleanup_count="$(_cleanup_stale_project_runtime_servers)"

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
  local run_id="$1" run_worktrees_dir worktree role branch cleaned_json='[]'
  local integration_branch

  run_worktrees_dir="$(_orchestrator_worktrees_root)/$run_id"
  if [[ -d "$run_worktrees_dir" ]]; then
    while IFS= read -r worktree; do
      [[ -n "$worktree" ]] || continue
      if [[ "$(basename "$worktree")" == integration* ]]; then
        role='integration'
      else
        role='worker'
      fi
      branch="$(_worktree_branch_from_path "$worktree" 2>/dev/null || true)"
      _delete_worktree_directory "$worktree"
      _delete_branch_if_allowed "$branch"
      cleaned_json="$(printf '%s\n' "$cleaned_json" | jq -c --arg path "$worktree" --arg role "$role" --arg branch "$branch" '. + [{path:$path, role:$role, branch:(if $branch == "" then null else $branch end)}]')"
    done < <(find "$run_worktrees_dir" -mindepth 1 -maxdepth 1 -type d | sort)
    rmdir "$run_worktrees_dir" 2>/dev/null || true
  fi

  integration_branch="$(_integration_branch_name "$run_id")"
  _delete_branch_if_allowed "$integration_branch"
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

_clean_stop_process_term_seconds() {
  if _timeout_is_positive_integer "${RESET_PROCESS_TERM:-}"; then
    printf '%s\n' "$RESET_PROCESS_TERM"
    return 0
  fi
  printf '5\n'
}

_clean_stop_registered_process_file_json() {
  local record_file="$1" pid run_id agent_id phase process_status output_file command action live term_deadline

  pid="$(jq -r '.pid // empty' "$record_file" 2>/dev/null || true)"
  run_id="$(jq -r '.run_id // empty' "$record_file" 2>/dev/null || true)"
  agent_id="$(jq -r '.agent_id // empty' "$record_file" 2>/dev/null || true)"
  phase="$(jq -r '.phase // empty' "$record_file" 2>/dev/null || true)"
  process_status="$(jq -r '.process_status // empty' "$record_file" 2>/dev/null || true)"
  output_file="$(jq -r '.output_file // empty' "$record_file" 2>/dev/null || true)"
  command="$(jq -r '.command // empty' "$record_file" 2>/dev/null || true)"
  action='stale_record_removed'
  live='false'

  if [[ "$process_status" != 'agent_exited' && "$pid" =~ ^[0-9]+$ ]] && kill -0 "$pid" >/dev/null 2>&1; then
    live='true'
    action='terminated'
    _signal_pid_tree "$pid" TERM
    term_deadline=$(( $(date +%s) + $(_clean_stop_process_term_seconds) ))
    if ! _wait_for_background_command "$pid" "$term_deadline"; then
      _signal_pid_tree "$pid" KILL
      action='killed'
    fi
  fi

  rm -f "$record_file" 2>/dev/null || true

  jq -n \
    --arg pid "$pid" \
    --arg run_id "$run_id" \
    --arg agent_id "$agent_id" \
    --arg phase "$phase" \
    --arg output_file "$output_file" \
    --arg command "$command" \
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
      match_reason: null,
      output_file: (if $output_file == "" then null else $output_file end),
      live: $live,
      action: $action
    }'
}

_clean_stop_run_processes_json() {
  local run_ids_json="$1" registry_root stopped_json='[]' record_file run_id stopped_one_json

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
    stopped_one_json="$(_clean_stop_registered_process_file_json "$record_file")"
    stopped_json="$(jq -nc --argjson existing "$stopped_json" --argjson stopped "$stopped_one_json" '$existing + [$stopped]')"
  done < <(find "$registry_root" -type f -name '*.json' | sort)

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
_clean_archive_run_artifacts() {
  local run_ids_json="$1" archive_base archive_json='[]' run_id archive_dir run_dir worktrees_dir cleaned_json artifact_json artifacts_json run_ok

  archive_base="$ORCHESTRATOR_ROOT/failed-runs"
  mkdir -p "$archive_base"

  while IFS= read -r run_id; do
    run_id="${run_id//$'\r'/}"
    [[ -n "$run_id" ]] || continue
    run_dir="$(_orchestrator_runs_root)/$run_id"
    worktrees_dir="$(_orchestrator_worktrees_root)/$run_id"
    [[ -d "$run_dir" || -d "$worktrees_dir" ]] || continue

    cleaned_json="$(_clean_cleanup_run_git_state "$run_id")"
    archive_dir="$archive_base/${run_id}-$(date -u +%Y%m%d-%H%M%S)"
    while [[ -e "$archive_dir" ]]; do
      archive_dir="${archive_dir}x"
    done
    mkdir -p "$archive_dir"
    artifacts_json='[]'
    run_ok='true'
    if [[ -d "$run_dir" ]]; then
      artifact_json="$(_clean_archive_path_json "$run_dir" "$archive_dir/run" "run")"
      artifacts_json="$(jq -nc --argjson existing "$artifacts_json" --argjson artifact "$artifact_json" '$existing + [$artifact]')"
      [[ "$(jq -r '.ok' <<< "$artifact_json")" == 'true' ]] || run_ok='false'
    fi
    if [[ -d "$worktrees_dir" ]]; then
      artifact_json="$(_clean_archive_path_json "$worktrees_dir" "$archive_dir/worktrees" "worktrees")"
      artifacts_json="$(jq -nc --argjson existing "$artifacts_json" --argjson artifact "$artifact_json" '$existing + [$artifact]')"
      [[ "$(jq -r '.ok' <<< "$artifact_json")" == 'true' ]] || run_ok='false'
    fi
    archive_json="$(printf '%s\n' "$archive_json" | jq -c --arg run_id "$run_id" --arg archive_dir "$archive_dir" --argjson cleaned "$cleaned_json" --argjson artifacts "$artifacts_json" --argjson ok "$run_ok" '. + [{ok:$ok, run_id:$run_id, archive_dir:$archive_dir, artifacts:$artifacts, cleaned_worktrees:$cleaned}]')"
  done < <(printf '%s\n' "$run_ids_json" | _jq_text '.[]')

  printf '%s\n' "$archive_json"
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

_clean_delete_reset_branches_json() {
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

# ── Prep Orchestration ────────────────────────────────────────────────────────
_clean_prepare_runs_json() {
  local run_ids_json="$1" selected_ticket_ids_json="${2:-[]}" backlog_mode="${3:-failed}" scale_enabled="${4:-false}" delete_branches="${5:-true}" label="${6:-clean}" include_scale_ids="${7:-false}" include_run_candidates="${8:-true}" archive_runs="${9:-true}"
  local recovered_attempts_json recovered_attempts_count recovered_ticket_ids_json repaired_results_json repaired_results_count ticket_ids_json scale_ids_json stopped_processes_json
  local registered_processes_json registered_processes_count unregistered_processes_json unregistered_processes_count total_stopped_processes_count
  local archived_runs_json archive_failure_count archived_run_count deleted_branches_json ticket_json='[]' ticket_id clean_run_id
  local archived_worktrees_json archived_worktrees_count candidates_json backlog_ids_json prepared_ticket_json runtime_stop_failed_count deleted_branches_count archive_summary_label branch_summary_label

  if [[ -n "${CLEAN_PREP_RECOVERED_ATTEMPTS_JSON+x}" ]]; then
    recovered_attempts_json="$CLEAN_PREP_RECOVERED_ATTEMPTS_JSON"
    printf '%s\n' "$recovered_attempts_json" | jq -e 'type == "array"' > /dev/null 2>&1 \
      || _error 'Retry supplied invalid preflight stale-recovery evidence.'
  else
    if ! recovered_attempts_json="$(_stale_attempt_recover_runs_json "$run_ids_json")"; then
      [[ -z "$recovered_attempts_json" ]] || printf '%s\n' "$recovered_attempts_json"
      return 1
    fi
  fi
  recovered_attempts_count="$(printf '%s\n' "$recovered_attempts_json" | jq '[.[]? | select(.status == "recovered")] | length')"
  recovered_ticket_ids_json="$(printf '%s\n' "$recovered_attempts_json" | jq -c '[.[]? | select(.status == "recovered") | .ticket_id] | unique')"
  if [[ "$recovered_attempts_count" -gt 0 ]]; then
    _run_logf 'Recovered %s stale completed worker attempt(s) before prep.' "$recovered_attempts_count"
  fi

  if ! repaired_results_json="$(_clean_repair_missing_result_files "$run_ids_json")"; then
    [[ -z "$repaired_results_json" ]] || printf '%s\n' "$repaired_results_json"
    return 1
  fi
  repaired_results_count="$(printf '%s\n' "$repaired_results_json" | jq 'length')"
  if [[ "$repaired_results_count" -gt 0 ]]; then
    _run_logf 'Repaired %s missing worker result file(s) before prep.' "$repaired_results_count"
  fi

  ticket_ids_json="$selected_ticket_ids_json"
  if [[ "$include_run_candidates" == 'true' ]]; then
    while IFS= read -r clean_run_id; do
      clean_run_id="${clean_run_id//$'\r'/}"
      [[ -n "$clean_run_id" ]] || continue
      if ! candidates_json="$(_clean_ticket_candidates_json "$clean_run_id")"; then
        [[ -z "$candidates_json" ]] || printf '%s\n' "$candidates_json"
        return 1
      fi
      ticket_ids_json="$(jq -nc \
        --argjson existing "$ticket_ids_json" \
        --argjson candidates "$candidates_json" \
        '$existing + $candidates | unique')"
    done < <(printf '%s\n' "$run_ids_json" | _jq_text '.[]')
  fi

  case "$backlog_mode" in
    all)
      if ! backlog_ids_json="$(_clean_all_backlog_ids_json)"; then
        [[ -z "$backlog_ids_json" ]] || printf '%s\n' "$backlog_ids_json"
        return 1
      fi
      ticket_ids_json="$(jq -nc \
        --argjson existing "$ticket_ids_json" \
        --argjson backlog "$backlog_ids_json" \
        '$existing + $backlog | unique')"
      ;;
    failed|'')
      if ! backlog_ids_json="$(_clean_backlog_failed_ids_json "$run_ids_json")"; then
        [[ -z "$backlog_ids_json" ]] || printf '%s\n' "$backlog_ids_json"
        return 1
      fi
      ticket_ids_json="$(jq -nc \
        --argjson existing "$ticket_ids_json" \
        --argjson backlog "$backlog_ids_json" \
        '$existing + $backlog | unique')"
      ;;
    leave)
      if ! ticket_ids_json="$(_clean_without_backlog_ids_json "$ticket_ids_json")"; then
        [[ -z "$ticket_ids_json" ]] || printf '%s\n' "$ticket_ids_json"
        return 1
      fi
      ;;
    selected)
      # The caller already resolved the exact ticket cohort. Cleanup may span
      # more runs than ticket preparation, so do not widen or filter it here.
      ;;
    *)
      _error "Invalid clean backlog mode: $backlog_mode"
      ;;
  esac

  scale_ids_json="$(_clean_timeout_ids_json "$run_ids_json")"
  if [[ "$scale_enabled" == 'true' && "$include_scale_ids" == 'true' ]]; then
    ticket_ids_json="$(jq -nc \
      --argjson existing "$ticket_ids_json" \
      --argjson scale "$scale_ids_json" \
      '$existing + $scale | unique')"
  fi
  ticket_ids_json="$(jq -nc --argjson selected "$ticket_ids_json" --argjson recovered "$recovered_ticket_ids_json" '$selected | map(. as $id | select(($recovered | index($id)) == null))')"
  scale_ids_json="$(jq -nc --argjson selected "$scale_ids_json" --argjson recovered "$recovered_ticket_ids_json" '$selected | map(. as $id | select(($recovered | index($id)) == null))')"
  _clean_validate_scale_targets "$ticket_ids_json" "$scale_ids_json" "$scale_enabled" || return 1

  while IFS= read -r ticket_id; do
    ticket_id="${ticket_id//$'\r'/}"
    [[ -n "$ticket_id" ]] || continue
    if ! prepared_ticket_json="$(_clean_prepare_ticket_json "$label" "$ticket_id" "$scale_enabled" "$scale_ids_json")"; then
      [[ -z "$prepared_ticket_json" ]] || printf '%s\n' "$prepared_ticket_json"
      return 1
    fi
    ticket_json="$(jq -nc \
      --argjson existing "$ticket_json" \
      --argjson ticket "$prepared_ticket_json" \
      '$existing + [$ticket]')"
  done < <(printf '%s\n' "$ticket_ids_json" | _jq_text '.[]')
  _clean_log_ticket_prep_summary "$label" "$ticket_json"

  registered_processes_json="$(_clean_stop_run_processes_json "$run_ids_json")"
  registered_processes_count="$(printf '%s\n' "$registered_processes_json" | jq '[.[]? | select(.action == "terminated" or .action == "killed" or .action == "stale_record_removed" or .action == "not_live")] | length')"
  _run_verbose_logf 'Stopped %s registered process record(s).' "$registered_processes_count"

  unregistered_processes_json="$(_runtime_cleanup_unregistered_processes_json "$run_ids_json")"
  unregistered_processes_count="$(printf '%s\n' "$unregistered_processes_json" | jq '[.[]? | select(.action == "terminated" or .action == "killed")] | length')"
  _run_verbose_logf 'Stopped %s unregistered g8ldfish runtime process(es).' "$unregistered_processes_count"
  stopped_processes_json="$(jq -nc \
    --argjson registered "$registered_processes_json" \
    --argjson unregistered "$unregistered_processes_json" \
    '$registered + $unregistered')"
  total_stopped_processes_count=$((registered_processes_count + unregistered_processes_count))

  if [[ "$archive_runs" == 'true' ]]; then
    archived_runs_json="$(_clean_archive_run_artifacts "$run_ids_json")"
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

  if [[ "$delete_branches" == 'true' ]]; then
    deleted_branches_json="$(_clean_delete_reset_branches_json)"
    deleted_branches_count="$(printf '%s\n' "$deleted_branches_json" | jq 'length')"
    branch_summary_label='deleted'
    _run_verbose_logf 'Deleted %s reset branch(es).' "$deleted_branches_count"
  else
    deleted_branches_json='[]'
    deleted_branches_count=0
    branch_summary_label='skipped'
  fi
  _clean_log_cleanup_summary "$registered_processes_count" "$unregistered_processes_count" "$archived_run_count" "$deleted_branches_count" "$archive_summary_label" "$branch_summary_label"

  archived_worktrees_json="$(printf '%s\n' "$archived_runs_json" | jq -c '[.[]?.cleaned_worktrees[]?]')"
  archived_worktrees_count="$(printf '%s\n' "$archived_worktrees_json" | jq 'length')"
  runtime_stop_failed_count="$(printf '%s\n' "$stopped_processes_json" | jq '[.[]? | select(.action == "stop_failed")] | length')"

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
  local backlog_mode="${1:-failed}" scale_enabled="${2:-false}"
  _clean_prepare_runs_json "$(_clean_all_run_ids_json)" '[]' "$backlog_mode" "$scale_enabled" true clean true true
}

_clean_prepare_retry_runs_json() {
  local run_ids_json="$1" ticket_ids_json="$2" backlog_mode="${3:-failed}" scale_enabled="${4:-false}" delete_branches="${5:-false}" label="${6:-retry}"
  local archive_runs='false'
  [[ "$delete_branches" == 'true' ]] && archive_runs='true'
  _clean_prepare_runs_json "$run_ids_json" "$ticket_ids_json" "$backlog_mode" "$scale_enabled" "$delete_branches" "$label" false false "$archive_runs"
}
