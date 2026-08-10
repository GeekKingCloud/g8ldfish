#!/usr/bin/env bash
# rerun_prep.sh — Destructive full-cohort restoration for fresh runs

# Rerun is intentionally stricter than retry. Retry may conservatively infer
# unfinished work, while rerun restores ticket state and therefore requires
# the source run's authoritative immutable cohort snapshot.

# ── Source And Selection Validation ──────────────────────────────────────────
_rerun_run_selector() {
  local selector="${1:-}"

  if [[ "$selector" == 'latest' ]]; then
    selector="$(_latest_run_id)"
  fi
  [[ "$selector" =~ ^[0-9]+$ ]] || _error "Invalid rerun run id: $selector"
  printf '%03d\n' "$((10#$selector))"
}

_rerun_source_snapshot_json() {
  local run_id="$1" cohort_file

  cohort_file="$(_run_ticket_cohort_file_for_id "$run_id")"
  [[ -f "$cohort_file" ]] \
    || _error "Run $run_id has no authoritative ticket cohort snapshot and cannot be replayed safely."
  _run_ticket_cohort_file_is_valid "$cohort_file" "$run_id" \
    || _error "Run $run_id has an invalid ticket cohort snapshot and cannot be replayed safely."
  jq -e '(.ticket_ids | length) > 0' "$cohort_file" > /dev/null 2>&1 \
    || _error "Run $run_id has an empty ticket cohort snapshot and cannot be replayed safely."
  jq -c '.' "$cohort_file"
}

_rerun_selected_ids_json() {
  local cohort_json="$1" tickets_csv="${2:-}" selected_json out_of_cohort_json

  if [[ -z "$tickets_csv" ]]; then
    printf '%s\n' "$cohort_json" | jq -c '.ticket_ids'
    return 0
  fi
  selected_json="$(jq -nc --arg tickets "$tickets_csv" '
    ($tickets | split(",") | map(gsub("^ +| +$"; ""))) as $ids
    | if ($ids | length) == 0 or any($ids[]; length == 0) then error("empty") else $ids end
    | reduce .[] as $id ([]; if index($id) then . else . + [$id] end)
  ' 2>/dev/null)" \
    || _error '--tickets requires a non-empty comma-separated ticket id list.'
  if ! printf '%s\n' "$selected_json" | jq -e '
    all(.[]; type == "string" and test("^[A-Za-z0-9][A-Za-z0-9._-]{0,79}$"))
  ' > /dev/null 2>&1; then
    _error 'Rerun ticket ids must use only letters, numbers, dots, underscores, and hyphens.'
  fi
  out_of_cohort_json="$(jq -nc \
    --argjson selected "$selected_json" \
    --argjson cohort "$(printf '%s\n' "$cohort_json" | jq -c '.ticket_ids')" \
    '$selected | map(. as $id | select(($cohort | index($id)) == null))')"
  if [[ "$(printf '%s\n' "$out_of_cohort_json" | jq 'length')" -gt 0 ]]; then
    _error "Rerun tickets must belong to the source run cohort. Outside cohort: $(printf '%s\n' "$out_of_cohort_json" | _jq_text 'join(", ")')"
  fi
  printf '%s\n' "$selected_json"
}

_rerun_validate_source_base() {
  local run_id="$1" cohort_json="$2" base_commit source_branch

  base_commit="$(printf '%s\n' "$cohort_json" | _jq_text '.base.commit')"
  git -C "$PROJECT_ROOT" cat-file -e "$base_commit^{commit}" 2>/dev/null \
    || _error "Run $run_id original base commit '$base_commit' is unavailable."
  source_branch="$(_run_integration_branch_for_id "$run_id")"
  if [[ -n "$source_branch" ]]; then
    git check-ref-format --branch "$source_branch" > /dev/null 2>&1 \
      || _error "Run $run_id records an invalid source integration branch."
  fi
  if [[ -n "$source_branch" ]] && _branch_exists "$source_branch"; then
    git -C "$PROJECT_ROOT" merge-base --is-ancestor "$base_commit" "refs/heads/$source_branch" \
      || _error "Run $run_id integration branch '$source_branch' does not contain its recorded original base commit."
  fi
}

_rerun_validate_target() {
  local run_id="$1" target_branch

  target_branch="$(_integration_branch_name "$run_id")"
  git check-ref-format --branch "$target_branch" > /dev/null 2>&1 \
    || _error "Rerun target branch name is invalid: $target_branch"
  if _branch_exists "$target_branch"; then
    _error "Rerun target branch '$target_branch' already exists. Rerun will not mutate ticket state for an ambiguous target."
  fi
}

