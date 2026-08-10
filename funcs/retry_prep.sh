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
_retry_source_advancement_matches_recovery() {
  local source_run_id="$1" source_commit_before="$2" source_commit_after="$3" prep_json="${4:-}"
  local recovered_ids_json actual_commits_json='[]' expected_commits_json='[]' ticket_id result_file integrated_commit

  [[ -n "$prep_json" ]] || prep_json='{}'
  [[ "$source_commit_before" != "$source_commit_after" ]] || return 0
  recovered_ids_json="$(printf '%s\n' "$prep_json" | jq -c '[.actions.recovered_attempts[]? | select(.status == "recovered") | .ticket_id | tostring] | unique' 2>/dev/null || printf '[]\n')"
  actual_commits_json="$(git -C "$PROJECT_ROOT" rev-list --reverse "$source_commit_before..$source_commit_after" \
    | jq -Rsc 'split("\n") | map(select(length > 0))')" || return 1
  while IFS= read -r ticket_id; do
    [[ -n "$ticket_id" ]] || continue
    for result_file in "$(_orchestrator_runs_root)/$source_run_id/results/$ticket_id.json" \
      "$(_orchestrator_runs_root)/$source_run_id/results/$ticket_id".attempt-*.json; do
      [[ -f "$result_file" ]] || continue
      integrated_commit="$(_jq_text '.integrated_commit_sha // empty' "$result_file" 2>/dev/null || true)"
      [[ "$integrated_commit" =~ ^[0-9a-fA-F]{40,64}$ ]] || continue
      expected_commits_json="$(printf '%s\n' "$expected_commits_json" | jq -c --arg commit "$integrated_commit" 'if index($commit) then . else . + [$commit] end')"
    done
  done < <(printf '%s\n' "$recovered_ids_json" | _jq_text '.[]')
  jq -en --argjson actual "$actual_commits_json" --argjson expected "$expected_commits_json" \
    '($actual | length) > 0 and ($actual | length) == ($expected | length) and all($actual[] as $commit; ($expected | index($commit)) != null)' >/dev/null
}

