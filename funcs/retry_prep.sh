#!/usr/bin/env bash
# retry_prep.sh — retry scope selection and launch prep helpers for g8ldfish runs

# ── Retry Scope Parsing ───────────────────────────────────────────────────────
_retry_run_selector() {
  local selector="${1:-latest}"
  if [[ "$selector" == "latest" ]]; then
    selector="$(_latest_run_id)"
  fi
  printf '%s\n' "$selector"
}

# ── Retry Lineage ──────────────────────────────────────────────────────────────
# A retry may create a new run id, but its code baseline still comes from the
# selected run. Resolve its recorded run-scoped branch before cleanup so missing
# or conflicting lineage fails before queue state is mutated.
_retry_source_lineage_before_prep_json() {
  local run_id="$1" expected_branch source_branch source_commit_before_prep base_ref
  local run_file summary_file state_file result_file integrated_result_commit
  local metadata_branch='' summary_branch='' inherited_source_commit='' metadata_branch_established='false'
  local processed_count=0 state_integrated_count=0 results_integrated_count=0
  local integrated_result_commits_json='[]' source_branch_required='false'

  expected_branch="$(_integration_branch_name "$run_id")"
  run_file="$(_orchestrator_runs_root)/$run_id/run.json"
  summary_file="$(_run_summary_file_for_id "$run_id")"
  state_file="$(_orchestrator_runs_root)/$run_id/state.json"

  if [[ -f "$run_file" ]]; then
    jq -e 'type == "object"' "$run_file" > /dev/null 2>&1 \
      || _error "Run $run_id has invalid retry lineage metadata in $run_file."
    metadata_branch="$(_jq_text '.integration_branch // empty' "$run_file")"
    metadata_branch_established="$(_jq_text '
      if has("integration_branch_established") then .integration_branch_established
      else ((.integration_branch // "") != "")
      end
    ' "$run_file")"
    inherited_source_commit="$(_jq_text '.retry.source_commit // empty' "$run_file")"
    if [[ -n "$inherited_source_commit" ]]; then
      [[ "$inherited_source_commit" =~ ^[0-9a-fA-F]{40,64}$ ]] \
        || _error "Run $run_id records an invalid inherited retry commit."
      git -C "$PROJECT_ROOT" cat-file -e "$inherited_source_commit^{commit}" 2>/dev/null \
        || _error "Run $run_id inherited retry commit '$inherited_source_commit', but that commit is unavailable."
    fi
  fi

  if [[ -f "$summary_file" ]] && jq -e 'type == "object"' "$summary_file" > /dev/null 2>&1; then
    summary_branch="$(_jq_text '.integration_branch // empty' "$summary_file")"
    processed_count="$(jq '(.processed // []) | length' "$summary_file")"
  fi
  if [[ -f "$state_file" ]] && jq -e 'type == "object"' "$state_file" > /dev/null 2>&1; then
    state_integrated_count="$(jq '[.tickets[]? | select(.phase == "completed" or .next_action == "integrated")] | length' "$state_file")"
    if [[ "$state_integrated_count" -gt "$processed_count" ]]; then
      processed_count="$state_integrated_count"
    fi
  fi
  if [[ -d "$(_orchestrator_runs_root)/$run_id/results" ]]; then
    while IFS= read -r result_file; do
      [[ -f "$result_file" ]] || continue
      integrated_result_commit="$(_jq_text '.integrated_commit_sha // empty' "$result_file" 2>/dev/null || true)"
      if [[ -n "$integrated_result_commit" ]]; then
        [[ "$integrated_result_commit" =~ ^[0-9a-fA-F]{40,64}$ ]] \
          || _error "Run $run_id result $(basename "$result_file") records an invalid integrated commit."
        git -C "$PROJECT_ROOT" cat-file -e "$integrated_result_commit^{commit}" 2>/dev/null \
          || _error "Run $run_id result $(basename "$result_file") records unavailable integrated commit '$integrated_result_commit'."
        integrated_result_commits_json="$(printf '%s\n' "$integrated_result_commits_json" | jq -c --arg commit "$integrated_result_commit" 'if index($commit) then . else . + [$commit] end')"
        results_integrated_count=$((results_integrated_count + 1))
      fi
    done < <(find "$(_orchestrator_runs_root)/$run_id/results" -maxdepth 1 -type f -name '*.json' -print)
    if [[ "$results_integrated_count" -gt "$processed_count" ]]; then
      processed_count="$results_integrated_count"
    fi
  fi

  if [[ -n "$metadata_branch" && -n "$summary_branch" && "$metadata_branch" != "$summary_branch" ]]; then
    _error "Run $run_id has conflicting integration branches in run metadata ('$metadata_branch') and summary ('$summary_branch')."
  fi
  source_branch="${metadata_branch:-${summary_branch:-$expected_branch}}"
  git check-ref-format --branch "$source_branch" > /dev/null 2>&1 \
    || _error "Run $run_id records invalid integration branch '$source_branch'."

  if ! _branch_exists "$source_branch"; then
    if [[ "$metadata_branch_established" == 'true' || "$processed_count" -gt 0 ]]; then
      _error "Run $run_id has integrated work, but source branch '$source_branch' is missing. Restore that branch before retrying so completed work is not lost."
    fi
  fi
  if _branch_exists "$source_branch"; then
    source_commit_before_prep="$(git -C "$PROJECT_ROOT" rev-parse --verify "refs/heads/$source_branch^{commit}")" \
      || _error "Could not resolve integration commit for retry source run $run_id on branch '$source_branch'."
    if [[ -n "$inherited_source_commit" ]] && ! git -C "$PROJECT_ROOT" merge-base --is-ancestor "$inherited_source_commit" "$source_commit_before_prep"; then
      _error "Run $run_id integration branch '$source_branch' does not contain its inherited retry commit '$inherited_source_commit'."
    fi
  elif [[ -n "$inherited_source_commit" ]]; then
    source_commit_before_prep="$inherited_source_commit"
  else
    base_ref="$(_base_ref)"
    source_commit_before_prep="$(git -C "$PROJECT_ROOT" rev-parse --verify "$base_ref^{commit}")" \
      || _error "Could not resolve base commit '$base_ref' for retry source run $run_id."
  fi
  while IFS= read -r integrated_result_commit; do
    [[ -n "$integrated_result_commit" ]] || continue
    git -C "$PROJECT_ROOT" merge-base --is-ancestor "$integrated_result_commit" "$source_commit_before_prep" \
      || _error "Run $run_id source commit '$source_commit_before_prep' does not contain recorded integrated commit '$integrated_result_commit'."
  done < <(printf '%s\n' "$integrated_result_commits_json" | _jq_text '.[]')
  if [[ "$metadata_branch_established" == 'true' || "$processed_count" -gt 0 ]]; then
    source_branch_required='true'
  fi

  jq -nc \
    --arg source_run_id "$run_id" \
    --arg source_integration_branch "$source_branch" \
    --arg inherited_source_commit "$inherited_source_commit" \
    --arg source_commit_before_prep "$source_commit_before_prep" \
    --argjson source_branch_required "$source_branch_required" \
    --argjson processed_count "$processed_count" \
    '{
      source_run_id:$source_run_id,
      source_integration_branch:$source_integration_branch,
      inherited_source_commit:(if $inherited_source_commit == "" then null else $inherited_source_commit end),
      source_commit_before_prep:$source_commit_before_prep,
      source_branch_required:$source_branch_required,
      processed_count:$processed_count
    }'
}

# Retry prep can recover a stale completed attempt into the source integration
# branch. Capture the immutable source commit afterwards so the new run includes
# every integration that prep made authoritative.
_retry_source_lineage_after_prep_json() {
  local lineage_json="$1" source_run_id source_branch inherited_source_commit source_branch_required source_commit baseline_kind base_ref

  source_run_id="$(printf '%s\n' "$lineage_json" | _jq_text '.source_run_id')"
  source_branch="$(printf '%s\n' "$lineage_json" | _jq_text '.source_integration_branch')"
  inherited_source_commit="$(printf '%s\n' "$lineage_json" | _jq_text '.inherited_source_commit // empty')"
  source_branch_required="$(printf '%s\n' "$lineage_json" | _jq_text '.source_branch_required // false')"
  if [[ "$source_branch_required" == 'true' ]] && ! _branch_exists "$source_branch"; then
    _error "Retry preparation removed required source branch '$source_branch' for run $source_run_id. Restore that branch before retrying so integrated work is not lost."
  fi
  if _branch_exists "$source_branch"; then
    source_commit="$(git -C "$PROJECT_ROOT" rev-parse --verify "refs/heads/$source_branch^{commit}")" \
      || _error "Could not resolve integration commit for retry source run $source_run_id on branch '$source_branch'."
    if [[ -n "$inherited_source_commit" ]] && ! git -C "$PROJECT_ROOT" merge-base --is-ancestor "$inherited_source_commit" "$source_commit"; then
      _error "Run $source_run_id integration branch '$source_branch' does not contain its inherited retry commit '$inherited_source_commit'."
    fi
    baseline_kind='integration_branch'
  elif [[ -n "$inherited_source_commit" ]]; then
    source_commit="$inherited_source_commit"
    source_branch=''
    baseline_kind='inherited_retry'
  else
    base_ref="$(_base_ref)"
    source_commit="$(git -C "$PROJECT_ROOT" rev-parse --verify "$base_ref^{commit}")" \
      || _error "Could not resolve base commit '$base_ref' for retry source run $source_run_id."
    source_branch=''
    baseline_kind='base_branch'
  fi

  printf '%s\n' "$lineage_json" | jq -c \
    --arg source_integration_branch "$source_branch" \
    --arg source_commit "$source_commit" \
    --arg baseline_kind "$baseline_kind" \
    '. + {
      source_integration_branch:(if $source_integration_branch == "" then null else $source_integration_branch end),
      source_commit:$source_commit,
      baseline_kind:$baseline_kind
    }'
}

