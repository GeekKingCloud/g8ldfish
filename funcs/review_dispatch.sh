#!/usr/bin/env bash
# review_dispatch.sh — review-dispatch helpers for Goldfish review runs

# ── Review Run Lifecycle ──────────────────────────────────────────────────────
# `goldfish review` is still a normal Goldfish run: shell owns run state, git
# integration, verification, and summary JSON; the worker owns PR review
# investigation through the configured source-control provider or available
# source-control tooling.
_run_review_dispatch() {
  local integration_data=() line

  [[ -n "${REVIEW_PR_NUMBER:-}" ]] || _error 'Missing --pr'

  _create_run "${RUN_REQUESTED:-}"
  _run_logf 'Starting review dispatch for PR #%s.' "$REVIEW_PR_NUMBER"
  while IFS= read -r line || [[ -n "$line" ]]; do
    integration_data+=("$line")
  done < <(_prepare_integration_worktree "$RUN_ID")
  [[ "${#integration_data[@]}" -ge 2 ]] || _error "Failed to prepare integration worktree for review run $RUN_ID."
  INTEGRATION_BRANCH="${integration_data[0]}"
  INTEGRATION_DIR="${integration_data[1]}"
  export INTEGRATION_BRANCH INTEGRATION_DIR
  _run_logf 'Review integration worktree ready: %s (%s).' "$INTEGRATION_BRANCH" "$INTEGRATION_DIR"
  _state_init
  _write_run_metadata

  local review_id review_file result_file review_description base_sha good_sha commit_sha
  review_id="review-pr-${REVIEW_PR_NUMBER}"
  review_file="$RUN_DIR/tickets/${review_id}.json"
  result_file="$RUN_DIR/results/${review_id}.json"
  review_description="$(printf '## Pull Request Review\n\n- PR: #%s\n\nInspect the full pull request review surface through the configured source-control provider or available source-control tooling. Address every actionable unresolved review comment and requested change that can be safely solved in one focused review run. If the PR review data cannot be accessed, report the blocker instead of guessing.\n' "$REVIEW_PR_NUMBER")"
  jq -n \
    --arg id "$review_id" \
    --arg title "Review PR #${REVIEW_PR_NUMBER}" \
    --arg description "$review_description" \
    '{
      id: $id,
      title: $title,
      description: $description,
      status: "Ready",
      priority: "P1",
      size: "S",
      type: "Review",
      disciplines: ["review"],
      accountable: [],
      dependencies: [],
      comments: [],
      created_by: "[agent]"
    }' \
    > "$review_file"
  _state_register_ticket "$review_file" 'queued' 'await_worker'

  base_sha=$(git -C "$INTEGRATION_DIR" rev-parse HEAD)
  _state_record_ticket_attempt "$review_id" '1' 'implement' 'running'
  _run_logf 'Launching review worker ticket #%s.' "$review_id"
  _execute_worker_job "$review_file" "$result_file" "$base_sha" 1 fresh
  _state_record_worker "$review_id" 'implement' "$(jq -r '.recommended_next_step // "manual_review"' "$result_file")" "$result_file"
  if [[ "$(jq -r '.status' "$result_file")" == 'success' ]]; then
    _run_logf 'Review worker #%s succeeded; integrating commit.' "$review_id"
    _state_record_verification "$review_id" 'worker' 'passed' "$(jq -r '.log_file' "$result_file")" 'integrate'
    good_sha=$(git -C "$INTEGRATION_DIR" rev-parse HEAD)
    commit_sha=$(jq -r '.commit_sha' "$result_file")
    if _integrate_worker_commit "$INTEGRATION_DIR" "$commit_sha" && _run_integration_verify "$INTEGRATION_DIR"; then
      _run_logf 'Review worker #%s integrated successfully.' "$review_id"
      _handle_worker_success "$review_id"
      _collect_worker_reports "$result_file" true
      _state_record_verification "$review_id" 'integration' 'passed' '' 'done'
      _state_mark_ticket_phase "$review_id" 'completed' 'done'
      REVIEW_SUMMARY_JSON=$(jq -n --arg status 'completed' --arg run_id "$RUN_ID" --arg run_dir "$RUN_DIR" --arg integration_branch "$INTEGRATION_BRANCH" --arg state_file "$(_run_state_file)" '{status:$status,run_id:$run_id,run_dir:$run_dir,integration_branch:$integration_branch,state_file:$state_file}')
    else
      _run_logf 'Review worker #%s integration failed.' "$review_id"
      _collect_worker_reports "$result_file" false
      _reset_integration_worktree "$INTEGRATION_DIR" "$good_sha"
      _state_record_verification "$review_id" 'integration' 'failed' '' 'manual_review'
      _state_mark_ticket_phase "$review_id" 'failed' 'manual_review'
      REVIEW_SUMMARY_JSON=$(jq -n --arg status 'failed' --arg reason 'integration_verify_failed' --arg state_file "$(_run_state_file)" '{status:$status,reason:$reason,state_file:$state_file}')
      return 1
    fi
  else
    _run_logf 'Review worker #%s failed with %s.' "$review_id" "$(jq -r '.reason' "$result_file")"
    _collect_worker_reports "$result_file" false
    _state_record_verification "$review_id" 'worker' 'failed' "$(jq -r '.log_file' "$result_file")" "$(jq -r '.recommended_next_step // "manual_review"' "$result_file")"
    _state_mark_ticket_phase "$review_id" 'failed' 'manual_review'
    REVIEW_SUMMARY_JSON=$(jq -n --arg status 'failed' --arg reason "$(jq -r '.reason' "$result_file")" --arg state_file "$(_run_state_file)" '{status:$status,reason:$reason,state_file:$state_file}')
    return 1
  fi
}