_rerun_run_id_from_dir() {
  local run_dir="$1" run_id='' physical_run_id='' archive_name metadata_file

  if [[ "$run_dir" == "$(_orchestrator_runs_root)"/* ]]; then
    physical_run_id="$(basename "$run_dir")"
    [[ "$physical_run_id" =~ ^[0-9]+$ ]] || physical_run_id=''
  elif [[ "$run_dir" == */failed-runs/*/run ]]; then
    archive_name="$(basename "$(dirname "$run_dir")")"
    [[ "$archive_name" =~ ^([0-9]+)- ]] && physical_run_id="${BASH_REMATCH[1]}"
  fi
  for metadata_file in "$run_dir/run.json" "$run_dir/summary.json" "$run_dir/state.json"; do
    if [[ -f "$metadata_file" ]] && jq -e 'type == "object"' "$metadata_file" > /dev/null 2>&1; then
      run_id="$(_jq_text '.run_id // empty' "$metadata_file")"
      [[ "$run_id" =~ ^[0-9]+$ ]] && break
      run_id=''
    fi
  done
  if [[ -n "$physical_run_id" ]]; then
    run_id="$physical_run_id"
  fi
  [[ "$run_id" =~ ^[0-9]+$ ]] || return 1
  printf '%03d\n' "$((10#$run_id))"
}

_rerun_run_evidence_ids_json() {
  local run_dir="$1" artifact_file ticket_file ticket_id ids_json='[]' found_json

  artifact_file="$run_dir/ticket-cohort.json"
  if [[ -f "$artifact_file" ]] && jq -e 'type == "object"' "$artifact_file" > /dev/null 2>&1; then
    found_json="$(jq -c '[.ticket_ids[]? | tostring]' "$artifact_file")"
    ids_json="$(jq -nc --argjson current "$ids_json" --argjson found "$found_json" '$current + $found | unique')"
  fi
  artifact_file="$run_dir/run.json"
  if [[ -f "$artifact_file" ]] && jq -e 'type == "object"' "$artifact_file" > /dev/null 2>&1; then
    found_json="$(jq -c '[.rerun.restored_ticket_ids[]?, .rerun.selected_ticket_ids[]? | tostring]' "$artifact_file")"
    ids_json="$(jq -nc --argjson current "$ids_json" --argjson found "$found_json" '$current + $found | unique')"
  fi
  artifact_file="$run_dir/summary.json"
  if [[ -f "$artifact_file" ]] && jq -e 'type == "object"' "$artifact_file" > /dev/null 2>&1; then
    found_json="$(jq -c '[.processed[]?, .failed[]?, .blocked[]?, .pending_proof[]?, .approval_needed[]? | tostring]' "$artifact_file")"
    ids_json="$(jq -nc --argjson current "$ids_json" --argjson found "$found_json" '$current + $found | unique')"
  fi
  artifact_file="$run_dir/state.json"
  if [[ -f "$artifact_file" ]] && jq -e 'type == "object"' "$artifact_file" > /dev/null 2>&1; then
    found_json="$(jq -c '[(.tickets // {}) | keys[]? | tostring]' "$artifact_file")"
    ids_json="$(jq -nc --argjson current "$ids_json" --argjson found "$found_json" '$current + $found | unique')"
  fi
  for ticket_file in "$run_dir"/tickets/*.json; do
    [[ -f "$ticket_file" ]] || continue
    ticket_id="$(_jq_text '.id // empty' "$ticket_file" 2>/dev/null || true)"
    [[ -n "$ticket_id" ]] || continue
    ids_json="$(printf '%s\n' "$ids_json" | jq -c --arg id "$ticket_id" 'if index($id) then . else . + [$id] end')"
  done
  printf '%s\n' "$ids_json"
}

_rerun_run_has_integrated_evidence() {
  local run_dir="$1" result_file

  if [[ -f "$run_dir/summary.json" ]] && jq -e '(.processed // []) | length > 0' "$run_dir/summary.json" > /dev/null 2>&1; then
    return 0
  fi
  if [[ -f "$run_dir/state.json" ]] && jq -e '
    any((.tickets // {})[]?; (.phase // "") == "completed" or (.next_action // "") == "integrated")
  ' "$run_dir/state.json" > /dev/null 2>&1; then
    return 0
  fi
  for result_file in "$run_dir"/results/*.json; do
    [[ -f "$result_file" ]] || continue
    if jq -e '(.integrated_commit_sha // "") != ""' "$result_file" > /dev/null 2>&1; then
      return 0
    fi
  done
  return 1
}

_rerun_newer_overlapping_run_ids_json() {
  local source_run_id="$1" source_ids_json="$2" run_dir run_id cohort_file rerun_status overlap_json evidence_ids_json ids_json='[]'

  for run_dir in "$(_orchestrator_runs_root)"/* "$ORCHESTRATOR_ROOT/failed-runs"/*/run; do
    [[ -d "$run_dir" ]] || continue
    run_id="$(_rerun_run_id_from_dir "$run_dir")" || continue
    ((10#$run_id > 10#$source_run_id)) || continue
    cohort_file="$run_dir/ticket-cohort.json"
    rerun_status="$(_jq_text '.status // empty' "$run_dir/rerun.json" 2>/dev/null || true)"
    if [[ "$rerun_status" == 'rolled_back' || "$rerun_status" == 'abandoned_by_clean' ]]; then
      if ! _rerun_run_has_integrated_evidence "$run_dir"; then
        continue
      fi
    fi
    if [[ -f "$cohort_file" ]] && ! _run_ticket_cohort_file_is_valid "$cohort_file" "$run_id"; then
      ids_json="$(printf '%s\n' "$ids_json" | jq -c --arg id "$run_id" 'if index($id) then . else . + [$id] end')"
      continue
    fi
    evidence_ids_json="$(_rerun_run_evidence_ids_json "$run_dir")"
    if [[ ! -f "$cohort_file" && "$(printf '%s\n' "$evidence_ids_json" | jq 'length')" -eq 0 ]]; then
      ids_json="$(printf '%s\n' "$ids_json" | jq -c --arg id "$run_id" 'if index($id) then . else . + [$id] end')"
      continue
    fi
    overlap_json="$(jq -nc --argjson source "$source_ids_json" --argjson newer "$evidence_ids_json" \
      '$source | map(. as $id | select(($newer | index($id)) != null))')"
    if [[ "$(printf '%s\n' "$overlap_json" | jq 'length')" -gt 0 ]]; then
      ids_json="$(printf '%s\n' "$ids_json" | jq -c --arg id "$run_id" 'if index($id) then . else . + [$id] end')"
    fi
  done
  printf '%s\n' "$ids_json" | jq -c 'sort'
}

# ── Restoration Planning ─────────────────────────────────────────────────────
_rerun_plan_json() {
  local source_run_id="$1" target_run_id="$2" cohort_json="$3" current_tickets_json="$4" selected_ids_json="$5"
  local source_ids_json missing_ids_json failure_counts_before approval_pending_before approval_file ready_status

  source_ids_json="$(printf '%s\n' "$cohort_json" | jq -c '.ticket_ids')"
  missing_ids_json="$(printf '%s\n%s\n' "$source_ids_json" "$current_tickets_json" | jq -sc '
    .[0] as $source
    | .[1] as $current
    | ($current | map(.id | tostring)) as $current_ids
    | $source | map(. as $id | select(($current_ids | index($id)) == null))
  ')"
  if [[ "$(printf '%s\n' "$missing_ids_json" | jq 'length')" -gt 0 ]]; then
    _error "Rerun source tickets are missing from the current adapter queue: $(printf '%s\n' "$missing_ids_json" | _jq_text 'join(", ")')"
  fi
  if ! ready_status="$(_adapter_operation_ready_status)"; then
    [[ -z "$ready_status" ]] || printf '%s\n' "$ready_status"
    return 1
  fi
  if ! printf '%s\n' "$cohort_json" | jq -e --arg ready "$ready_status" 'all(.tickets[]; .status == $ready)' > /dev/null 2>&1; then
    _error "Run $source_run_id cohort contains a ticket that was not captured in the adapter Ready state."
  fi
  failure_counts_before="$(_adapter_operation_failure_counts)"
  approval_pending_before='{"tickets":[]}'
  approval_file="$(_approval_pending_file)"
  [[ -f "$approval_file" ]] && approval_pending_before="$(cat "$approval_file")"

  printf '%s\n%s\n%s\n%s\n%s\n' \
    "$cohort_json" \
    "$current_tickets_json" \
    "$selected_ids_json" \
    "$failure_counts_before" \
    "$approval_pending_before" \
  | jq -sc \
    --arg schema_version '1' \
    --arg source_run_id "$source_run_id" \
    --arg target_run_id "$target_run_id" \
    --arg created_at "$(_timestamp)" '
    .[0] as $source
    | .[1] as $current
    | .[2] as $selected
    | .[3] as $failure_counts_before
    | .[4] as $approval_pending_before
    | {
      schema_version:$schema_version,
      status:"planned",
      source_run_id:$source_run_id,
      target_run_id:$target_run_id,
      created_at:$created_at,
      source_base:$source.base,
      restored_ticket_ids:$source.ticket_ids,
      selected_ticket_ids:$selected,
      failure_counts_before:$failure_counts_before,
      approval_pending_before:$approval_pending_before,
      tickets:[
        $source.tickets[] as $snapshot
        | ($current | map(select((.id | tostring) == $snapshot.id))[0]) as $ticket
        | {
            id:$snapshot.id,
            before_status:($ticket.status // ""),
            target_status:$snapshot.status,
            target_failure_count:$snapshot.failure_count,
            target_approval_entry:$snapshot.approval_entry
          }
      ],
      applied_ticket_ids:[],
      in_flight_ticket_id:null,
      rolled_back_ticket_ids:[],
      unresolved_ticket_ids:[]
    }
  '
}

_rerun_projected_tickets_json() {
  local current_tickets_json="$1" plan_json="$2"

  printf '%s\n%s\n' "$current_tickets_json" "$plan_json" | jq -sc '
    .[0] as $current
    | .[1] as $plan
    |
    reduce $plan.tickets[] as $restore ($current;
      map(if (.id | tostring) == $restore.id then .status = $restore.target_status else . end))
  '
}

_rerun_adapter_state_matches_plan() {
  local current_tickets_json="$1" plan_json="$2"

  printf '%s\n%s\n' "$current_tickets_json" "$plan_json" | jq -se '
    .[0] as $current
    | .[1] as $plan
    | all($plan.tickets[];
        . as $restore
        | ($current | map(select((.id | tostring) == $restore.id))[0].status // "") == $restore.target_status)
  ' > /dev/null
}

_rerun_owned_state_matches_plan() {
  local plan_json="$1" current_tickets_json ticket_id expected_count current_count
  local expected_approval_json current_approval_json approval_file

  current_tickets_json="$(_adapter_operation_load_all_tickets)" || return 1
  _rerun_adapter_state_matches_plan "$current_tickets_json" "$plan_json" || return 1
  approval_file="$(_approval_pending_file)"
  while IFS= read -r ticket_id; do
    [[ -n "$ticket_id" ]] || continue
    expected_count="$(printf '%s\n' "$plan_json" | jq -r --arg id "$ticket_id" '.tickets[] | select(.id == $id) | .target_failure_count')"
    current_count="$(_adapter_operation_get_ticket_failures "$ticket_id")" || return 1
    [[ "$current_count" -eq "$expected_count" ]] || return 1
    expected_approval_json="$(printf '%s\n' "$plan_json" | jq -c --arg id "$ticket_id" '.tickets[] | select(.id == $id) | .target_approval_entry')"
    if [[ -f "$approval_file" ]]; then
      current_approval_json="$(jq -c --arg id "$ticket_id" '(.tickets // []) | map(select((.id | tostring) == $id))[0] // null' "$approval_file")"
    else
      current_approval_json='null'
    fi
    printf '%s\n%s\n' "$expected_approval_json" "$current_approval_json" | jq -se '.[0] == .[1]' >/dev/null \
      || return 1
  done < <(printf '%s\n' "$plan_json" | jq -r '.restored_ticket_ids[]?')
}

_rerun_target_handoff_is_owned() {
  local plan_file="$1" plan_json target_run_id target_run_dir run_file

  plan_json="$(jq -c '.' "$plan_file")" || return 1
  [[ "$(printf '%s\n' "$plan_json" | _jq_text '.status // empty')" == 'restored_pending_handoff' ]] || return 1
  target_run_id="$(printf '%s\n' "$plan_json" | _jq_text '.target_run_id // empty')"
  [[ "$target_run_id" =~ ^[0-9]{3}$ ]] || return 1
  target_run_dir="$(_orchestrator_runs_root)/$target_run_id"
  run_file="$target_run_dir/run.json"
  _run_execution_metadata_is_valid "$target_run_id" || return 1
  jq -e \
    --arg source "$(printf '%s\n' "$plan_json" | _jq_text '.source_run_id')" \
    --arg target "$target_run_id" \
    --arg plan "$plan_file" \
    --argjson restored "$(printf '%s\n' "$plan_json" | jq -c '.restored_ticket_ids | map(tostring)')" \
    --argjson selected "$(printf '%s\n' "$plan_json" | jq -c '.selected_ticket_ids | map(tostring)')" '
      .run_id == $target
      and .rerun.source_run_id == $source
      and .rerun.plan_file == $plan
      and .rerun.restored_ticket_ids == $restored
      and .rerun.selected_ticket_ids == $selected
      and .execution.ticket_ids == $selected
    ' "$run_file" >/dev/null 2>&1 || return 1
  _rerun_owned_state_matches_plan "$plan_json"
}

_rerun_write_plan() {
  local plan_file="$1" plan_json="$2" tmp_file="${plan_file}.tmp.$$"

  printf '%s\n' "$plan_json" | jq '.' > "$tmp_file"
  mv "$tmp_file" "$plan_file"
}

_rerun_install_target_cohort() {
  local target_run_id="$1" cohort_json="$2" selected_ids_json="$3" cohort_file tmp_file

  cohort_file="$(_run_ticket_cohort_file_for_id "$target_run_id")"
  tmp_file="$cohort_file.tmp.$$"
  printf '%s\n' "$cohort_json" | jq \
    --arg run_id "$target_run_id" \
    --arg captured_at "$(_timestamp)" \
    --argjson selected "$selected_ids_json" '
      .run_id = $run_id
      | .captured_at = $captured_at
      | .ticket_ids = $selected
      | .tickets = [
          $selected[] as $id
          | .tickets[]
          | select(.id == $id)
        ]
    ' > "$tmp_file"
  _run_ticket_cohort_file_is_valid "$tmp_file" "$target_run_id" \
    || { rm -f "$tmp_file"; _error "Could not install the rerun cohort for run $target_run_id."; }
  mv "$tmp_file" "$cohort_file"
}

# ── Transactional Status Restoration ─────────────────────────────────────────
_rerun_plan_run_ids_json() {
  printf '%s\n' "$1" | jq -c '[.source_run_id, .target_run_id] | map(select(. != null and . != "") | tostring) | unique'
}

_rerun_quiesce_plan_processes_json() {
  _clean_quiesce_run_processes_json "$(_rerun_plan_run_ids_json "$1")"
}

_rerun_rollback_statuses_json() {
  local plan_json="$1" applied_ids_json="$2" ticket_id before_status target_status output verification_json current_ticket_json current_status
  local rolled_back_json='[]' unresolved_json='[]' process_cleanup_json='[]'

  if [[ "$(printf '%s\n' "$applied_ids_json" | jq 'length')" -eq 0 ]]; then
    jq -nc '{rolled_back_ticket_ids:[],unresolved_ticket_ids:[]}'
    return 0
  fi

  while IFS= read -r ticket_id; do
    [[ -n "$ticket_id" ]] || continue
    before_status="$(printf '%s\n' "$plan_json" | jq -r --arg id "$ticket_id" '.tickets[] | select(.id == $id) | .before_status')"
    target_status="$(printf '%s\n' "$plan_json" | jq -r --arg id "$ticket_id" '.tickets[] | select(.id == $id) | .target_status')"
    if ! current_ticket_json="$(_adapter_operation_get_ticket "$ticket_id" 2>/dev/null)"; then
      unresolved_json="$(printf '%s\n' "$unresolved_json" | jq -c --arg id "$ticket_id" 'if index($id) == null then . + [$id] else . end')"
      continue
    fi
    current_status="$(printf '%s\n' "$current_ticket_json" | _jq_text '.status // empty')"
    if [[ "$current_status" == "$before_status" ]]; then
      continue
    fi
    if [[ "$current_status" != "$target_status" ]]; then
      unresolved_json="$(printf '%s\n' "$unresolved_json" | jq -c --arg id "$ticket_id" 'if index($id) == null then . + [$id] else . end')"
      continue
    fi
    if ! output="$( _adapter_operation_set_ticket_status "$ticket_id" "$before_status" 2>&1 )"; then
      _run_verbose_logf 'Rerun rollback adapter mutation failed for ticket #%s; verification will determine the final state.' "$ticket_id"
      if ! process_cleanup_json="$(_rerun_quiesce_plan_processes_json "$plan_json")"; then
        jq -nc --argjson unresolved "$applied_ids_json" --argjson cleanup "$process_cleanup_json" \
          '{rolled_back_ticket_ids:[],unresolved_ticket_ids:$unresolved,process_cleanup:$cleanup}'
        return 0
      fi
    fi
  done < <(printf '%s\n' "$applied_ids_json" | _jq_text 'reverse[]')

  _adapter_operation_clear_all_tickets_cache
  if ! verification_json="$(_adapter_operation_load_all_tickets)"; then
    jq -nc --argjson unresolved "$applied_ids_json" \
      '{rolled_back_ticket_ids:[],unresolved_ticket_ids:$unresolved}'
    return 0
  fi
  while IFS= read -r ticket_id; do
    [[ -n "$ticket_id" ]] || continue
    before_status="$(printf '%s\n' "$plan_json" | jq -r --arg id "$ticket_id" '.tickets[] | select(.id == $id) | .before_status')"
    current_status="$(printf '%s\n' "$verification_json" | jq -r --arg id "$ticket_id" 'map(select((.id | tostring) == $id))[0].status // empty')"
    if [[ "$current_status" == "$before_status" ]]; then
      rolled_back_json="$(printf '%s\n' "$rolled_back_json" | jq -c --arg id "$ticket_id" '. + [$id]')"
    else
      unresolved_json="$(printf '%s\n' "$unresolved_json" | jq -c --arg id "$ticket_id" 'if index($id) == null then . + [$id] else . end')"
    fi
  done < <(printf '%s\n' "$applied_ids_json" | _jq_text '.[]')
  jq -nc --argjson rolled_back "$rolled_back_json" --argjson unresolved "$unresolved_json" --argjson cleanup "$process_cleanup_json" \
    '{rolled_back_ticket_ids:$rolled_back,unresolved_ticket_ids:$unresolved,process_cleanup:$cleanup}'
}

_rerun_rollback_after_ambiguous_mutation_json() {
  local plan_json="$1" applied_ids_json="$2" ticket_id="$3" before_status="$4" target_status="$5"
  local current_ticket_json current_status rollback_ids_json="$applied_ids_json" rollback_json unresolved_json='[]'

  _adapter_operation_clear_all_tickets_cache
  if current_ticket_json="$(_adapter_operation_get_ticket "$ticket_id" 2>/dev/null)"; then
    current_status="$(printf '%s\n' "$current_ticket_json" | _jq_text '.status')"
    if [[ "$current_status" == "$target_status" ]]; then
      rollback_ids_json="$(printf '%s\n' "$rollback_ids_json" | jq -c --arg id "$ticket_id" 'if index($id) then . else . + [$id] end')"
    elif [[ "$current_status" != "$before_status" ]]; then
      unresolved_json="$(printf '%s\n' "$unresolved_json" | jq -c --arg id "$ticket_id" '. + [$id]')"
    fi
  else
    unresolved_json="$(printf '%s\n' "$unresolved_json" | jq -c --arg id "$ticket_id" '. + [$id]')"
  fi
  rollback_json="$(_rerun_rollback_statuses_json "$plan_json" "$rollback_ids_json")"
  jq -nc --argjson rollback "$rollback_json" --argjson unresolved "$unresolved_json" '{
    rolled_back_ticket_ids:$rollback.rolled_back_ticket_ids,
    unresolved_ticket_ids:($rollback.unresolved_ticket_ids + $unresolved | unique),
    process_cleanup:($rollback.process_cleanup // [])
  }'
}

_rerun_write_json_file() {
  local file="$1" json="$2" tmp_file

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
  printf '%s\n' "$json" | jq -e --slurpfile actual "$file" '. == $actual[0]' > /dev/null 2>&1
}

_rerun_restore_local_state() {
  local plan_json="$1" failure_file approval_file failure_json approval_json ticket_id target_count target_approval_entry

  failure_file="$(_adapter_operation_failure_counts_file)"
  approval_file="$(_approval_pending_file)"
  failure_json="$(printf '%s\n' "$plan_json" | jq -c '.failure_counts_before')"
  approval_json="$(printf '%s\n' "$plan_json" | jq -c '.approval_pending_before')"

  while IFS= read -r ticket_id; do
    [[ -n "$ticket_id" ]] || continue
    target_count="$(printf '%s\n' "$plan_json" | jq -r --arg id "$ticket_id" '.tickets[] | select(.id == $id) | .target_failure_count')"
    if [[ "$target_count" -eq 0 ]]; then
      failure_json="$(printf '%s\n' "$failure_json" | jq -c --arg id "$ticket_id" 'del(.[$id])')"
    else
      failure_json="$(printf '%s\n' "$failure_json" | jq -c --arg id "$ticket_id" --argjson count "$target_count" '. + {($id):$count}')"
    fi
    approval_json="$(printf '%s\n' "$approval_json" | jq -c --arg id "$ticket_id" '.tickets = ((.tickets // []) | map(select((.id | tostring) != $id)))')"
    target_approval_entry="$(printf '%s\n' "$plan_json" | jq -c --arg id "$ticket_id" '.tickets[] | select(.id == $id) | .target_approval_entry')"
    if [[ "$target_approval_entry" != 'null' ]]; then
      approval_json="$(printf '%s\n' "$approval_json" | jq -c --argjson entry "$target_approval_entry" '.tickets = ((.tickets // []) + [$entry])')"
    fi
  done < <(printf '%s\n' "$plan_json" | _jq_text '.restored_ticket_ids[]')

  _rerun_write_json_file "$failure_file" "$failure_json" || return 1
  _rerun_write_json_file "$approval_file" "$approval_json" || return 1
}

_rerun_restore_local_state_before() {
  local plan_json="$1" failure_file approval_file

  failure_file="$(_adapter_operation_failure_counts_file)"
  approval_file="$(_approval_pending_file)"
  _rerun_write_json_file "$failure_file" "$(printf '%s\n' "$plan_json" | jq -c '.failure_counts_before')" || return 1
  _rerun_write_json_file "$approval_file" "$(printf '%s\n' "$plan_json" | jq -c '.approval_pending_before')" || return 1
}

# ── Interrupted Transaction Recovery ─────────────────────────────────────────
_rerun_require_plan_status() {
  local plan_file="$1" status
  [[ -f "$plan_file" && ! -L "$plan_file" ]] \
    || _error "Rerun transaction evidence is linked or non-regular: $plan_file"
  status="$(jq -er '. | select(type == "object") | .status | select(type == "string" and length > 0)' "$plan_file" 2>/dev/null)" \
    || _error "Rerun transaction evidence is malformed or missing status: $plan_file"
  case "$status" in
    planned|restoring|quarantining_process_records|restored_pending_handoff|partial_failure|rolled_back|restored|abandoned_by_clean) ;;
    *) _error "Rerun transaction evidence has unknown status '$status': $plan_file" ;;
  esac
  RERUN_REQUIRED_PLAN_STATUS="$status"
}

_rerun_recover_incomplete_plan_file() {
  local plan_file="$1" plan_json transaction_status applied_ids_json in_flight_ticket_id
  local before_status target_status rollback_json local_state_rollback_ok='true' process_records_rollback_ok='true' recovered_status
  local recovery_run_ids_json quiesced_json

  [[ -e "$plan_file" || -L "$plan_file" ]] || return 0
  _rerun_require_plan_status "$plan_file"
  plan_json="$(jq -c '.' "$plan_file")" || return 1
  transaction_status="$RERUN_REQUIRED_PLAN_STATUS"
  [[ "$transaction_status" == 'planned' || "$transaction_status" == 'restoring' || "$transaction_status" == 'quarantining_process_records' || "$transaction_status" == 'restored_pending_handoff' ]] || return 0
  recovery_run_ids_json="$(_rerun_plan_run_ids_json "$plan_json")"
  if ! quiesced_json="$(_clean_quiesce_run_processes_json "$recovery_run_ids_json")"; then
    plan_json="$(printf '%s\n' "$plan_json" | jq -c --argjson cleanup "$quiesced_json" '
      .error="Interrupted rerun recovery could not stop all source and target run processes."
      | .recovery_process_cleanup=$cleanup
    ')"
    _rerun_write_plan "$plan_file" "$plan_json" || return 1
    return 1
  fi
  plan_json="$(printf '%s\n' "$plan_json" | jq -c --argjson cleanup "$quiesced_json" '.recovery_process_cleanup=$cleanup')"
  _rerun_write_plan "$plan_file" "$plan_json" || return 1
  if [[ "$transaction_status" == 'restored_pending_handoff' ]] && _rerun_target_handoff_is_owned "$plan_file"; then
    _rerun_finalize_handoff "$plan_file"
    _run_logf 'Recovered completed rerun handoff to run %s before continuing.' "$(printf '%s\n' "$plan_json" | _jq_text '.target_run_id')"
    return 0
  fi
  applied_ids_json="$(printf '%s\n' "$plan_json" | jq -c '.applied_ticket_ids // []')"
  in_flight_ticket_id="$(printf '%s\n' "$plan_json" | _jq_text '.in_flight_ticket_id // empty')"

  if [[ -n "$in_flight_ticket_id" ]]; then
    before_status="$(printf '%s\n' "$plan_json" | jq -r --arg id "$in_flight_ticket_id" '.tickets[] | select(.id == $id) | .before_status')"
    target_status="$(printf '%s\n' "$plan_json" | jq -r --arg id "$in_flight_ticket_id" '.tickets[] | select(.id == $id) | .target_status')"
    rollback_json="$(_rerun_rollback_after_ambiguous_mutation_json "$plan_json" "$applied_ids_json" "$in_flight_ticket_id" "$before_status" "$target_status")"
  else
    rollback_json="$(_rerun_rollback_statuses_json "$plan_json" "$applied_ids_json")"
  fi
  _rerun_restore_local_state_before "$plan_json" || local_state_rollback_ok='false'
  _rerun_restore_quarantined_process_records "$plan_json" || process_records_rollback_ok='false'
  recovered_status="$(jq -nr --argjson rollback "$rollback_json" --argjson local_ok "$local_state_rollback_ok" --argjson process_ok "$process_records_rollback_ok" \
    'if (($rollback.unresolved_ticket_ids | length) == 0 and $local_ok and $process_ok) then "rolled_back" else "partial_failure" end')"
  plan_json="$(printf '%s\n' "$plan_json" | jq -c \
    --arg status "$recovered_status" \
    --arg recovered_at "$(_timestamp)" \
    --argjson rollback "$rollback_json" \
    --argjson local_ok "$local_state_rollback_ok" \
    --argjson process_ok "$process_records_rollback_ok" '
      .status=$status
      | .error="Interrupted rerun transaction recovered before new work."
      | .interruption_recovered_at=$recovered_at
      | .in_flight_ticket_id=null
      | .rolled_back_ticket_ids=$rollback.rolled_back_ticket_ids
      | .unresolved_ticket_ids=$rollback.unresolved_ticket_ids
      | .rollback_process_cleanup=($rollback.process_cleanup // [])
      | .local_state_rollback_ok=$local_ok
      | .process_records_rollback_ok=$process_ok
    ')"
  _rerun_write_plan "$plan_file" "$plan_json" || return 1
  [[ "$recovered_status" == 'rolled_back' ]]
}

_rerun_has_unresolved_transaction() {
  local plan_file status found='false'
  for plan_file in "$(_orchestrator_runs_root)"/*/rerun.json "$ORCHESTRATOR_ROOT/failed-runs"/*/run/rerun.json; do
    [[ -e "$plan_file" || -L "$plan_file" ]] || continue
    _rerun_require_plan_status "$plan_file"
    status="$RERUN_REQUIRED_PLAN_STATUS"
    case "$status" in
      planned|restoring|quarantining_process_records|restored_pending_handoff|partial_failure)
        found='true' ;;
    esac
  done
  [[ "$found" == 'true' ]]
}

_rerun_has_nonterminal_transaction() {
  local plan_file status found='false'
  for plan_file in "$(_orchestrator_runs_root)"/*/rerun.json "$ORCHESTRATOR_ROOT/failed-runs"/*/run/rerun.json; do
    [[ -e "$plan_file" || -L "$plan_file" ]] || continue
    _rerun_require_plan_status "$plan_file"
    status="$RERUN_REQUIRED_PLAN_STATUS"
    case "$status" in
      planned|restoring|quarantining_process_records|restored_pending_handoff)
        found='true' ;;
    esac
  done
  [[ "$found" == 'true' ]]
}

_rerun_has_unresolved_transaction_for_runs() {
  local run_ids_json="$1" plan_file status source_run target_run container_run found='false'
  for plan_file in "$(_orchestrator_runs_root)"/*/rerun.json "$ORCHESTRATOR_ROOT/failed-runs"/*/run/rerun.json; do
    [[ -e "$plan_file" || -L "$plan_file" ]] || continue
    _rerun_require_plan_status "$plan_file"
    status="$RERUN_REQUIRED_PLAN_STATUS"
    case "$status" in
      planned|restoring|quarantining_process_records|restored_pending_handoff|partial_failure) ;;
      *) continue ;;
    esac
    source_run="$(_jq_text '.source_run_id // empty' "$plan_file" 2>/dev/null || true)"
    target_run="$(_jq_text '.target_run_id // .run_id // empty' "$plan_file" 2>/dev/null || true)"
    container_run="$(basename "$(dirname "$plan_file")")"
    if jq -e \
      --arg source "$source_run" \
      --arg target "$target_run" \
      --arg container "$container_run" \
      'index($source) != null or index($target) != null or index($container) != null' \
      >/dev/null <<< "$run_ids_json"; then
      found='true'
    fi
  done
  [[ "$found" == 'true' ]]
}

_rerun_recover_incomplete_transactions() {
  local mode="${1:-execution}" protected_run_ids_arg="${2:-[]}" protected_ticket_ids_json="${3:-[]}" selected_clean_run_ids_json="${4:-[]}" protected_run_ids_json
  local plan_file plan_json transaction_status recovered_count=0 plan_source_run_id plan_target_run_id plan_container_run_id plan_ticket_ids_json protection_overlap selected_overlap

  if jq -e 'type == "array"' >/dev/null 2>&1 <<< "$protected_run_ids_arg"; then
    protected_run_ids_json="$protected_run_ids_arg"
  elif [[ -n "$protected_run_ids_arg" ]]; then
    protected_run_ids_json="$(jq -nc --arg id "$protected_run_ids_arg" '[$id]')"
  else
    protected_run_ids_json='[]'
  fi

  for plan_file in "$(_orchestrator_runs_root)"/*/rerun.json "$ORCHESTRATOR_ROOT/failed-runs"/*/run/rerun.json; do
    [[ -e "$plan_file" || -L "$plan_file" ]] || continue
    _rerun_require_plan_status "$plan_file"
    plan_source_run_id="$(_jq_text '.source_run_id // empty' "$plan_file" 2>/dev/null || true)"
    plan_target_run_id="$(_jq_text '.target_run_id // .run_id // empty' "$plan_file" 2>/dev/null || true)"
    plan_container_run_id="$(basename "$(dirname "$plan_file")")"
    if [[ "$mode" == 'destructive_clean' && "$(printf '%s\n' "$selected_clean_run_ids_json" | jq 'length')" -gt 0 ]]; then
      selected_overlap="$(jq -nc \
        --argjson selected "$selected_clean_run_ids_json" \
        --arg source_run "$plan_source_run_id" \
        --arg target_run "$plan_target_run_id" \
        --arg container_run "$plan_container_run_id" '
          (($selected | index($source_run)) != null)
          or (($selected | index($target_run)) != null)
          or (($selected | index($container_run)) != null)
        ')"
      [[ "$selected_overlap" == 'true' ]] || continue
    fi
    if [[ "$(printf '%s\n' "$protected_run_ids_json" | jq 'length')" -gt 0 ]]; then
      plan_ticket_ids_json="$(jq -c '[.restored_ticket_ids[]?, .selected_ticket_ids[]?, .applied_ticket_ids[]?, .rolled_back_ticket_ids[]?, .unresolved_ticket_ids[]?, .in_flight_ticket_id? | select(. != null) | tostring] | unique' "$plan_file" 2>/dev/null || printf '[]\n')"
      protection_overlap="$(jq -nc \
        --argjson protected_runs "$protected_run_ids_json" \
        --arg source_run "$plan_source_run_id" \
        --arg target_run "$plan_target_run_id" \
        --arg container_run "$plan_container_run_id" \
        --argjson protected_tickets "$protected_ticket_ids_json" \
        --argjson plan_tickets "$plan_ticket_ids_json" '
          (($protected_runs | index($source_run)) != null)
          or (($protected_runs | index($target_run)) != null)
          or (($protected_runs | index($container_run)) != null)
          or (($protected_tickets - ($protected_tickets - $plan_tickets)) | length > 0)
        ')"
      [[ "$protection_overlap" == 'false' ]] \
        || _error "Interrupted rerun transaction overlaps protected clean state. Resume or retry the protected run before cleaning other run state: $plan_file"
    fi
    transaction_status="$RERUN_REQUIRED_PLAN_STATUS"
    if [[ "$transaction_status" == 'partial_failure' ]]; then
      if [[ "$mode" == 'destructive_clean' ]]; then
        plan_json="$(jq -c --arg abandoned_at "$(_timestamp)" '
          .previous_status=.status
          | .status="abandoned_by_clean"
          | .abandoned_at=$abandoned_at
        ' "$plan_file")"
        _rerun_write_plan "$plan_file" "$plan_json" \
          || _error "Could not durably record abandoned rerun transaction: $plan_file"
        _run_logf 'Clean marked unresolved rerun transaction abandoned before archival: %s' "$plan_file"
        continue
      fi
      _error "An unresolved rerun transaction blocks new work. Inspect $plan_file or run g8ldfish clean --dangerous after manual review."
    fi
    if [[ "$transaction_status" == 'planned' || "$transaction_status" == 'restoring' || "$transaction_status" == 'quarantining_process_records' || "$transaction_status" == 'restored_pending_handoff' ]]; then
      if ! _rerun_recover_incomplete_plan_file "$plan_file"; then
        _error "An interrupted rerun transaction could not be fully rolled back. Inspect $plan_file before starting new work."
      fi
      recovered_count=$((recovered_count + 1))
    fi
  done
  if [[ "$recovered_count" -gt 0 ]]; then
    _run_logf 'Recovered %s interrupted rerun transaction(s) before starting new work.' "$recovered_count"
  fi
}

_rerun_interrupt_handler() {
  local signal_name="$1"

  trap - INT TERM
  if [[ -n "${G8LDFISH_ACTIVE_RERUN_PLAN_FILE:-}" ]]; then
    _rerun_recover_incomplete_plan_file "$G8LDFISH_ACTIVE_RERUN_PLAN_FILE" || true
  fi
  kill -s "$signal_name" "$$"
}

_rerun_restore_signal_traps() {
  local previous_int_trap="$1" previous_term_trap="$2"

  trap - INT TERM
  [[ -z "$previous_int_trap" ]] || eval "$previous_int_trap"
  [[ -z "$previous_term_trap" ]] || eval "$previous_term_trap"
}

_rerun_stage_source_process_records_json() {
  local source_run_id="$1" target_dir="$2" record_file record_run_id destination tmp_file entries_json='[]'

  mkdir -p "$target_dir" || return 1
  for record_file in "$(_process_registry_root)"/*.json; do
    [[ -f "$record_file" ]] || continue
    record_run_id="$(_jq_text '.run_id // empty' "$record_file" 2>/dev/null || true)"
    [[ "$record_run_id" == "$source_run_id" ]] || continue
    destination="$target_dir/$(basename "$record_file")"
    tmp_file="${destination}.tmp.$$"
    if ! cp "$record_file" "$tmp_file" || ! mv "$tmp_file" "$destination"; then
      rm -f "$tmp_file"
      return 1
    fi
    entries_json="$(printf '%s\n' "$entries_json" | jq -c --arg source "$record_file" --arg quarantine "$destination" \
      '. + [{source:$source,quarantine:$quarantine}]')"
  done
  printf '%s\n' "$entries_json"
}

_rerun_remove_staged_source_process_records() {
  local plan_json="$1" source_file

  while IFS= read -r source_file; do
    [[ -n "$source_file" ]] || continue
    rm -f "$source_file" || return 1
    [[ ! -e "$source_file" ]] || return 1
  done < <(printf '%s\n' "$plan_json" | _jq_text '.process_record_quarantine[]?.source')
}

_rerun_restore_quarantined_process_records() {
  local plan_json="$1" source_file quarantine_file tmp_file

  while IFS=$'\t' read -r source_file quarantine_file; do
    [[ -n "$source_file" ]] || continue
    [[ -f "$source_file" ]] && continue
    [[ -f "$quarantine_file" ]] || return 1
    mkdir -p "$(dirname "$source_file")" || return 1
    tmp_file="${source_file}.tmp.$$"
    if ! cp "$quarantine_file" "$tmp_file" || ! mv "$tmp_file" "$source_file"; then
      rm -f "$tmp_file"
      return 1
    fi
  done < <(printf '%s\n' "$plan_json" | jq -r '.process_record_quarantine[]? | [.source,.quarantine] | @tsv' | tr -d '\r')
}

_rerun_finalize_handoff() {
  local plan_file="$1" plan_json

  plan_json="$(jq -c '.' "$plan_file")"
  [[ "$(printf '%s\n' "$plan_json" | _jq_text '.status')" == 'restored_pending_handoff' ]] \
    || _error "Rerun handoff cannot finalize from the current transaction state."
  plan_json="$(printf '%s\n' "$plan_json" | jq -c --arg completed_at "$(_timestamp)" '
    .status="restored" | .handoff_completed_at=$completed_at
  ')"
  _rerun_write_plan "$plan_file" "$plan_json" \
    || _error "Could not durably finalize rerun transaction: $plan_file"
  unset G8LDFISH_ACTIVE_RERUN_PLAN_FILE
  _rerun_restore_signal_traps "${G8LDFISH_RERUN_PREVIOUS_INT_TRAP:-}" "${G8LDFISH_RERUN_PREVIOUS_TERM_TRAP:-}"
  unset G8LDFISH_RERUN_PREVIOUS_INT_TRAP G8LDFISH_RERUN_PREVIOUS_TERM_TRAP
}

_rerun_apply_plan() {
  local plan_file="$1" plan_json current_ticket_json current_status target_status ticket_id output
  local applied_ids_json='[]' rollback_json verification_json local_state_rollback_ok process_records_rollback_ok
  local previous_int_trap previous_term_trap quarantined_records_json quarantine_dir failure_process_cleanup_json
  local_state_rollback_ok='true'
  process_records_rollback_ok='true'

  plan_json="$(jq -c '.' "$plan_file")"
  plan_json="$(printf '%s\n' "$plan_json" | jq -c '.status="restoring" | .in_flight_ticket_id=null')"
  _rerun_write_plan "$plan_file" "$plan_json" \
    || _error "Could not durably start rerun transaction: $plan_file"
  previous_int_trap="$(trap -p INT || true)"
  previous_term_trap="$(trap -p TERM || true)"
  G8LDFISH_RERUN_PREVIOUS_INT_TRAP="$previous_int_trap"
  G8LDFISH_RERUN_PREVIOUS_TERM_TRAP="$previous_term_trap"
  export G8LDFISH_RERUN_PREVIOUS_INT_TRAP G8LDFISH_RERUN_PREVIOUS_TERM_TRAP
  G8LDFISH_ACTIVE_RERUN_PLAN_FILE="$plan_file"
  export G8LDFISH_ACTIVE_RERUN_PLAN_FILE
  trap '_rerun_interrupt_handler INT' INT
  trap '_rerun_interrupt_handler TERM' TERM
  while IFS= read -r ticket_id; do
    [[ -n "$ticket_id" ]] || continue
    current_status="$(printf '%s\n' "$plan_json" | jq -r --arg id "$ticket_id" '.tickets[] | select(.id == $id) | .before_status')"
    target_status="$(printf '%s\n' "$plan_json" | jq -r --arg id "$ticket_id" '.tickets[] | select(.id == $id) | .target_status')"
    if ! current_ticket_json="$( _adapter_operation_get_ticket "$ticket_id" 2>&1 )"; then
      output="$current_ticket_json"
      rollback_json="$(_rerun_rollback_statuses_json "$plan_json" "$applied_ids_json")"
      plan_json="$(printf '%s\n' "$plan_json" | jq -c --argjson rollback "$rollback_json" '
        .status=(if ($rollback.unresolved_ticket_ids | length) == 0 then "rolled_back" else "partial_failure" end)
        | .error="Rerun could not re-read a ticket before mutation."
        | .rolled_back_ticket_ids=$rollback.rolled_back_ticket_ids
        | .unresolved_ticket_ids=$rollback.unresolved_ticket_ids
        | .rollback_process_cleanup=($rollback.process_cleanup // [])')"
      _rerun_write_plan "$plan_file" "$plan_json" \
        || _error "Could not durably record rerun rollback: $plan_file"
      _error "Rerun could not re-read ticket #$ticket_id before mutation. Restoration was rolled back."
    fi
    [[ "$(printf '%s\n' "$current_ticket_json" | _jq_text '.status')" == "$current_status" ]] || {
      rollback_json="$(_rerun_rollback_statuses_json "$plan_json" "$applied_ids_json")"
      plan_json="$(printf '%s\n' "$plan_json" | jq -c --arg id "$ticket_id" --argjson rollback "$rollback_json" '
        .status=(if ($rollback.unresolved_ticket_ids | length) == 0 then "rolled_back" else "partial_failure" end)
        | .error=("Ticket " + $id + " changed during rerun preparation.")
        | .rolled_back_ticket_ids=$rollback.rolled_back_ticket_ids
        | .unresolved_ticket_ids=$rollback.unresolved_ticket_ids
        | .rollback_process_cleanup=($rollback.process_cleanup // [])')"
      _rerun_write_plan "$plan_file" "$plan_json" \
        || _error "Could not durably record rerun rollback: $plan_file"
      _error "Ticket #$ticket_id changed during rerun preparation. Restoration was rolled back."
    }
    [[ "$current_status" == "$target_status" ]] && continue
    plan_json="$(printf '%s\n' "$plan_json" | jq -c --arg id "$ticket_id" '.in_flight_ticket_id=$id')"
    _rerun_write_plan "$plan_file" "$plan_json" \
      || _error "Could not durably record in-flight rerun mutation: $plan_file"
    if ! output="$( _adapter_operation_set_ticket_status "$ticket_id" "$target_status" 2>&1 )"; then
      if ! failure_process_cleanup_json="$(_rerun_quiesce_plan_processes_json "$plan_json")"; then
        rollback_json="$(jq -nc --argjson applied "$applied_ids_json" --arg id "$ticket_id" --argjson cleanup "$failure_process_cleanup_json" '
          {rolled_back_ticket_ids:[],unresolved_ticket_ids:($applied + [$id] | unique),process_cleanup:$cleanup}
        ')"
        plan_json="$(printf '%s\n' "$plan_json" | jq -c --argjson applied "$applied_ids_json" --argjson rollback "$rollback_json" '
          .status="partial_failure"
          | .error="Adapter status restoration failed and its process could not be quiesced; compensation was not attempted."
          | .applied_ticket_ids=$applied
          | .rolled_back_ticket_ids=[]
          | .unresolved_ticket_ids=$rollback.unresolved_ticket_ids
          | .failure_process_cleanup=$rollback.process_cleanup
        ')"
        _rerun_write_plan "$plan_file" "$plan_json" \
          || _error "Could not durably record rerun process failure: $plan_file"
        _error "Rerun failed while restoring ticket #$ticket_id and could not stop the adapter process. See $plan_file."
      fi
      rollback_json="$(_rerun_rollback_after_ambiguous_mutation_json "$plan_json" "$applied_ids_json" "$ticket_id" "$current_status" "$target_status")"
      plan_json="$(printf '%s\n' "$plan_json" | jq -c --argjson applied "$applied_ids_json" --argjson rollback "$rollback_json" '
        .status=(if ($rollback.unresolved_ticket_ids | length) == 0 then "rolled_back" else "partial_failure" end)
        | .error="Adapter status restoration failed; the affected ticket was re-read before rollback."
        | .applied_ticket_ids=$applied
        | .in_flight_ticket_id=null
        | .rolled_back_ticket_ids=$rollback.rolled_back_ticket_ids
        | .unresolved_ticket_ids=$rollback.unresolved_ticket_ids
        | .rollback_process_cleanup=($rollback.process_cleanup // [])
      ')"
      _rerun_write_plan "$plan_file" "$plan_json" \
        || _error "Could not durably record rerun rollback: $plan_file"
      _error "Rerun failed while restoring ticket #$ticket_id. See $plan_file for rollback evidence."
    fi
    applied_ids_json="$(printf '%s\n' "$applied_ids_json" | jq -c --arg id "$ticket_id" '. + [$id]')"
    plan_json="$(printf '%s\n' "$plan_json" | jq -c --argjson applied "$applied_ids_json" \
      '.applied_ticket_ids=$applied | .in_flight_ticket_id=null')"
    _rerun_write_plan "$plan_file" "$plan_json" \
      || _error "Could not durably record applied rerun mutation: $plan_file"
  done < <(printf '%s\n' "$plan_json" | _jq_text '.restored_ticket_ids[]')

  _adapter_operation_clear_all_tickets_cache
  if ! verification_json="$(_adapter_operation_load_all_tickets)"; then
    rollback_json="$(_rerun_rollback_statuses_json "$plan_json" "$applied_ids_json")"
    plan_json="$(printf '%s\n' "$plan_json" | jq -c --argjson applied "$applied_ids_json" --argjson rollback "$rollback_json" '
      .status=(if ($rollback.unresolved_ticket_ids | length) == 0 then "rolled_back" else "partial_failure" end)
      | .error="Adapter state could not be reloaded after restoration."
      | .applied_ticket_ids=$applied
      | .rolled_back_ticket_ids=$rollback.rolled_back_ticket_ids
      | .unresolved_ticket_ids=$rollback.unresolved_ticket_ids
      | .rollback_process_cleanup=($rollback.process_cleanup // [])
    ')"
    _rerun_write_plan "$plan_file" "$plan_json" \
      || _error "Could not durably record rerun rollback: $plan_file"
    [[ -z "$verification_json" ]] || printf '%s\n' "$verification_json"
    _error "Rerun could not reload adapter state after restoration. See $plan_file for rollback evidence."
  fi
  if ! _rerun_adapter_state_matches_plan "$verification_json" "$plan_json"; then
    rollback_json="$(_rerun_rollback_statuses_json "$plan_json" "$applied_ids_json")"
    plan_json="$(printf '%s\n' "$plan_json" | jq -c --argjson applied "$applied_ids_json" --argjson rollback "$rollback_json" '
      .status=(if ($rollback.unresolved_ticket_ids | length) == 0 then "rolled_back" else "partial_failure" end)
      | .error="Adapter verification did not confirm the restored ticket statuses."
      | .applied_ticket_ids=$applied
      | .rolled_back_ticket_ids=$rollback.rolled_back_ticket_ids
      | .unresolved_ticket_ids=$rollback.unresolved_ticket_ids
      | .rollback_process_cleanup=($rollback.process_cleanup // [])
    ')"
    _rerun_write_plan "$plan_file" "$plan_json" \
      || _error "Could not durably record rerun rollback: $plan_file"
    _error "Rerun could not verify restored ticket state. See $plan_file for rollback evidence."
  fi

  if ! ( _rerun_restore_local_state "$plan_json" ); then
    local_state_rollback_ok='true'
    _rerun_restore_local_state_before "$plan_json" || local_state_rollback_ok='false'
    rollback_json="$(_rerun_rollback_statuses_json "$plan_json" "$applied_ids_json")"
    plan_json="$(printf '%s\n' "$plan_json" | jq -c --argjson applied "$applied_ids_json" --argjson rollback "$rollback_json" --argjson local_rollback_ok "$local_state_rollback_ok" '
      .status=(if (($rollback.unresolved_ticket_ids | length) == 0 and $local_rollback_ok) then "rolled_back" else "partial_failure" end)
      | .error="Goldfish-owned ticket state could not be restored."
      | .applied_ticket_ids=$applied
      | .rolled_back_ticket_ids=$rollback.rolled_back_ticket_ids
      | .unresolved_ticket_ids=$rollback.unresolved_ticket_ids
      | .rollback_process_cleanup=($rollback.process_cleanup // [])
      | .local_state_rollback_ok=$local_rollback_ok
    ')"
    _rerun_write_plan "$plan_file" "$plan_json" \
      || _error "Could not durably record rerun rollback: $plan_file"
    _error "Rerun could not restore Goldfish-owned ticket state. See $plan_file for rollback evidence."
  fi
  quarantine_dir="$RUN_DIR/superseded-process-records"
  if ! quarantined_records_json="$(_rerun_stage_source_process_records_json "$(printf '%s\n' "$plan_json" | _jq_text '.source_run_id')" "$quarantine_dir")"; then
    _rerun_restore_local_state_before "$plan_json" || local_state_rollback_ok='false'
    rollback_json="$(_rerun_rollback_statuses_json "$plan_json" "$applied_ids_json")"
    plan_json="$(printf '%s\n' "$plan_json" | jq -c --argjson applied "$applied_ids_json" --argjson rollback "$rollback_json" --argjson local_ok "$local_state_rollback_ok" '
      .status=(if (($rollback.unresolved_ticket_ids | length) == 0 and $local_ok) then "rolled_back" else "partial_failure" end)
      | .error="Source-run stale process records could not be quarantined."
      | .applied_ticket_ids=$applied
      | .in_flight_ticket_id=null
      | .rolled_back_ticket_ids=$rollback.rolled_back_ticket_ids
      | .unresolved_ticket_ids=$rollback.unresolved_ticket_ids
      | .rollback_process_cleanup=($rollback.process_cleanup // [])
      | .local_state_rollback_ok=$local_ok
    ')"
    _rerun_write_plan "$plan_file" "$plan_json" \
      || _error "Could not durably record rerun rollback: $plan_file"
    _error "Rerun could not quarantine superseded source-run process records. See $plan_file."
  fi
  plan_json="$(printf '%s\n' "$plan_json" | jq -c --argjson quarantined "$quarantined_records_json" '
    .status="quarantining_process_records"
    | .process_record_quarantine=$quarantined
  ')"
  _rerun_write_plan "$plan_file" "$plan_json" \
    || _error "Could not durably record rerun process quarantine: $plan_file"
  if ! _rerun_remove_staged_source_process_records "$plan_json"; then
    _rerun_restore_quarantined_process_records "$plan_json" || process_records_rollback_ok='false'
    _rerun_restore_local_state_before "$plan_json" || local_state_rollback_ok='false'
    rollback_json="$(_rerun_rollback_statuses_json "$plan_json" "$applied_ids_json")"
    plan_json="$(printf '%s\n' "$plan_json" | jq -c --argjson applied "$applied_ids_json" --argjson rollback "$rollback_json" --argjson local_ok "$local_state_rollback_ok" --argjson process_ok "$process_records_rollback_ok" '
      .status=(if (($rollback.unresolved_ticket_ids | length) == 0 and $local_ok and $process_ok) then "rolled_back" else "partial_failure" end)
      | .error="Source-run stale process records could not be removed after staging."
      | .applied_ticket_ids=$applied
      | .in_flight_ticket_id=null
      | .rolled_back_ticket_ids=$rollback.rolled_back_ticket_ids
      | .unresolved_ticket_ids=$rollback.unresolved_ticket_ids
      | .rollback_process_cleanup=($rollback.process_cleanup // [])
      | .local_state_rollback_ok=$local_ok
      | .process_records_rollback_ok=$process_ok
    ')"
    _rerun_write_plan "$plan_file" "$plan_json" \
      || _error "Could not durably record rerun rollback: $plan_file"
    _error "Rerun could not finish superseding source-run process records. See $plan_file."
  fi
  plan_json="$(printf '%s\n' "$plan_json" | jq -c --arg restored_at "$(_timestamp)" --argjson applied "$applied_ids_json" '
    .status="restored_pending_handoff"
    | .restored_at=$restored_at
    | .applied_ticket_ids=$applied
    | .in_flight_ticket_id=null
    | .superseded_process_record_files=[.process_record_quarantine[]?.quarantine]
  ')"
  _rerun_write_plan "$plan_file" "$plan_json" \
    || _error "Could not durably record rerun handoff: $plan_file"
}

# ── Public Rerun Preparation ────────────────────────────────────────────────
_run_rerun_static_preflight() {
  local selector="$1" tickets_csv="${2:-}" source_run_id cohort_json target_run_id selected_ids_json source_ids_json newer_overlap_json

  if ! source_run_id="$(_rerun_run_selector "$selector")"; then
    [[ -z "$source_run_id" ]] || printf '%s\n' "$source_run_id"
    return 1
  fi
  if ! cohort_json="$(_rerun_source_snapshot_json "$source_run_id")"; then
    [[ -z "$cohort_json" ]] || printf '%s\n' "$cohort_json"
    return 1
  fi
  _rerun_validate_source_base "$source_run_id" "$cohort_json"
  target_run_id="$(_next_fresh_run_id)"
  _rerun_validate_target "$target_run_id"
  if ! selected_ids_json="$(_rerun_selected_ids_json "$cohort_json" "$tickets_csv")"; then
    [[ -z "$selected_ids_json" ]] || printf '%s\n' "$selected_ids_json"
    return 1
  fi
  source_ids_json="$(printf '%s\n' "$cohort_json" | jq -c '.ticket_ids')"
  newer_overlap_json="$(_rerun_newer_overlapping_run_ids_json "$source_run_id" "$source_ids_json")"
  if [[ "$(printf '%s\n' "$newer_overlap_json" | jq 'length')" -gt 0 ]]; then
    _error "Run $source_run_id has newer overlapping run cohort(s): $(printf '%s\n' "$newer_overlap_json" | _jq_text 'join(", ")'). Rerun the newest applicable run instead."
  fi

  RERUN_PREFLIGHT_SOURCE_RUN_ID="$source_run_id"
  RERUN_PREFLIGHT_COHORT_JSON="$cohort_json"
  RERUN_PREFLIGHT_TARGET_RUN_ID="$target_run_id"
  RERUN_PREFLIGHT_SELECTED_IDS_JSON="$selected_ids_json"
  RUN_BASE_REF="$(printf '%s\n' "$cohort_json" | _jq_text '.base.ref')"
  RUN_BASE_COMMIT="$(printf '%s\n' "$cohort_json" | _jq_text '.base.commit')"
  INTEGRATION_BASE_COMMIT="$RUN_BASE_COMMIT"
  export RERUN_PREFLIGHT_SOURCE_RUN_ID RERUN_PREFLIGHT_COHORT_JSON
  export RERUN_PREFLIGHT_TARGET_RUN_ID RERUN_PREFLIGHT_SELECTED_IDS_JSON
  export RUN_BASE_REF RUN_BASE_COMMIT INTEGRATION_BASE_COMMIT
}

_run_rerun_prepare() {
  local selector="$1" tickets_csv="${2:-}" source_run_id target_run_id cohort_json current_tickets_json selected_ids_json
  local plan_json projected_tickets_json plan_file source_base_ref source_base_commit source_ids_json

  if [[ -z "${RERUN_PREFLIGHT_SOURCE_RUN_ID:-}" ]]; then
    _run_rerun_static_preflight "$selector" "$tickets_csv" || return 1
  fi
  source_run_id="$RERUN_PREFLIGHT_SOURCE_RUN_ID"
  cohort_json="$RERUN_PREFLIGHT_COHORT_JSON"
  target_run_id="$RERUN_PREFLIGHT_TARGET_RUN_ID"
  selected_ids_json="$RERUN_PREFLIGHT_SELECTED_IDS_JSON"
  if ! current_tickets_json="$(_adapter_operation_load_all_tickets)"; then
    [[ -z "$current_tickets_json" ]] || printf '%s\n' "$current_tickets_json"
    return 1
  fi
  if ! plan_json="$(_rerun_plan_json "$source_run_id" "$target_run_id" "$cohort_json" "$current_tickets_json" "$selected_ids_json")"; then
    [[ -z "$plan_json" ]] || printf '%s\n' "$plan_json"
    return 1
  fi
  projected_tickets_json="$(_rerun_projected_tickets_json "$current_tickets_json" "$plan_json")"
  _validate_selected_ticket_dependencies "$projected_tickets_json" "$(printf '%s\n' "$selected_ids_json" | _jq_text 'join(",")')"

  _create_run "$target_run_id"
  _rerun_install_target_cohort "$target_run_id" "$cohort_json" "$selected_ids_json"
  plan_file="$RUN_DIR/rerun.json"
  _rerun_write_plan "$plan_file" "$plan_json" \
    || _error "Could not create durable rerun transaction: $plan_file"
  _rerun_apply_plan "$plan_file"

  source_base_ref="$(printf '%s\n' "$cohort_json" | _jq_text '.base.ref')"
  source_base_commit="$(printf '%s\n' "$cohort_json" | _jq_text '.base.commit')"
  source_ids_json="$(printf '%s\n' "$cohort_json" | jq -c '.ticket_ids')"
  G8LDFISH_INTERNAL_RERUN_SOURCE_RUN_ID="$source_run_id"
  G8LDFISH_INTERNAL_RERUN_BASE_REF="$source_base_ref"
  G8LDFISH_INTERNAL_RERUN_BASE_COMMIT="$source_base_commit"
  G8LDFISH_INTERNAL_RERUN_RESTORED_IDS_JSON="$source_ids_json"
  G8LDFISH_INTERNAL_RERUN_SELECTED_IDS_JSON="$selected_ids_json"
  G8LDFISH_INTERNAL_RERUN_PLAN_FILE="$plan_file"
  RUN_BASE_REF="$source_base_ref"
  RUN_BASE_COMMIT="$source_base_commit"
  INTEGRATION_BASE_COMMIT="$source_base_commit"
  RERUN_EFFECTIVE_TICKETS_CSV="$(printf '%s\n' "$selected_ids_json" | _jq_text 'join(",")')"
  export G8LDFISH_INTERNAL_RERUN_SOURCE_RUN_ID G8LDFISH_INTERNAL_RERUN_BASE_REF
  export G8LDFISH_INTERNAL_RERUN_BASE_COMMIT G8LDFISH_INTERNAL_RERUN_RESTORED_IDS_JSON
  export G8LDFISH_INTERNAL_RERUN_SELECTED_IDS_JSON G8LDFISH_INTERNAL_RERUN_PLAN_FILE
  export RUN_BASE_REF RUN_BASE_COMMIT INTEGRATION_BASE_COMMIT RERUN_EFFECTIVE_TICKETS_CSV
  INTEGRATION_BRANCH="$(_integration_branch_name "$RUN_ID")"
  INTEGRATION_DIR="$(_orchestrator_worktrees_root)/$RUN_ID/integration"
  export INTEGRATION_BRANCH INTEGRATION_DIR
  _write_run_metadata
  _rerun_finalize_handoff "$plan_file"

  _run_logf 'Rerun restored %s ticket(s) from run %s; new run %s will execute %s ticket(s).' \
    "$(printf '%s\n' "$source_ids_json" | jq 'length')" \
    "$source_run_id" \
    "$target_run_id" \
    "$(printf '%s\n' "$selected_ids_json" | jq 'length')"
}