_retry_validate_fresh_target() {
  local run_id="$1" target_branch

  target_branch="$(_integration_branch_name "$run_id")"
  if _branch_exists "$target_branch"; then
    _error "Retry target branch '$target_branch' already exists. Retry requires a new run id and will not mutate ticket state for an ambiguous target."
  fi
}

_retry_newer_conflicting_integrated_run_ids_json() {
  local source_run_id="$1" source_commit="$2" run_dir run_id run_branch run_commit summary_file state_file result_file result_commit integrated_count state_count result_conflict ids_json='[]'

  for run_dir in "$(_orchestrator_runs_root)"/* "$ORCHESTRATOR_ROOT/failed-runs"/*/run; do
    [[ -d "$run_dir" ]] || continue
    summary_file="$run_dir/summary.json"
    state_file="$run_dir/state.json"
    run_id=''
    if [[ -f "$run_dir/run.json" ]] && jq -e 'type == "object"' "$run_dir/run.json" > /dev/null 2>&1; then
      run_id="$(_jq_text '.run_id // empty' "$run_dir/run.json")"
    elif [[ -f "$summary_file" ]] && jq -e 'type == "object"' "$summary_file" > /dev/null 2>&1; then
      run_id="$(_jq_text '.run_id // empty' "$summary_file")"
    elif [[ -f "$state_file" ]] && jq -e 'type == "object"' "$state_file" > /dev/null 2>&1; then
      run_id="$(_jq_text '.run_id // empty' "$state_file")"
    fi
    [[ "$run_id" =~ ^[0-9]+$ ]] || continue
    ((10#$run_id > 10#$source_run_id)) || continue

    integrated_count=0
    result_conflict='false'
    if [[ -f "$summary_file" ]] && jq -e 'type == "object"' "$summary_file" > /dev/null 2>&1; then
      integrated_count="$(jq '(.processed // []) | length' "$summary_file")"
    fi
    if [[ -f "$state_file" ]] && jq -e 'type == "object"' "$state_file" > /dev/null 2>&1; then
      state_count="$(jq '[.tickets[]? | select(.phase == "completed" or .next_action == "integrated")] | length' "$state_file")"
      if [[ "$state_count" -gt "$integrated_count" ]]; then
        integrated_count="$state_count"
      fi
    fi
    if [[ -d "$run_dir/results" ]]; then
      while IFS= read -r result_file; do
        [[ -f "$result_file" ]] || continue
        result_commit="$(_jq_text '.integrated_commit_sha // empty' "$result_file" 2>/dev/null || true)"
        if [[ -n "$result_commit" ]]; then
          integrated_count=$((integrated_count + 1))
          if ! [[ "$result_commit" =~ ^[0-9a-fA-F]{40,64}$ ]] \
            || ! git -C "$PROJECT_ROOT" cat-file -e "$result_commit^{commit}" 2>/dev/null \
            || ! git -C "$PROJECT_ROOT" merge-base --is-ancestor "$result_commit" "$source_commit"; then
            result_conflict='true'
          fi
        fi
      done < <(find "$run_dir/results" -maxdepth 1 -type f -name '*.json' -print)
    fi
    if [[ "$integrated_count" -gt 0 ]]; then
      run_branch=''
      if [[ -f "$run_dir/run.json" ]] && jq -e 'type == "object"' "$run_dir/run.json" > /dev/null 2>&1; then
        run_branch="$(_jq_text '.integration_branch // empty' "$run_dir/run.json")"
      elif [[ -f "$summary_file" ]]; then
        run_branch="$(_jq_text '.integration_branch // empty' "$summary_file")"
      fi
      run_commit=''
      if [[ -n "$run_branch" ]] && _branch_exists "$run_branch"; then
        run_commit="$(git -C "$PROJECT_ROOT" rev-parse --verify "refs/heads/$run_branch^{commit}" 2>/dev/null || true)"
      fi
      if [[ "$result_conflict" == 'true' || -z "$run_commit" ]] || ! git -C "$PROJECT_ROOT" merge-base --is-ancestor "$run_commit" "$source_commit"; then
        ids_json="$(printf '%s\n' "$ids_json" | jq -c --arg id "$(printf '%03d' "$((10#$run_id))")" 'if index($id) then . else . + [$id] end')"
      fi
    fi
  done

  printf '%s\n' "$ids_json" | jq -c 'sort'
}

_retry_validate_lineage_head() {
  local source_run_id="$1" source_commit="$2" conflicting_integrated_json

  conflicting_integrated_json="$(_retry_newer_conflicting_integrated_run_ids_json "$source_run_id" "$source_commit")"
  if [[ "$(printf '%s\n' "$conflicting_integrated_json" | jq 'length')" -gt 0 ]]; then
    _error "Run $source_run_id is not the current integrated lineage. Run(s) $(printf '%s\n' "$conflicting_integrated_json" | jq -r 'join(", ")') contain completed work that is not represented by its source commit; retry the newest applicable lineage so Git and ticket state stay aligned."
  fi
}

_retry_require_clean_stale_recovery() {
  local recovered_json="$1" error_count first_error

  printf '%s\n' "$recovered_json" | jq -e 'type == "array"' > /dev/null 2>&1 \
    || _error 'Stale attempt recovery returned invalid evidence before retry preparation.'
  error_count="$(printf '%s\n' "$recovered_json" | jq '[.[]? | select(.status == "error")] | length')"
  [[ "$error_count" -eq 0 ]] && return 0
  first_error="$(printf '%s\n' "$recovered_json" | _jq_text '[.[]? | select(.status == "error")][0].error // "unknown stale recovery error"')"
  _error "Stale attempt recovery failed before retry mutation: $first_error"
}

# ── Retry Preparation Entrypoint ──────────────────────────────────────────────
# Retry delegates mutation/archive work to clean helpers so destructive behavior
# stays in one lifecycle module.
_run_retry_prep() {
  local run_id summary_file tickets_csv ticket_id tickets_json first_ticket_json
  local run_ids_to_clean_json retry_backlog_mode clean_prep_json delete_branches
  local cohort_ids_json all_tickets_json backlog_status cohort_backlog_ids_json
  local unfinished_ids_json out_of_cohort_ids completed_ids

  run_id="$(_retry_run_selector "${RUN_REQUESTED:-latest}")"
  _run_logf 'Preparing retry from run %s.' "$run_id"
  summary_file="$(_run_summary_file_for_id "$run_id")"
  run_ids_to_clean_json="$(if [[ "${RETRY_RESET:-false}" == 'true' ]]; then _clean_all_run_ids_json; else jq -nc --arg id "$run_id" 'if $id == "" then [] else [$id] end'; fi)"
  retry_backlog_mode="${RETRY_BACKLOG_MODE:-failed}"

  tickets_csv="${RETRY_TICKETS_CSV:-}"
  if [[ -n "$tickets_csv" ]]; then
    tickets_json="$(jq -nc --arg tickets "$tickets_csv" '$tickets | split(",") | map(gsub("^ +| +$"; "")) | map(select(length > 0)) | unique')"
    if ! cohort_ids_json="$(_clean_ticket_cohort_ids_json "$run_id")"; then
      [[ -z "$cohort_ids_json" ]] || printf '%s\n' "$cohort_ids_json"
      exit 1
    fi
    if ! unfinished_ids_json="$(_clean_unfinished_ticket_cohort_ids_json "$run_id")"; then
      [[ -z "$unfinished_ids_json" ]] || printf '%s\n' "$unfinished_ids_json"
      exit 1
    fi
    out_of_cohort_ids="$(jq -nr --argjson selected "$tickets_json" --argjson cohort "$cohort_ids_json" '$selected - $cohort | join(",")')"
    [[ -z "$out_of_cohort_ids" ]] \
      || _error "Retry ticket ids are outside source run $run_id's recorded cohort: $out_of_cohort_ids"
    completed_ids="$(jq -nr --argjson selected "$tickets_json" --argjson unfinished "$unfinished_ids_json" '$selected - $unfinished | join(",")')"
    [[ -z "$completed_ids" ]] \
      || _error "Retry ticket ids are already completed in source run $run_id: $completed_ids"
    if [[ "$(printf '%s\n' "$tickets_json" | jq 'length')" -eq 1 ]]; then
      ticket_id="$(printf '%s\n' "$tickets_json" | _jq_text '.[0]')"
    fi
  else
    if ! tickets_json="$(_clean_ticket_candidates_json "$run_id")"; then
      [[ -z "$tickets_json" ]] || printf '%s\n' "$tickets_json"
      exit 1
    fi
    if [[ "$(printf '%s\n' "$tickets_json" | jq 'length')" -eq 1 ]]; then
      ticket_id="$(printf '%s\n' "$tickets_json" | _jq_text '.[0]')"
    elif [[ "$(printf '%s\n' "$tickets_json" | jq 'length')" -eq 0 ]]; then
      tickets_json='[]'
    fi
  fi

  if [[ "$retry_backlog_mode" == 'all' ]]; then
    if ! cohort_ids_json="$(_clean_ticket_cohort_ids_json "$run_id")"; then
      [[ -z "$cohort_ids_json" ]] || printf '%s\n' "$cohort_ids_json"
      exit 1
    fi
    if ! backlog_status="$(_adapter_operation_backlog_status)"; then
      [[ -z "$backlog_status" ]] || printf '%s\n' "$backlog_status"
      exit 1
    fi
    if ! all_tickets_json="$(_adapter_operation_load_all_tickets)"; then
      [[ -z "$all_tickets_json" ]] || printf '%s\n' "$all_tickets_json"
      exit 1
    fi
    cohort_backlog_ids_json="$(printf '%s\n' "$all_tickets_json" | jq -c \
      --arg status "$backlog_status" \
      --argjson cohort "$cohort_ids_json" \
      '[.[]? | (.id | tostring) as $id | select(($cohort | index($id)) != null and (.status // "") == $status) | $id]')"
    tickets_json="$(jq -nc --argjson selected "$tickets_json" --argjson backlog "$cohort_backlog_ids_json" '$selected + $backlog | unique')"
  fi

  if [[ "$retry_backlog_mode" == 'leave' ]]; then
    if ! tickets_json="$(_clean_without_backlog_ids_json "$tickets_json")"; then
      [[ -z "$tickets_json" ]] || printf '%s\n' "$tickets_json"
      exit 1
    fi
  fi

  delete_branches='false'
  [[ "${RETRY_RESET:-false}" == 'true' ]] && delete_branches='true'
  if ! clean_prep_json="$(_clean_prepare_retry_runs_json "$run_ids_to_clean_json" "$tickets_json" selected "${RETRY_SCALE:-false}" "$delete_branches" "Retry source run $run_id")"; then
    [[ -z "$clean_prep_json" ]] || printf '%s\n' "$clean_prep_json"
    exit 1
  fi
  first_ticket_json="$(printf '%s\n' "$clean_prep_json" | jq -c '.tickets[0] // null')"

  RETRY_SUMMARY_JSON="$(jq -n \
    --arg project_root "$PROJECT_ROOT" \
    --arg config_root "$CONFIG_ROOT" \
    --arg run_id "$run_id" \
    --arg summary_file "$summary_file" \
    --argjson prep "$clean_prep_json" \
    --argjson ticket "$first_ticket_json" \
    '{
      ok: true,
      project_root: $project_root,
      config_root: $config_root,
      run_id: $run_id,
      summary_file: $summary_file,
      tickets: $prep.tickets,
      ticket: $ticket,
      actions: ($prep.actions + {
        failure_count: ($ticket.actions.failure_count // null),
        approval_pending: ($ticket.actions.approval_pending // "not_pending"),
        move_ready: ($ticket.actions.move_ready // "skipped"),
        size: ($ticket.actions.size // "skipped")
      })
    }')"
  export RETRY_SUMMARY_JSON
}
