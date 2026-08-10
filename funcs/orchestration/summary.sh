#!/usr/bin/env bash
# summary.sh — run-summary helpers for g8ldfish orchestration
#
# Run metadata, summary, final goal checks, and ready-ticket selection helpers.
# Per-ticket success is not enough for a PR-ready run; this module also records
# the integrated spec reevaluation and recovery recommendation when the backlog
# has been fully processed.

# ── Run ID Allocation ─────────────────────────────────────────────────────────
_latest_run_id() {
  local path=""
  local run_id=""

  [[ -d "$(_orchestrator_runs_root)" ]] || return 0
  for path in "$(_orchestrator_runs_root)"/*; do
    [[ -d "$path" ]] || continue
    run_id="$(basename "$path")"
    [[ "$run_id" =~ ^[0-9]+$ ]] || continue
    printf '%s\n' "$run_id"
  done | sort -n | tail -1 || true
}

_allocated_run_ids_from_numeric_dirs() {
  local root="$1"
  local path=""
  local run_id=""

  [[ -d "$root" ]] || return 0
  for path in "$root"/*; do
    [[ -d "$path" ]] || continue
    run_id="$(basename "$path")"
    [[ "$run_id" =~ ^[0-9]+$ ]] || continue
    printf '%03d\n' "$((10#$run_id))"
  done
}

_allocated_run_ids_from_archives() {
  local root="$1"
  local path=""
  local archive_name=""
  local run_id=""

  [[ -d "$root" ]] || return 0
  for path in "$root"/*; do
    [[ -d "$path" ]] || continue
    archive_name="$(basename "$path")"
    [[ "$archive_name" =~ ^([0-9]+)- ]] || continue
    run_id="${BASH_REMATCH[1]}"
    printf '%03d\n' "$((10#$run_id))"
  done
}

_latest_allocated_run_id() {
  {
    _allocated_run_ids_from_numeric_dirs "$(_orchestrator_runs_root)"
    _allocated_run_ids_from_numeric_dirs "$(_orchestrator_worktrees_root)"
    _allocated_run_ids_from_archives "$ORCHESTRATOR_ROOT/failed-runs"
  } | sort -n | tail -1 || true
}

_next_fresh_run_id() {
  local latest=""

  latest="$(_latest_allocated_run_id)"
  if [[ -z "$latest" ]]; then
    printf '001\n'
  else
    printf '%03d\n' "$((10#$latest + 1))"
  fi
}

# ── Summary Artifact Paths ────────────────────────────────────────────────────
_run_summary_file_for_id() {
  local run_id="$1"
  printf '%s/%s/summary.json' "$(_orchestrator_runs_root)" "$run_id"
}

_run_ticket_cohort_file_for_id() {
  local run_id="$1"
  printf '%s/%s/ticket-cohort.json' "$(_orchestrator_runs_root)" "$run_id"
}

_run_finalization_trust_root() {
  printf '%s/runtime/run-trust' "$ORCHESTRATOR_ROOT"
}

_run_finalization_trust_file_for_id() {
  local run_id="$1"
  printf '%s/%s.json' "$(_run_finalization_trust_root)" "$run_id"
}

_run_ticket_cohort_file_is_valid() {
  local cohort_file="$1" expected_run_id="$2"

  jq -e --arg run_id "$expected_run_id" '
    type == "object" and
    .schema_version == "1" and
    .run_id == $run_id and
    (.captured_at | type == "string" and length > 0) and
    (.base | type == "object") and
    (.base.ref | type == "string" and length > 0) and
    (.base.commit | type == "string" and test("^[0-9a-fA-F]{40,64}$")) and
    (.ticket_ids | type == "array") and
    (.tickets | type == "array") and
    all(.ticket_ids[]?; type == "string" and test("^[A-Za-z0-9][A-Za-z0-9._-]{0,79}$")) and
    (.ticket_ids | length) == (.ticket_ids | unique | length) and
    all(.tickets[]?;
      . as $ticket
      | type == "object" and
      (.id | type == "string") and
      (.title | type == "string") and
      (.status | type == "string" and length > 0) and
      has("failure_count") and
      (.failure_count | type == "number" and floor == . and . >= 0) and
      has("approval_entry") and
      (($ticket.approval_entry == null) or
        (($ticket.approval_entry | type) == "object" and
         ($ticket.approval_entry.id | tostring) == $ticket.id))) and
    [.tickets[].id] == .ticket_ids
  ' "$cohort_file" > /dev/null 2>&1
}

_run_finalization_trust_json_is_valid() {
  local trust_file="$1" expected_run_id="$2"
  local cohort_file cohort_oid recorded_oid branch

  [[ -f "$trust_file" && ! -L "$trust_file" ]] || return 1
  _path_has_symlink_component_below_project "$trust_file" && return 1
  jq -e --arg run_id "$expected_run_id" '
    type == "object" and
    .schema_version == 1 and
    .run_id == $run_id and
    (.captured_at | type == "string" and length > 0) and
    (.integration_branch | type == "string" and length > 0) and
    (.integration_head | type == "string" and test("^[0-9a-fA-F]{40,64}$")) and
    (.cohort | type == "object") and
    (.cohort.oid | type == "string" and test("^[0-9a-fA-F]{40,64}$")) and
    (.cohort.ticket_ids | type == "array") and
    all(.cohort.ticket_ids[]?; type == "string" and test("^[A-Za-z0-9][A-Za-z0-9._-]{0,79}$")) and
    (.base | type == "object") and
    (.base.ref | type == "string" and length > 0) and
    (.base.commit | type == "string" and test("^[0-9a-fA-F]{40,64}$"))
  ' "$trust_file" > /dev/null 2>&1 || return 1

  branch="$(_jq_text '.integration_branch' "$trust_file")"
  git -C "$PROJECT_ROOT" check-ref-format "refs/heads/$branch" > /dev/null 2>&1 || return 1
  cohort_file="$(_run_ticket_cohort_file_for_id "$expected_run_id")"
  [[ -f "$cohort_file" && ! -L "$cohort_file" ]] || return 1
  _path_has_symlink_component_below_project "$cohort_file" && return 1
  _run_ticket_cohort_file_is_valid "$cohort_file" "$expected_run_id" || return 1
  cohort_oid="$(git -C "$PROJECT_ROOT" hash-object --no-filters "$cohort_file" 2>/dev/null || true)"
  recorded_oid="$(_jq_text '.cohort.oid' "$trust_file")"
  [[ -n "$cohort_oid" && "$cohort_oid" == "$recorded_oid" ]] || return 1
  jq -e --slurpfile cohort "$cohort_file" '
    .base == $cohort[0].base and .cohort.ticket_ids == $cohort[0].ticket_ids
  ' "$trust_file" > /dev/null 2>&1
}

_run_finalization_trust_matches() {
  local run_id="$1" branch="$2" head="$3" trust_file

  trust_file="$(_run_finalization_trust_file_for_id "$run_id")"
  _run_finalization_trust_json_is_valid "$trust_file" "$run_id" || return 1
  jq -e --arg branch "$branch" --arg head "$head" \
    '.integration_branch == $branch and .integration_head == $head' \
    "$trust_file" > /dev/null 2>&1
}

_ensure_run_finalization_trust() {
  local run_id="$1" branch="$2" head="$3"
  local trust_root trust_file cohort_file cohort_oid trust_json

  [[ "$run_id" =~ ^[0-9]+$ ]] || _error "Cannot establish finalization trust for invalid run id: $run_id"
  [[ "$head" =~ ^[0-9a-fA-F]{40,64}$ ]] || _error "Cannot establish finalization trust without an exact integration head."
  git -C "$PROJECT_ROOT" check-ref-format "refs/heads/$branch" > /dev/null 2>&1 \
    || _error "Cannot establish finalization trust for invalid integration branch: $branch"
  cohort_file="$(_run_ticket_cohort_file_for_id "$run_id")"
  [[ -f "$cohort_file" && ! -L "$cohort_file" ]] \
    || _error "Cannot establish finalization trust without a regular immutable ticket cohort."
  _path_has_symlink_component_below_project "$cohort_file" \
    && _error "Refusing to establish finalization trust through a symbolic-link cohort path: $cohort_file"
  _run_ticket_cohort_file_is_valid "$cohort_file" "$run_id" \
    || _error "Cannot establish finalization trust without a valid immutable ticket cohort."
  cohort_oid="$(git -C "$PROJECT_ROOT" hash-object --no-filters "$cohort_file")"
  trust_root="$(_run_finalization_trust_root)"
  trust_file="$(_run_finalization_trust_file_for_id "$run_id")"
  _path_has_symlink_component_below_project "$trust_file" \
    && _error "Refusing to establish finalization trust through a symbolic-link path: $trust_file"
  mkdir -p "$trust_root"

  if [[ -e "$trust_file" || -L "$trust_file" ]]; then
    _run_finalization_trust_matches "$run_id" "$branch" "$head" \
      || _error "Run $run_id finalization trust is invalid or conflicts with the current integration identity."
    return 0
  fi

  trust_json="$(jq -nc \
    --argjson schema_version 1 \
    --arg run_id "$run_id" \
    --arg captured_at "$(_timestamp)" \
    --arg integration_branch "$branch" \
    --arg integration_head "$head" \
    --arg cohort_oid "$cohort_oid" \
    --slurpfile cohort "$cohort_file" \
    '{
      schema_version:$schema_version,
      run_id:$run_id,
      captured_at:$captured_at,
      integration_branch:$integration_branch,
      integration_head:$integration_head,
      cohort:{oid:$cohort_oid,ticket_ids:$cohort[0].ticket_ids},
      base:$cohort[0].base
    }')"
  printf '%s\n' "$trust_json" | _atomic_replace_canonical_file "$trust_file" 'run finalization trust'
  _run_finalization_trust_matches "$run_id" "$branch" "$head" \
    || _error "Run $run_id finalization trust did not verify after installation."
}

_write_run_ticket_cohort() {
  local tickets_json="$1" ticket_ids_json="$2" cohort_file tmp_file tickets_snapshot_json='[]'
  local ticket_id ticket_json failure_count approval_entry approval_file

  cohort_file="$(_run_ticket_cohort_file_for_id "$RUN_ID")"
  if [[ -f "$cohort_file" ]]; then
    _run_ticket_cohort_file_is_valid "$cohort_file" "$RUN_ID" \
      || _error "Run $RUN_ID has an invalid ticket cohort artifact: $cohort_file"
    return 0
  fi
  [[ -n "${RUN_BASE_REF:-}" ]] || _error "Run $RUN_ID is missing its immutable base ref before cohort capture."
  [[ "${RUN_BASE_COMMIT:-}" =~ ^[0-9a-fA-F]{40,64}$ ]] \
    || _error "Run $RUN_ID is missing its immutable base commit before cohort capture."
  approval_file="$(_approval_pending_file)"

  while IFS= read -r ticket_id; do
    [[ -n "$ticket_id" ]] || continue
    ticket_json="$(printf '%s\n' "$tickets_json" | jq -c --arg id "$ticket_id" 'map(select((.id | tostring) == $id))[0] // empty')"
    [[ -n "$ticket_json" ]] || _error "Run $RUN_ID could not snapshot selected ticket #$ticket_id."
    failure_count="$(_adapter_operation_get_ticket_failures "$ticket_id")"
    approval_entry='null'
    if [[ -f "$approval_file" ]]; then
      approval_entry="$(jq -c --arg id "$ticket_id" '[.tickets[]? | select((.id | tostring) == $id)][0] // null' "$approval_file")"
    fi
    tickets_snapshot_json="$(printf '%s\n' "$tickets_snapshot_json" | jq -c \
      --argjson ticket "$ticket_json" \
      --argjson failure_count "$failure_count" \
      --argjson approval_entry "$approval_entry" \
      '. + [{
        id:($ticket.id | tostring),
        title:($ticket.title // ""),
        status:($ticket.status // ""),
        failure_count:$failure_count,
        approval_entry:$approval_entry
      }]')"
  done < <(printf '%s\n' "$ticket_ids_json" | _jq_text '.[]')

  tmp_file="${cohort_file}.tmp.$$"
  jq -n \
    --arg schema_version '1' \
    --arg run_id "$RUN_ID" \
    --arg captured_at "$(_timestamp)" \
    --arg base_ref "$RUN_BASE_REF" \
    --arg base_commit "$RUN_BASE_COMMIT" \
    --argjson ticket_ids "$ticket_ids_json" \
    --argjson tickets "$tickets_snapshot_json" \
    '{
      schema_version:$schema_version,
      run_id:$run_id,
      captured_at:$captured_at,
      base:{ref:$base_ref,commit:$base_commit},
      ticket_ids:($ticket_ids | map(tostring)),
      tickets:$tickets
    }' > "$tmp_file"
  if ! _run_ticket_cohort_file_is_valid "$tmp_file" "$RUN_ID"; then
    rm -f "$tmp_file"
    _error "Could not write a valid ticket cohort artifact for run $RUN_ID."
  fi
  mv "$tmp_file" "$cohort_file"
}

# ── Existing Run Metadata ─────────────────────────────────────────────────────
_tickets_backlog_complete() {
  local tickets_json="$1"
  local complete_statuses_json
  complete_statuses_json="$(_adapter_operation_complete_statuses_json)"
  printf '%s\n' "$tickets_json" | jq -r --argjson complete "$complete_statuses_json" '
    if any(.[]?; (.status // "") as $status | (($complete | index($status)) == null)) then "false" else "true" end
  '
}

_load_existing_run_metadata() {
  local run_file="$RUN_DIR/run.json" trust_file integration_branch_established

  trust_file="$(_run_finalization_trust_file_for_id "$RUN_ID")"
  if _run_finalization_trust_json_is_valid "$trust_file" "$RUN_ID"; then
    RUN_BASE_REF="$(_jq_text '.base.ref' "$trust_file")"
    RUN_BASE_COMMIT="$(_jq_text '.base.commit' "$trust_file")"
    INTEGRATION_BASE_COMMIT="$RUN_BASE_COMMIT"
    INTEGRATION_BRANCH="$(_jq_text '.integration_branch' "$trust_file")"
    INTEGRATION_DIR="$(_canonical_run_integration_worktree_path "$RUN_ID")"
    export RUN_BASE_REF RUN_BASE_COMMIT INTEGRATION_BASE_COMMIT INTEGRATION_BRANCH INTEGRATION_DIR
    return 0
  fi

  [[ -f "$run_file" ]] || return 0
  RUN_BASE_REF="$(_jq_text '.base.ref // empty' "$run_file")"
  RUN_BASE_COMMIT="$(_jq_text '.base.commit // .retry.source_commit // empty' "$run_file")"
  INTEGRATION_BASE_COMMIT="$RUN_BASE_COMMIT"
  export RUN_BASE_REF RUN_BASE_COMMIT
  export INTEGRATION_BASE_COMMIT
  integration_branch_established="$(_jq_text '
    if has("integration_branch_established") then .integration_branch_established
    else ((.integration_branch // "") != "")
    end
  ' "$run_file")"
  if [[ "$integration_branch_established" != 'true' ]]; then
    INTEGRATION_BRANCH_OVERRIDE="$(_jq_text '.integration_branch // empty' "$run_file")"
    export INTEGRATION_BRANCH_OVERRIDE
    return 0
  fi
  if [[ -z "${INTEGRATION_BRANCH:-}" ]]; then
    INTEGRATION_BRANCH="$(_jq_text '.integration_branch // empty' "$run_file")"
    export INTEGRATION_BRANCH
  fi
  if [[ -z "${INTEGRATION_DIR:-}" ]]; then
    INTEGRATION_DIR="$(_jq_text '.integration_dir // empty' "$run_file")"
    export INTEGRATION_DIR
  fi
}

# ── Summary ID Lists ──────────────────────────────────────────────────────────
_summary_ids_for_phase() {
  local phase="$1"

  if [[ -f "$(_run_state_file)" ]]; then
    jq -c --arg phase "$phase" '
      [
        .tickets
        | to_entries[]
        | {
            id: .key,
            current_phase: (.value.phase // ""),
            last_phase_timestamp: (
              [.value.phase_history[]? | select((.phase // "") == $phase) | .timestamp]
              | last
            )
          }
        | select(.current_phase == $phase)
      ]
      | sort_by(.last_phase_timestamp // "")
      | map(.id)
    ' "$(_run_state_file)"
  else
    printf '[]\n'
  fi
}

_summary_processed_ids() {
  if [[ -f "$(_run_state_file)" ]]; then
    jq -c '
      [
        .tickets
        | to_entries[]
        | {
            id: .key,
            integrated: ((.value.verification.integration.status // "") == "passed"),
            completed_at: (
              [.value.phase_history[]? | select((.phase // "") == "completed") | .timestamp]
              | last
            )
          }
        | select(.integrated)
      ]
      | sort_by(.completed_at // "")
      | map(.id)
    ' "$(_run_state_file)"
  else
    printf '[]\n'
  fi
}

_summary_pending_proof_ids() {
  local pending_json=''
  if [[ -f "$(_run_state_file)" ]]; then
    pending_json="$(jq -c '
      [
        .tickets
        | to_entries[]
        | {
            id: .key,
            pending: ((.value.pending_proof // false) == true or (.value.proof_status // "") == "pending_target_runtime"),
            completed_at: (
              [.value.phase_history[]? | select((.phase // "") == "completed") | .timestamp]
              | last
            )
          }
        | select(.pending)
      ]
      | sort_by(.completed_at // "")
      | map(.id)
    ' "$(_run_state_file)" 2>/dev/null || true)"
    if [[ -n "${pending_json//[[:space:]]/}" ]]; then
      printf '%s\n' "$pending_json"
    else
      printf '[]\n'
    fi
  else
    printf '[]\n'
  fi
}

# ── Final Goal Gate ───────────────────────────────────────────────────────────
# The run becomes PR-ready only after backlog completion and a successful
# integrated-branch reevaluation.
_default_run_spec_reevaluation_json() {
  _default_spec_reevaluation_json \
    'not_run' \
    'Spec reevaluation only runs after the backlog has been rolled up onto the integration branch.' \
    'This run is not PR-ready yet, so g8ldfish did not generate a final spec verdict.'
}

_ensure_run_integration_worktree() {
  local integration_data integration_output

  if [[ -n "${INTEGRATION_DIR:-}" && -d "${INTEGRATION_DIR:-}" && -n "${INTEGRATION_BRANCH:-}" ]]; then
    return 0
  fi

  if ! integration_output="$(_prepare_integration_worktree "$RUN_ID")"; then
    [[ -z "$integration_output" ]] || printf '%s\n' "$integration_output"
    return 1
  fi
  mapfile -t integration_data <<< "$integration_output"
  [[ "${#integration_data[@]}" -ge 2 ]] || _error "Failed to prepare integration worktree for run $RUN_ID."
  INTEGRATION_BRANCH="${integration_data[0]}"
  INTEGRATION_DIR="${integration_data[1]}"
  export INTEGRATION_BRANCH INTEGRATION_DIR
  _write_run_metadata
}

_ensure_canonical_final_review_worktree() {
  local branch_head trust_file

  if [[ -z "${INTEGRATION_BRANCH:-}" ]]; then
    INTEGRATION_DIR=''
    _ensure_run_integration_worktree
  fi
  branch_head="$(git -C "$PROJECT_ROOT" rev-parse --verify "refs/heads/$INTEGRATION_BRANCH^{commit}" 2>/dev/null || true)"
  [[ "$branch_head" =~ ^[0-9a-fA-F]{40,64}$ ]] \
    || _error 'Final review could not resolve the integration branch head.'
  trust_file="$(_run_finalization_trust_file_for_id "$RUN_ID")"
  if [[ -e "$trust_file" || -L "$trust_file" ]]; then
    _run_finalization_trust_matches "$RUN_ID" "$INTEGRATION_BRANCH" "$branch_head" \
      || _error 'Final review could not match the integration branch to immutable run trust.'
  else
    _run_integration_branch_ownership_is_valid "$RUN_ID" "$INTEGRATION_BRANCH" \
      || _error 'Final review could not prove that the integration branch belongs to this run.'
    _ensure_run_finalization_trust "$RUN_ID" "$INTEGRATION_BRANCH" "$branch_head"
  fi
  INTEGRATION_DIR="$(_prepare_existing_integration_worktree_canonical "$RUN_ID" "$INTEGRATION_BRANCH" "$branch_head")"
  export INTEGRATION_DIR
}

_assert_canonical_final_review_branch_commit() {
  local expected_head="$1" branch_head

  branch_head="$(git -C "$PROJECT_ROOT" rev-parse --verify "refs/heads/$INTEGRATION_BRANCH^{commit}" 2>/dev/null || true)"
  [[ "$branch_head" == "$expected_head" ]] \
    || _error 'The integration branch moved during or after final review.'
  _run_finalization_trust_matches "$RUN_ID" "$INTEGRATION_BRANCH" "$expected_head" \
    || _error 'The immutable run finalization trust no longer matches the integration branch and head.'
}

_assert_canonical_final_review_artifacts() {
  local expected_head="$1" spec_file pr_file

  spec_file="$(_run_spec_reevaluation_json_file)"
  [[ -f "$spec_file" && ! -L "$spec_file" ]] \
    && jq -e --arg expected "$expected_head" 'type == "object" and .reviewed_commit_sha == $expected' "$spec_file" >/dev/null 2>&1 \
    || _error 'The canonical final-review artifact no longer matches the reviewed integration commit.'
  pr_file="$(_run_pr_message_file)"
  [[ -f "$pr_file" && ! -L "$pr_file" ]] \
    || _error 'The canonical PR artifact is missing or linked after finalization.'
}

_assert_canonical_final_review_commit() {
  local expected_head="$1" assigned

  _assert_canonical_final_review_branch_commit "$expected_head"
  assigned="$(_worktree_path_for_branch "$INTEGRATION_BRANCH" 2>/dev/null || true)"
  _canonical_integration_worktree_is_valid "$RUN_ID" "$INTEGRATION_BRANCH" "$expected_head" "$assigned" \
    || _error "The canonical final-review worktree no longer matches its branch, head, and Git assignment. ${CANONICAL_INTEGRATION_WORKTREE_ERROR:-Validation failed without a specific reason.}"
}

_write_pr_message_artifact() {
  local reevaluation_json="$1" recovery_json="$2" processed_json="$3" failed_json="$4" blocked_json="$5"
  local pr_message_file reviewed_commit_sha

  pr_message_file="$(_run_pr_message_file)"
  reviewed_commit_sha="$(printf '%s\n' "$reevaluation_json" | jq -r '.reviewed_commit_sha // empty')"
  {
    printf '# PR Draft\n\n'
    printf '## Overview\n\n'
    printf '%s\n' "$(printf '%s\n' "$reevaluation_json" | jq -r '.pr_summary')"
    printf '\n## Run Snapshot\n\n'
    printf -- '- Run: %s\n' "$RUN_ID"
    printf -- '- Integration branch: %s\n' "${INTEGRATION_BRANCH:-}"
    printf -- '- Reviewed commit: %s\n' "${reviewed_commit_sha:-not reviewed}"
    printf -- '- Goal status: %s\n' "${RUN_GOAL_STATUS:-not_accomplished}"
    printf -- '- Ready for PR: %s\n' "${RUN_READY_FOR_PR:-false}"
    printf -- '- Processed tickets: %s\n' "$(printf '%s\n' "$processed_json" | jq -r 'if length == 0 then "none" else join(", ") end')"
    printf -- '- Failed tickets: %s\n' "$(printf '%s\n' "$failed_json" | jq -r 'if length == 0 then "none" else join(", ") end')"
    printf -- '- Blocked tickets: %s\n' "$(printf '%s\n' "$blocked_json" | jq -r 'if length == 0 then "none" else join(", ") end')"
    printf '\n## Spec Reevaluation\n\n'
    printf -- '- Outcome: %s\n' "$(printf '%s\n' "$reevaluation_json" | jq -r '.status')"
    printf -- '- Goal accomplished: %s\n' "$(printf '%s\n' "$reevaluation_json" | jq -r '.goal_accomplished')"
    printf -- '- Summary: %s\n' "$(printf '%s\n' "$reevaluation_json" | jq -r '.summary')"
    if [[ "$(printf '%s\n' "$reevaluation_json" | jq '.why_not | length')" -gt 0 ]]; then
      printf '\n## Why The Spec Is Not Fully Met Yet\n\n'
      printf '%s\n' "$reevaluation_json" | jq -r '.why_not[] | "- " + .'
    fi
    printf '\n## Evidence\n\n'
    if [[ "$(printf '%s\n' "$reevaluation_json" | jq '.evidence | length')" -gt 0 ]]; then
      printf '%s\n' "$reevaluation_json" | jq -r '.evidence[] | "- " + .'
    else
      printf -- '- No concrete evidence was captured.\n'
    fi
    if [[ "$(printf '%s\n' "$recovery_json" | jq -r '.status // "not_needed"')" != 'not_needed' ]]; then
      printf '\n## Recovery\n\n'
      printf -- '- Status: %s\n' "$(printf '%s\n' "$recovery_json" | jq -r '.status')"
      if [[ "$(printf '%s\n' "$recovery_json" | jq -r '.reason // empty')" != '' ]]; then
        printf -- '- Reason: %s\n' "$(printf '%s\n' "$recovery_json" | jq -r '.reason')"
      fi
      if [[ "$(printf '%s\n' "$recovery_json" | jq -r '.error // empty')" != '' ]]; then
        printf -- '- Error: %s\n' "$(printf '%s\n' "$recovery_json" | jq -r '.error')"
      fi
      if [[ "$(printf '%s\n' "$recovery_json" | jq -r '.recommended_fix // empty')" != '' ]]; then
        printf -- '- Recommended fix: %s\n' "$(printf '%s\n' "$recovery_json" | jq -r '.recommended_fix')"
      fi
      if [[ "$(printf '%s\n' "$recovery_json" | jq -r '.child_orchestrator_run_id // empty')" != '' ]]; then
        printf -- '- Child g8ldfish run: %s\n' "$(printf '%s\n' "$recovery_json" | jq -r '.child_orchestrator_run_id')"
      fi
      if [[ "$(printf '%s\n' "$recovery_json" | jq -r '.agent_fix_prompt // empty')" != '' ]]; then
        printf '\n## Agent Fix Prompt\n\n'
        printf '%s\n' "$(printf '%s\n' "$recovery_json" | jq -r '.agent_fix_prompt')"
      fi
    fi
    if [[ -s "$(_shared_changelog_file)" ]]; then
      printf '\n## Integrated Changes\n\n'
      cat "$(_shared_changelog_file)"
      printf '\n'
    fi
  } | _atomic_replace_canonical_file "$pr_message_file" 'PR message'
}

_run_final_goal_gate_if_needed() {
  local backlog_complete="$1" processed_json="$2" failed_json="$3" blocked_json="$4" pending_proof_json="${5:-[]}"
  local persist_guard="${6:-}" defer_persistence="${7:-false}" pending_proof_count reviewed_commit_sha

  RUN_SPEC_REEVALUATION_JSON="$(_default_run_spec_reevaluation_json)"
  RUN_GOAL_STATUS='not_accomplished'
  RUN_READY_FOR_PR='false'
  RUN_RECOVERY_JSON="$(_default_run_recovery_json)"
  RUN_PR_MESSAGE_FILE=''

  if [[ "$backlog_complete" != 'true' ]]; then
    return 0
  fi
  if [[ "$(printf '%s\n' "$processed_json" | jq 'length')" -eq 0 ]] \
    && { [[ -z "${INTEGRATION_BRANCH:-}" ]] || ! _branch_exists "$INTEGRATION_BRANCH"; }; then
    return 0
  fi
  [[ -n "${INTEGRATION_BRANCH:-}" ]] \
    || _error 'Final spec reevaluation requires an authoritative integration branch after processing work.'

  pending_proof_count="$(printf '%s\n' "$pending_proof_json" | jq 'length')"
  if [[ "$pending_proof_count" -gt 0 ]]; then
    RUN_SPEC_REEVALUATION_JSON="$(_default_spec_reevaluation_json \
      'not_run' \
      'Spec reevaluation is skipped while target-runtime proof is pending.' \
      'This run is not PR-ready yet because target-runtime proof is still pending.')"
    _run_logf 'Final spec reevaluation skipped: %s ticket(s) still need target-runtime proof.' "$pending_proof_count"
    return 0
  fi

  _ensure_canonical_final_review_worktree
  reviewed_commit_sha="$(git -C "$INTEGRATION_DIR" rev-parse --verify 'HEAD^{commit}' 2>/dev/null || true)"
  [[ "$reviewed_commit_sha" =~ ^[0-9a-fA-F]{40,64}$ ]] \
    || _error 'Final spec reevaluation could not resolve the exact integration commit.'
  _run_log 'Final spec reevaluation started.'
  RUN_SPEC_REEVALUATION_JSON="$(_run_spec_reevaluation "$INTEGRATION_DIR" "$processed_json" "$failed_json" "$blocked_json")"
  RUN_SPEC_REEVALUATION_JSON="$(printf '%s\n' "$RUN_SPEC_REEVALUATION_JSON" | jq -c --arg reviewed_commit_sha "$reviewed_commit_sha" '. + {reviewed_commit_sha:$reviewed_commit_sha}')"
  if _final_review_reserve_canonical_artifact "$(_run_spec_reevaluation_json_file)"; then
    printf '%s\n' "$RUN_SPEC_REEVALUATION_JSON" \
      | _final_review_atomic_replace_artifact "$(_run_spec_reevaluation_json_file)" \
      || _error 'Final-review JSON could not be published atomically.'
  else
    _error 'Final-review JSON was not published because its canonical path was linked or non-regular.'
  fi
  _assert_canonical_final_review_commit "$reviewed_commit_sha"
  RUN_GOAL_STATUS="$(_goal_status_from_reevaluation_json "$RUN_SPEC_REEVALUATION_JSON")"
  _run_logf 'Final spec reevaluation finished: %s.' "$(printf '%s\n' "$RUN_SPEC_REEVALUATION_JSON" | jq -r '.status // "unknown"')"
  if [[ "$(printf '%s\n' "$RUN_SPEC_REEVALUATION_JSON" | jq -r '.goal_accomplished')" == 'true' ]]; then
    RUN_READY_FOR_PR='true'
  else
    _run_log 'Final recovery assessment started.'
    RUN_RECOVERY_JSON="$(_post_reevaluation_recovery_json "$RUN_SPEC_REEVALUATION_JSON" "$processed_json" "$failed_json" "$blocked_json")"
    _run_logf 'Final recovery assessment finished: %s.' "$(printf '%s\n' "$RUN_RECOVERY_JSON" | jq -r '.status // "unknown"')"
  fi
  if [[ -n "$persist_guard" ]]; then
    "$persist_guard"
  fi
  RUN_PR_MESSAGE_FILE="$(_run_pr_message_file)"
  if [[ "$defer_persistence" != 'true' ]]; then
    _assert_canonical_final_review_commit "$reviewed_commit_sha"
    if [[ -n "$persist_guard" ]]; then
      "$persist_guard"
    fi
    _write_pr_message_artifact "$RUN_SPEC_REEVALUATION_JSON" "$RUN_RECOVERY_JSON" "$processed_json" "$failed_json" "$blocked_json"
  fi
}

# ── Issue Detail Rendering ────────────────────────────────────────────────────
_summary_blocked_ids_excluding_approval_json() {
  local blocked_json="$1" approval_needed_json="$2"
  jq -nc --argjson blocked "$blocked_json" --argjson approval_needed "$approval_needed_json" '
    [ $blocked[] | tostring as $id | select(($approval_needed | index($id)) == null) | $id ]
  '
}

_summary_status_with_approval() {
  local summary_status="$1" failed_json="$2" blocked_json="$3" approval_needed_json="$4"
  local nonapproval_blocked_json approval_count failed_count nonapproval_blocked_count

  nonapproval_blocked_json="$(_summary_blocked_ids_excluding_approval_json "$blocked_json" "$approval_needed_json")"
  approval_count="$(printf '%s\n' "$approval_needed_json" | jq 'length')"
  failed_count="$(printf '%s\n' "$failed_json" | jq 'length')"
  nonapproval_blocked_count="$(printf '%s\n' "$nonapproval_blocked_json" | jq 'length')"

  if [[ "$approval_count" -gt 0 && "$failed_count" -eq 0 && "$nonapproval_blocked_count" -eq 0 && "$summary_status" != 'completed' ]]; then
    printf 'awaiting_approval\n'
  else
    printf '%s\n' "$summary_status"
  fi
}

_summary_issue_detail_for_id() {
  local id="$1" failed_json="$2" blocked_json="$3" approval_needed_json="$4"
  local category result_file state_file

  category="$(jq -nr \
    --arg id "$id" \
    --argjson failed "$failed_json" \
    --argjson blocked "$blocked_json" \
    --argjson approval_needed "$approval_needed_json" \
    'if ($failed | index($id)) != null then "failed"
     elif ($blocked | index($id)) != null then "blocked"
     elif ($approval_needed | index($id)) != null then "awaiting_approval"
     else "unknown" end'
  )"
  result_file="$RUN_DIR/results/${id}.json"
  state_file="$(_run_state_file)"
  [[ -f "$state_file" ]] || state_file='/dev/null'

  if [[ -f "$result_file" ]]; then
    jq -c \
      --arg id "$id" \
      --arg category "$category" \
      --slurpfile state "$state_file" \
      '
        def last_history($ticket): (($ticket.history // []) | last // {});
        def last_phase($ticket): (($ticket.phase_history // []) | last // {});
        . as $result
        | (($state[0].tickets[$id] // {}) as $ticket
        | {
            id:$id,
            title: ($result.title // $ticket.title // $id),
            category:$category,
            status: ($result.status // $ticket.phase // $category),
            phase: ($result.phase // $ticket.phase // ""),
            reason: ($result.reason // last_history($ticket).reason // last_phase($ticket).next_action // ""),
            summary: ($result.summary // last_history($ticket).summary // ""),
            error: ($result.error // null),
            attempt: ($result.attempt // $ticket.worker.attempt // 0),
            implementation_attempts: ($ticket.implementation_attempt_count // $result.attempt // 0),
            proof_repair_attempts_used: ($ticket.proof_auto_repair_count // 0),
            proof_repair_attempts_allowed: ($ticket.proof_auto_repair_allowed // $result.execution_policy.proof_auto_repair_attempts // 0),
            proof_repair_scheduled: ($ticket.proof_auto_repair_scheduled // false),
            implementation_status: ($result.implementation_status // $ticket.implementation_status // null),
            local_verification_status: ($result.local_verification_status // $ticket.local_verification_status // null),
            proof_status: ($result.proof_status // $ticket.proof_status // null),
            provisional_integration: ($result.provisional_integration // $ticket.provisional_integration // false),
            requires_manual_follow_up: ($result.completion_report.requires_manual_follow_up // false),
            block_classification: ($result.block_classification // $result.completion_report.block_classification // $ticket.block_classification // null),
            recommended_fix: ($result.recommended_fix // null),
            agent_fix_prompt: ($result.agent_fix_prompt // null),
            recommended_next_step: ($result.recommended_next_step // $ticket.next_action // last_history($ticket).recommended_next_step // ""),
            unmet_acceptance: ($result.unmet_acceptance // []),
            unmet_proof: ($result.unmet_proof // []),
            log_file: ($result.log_file // $result.evidence.log_file // null),
            completion_report_file: ($result.completion_report_file // $ticket.completion_report_file // null),
            verification_level: ($result.verification_level // $ticket.verification_level // null),
            quality_review: ($result.quality_review // $ticket.quality_review // null),
            independent_verification: ($result.independent_verification // $ticket.independent_verification // null),
            branch: ($result.branch // $ticket.worker.branch // null),
            worktree: ($result.worktree // $ticket.worker.worktree // null),
            evidence: ($result.evidence // {})
          })
        | .summary = (
            if (.summary // "") != "" then .summary
            elif (.reason // "") != "" then "Ticket ended with reason: " + .reason
            else "No ticket-level summary was captured; inspect the run state and result artifacts."
            end
          )
      ' "$result_file"
  else
    jq -nc \
      --arg id "$id" \
      --arg category "$category" \
      --slurpfile state "$state_file" \
      '
        def last_history($ticket): (($ticket.history // []) | last // {});
        def last_phase($ticket): (($ticket.phase_history // []) | last // {});
        (($state[0].tickets[$id] // {}) as $ticket
        | {
            id:$id,
            title: ($ticket.title // $id),
            category:$category,
            status: ($ticket.phase // $category),
            phase: ($ticket.phase // ""),
            reason: (last_history($ticket).reason // last_phase($ticket).next_action // $ticket.next_action // ""),
            summary: (last_history($ticket).summary // ""),
            implementation_attempts: ($ticket.implementation_attempt_count // 0),
            proof_repair_attempts_used: ($ticket.proof_auto_repair_count // 0),
            proof_repair_attempts_allowed: ($ticket.proof_auto_repair_allowed // $ticket.execution_policy.proof_auto_repair_attempts // 0),
            proof_repair_scheduled: ($ticket.proof_auto_repair_scheduled // false),
            implementation_status: ($ticket.implementation_status // null),
            local_verification_status: ($ticket.local_verification_status // null),
            proof_status: ($ticket.proof_status // null),
            provisional_integration: ($ticket.provisional_integration // false),
            requires_manual_follow_up: false,
            block_classification: ($ticket.block_classification // null),
            recommended_next_step: ($ticket.next_action // last_history($ticket).recommended_next_step // ""),
            log_file: null,
            completion_report_file: ($ticket.completion_report_file // null),
            verification_level: ($ticket.verification_level // null),
            quality_review: ($ticket.quality_review // null),
            independent_verification: ($ticket.independent_verification // null),
            branch: ($ticket.worker.branch // null),
            worktree: ($ticket.worker.worktree // null),
            evidence: {}
          })
        | .summary = (
            if (.summary // "") != "" then .summary
            elif (.reason // "") == "await_dependencies" then "Ticket did not run because one or more dependencies are still unfinished."
            elif (.reason // "") != "" then "Ticket is waiting at run phase: " + .reason
            else "No ticket-level summary was captured; inspect the run state for dependency or approval details."
            end
          )
      '
  fi
}

_summary_issue_details_json() {
  local failed_json="$1" blocked_json="$2" approval_needed_json="$3"
  local issue_ids_json issues_json id issue_json

  issue_ids_json="$(jq -nc \
    --argjson failed "$failed_json" \
    --argjson blocked "$blocked_json" \
    --argjson approval_needed "$approval_needed_json" \
    '$failed + $blocked + $approval_needed | unique'
  )"
  issues_json='[]'
  while IFS= read -r id; do
    id="${id//$'\r'/}"
    [[ -n "$id" ]] || continue
    issue_json="$(_summary_issue_detail_for_id "$id" "$failed_json" "$blocked_json" "$approval_needed_json")"
    issues_json="$(jq -nc --argjson issues "$issues_json" --argjson issue "$issue_json" '$issues + [$issue]')"
  done < <(printf '%s\n' "$issue_ids_json" | jq -r '.[]')

  printf '%s\n' "$issues_json"
}

# ── Run Summary Writer ────────────────────────────────────────────────────────
_write_run_summary() {
  local summary_status="$1" backlog_complete="$2" rolled_up_branch="$3" processed_json="$4" failed_json="$5" blocked_json="$6"
  local approval_needed_json issues_json pending_proof_json reviewed_commit_sha rerun_json='null'

  if [[ -f "$RUN_DIR/run.json" ]] && jq -e 'type == "object"' "$RUN_DIR/run.json" > /dev/null 2>&1; then
    rerun_json="$(jq -c '.rerun // null' "$RUN_DIR/run.json")"
  fi

  pending_proof_json="$(_summary_pending_proof_ids)"
  _run_final_goal_gate_if_needed "$backlog_complete" "$processed_json" "$failed_json" "$blocked_json" "$pending_proof_json"
  if [[ "$(printf '%s\n' "$pending_proof_json" | jq 'length')" -gt 0 ]]; then
    RUN_READY_FOR_PR='false'
    if [[ "$summary_status" == 'completed' ]]; then
      summary_status='completed_pending_proof'
    fi
  fi
  approval_needed_json="$(_current_approval_pending_ids_json)"
  issues_json="$(_summary_issue_details_json "$failed_json" "$blocked_json" "$approval_needed_json")"
  summary_status="$(_summary_status_with_approval "$summary_status" "$failed_json" "$blocked_json" "$approval_needed_json")"
  if [[ "$backlog_complete" == 'true' && -z "$rolled_up_branch" && -n "${INTEGRATION_BRANCH:-}" ]]; then
    rolled_up_branch="$INTEGRATION_BRANCH"
  fi
  if [[ "${RUN_READY_FOR_PR:-false}" == 'true' ]]; then
    reviewed_commit_sha="$(printf '%s\n' "$RUN_SPEC_REEVALUATION_JSON" | jq -r '.reviewed_commit_sha // empty')"
    _assert_canonical_final_review_commit "$reviewed_commit_sha"
  fi

  SUMMARY_JSON=$(jq -n \
    --arg status "$summary_status" \
    --arg run_id "$RUN_ID" \
    --arg run_dir "$RUN_DIR" \
    --arg ticket_cohort_file "$(_run_ticket_cohort_file_for_id "$RUN_ID")" \
    --arg integration_branch "${INTEGRATION_BRANCH:-}" \
    --arg integration_dir "${INTEGRATION_DIR:-}" \
    --arg state_file "$(_run_state_file)" \
    --arg verification_level "${VERIFICATION_LEVEL:-medium}" \
    --arg rolled_up_branch "$rolled_up_branch" \
    --arg pr_message_file "${RUN_PR_MESSAGE_FILE:-}" \
    --arg goal_status "${RUN_GOAL_STATUS:-not_accomplished}" \
    --argjson ready_for_pr "$(if [[ "${RUN_READY_FOR_PR:-false}" == 'true' ]]; then printf 'true'; else printf 'false'; fi)" \
    --argjson processed "$processed_json" \
    --argjson failed "$failed_json" \
    --argjson blocked "$blocked_json" \
    --argjson pending_proof "$pending_proof_json" \
    --argjson approval_needed "$approval_needed_json" \
    --argjson issues "$issues_json" \
    --argjson backlog_complete "$(if [[ "$backlog_complete" == 'true' ]]; then printf 'true'; else printf 'false'; fi)" \
    --argjson spec_reevaluation "$RUN_SPEC_REEVALUATION_JSON" \
    --argjson recovery "$RUN_RECOVERY_JSON" \
    --argjson rerun "$rerun_json" \
    '{
      status:$status,
      run_id:$run_id,
      run_dir:$run_dir,
      ticket_cohort_file:$ticket_cohort_file,
      integration_branch:(if $integration_branch == "" then null else $integration_branch end),
      integration_dir:(if $integration_dir == "" then null else $integration_dir end),
      state_file:$state_file,
      verification_level:$verification_level,
      goal_status:$goal_status,
      ready_for_pr:$ready_for_pr,
      processed:$processed,
      failed:$failed,
      blocked:$blocked,
      pending_proof:$pending_proof,
      approval_needed:$approval_needed,
      issues:$issues,
      backlog_complete:$backlog_complete,
      rolled_up_branch:(if $rolled_up_branch == "" then null else $rolled_up_branch end),
      pr_message_file:(if $pr_message_file == "" then null else $pr_message_file end),
      spec_reevaluation:$spec_reevaluation,
      recovery:$recovery,
      rerun:$rerun
    }')
  if [[ "${RUN_READY_FOR_PR:-false}" == 'true' ]]; then
    _assert_canonical_final_review_commit "$reviewed_commit_sha"
  fi
  printf '%s\n' "$SUMMARY_JSON" | _atomic_replace_canonical_file "$RUN_DIR/summary.json" 'run summary'
}

# ── Run Creation And Metadata ─────────────────────────────────────────────────
_create_run() {
  local requested="${1:-}"
  if [[ -n "$requested" && "$requested" != "latest" ]]; then
    RUN_ID="$requested"
  elif [[ "$requested" == "latest" ]]; then
    RUN_ID="$(_latest_run_id)"
    [[ -n "$RUN_ID" ]] || _error 'No previous runs found.'
  else
    RUN_ID="$(_next_fresh_run_id)"
  fi
  RUN_DIR="$(_orchestrator_runs_root)/$RUN_ID"
  mkdir -p "$RUN_DIR/tickets" "$RUN_DIR/results" "$RUN_DIR/logs" "$RUN_DIR/notes" "$RUN_DIR/requests/inbox" "$RUN_DIR/decisions" "$RUN_DIR/runtime"
  export RUN_ID RUN_DIR
}

_validate_selected_ticket_dependencies() {
  local tickets_json="$1" tickets_csv="${2:-}" complete_statuses_json issues
  [[ -n "$tickets_csv" ]] || return 0

  complete_statuses_json="$(_adapter_operation_complete_statuses_json)"
  issues="$(printf '%s\n' "$tickets_json" | jq -r --arg selected_tickets "$tickets_csv" --argjson complete "$complete_statuses_json" '
    def selected:
      ($selected_tickets | split(",") | map(gsub("^ +| +$"; "")) | map(select(length > 0)));
    selected as $selected
    | map({id:(.id | tostring), status:(.status // ""), dependencies:((.dependencies // []) | map(tostring))}) as $tickets
      | $tickets[]
      | . as $ticket
      | select($selected | index($ticket.id))
    | [
        $ticket.dependencies[]
        | . as $dep
        | select(($selected | index($dep)) == null)
        | select(
            ($tickets | map(select(.id == $dep))[0].status // "") as $status
            | ($complete | index($status)) == null
          )
      ] as $missing
    | select($missing | length > 0)
    | "ticket #" + $ticket.id + " missing dependencies: " + ($missing | join(","))
  ')"

  [[ -z "${issues//[[:space:]]/}" ]] && return 0
  _error "Selected tickets have unmet dependencies. ${issues//$'\n'/; }"
}

_run_execution_metadata_is_valid() {
  local run_id="$1" run_file cohort_file recorded_branch recorded_prefix recorded_dir normalized_recorded_dir expected_dir
  local branch_established base_commit
  run_file="$(_orchestrator_runs_root)/$run_id/run.json"
  [[ -f "$run_file" && ! -L "$run_file" ]] || return 1
  cohort_file="$(_run_ticket_cohort_file_for_id "$run_id")"
  _run_ticket_cohort_file_is_valid "$cohort_file" "$run_id" || return 1
  recorded_branch="$(_jq_text '.integration_branch // empty' "$run_file" 2>/dev/null || true)"
  recorded_dir="$(_jq_text '.integration_dir // empty' "$run_file" 2>/dev/null || true)"
  normalized_recorded_dir="$(_path_normalize_abs "$recorded_dir")" || return 1
  expected_dir="$(_canonical_run_integration_worktree_path "$run_id")" || return 1
  [[ -n "$recorded_branch" ]] || return 1
  git check-ref-format --branch "$recorded_branch" >/dev/null 2>&1 || return 1
  [[ "$recorded_branch" == *"_$run_id" ]] || return 1
  recorded_prefix="${recorded_branch%"_$run_id"}"
  [[ "$recorded_prefix" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || return 1
  [[ "$recorded_branch" == "${recorded_prefix}_${run_id}" ]] || return 1
  [[ "$normalized_recorded_dir" == "$expected_dir" ]] || return 1
  branch_established="$(_jq_text 'if has("integration_branch_established") then .integration_branch_established else false end' "$run_file")"
  if [[ "$branch_established" == 'true' ]]; then
    _branch_exists "$recorded_branch" || return 1
    base_commit="$(_jq_text '.base.commit // empty' "$run_file")"
    git -C "$PROJECT_ROOT" merge-base --is-ancestor "$base_commit" "refs/heads/$recorded_branch" >/dev/null 2>&1 || return 1
  fi
  jq -e --arg run_id "$run_id" --slurpfile cohort "$cohort_file" '
    . as $run
    | $cohort[0] as $cohort
    | .execution as $execution
    | ($cohort.ticket_ids | map(tostring)) as $cohort_ids
    | ($run.run_id == $run_id)
      and ($run.integration_branch | type == "string" and length > 0)
      and ($run.base == $cohort.base)
      and ($execution | type == "object")
      and ($execution.schema_version == "1")
      and ($execution.ticket_ids | type == "array" and all(.[]; type == "string" and length > 0))
      and (($execution.ticket_ids | length) == ($execution.ticket_ids | unique | length))
      and ($execution.ticket_ids == $cohort_ids)
      and ($execution.max_parallel | type == "number" and . >= 1 and . <= 5 and floor == .)
      and ($execution.verification_level == "low" or $execution.verification_level == "medium" or $execution.verification_level == "heavy")
      and ($execution.policy_mode == "approval-aware" or $execution.policy_mode == "dangerous")
      and ($execution.backlog | type == "boolean")
      and (($run.retry == null) or ($run.retry.source_commit == $run.base.commit))
      and (($run.rerun == null) or ($run.rerun.source_base == $run.base and $run.rerun.selected_ticket_ids == $cohort_ids))
  ' "$run_file" >/dev/null 2>&1
}

_run_apply_recorded_identity() {
  local run_id="$1" run_file

  _run_execution_metadata_is_valid "$run_id" || return 1
  run_file="$(_orchestrator_runs_root)/$run_id/run.json"
  INTEGRATION_BRANCH="$(_jq_text '.integration_branch' "$run_file")"
  INTEGRATION_DIR="$(_canonical_run_integration_worktree_path "$run_id")" || return 1
  export INTEGRATION_BRANCH INTEGRATION_DIR
}

_run_execution_contract_json() {
  local run_id="$1" run_file execution_json rerun_plan_file rerun_source_run_id cohort_file base_commit recorded_branch branch_established retry_source_commit
  run_file="$(_orchestrator_runs_root)/$run_id/run.json"
  [[ -f "$run_file" ]] || _error "Run $run_id is missing run metadata and cannot be resumed, retried, or rerun safely."
  cohort_file="$(_run_ticket_cohort_file_for_id "$run_id")"
  if [[ ! -f "$cohort_file" || -L "$cohort_file" ]]; then
    if [[ "$(jq -r '.rerun != null' "$run_file" 2>/dev/null || true)" == 'true' ]]; then
      _error "Run $run_id has no authoritative ticket cohort snapshot and cannot be rerun safely."
    fi
    _error "Run $run_id declares a ticket cohort artifact, but it is missing or linked."
  fi
  _run_ticket_cohort_file_is_valid "$cohort_file" "$run_id" \
    || _error "Run $run_id has an invalid ticket cohort artifact."
  base_commit="$(_jq_text '.base.commit // empty' "$run_file" 2>/dev/null || true)"
  if [[ -z "$base_commit" ]] || ! git -C "$PROJECT_ROOT" cat-file -e "$base_commit^{commit}" >/dev/null 2>&1; then
    if [[ "$(jq -r '.rerun != null' "$run_file" 2>/dev/null || true)" == 'true' ]]; then
      _error "Run $run_id original base commit is unavailable."
    fi
    _error "Run $run_id has invalid execution metadata because its recorded base commit is unavailable."
  fi
  branch_established="$(_jq_text '.integration_branch_established // false' "$run_file" 2>/dev/null || true)"
  recorded_branch="$(_jq_text '.integration_branch // empty' "$run_file" 2>/dev/null || true)"
  retry_source_commit="$(_jq_text '.retry.source_commit // empty' "$run_file" 2>/dev/null || true)"
  if [[ "$branch_established" == 'true' && -n "$recorded_branch" && -n "$retry_source_commit" ]] \
    && _branch_exists "$recorded_branch" \
    && ! git -C "$PROJECT_ROOT" merge-base --is-ancestor "$retry_source_commit" "refs/heads/$recorded_branch" >/dev/null 2>&1; then
    _error "Run $run_id integration branch does not contain its inherited retry commit."
  fi
  if [[ "$branch_established" == 'true' && -n "$recorded_branch" ]] \
    && _branch_exists "$recorded_branch" \
    && ! git -C "$PROJECT_ROOT" merge-base --is-ancestor "$base_commit" "refs/heads/$recorded_branch" >/dev/null 2>&1; then
    if [[ "$(jq -r '.retry != null' "$run_file" 2>/dev/null || true)" == 'true' ]]; then
      _error "Run $run_id integration branch does not contain its inherited retry commit."
    fi
    _error "Run $run_id integration branch does not descend from its original base commit."
  fi
  _run_execution_metadata_is_valid "$run_id" \
    || _error "Run $run_id has invalid execution metadata and cannot be resumed, retried, or rerun safely."
  execution_json="$(jq -c '.execution' "$run_file")"
  if [[ "$(jq -r '.rerun != null' "$run_file")" == 'true' ]]; then
    rerun_plan_file="$(jq -r '.rerun.plan_file // empty' "$run_file")"
    rerun_source_run_id="$(jq -r '.rerun.source_run_id // empty' "$run_file")"
    [[ "$rerun_plan_file" == "$(_orchestrator_runs_root)/$run_id/rerun.json" && -f "$rerun_plan_file" && ! -L "$rerun_plan_file" ]] \
      || _error "Run $run_id has invalid rerun handoff metadata and cannot be resumed, retried, or rerun safely."
    jq -e --arg source "$rerun_source_run_id" --arg target "$run_id" '
      type == "object" and .status == "restored" and .source_run_id == $source and .target_run_id == $target
    ' "$rerun_plan_file" >/dev/null 2>&1 \
      || _error "Run $run_id does not have a completed rerun handoff and cannot be resumed, retried, or rerun safely."
  fi
  printf '%s\n' "$execution_json"
}

_write_run_metadata() {
  local existing_retry_json='null' existing_rerun_json='null' existing_execution_json='null'
  local existing_branch_established='false' integration_branch_established='false' retry_json rerun_json execution_json
  local cohort_file cohort_ticket_ids_json policy_mode

  if [[ -f "$RUN_DIR/run.json" ]] && jq -e 'type == "object"' "$RUN_DIR/run.json" > /dev/null 2>&1; then
    existing_retry_json="$(jq -c '.retry // null' "$RUN_DIR/run.json")"
    existing_rerun_json="$(jq -c '.rerun // null' "$RUN_DIR/run.json")"
    existing_execution_json="$(jq -c '.execution // null' "$RUN_DIR/run.json")"
    existing_branch_established="$(_jq_text '
      if has("integration_branch_established") then .integration_branch_established
      else ((.integration_branch // "") != "")
      end
    ' "$RUN_DIR/run.json")"
  fi
  if [[ -n "${G8LDFISH_INTERNAL_RETRY_SOURCE_RUN_ID:-}" ]]; then
    retry_json="$(jq -nc \
      --arg source_run_id "$G8LDFISH_INTERNAL_RETRY_SOURCE_RUN_ID" \
      --arg source_integration_branch "${G8LDFISH_INTERNAL_RETRY_SOURCE_BRANCH:-}" \
      --arg source_commit "${G8LDFISH_INTERNAL_RETRY_SOURCE_COMMIT:-}" \
      --arg baseline_kind "${G8LDFISH_INTERNAL_RETRY_BASELINE_KIND:-}" \
      '{
        source_run_id:$source_run_id,
        source_integration_branch:(if $source_integration_branch == "" then null else $source_integration_branch end),
        source_commit:$source_commit,
        baseline_kind:$baseline_kind
      }')"
  else
    retry_json="$existing_retry_json"
  fi
  if [[ -n "${G8LDFISH_INTERNAL_RERUN_SOURCE_RUN_ID:-}" ]]; then
    rerun_json="$(jq -nc \
      --arg source_run_id "$G8LDFISH_INTERNAL_RERUN_SOURCE_RUN_ID" \
      --arg source_base_ref "${G8LDFISH_INTERNAL_RERUN_BASE_REF:-}" \
      --arg source_base_commit "${G8LDFISH_INTERNAL_RERUN_BASE_COMMIT:-}" \
      --arg plan_file "${G8LDFISH_INTERNAL_RERUN_PLAN_FILE:-}" \
      --argjson restored_ticket_ids "${G8LDFISH_INTERNAL_RERUN_RESTORED_IDS_JSON:-[]}" \
      --argjson selected_ticket_ids "${G8LDFISH_INTERNAL_RERUN_SELECTED_IDS_JSON:-[]}" \
      '{
        source_run_id:$source_run_id,
        source_base:{ref:$source_base_ref,commit:$source_base_commit},
        restored_ticket_ids:$restored_ticket_ids,
        selected_ticket_ids:$selected_ticket_ids,
        plan_file:$plan_file
      }')"
  else
    rerun_json="$existing_rerun_json"
  fi
  cohort_file="$(_run_ticket_cohort_file_for_id "$RUN_ID")"
  _run_ticket_cohort_file_is_valid "$cohort_file" "$RUN_ID" \
    || _error "Run $RUN_ID cannot record execution settings without a valid ticket cohort."
  cohort_ticket_ids_json="$(jq -c '.ticket_ids | map(tostring)' "$cohort_file")"
  if [[ "$existing_execution_json" != 'null' ]]; then
    execution_json="$existing_execution_json"
  else
    policy_mode="$(_orchestrator_active_policy_mode)"
    execution_json="$(jq -nc \
      --argjson ticket_ids "$cohort_ticket_ids_json" \
      --argjson max_parallel "${max_parallel:-${MAX_PARALLEL:-1}}" \
      --arg verification_level "${VERIFICATION_LEVEL:-medium}" \
      --arg policy_mode "$policy_mode" \
      --argjson backlog "$(if [[ "${run_backlog:-false}" == 'true' ]]; then printf true; else printf false; fi)" \
      '{schema_version:"1",ticket_ids:$ticket_ids,max_parallel:$max_parallel,verification_level:$verification_level,policy_mode:$policy_mode,backlog:$backlog}')"
  fi
  printf '%s\n%s\n' "$execution_json" "$cohort_ticket_ids_json" | jq -se '
    .[0] as $execution
    | .[1] as $cohort_ids
    | ($execution | type == "object")
      and ($execution.schema_version == "1")
      and ($execution.ticket_ids == $cohort_ids)
      and ($execution.max_parallel | type == "number" and . >= 1 and . <= 5 and floor == .)
      and ($execution.verification_level == "low" or $execution.verification_level == "medium" or $execution.verification_level == "heavy")
      and ($execution.policy_mode == "approval-aware" or $execution.policy_mode == "dangerous")
      and ($execution.backlog | type == "boolean")
  ' >/dev/null 2>&1 \
    || _error "Run $RUN_ID cannot record execution settings that disagree with its ticket cohort."
  if [[ "$existing_branch_established" == 'true' ]] || { [[ -n "${INTEGRATION_BRANCH:-}" ]] && _branch_exists "$INTEGRATION_BRANCH"; }; then
    integration_branch_established='true'
  fi

  jq -n \
    --arg run_id "$RUN_ID" \
    --arg run_dir "$RUN_DIR" \
    --arg ticket_cohort_file "$(_run_ticket_cohort_file_for_id "$RUN_ID")" \
    --arg integration_branch "$INTEGRATION_BRANCH" \
    --arg integration_dir "$INTEGRATION_DIR" \
    --argjson integration_branch_established "$integration_branch_established" \
    --arg base_ref "${RUN_BASE_REF:-}" \
    --arg base_commit "${RUN_BASE_COMMIT:-}" \
    --argjson retry "$retry_json" \
    --argjson rerun "$rerun_json" \
    --argjson execution "$execution_json" \
    --arg recovery_parent_run_id "${ORCHESTRATOR_RECOVERY_PARENT_RUN_ID:-}" \
    --argjson recovery_round "$(if [[ -n "${ORCHESTRATOR_RECOVERY_ROUND:-}" ]]; then printf '%s' "${ORCHESTRATOR_RECOVERY_ROUND}"; else printf '0'; fi)" \
    '{
      run_id:$run_id,
      run_dir:$run_dir,
      ticket_cohort_file:$ticket_cohort_file,
      integration_branch:$integration_branch,
      integration_dir:$integration_dir,
      integration_branch_established:$integration_branch_established,
      base:{ref:$base_ref,commit:$base_commit},
      retry:$retry,
      rerun:$rerun,
      execution:$execution,
      recovery:{
        round:$recovery_round,
        parent_run_id:(if $recovery_parent_run_id == "" then null else $recovery_parent_run_id end)
      }
    }' | _atomic_replace_canonical_file "$RUN_DIR/run.json" 'run metadata'
  _state_with_run_metadata
}

# ── Ready Ticket Selection ────────────────────────────────────────────────────
_ready_ticket_ids() {
  local tickets_json="$1" tickets_csv="${2:-}"
  local approval_pending_json approval_bypass_json

  approval_pending_json="$(_current_approval_pending_ids_json)"
  approval_bypass_json="$(if [[ "$(_approval_pending_bypass_enabled)" == 'true' ]]; then printf 'true'; else printf 'false'; fi)"
  printf '%s
' "$tickets_json" | jq     --arg selected_tickets "$tickets_csv"     --argjson approval_pending "$approval_pending_json"     --argjson approval_bypass "$approval_bypass_json" '
    def wanted:
      if $selected_tickets == "" then null
      else ($selected_tickets | split(",") | map(gsub("^ +| +$"; "")) | map(select(length > 0)))
      end;
    def eligible:
      (.id | tostring) as $id
      | select(.status == "Ready")
      | select($approval_bypass or (($approval_pending | index($id)) == null))
      | $id;
    . as $tickets
    | if wanted == null then
        [$tickets[] | eligible]
      else
        [wanted[] as $wanted_id | $tickets[] | select((.id | tostring) == $wanted_id) | eligible]
      end
  '
}

_ticket_deps_satisfied() {
  local tickets_json="$1" ticket_file="$2" completed_json="$3" implementation_ready_json="$4"
  local dep_id=""
  local gate=""
  local dep_status=""

  while IFS= read -r dep_id; do
    dep_id="${dep_id//$'\r'/}"
    [[ -n "$dep_id" ]] || continue
    gate="$(_ticket_dependency_gate_for "$ticket_file" "$dep_id")"
    dep_status="$(printf '%s\n' "$tickets_json" | jq -r --arg id "$dep_id" '((map(select(.id == $id))[0].status) // "")')"
    if [[ "$gate" == 'implementation_complete' ]]; then
      if [[ "$(printf '%s\n' "$implementation_ready_json" | jq --arg id "$dep_id" 'index($id) != null')" != 'true' ]] \
        && ! _adapter_operation_status_is_complete "$dep_status"; then
        printf 'false\n'
        return 0
      fi
    else
      if [[ "$(printf '%s\n' "$completed_json" | jq --arg id "$dep_id" 'index($id) != null')" != 'true' ]] \
        && ! _adapter_operation_status_is_complete "$dep_status"; then
        printf 'false\n'
        return 0
      fi
    fi
  done < <(jq -r '.dependencies[]? | tostring' "$ticket_file")

  printf 'true\n'
}

_is_research_ticket() {
  local tickets_json="$1"
  local ticket_id="$2"
  printf '%s\n' "$tickets_json" | jq -r --arg id "$ticket_id" '
    map(select(.id == $id))[0] as $ticket
    | (
      if ((($ticket.disciplines // []) | type) == "array") then
        (($ticket.disciplines // []) | map(tostring | ascii_downcase) | any(. == "research"))
      else
        false
      end
    )
  '
}

# ── Result State Projection ───────────────────────────────────────────────────
_result_update() {
  local result_file="$1"
  shift
  if ! jq "$@" "$result_file" > "$result_file.tmp"; then
    rm -f "$result_file.tmp" 2>/dev/null || true
    return 1
  fi
  mv "$result_file.tmp" "$result_file"
}