_retry_source_lineage_after_prep_json() {
  local lineage_json="$1" prep_json="${2:-}" source_run_id source_branch inherited_source_commit source_branch_required source_commit source_commit_before_prep baseline_kind base_ref

  [[ -n "$prep_json" ]] || prep_json='{}'
  source_run_id="$(printf '%s\n' "$lineage_json" | _jq_text '.source_run_id')"
  source_branch="$(printf '%s\n' "$lineage_json" | _jq_text '.source_integration_branch')"
  inherited_source_commit="$(printf '%s\n' "$lineage_json" | _jq_text '.inherited_source_commit // empty')"
  source_commit_before_prep="$(printf '%s\n' "$lineage_json" | _jq_text '.source_commit_before_prep')"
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
  git -C "$PROJECT_ROOT" merge-base --is-ancestor "$source_commit_before_prep" "$source_commit" \
    || _error "Retry preparation moved run $source_run_id to an unrelated source commit. Ticket state was not handed to a new run."
  _retry_source_advancement_matches_recovery "$source_run_id" "$source_commit_before_prep" "$source_commit" "$prep_json" \
    || _error "Retry preparation advanced run $source_run_id with commits that are not proven stale-attempt recovery. Ticket state was not handed to a new run."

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

_retry_context_json_for_ticket() {
  local source_run_id="$1" ticket_id="$2" source_dir result_file='' summary_file issue_json='null' result_json='null'

  source_dir="$(_orchestrator_runs_root)/$source_run_id"
  summary_file="$source_dir/summary.json"
  if [[ -f "$source_dir/results/$ticket_id.json" && ! -L "$source_dir/results/$ticket_id.json" ]] \
    && jq -e 'type == "object"' "$source_dir/results/$ticket_id.json" >/dev/null 2>&1; then
    result_file="$source_dir/results/$ticket_id.json"
  else
    result_file="$(find "$source_dir/results" -maxdepth 1 -type f -name "$ticket_id.attempt-*.json" -print 2>/dev/null | sort -V | tail -1 || true)"
    [[ -n "$result_file" && ! -L "$result_file" ]] || result_file=''
  fi
  if [[ -n "$result_file" ]] && jq -e 'type == "object"' "$result_file" >/dev/null 2>&1; then
    result_json="$(jq -c '.' "$result_file")"
  fi
  if [[ -f "$summary_file" && ! -L "$summary_file" ]] && jq -e 'type == "object"' "$summary_file" >/dev/null 2>&1; then
    issue_json="$(jq -c --arg id "$ticket_id" '[.issues[]? | select((.id | tostring) == $id)][0] // null' "$summary_file")"
  fi

  jq -nc \
    --arg source_run_id "$source_run_id" \
    --arg ticket_id "$ticket_id" \
    --argjson result "$result_json" \
    --argjson issue "$issue_json" '
    def pick($primary; $fallback; $default):
      if ($primary != null and $primary != "") then $primary
      elif ($fallback != null and $fallback != "") then $fallback
      else $default end;
    {
      schema_version:"1",
      source_run_id:$source_run_id,
      id:$ticket_id,
      ticket_id:$ticket_id,
      status:pick($result.status; $issue.status; "failed"),
      reason:pick($result.reason; $issue.reason; "retry_boundary"),
      summary:pick($result.summary; $issue.summary; "The source run stopped before this ticket completed."),
      recommended_fix:pick($result.recommended_fix; $issue.recommended_fix; "Use the source-run evidence to complete this ticket without reopening integrated work."),
      agent_fix_prompt:pick($result.agent_fix_prompt; $issue.agent_fix_prompt; "Complete this ticket from the preserved retry baseline and verify its acceptance criteria."),
      recommended_next_step:pick($result.recommended_next_step; $issue.recommended_next_step; "retry_continue"),
      unmet_acceptance:($result.unmet_acceptance // []),
      unmet_proof:($result.unmet_proof // []),
      quality_review:($result.quality_review // null),
      independent_verification:($result.independent_verification // null),
      completion_report:($result.completion_report // null),
      phase:($result.phase // null),
      integrated_commit_sha:($result.integrated_commit_sha // null),
      integration_branch:($result.integration_branch // null),
      provisional_integration:($result.provisional_integration // false),
      pending_proof:($result.pending_proof // false),
      implementation_status:($result.implementation_status // "incomplete"),
      local_verification_status:($result.local_verification_status // "not_run"),
      proof_status:($result.proof_status // "not_run"),
      timed_out:($result.timed_out // false),
      worker_timeout_retry_count:($result.worker_timeout_retry_count // 0)
    }'
}

_retry_install_context_artifacts() {
  local source_run_id="$1" target_run_dir="$2" ticket_ids_json="$3" ticket_id context_dir target_file tmp_file

  context_dir="$target_run_dir/retry-context"
  mkdir -p "$context_dir"
  while IFS= read -r ticket_id; do
    [[ -n "$ticket_id" ]] || continue
    target_file="$context_dir/$ticket_id.json"
    tmp_file="$target_file.tmp.$$"
    _retry_context_json_for_ticket "$source_run_id" "$ticket_id" > "$tmp_file"
    jq -e --arg source "$source_run_id" --arg id "$ticket_id" '
      type == "object" and .schema_version == "1" and .source_run_id == $source
      and .ticket_id == $id and (.reason | type == "string" and length > 0)
    ' "$tmp_file" >/dev/null 2>&1 \
      || { rm -f "$tmp_file"; _error "Retry context for ticket #$ticket_id is invalid."; }
    mv "$tmp_file" "$target_file"
  done < <(printf '%s\n' "$ticket_ids_json" | _jq_text '.[]')
}

# ── Retry Preparation Entrypoint ──────────────────────────────────────────────
# Retry delegates mutation/archive work to clean helpers so destructive behavior
# stays in one lifecycle module.
_run_retry_prep() {
  local run_id summary_file ticket_id tickets_json first_ticket_json
  local run_ids_to_clean_json clean_prep_json unfinished_ids_json priority_ids_json

  run_id="$(_retry_run_selector "${RUN_REQUESTED:-latest}")"
  _run_logf 'Preparing retry from run %s.' "$run_id"
  summary_file="$(_run_summary_file_for_id "$run_id")"
  run_ids_to_clean_json="$(jq -nc --arg id "$run_id" 'if $id == "" then [] else [$id] end')"
  if ! unfinished_ids_json="$(_clean_unfinished_ticket_cohort_ids_json "$run_id")"; then
    [[ -z "$unfinished_ids_json" ]] || printf '%s\n' "$unfinished_ids_json"
    exit 1
  fi
  if ! priority_ids_json="$(_clean_ticket_candidates_json "$run_id")"; then
    [[ -z "$priority_ids_json" ]] || printf '%s\n' "$priority_ids_json"
    exit 1
  fi
  tickets_json="$(jq -nc --argjson unfinished "$unfinished_ids_json" --argjson priority "$priority_ids_json" '
    reduce (($priority | map(. as $id | select(($unfinished | index($id)) != null))) + $unfinished)[] as $id
      ([]; if index($id) then . else . + [$id] end)
  ')"
  if [[ "$(printf '%s\n' "$tickets_json" | jq 'length')" -eq 1 ]]; then
    ticket_id="$(printf '%s\n' "$tickets_json" | _jq_text '.[0]')"
  fi

  if ! clean_prep_json="$(_clean_prepare_retry_runs_json "$run_ids_to_clean_json" "$tickets_json" selected false "Retry source run $run_id")"; then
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
