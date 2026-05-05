#!/usr/bin/env bash
# pipeline.sh — worker execution pipeline helpers for Goldfish agents

# Result summarization, report collection, verification, and synthesis flow helpers.

# ── Result Classification Text ────────────────────────────────────────────────
_result_summary_for_reason() {
  local reason="$1" phase="${2:-implement}"
  case "$reason" in
    '') printf 'Completed %s work and passed local verification.' "$phase" ;;
    worker_verify_required) printf 'Implementation finished, but local verification still needs its own verification pass.' ;;
    acceptance_incomplete) printf 'Implementation finished, but acceptance or proof obligations were still incomplete.' ;;
    target_runtime_verification_missing) printf 'Ticket is blocked on proof from the required target runtime.' ;;
    proof_harness_failure) printf 'Implementation finished, but the proof harness failed before target-runtime proof could settle.' ;;
    proof_inconclusive) printf 'Implementation finished, but the target-runtime proof was inconclusive.' ;;
    product_behavior_failed) printf 'Target-runtime proof ran, but the actual product behavior still failed.' ;;
    external_blocker) printf 'Implementation finished, but an external blocker prevented target-runtime proof from completing.' ;;
    worker_verify_failed) printf 'Local verification ran against the current implementation candidate and failed.' ;;
    worker_verify_timed_out) printf 'Local verification ran against the current implementation candidate but timed out.' ;;
    independent_verify_failed) printf 'Implementation finished, but the fresh verification pass failed.' ;;
    independent_verify_timed_out) printf 'Implementation finished, but the fresh verification pass timed out.' ;;
    integration_verify_failed) printf 'Implementation finished, but integration verification failed.' ;;
    integration_verify_timed_out) printf 'Implementation finished, but integration verification timed out.' ;;
    agent_failed) printf 'Agent execution failed before the ticket could be verified.' ;;
    agent_timed_out) printf 'Agent execution timed out before the ticket could be verified.' ;;
    already_satisfied) printf 'Worker verified the ticket was already satisfied by the current integration branch.' ;;
    no_changes) printf 'Agent finished without producing committable changes.' ;;
    synthesis_failed) printf 'Research integrated, but synthesis did not refresh the implementation brief.' ;;
    synthesis_timed_out) printf 'Research integrated, but synthesis timed out before refreshing the implementation brief.' ;;
    *) printf 'Ticket ended with reason: %s.' "$reason" ;;
  esac
}

_recommended_next_step_for_reason() {
  local reason="$1"
  case "$reason" in
    '') printf 'integrate' ;;
    worker_verify_required|worker_verify_timed_out) printf 'retry_continue' ;;
    acceptance_incomplete) printf 'manual_review' ;;
    target_runtime_verification_missing) printf 'await_target_runtime' ;;
    proof_harness_failure|proof_inconclusive) printf 'retry_continue' ;;
    product_behavior_failed|external_blocker) printf 'manual_review' ;;
    worker_verify_failed) printf 'retry_fresh' ;;
    agent_failed|agent_timed_out) printf 'retry_continue' ;;
    already_satisfied) printf 'done' ;;
    independent_verify_failed|independent_verify_timed_out|integration_verify_failed|integration_verify_timed_out|no_changes) printf 'retry_fresh' ;;
    synthesis_failed|synthesis_timed_out) printf 'review_research' ;;
    *) printf 'manual_review' ;;
  esac
}

# ── Worker Report Collection ──────────────────────────────────────────────────
_append_worker_report() {
  local shared_file="$1" report_file="$2" ticket_id="$3" ticket_title="$4"
  [[ -s "$report_file" ]] || return 0
  {
    if [[ -s "$shared_file" ]]; then
      printf '\n\n'
    fi
    printf '## Run %s Ticket #%s - %s\n\n' "$RUN_ID" "$ticket_id" "$ticket_title"
    cat "$report_file"
  } >> "$shared_file"
}

_archive_worker_report_file() {
  local report_file="$1"
  [[ -e "$report_file" ]] || return 0
  if [[ -s "$report_file" ]]; then
    mv -f "$report_file" "$RUN_DIR/notes/$(basename "$report_file")"
  else
    rm -f "$report_file"
  fi
}

_collect_worker_reports() {
  local result_file="$1" merge_changelog="${2:-false}"
  local ticket_id ticket_title changelog_file lessons_file archived_changelog archived_lessons
  ticket_id=$(_jq_text '.id' "$result_file")
  ticket_title=$(jq -r '.title' "$result_file")
  changelog_file=$(jq -r '.agent_changelog_file' "$result_file")
  lessons_file=$(jq -r '.agent_lessons_file' "$result_file")
  archived_changelog="$RUN_DIR/notes/$(basename "$changelog_file")"
  archived_lessons="$RUN_DIR/notes/$(basename "$lessons_file")"

  if [[ -s "$lessons_file" ]]; then
    _append_worker_report "$(_shared_lessons_file)" "$lessons_file" "$ticket_id" "$ticket_title"
  fi
  if [[ "$merge_changelog" == "true" && -s "$changelog_file" ]]; then
    _append_worker_report "$(_shared_changelog_file)" "$changelog_file" "$ticket_id" "$ticket_title"
  fi

  _archive_worker_report_file "$lessons_file"
  _archive_worker_report_file "$changelog_file"

  jq \
    --arg archived_changelog_file "$archived_changelog" \
    --arg archived_lessons_file "$archived_lessons" \
    '. + {archived_changelog_file:$archived_changelog_file, archived_lessons_file:$archived_lessons_file}' \
    "$result_file" > "$result_file.tmp"
  mv "$result_file.tmp" "$result_file"
}

# ── Deterministic Verification Commands ───────────────────────────────────────
# VERIFY_CMD remains shell-owned: workers can report proof, but Goldfish decides
# whether local/integration verification passed.
_verify_cmd_timeout_seconds() {
  printf '%s\n' "${VERIFY_CMD_TIMEOUT:-300}"
}

_run_worker_verify() {
  local worktree="$1" log_file="$2"
  local rc timeout_seconds
  if [[ -n "$VERIFY_CMD" && "$VERIFY_CMD" != "true" ]]; then
    timeout_seconds="$(_verify_cmd_timeout_seconds)"
    (
      cd "$worktree"
      _timeout_wrap "$timeout_seconds" "${BASH:-bash}" -c "$VERIFY_CMD"
    ) >> "$log_file" 2>&1
    rc=$?
    if [[ "$rc" -eq 124 ]]; then
      _append_timeout_note "$log_file" 'Worker VERIFY_CMD' "$timeout_seconds"
    fi
    return "$rc"
  fi
}

_run_integration_verify() {
  local integration_dir="$1"
  local timeout_seconds
  if [[ -n "$VERIFY_CMD" && "$VERIFY_CMD" != "true" ]]; then
    timeout_seconds="$(_verify_cmd_timeout_seconds)"
    (
      cd "$integration_dir"
      _timeout_wrap "$timeout_seconds" "${BASH:-bash}" -c "$VERIFY_CMD"
    )
    return $?
  fi
}

# ── Independent Verification ──────────────────────────────────────────────────
_should_run_independent_verify() {
  local ticket_file="$1" attempt="$2"
  local size priority labels

  [[ "${ENABLE_INDEPENDENT_VERIFY:-0}" == "1" ]] || return 1
  [[ "$(_ticket_is_research "$ticket_file")" == "false" ]] || return 1

  if [[ "$attempt" -gt 1 ]]; then
    return 0
  fi

  size="$(jq -r '.size // "M"' "$ticket_file" | tr '[:lower:]' '[:upper:]')"
  priority="$(jq -r '.priority // "P2"' "$ticket_file" | tr '[:lower:]' '[:upper:]')"
  labels="$(jq -r '((.labels // []) | map(tostring | ascii_downcase) | join(" "))' "$ticket_file")"

  [[ "$size" == "L" || "$size" == "XL" || "$priority" == "P0" || "$labels" == *'risk:high'* || "$labels" == *'verify:independent'* ]]
}

_run_independent_verify() {
  local ticket_file="$1" result_file="$2"
  local ticket_id ticket_title commit_sha attempt prompt_file log_file report_file verifier_agent_id verifier_branch verifier_worktree
  local verifier_timeout_meta_file verifier_timeout_meta_json verifier_timeout_meta_input_file

  ticket_id=$(jq -r '.id' "$result_file")
  ticket_title=$(jq -r '.title' "$result_file")
  commit_sha=$(jq -r '.commit_sha // empty' "$result_file")
  attempt=$(jq -r '.attempt // 1' "$result_file")

  if ! _should_run_independent_verify "$ticket_file" "$attempt"; then
    jq -n '{status:"skipped"}'
    return 0
  fi

  mapfile -t verifier_data < <(_prepare_verifier_worktree "$RUN_ID" "$ticket_id" "$ticket_title" "$commit_sha" "$attempt")
  [[ "${#verifier_data[@]}" -ge 2 ]] || _error "Failed to prepare verifier worktree for ticket $ticket_id."
  verifier_branch="${verifier_data[0]}"
  verifier_worktree="${verifier_data[1]}"
  verifier_agent_id="$(_worker_agent_id "$ticket_id" "$attempt" "verify")"
  verifier_timeout_meta_file="$(_agent_timeout_meta_file "$verifier_agent_id")"
  prompt_file="$RUN_DIR/tickets/${ticket_id}.verify.prompt.md"
  log_file="$RUN_DIR/logs/${ticket_id}.verify.log"
  report_file="$RUN_DIR/notes/${ticket_id}.verify.md"
  : > "$report_file"
  rm -f "$verifier_timeout_meta_file"
  _write_verify_prompt "$result_file" "$prompt_file" "$report_file"

  local verifier_rc verifier_reason verify_cmd_rc verify_cmd_timeout_seconds

  if _run_verifier_agent "$verifier_worktree" "$ticket_file" "$prompt_file" "$log_file" "$verifier_agent_id" "$report_file" "$attempt"; then
    verifier_rc=0
  else
    verifier_rc=$?
  fi
  if [[ "$verifier_rc" -ne 0 ]]; then
    verifier_reason='independent_verify_failed'
    if [[ "$verifier_rc" -eq 124 ]]; then
      verifier_reason='independent_verify_timed_out'
    fi
    verifier_timeout_meta_json="$(_read_timeout_meta_file "$verifier_timeout_meta_file")"
    verifier_timeout_meta_input_file="$(_goldfish_temp_file verifier-timeout-meta)"
    printf '%s\n' "$verifier_timeout_meta_json" > "$verifier_timeout_meta_input_file"
    jq -n \
      --arg status 'failed' \
      --arg reason "$verifier_reason" \
      --arg report_file "$report_file" \
      --arg log_file "$log_file" \
      --arg branch "$verifier_branch" \
      --arg worktree "$verifier_worktree" \
      --slurpfile evidence "$verifier_timeout_meta_input_file" \
      '{status:$status,reason:$reason,report_file:$report_file,log_file:$log_file,branch:$branch,worktree:$worktree,evidence:($evidence[0] // {})}'
    rm -f "$verifier_timeout_meta_input_file"
    return 1
  fi

  if [[ -n "$VERIFY_CMD" && "$VERIFY_CMD" != "true" ]]; then
    verify_cmd_timeout_seconds="$(_verify_cmd_timeout_seconds)"
    if (
      cd "$verifier_worktree"
      _timeout_wrap "$verify_cmd_timeout_seconds" "${BASH:-bash}" -c "$VERIFY_CMD"
    ) >> "$log_file" 2>&1; then
      verify_cmd_rc=0
    else
      verify_cmd_rc=$?
    fi
    if [[ "$verify_cmd_rc" -ne 0 ]]; then
      verifier_reason='independent_verify_failed'
      if [[ "$verify_cmd_rc" -eq 124 ]]; then
        verifier_reason='independent_verify_timed_out'
        _append_timeout_note "$log_file" 'Independent VERIFY_CMD' "$verify_cmd_timeout_seconds"
      fi
      jq -n \
        --arg status 'failed' \
        --arg reason "$verifier_reason" \
        --arg report_file "$report_file" \
        --arg log_file "$log_file" \
        --arg branch "$verifier_branch" \
        --arg worktree "$verifier_worktree" \
        --arg verify_cmd_exit_code "$verify_cmd_rc" \
        --arg verify_cmd_timeout_seconds "$verify_cmd_timeout_seconds" \
        '{status:$status,reason:$reason,report_file:$report_file,log_file:$log_file,branch:$branch,worktree:$worktree,evidence:{timeout_harvest_source:"none",verify_stage:"independent_verify_cmd",verify_cmd_exit_code:($verify_cmd_exit_code|tonumber),verify_cmd_timeout_seconds:(if ($verify_cmd_timeout_seconds | test("^[0-9]+$")) then ($verify_cmd_timeout_seconds | tonumber) else null end),verify_cmd_timed_out:($verify_cmd_exit_code == "124")}}'
      return 1
    fi
  fi

  verifier_timeout_meta_json="$(_read_timeout_meta_file "$verifier_timeout_meta_file")"
  verifier_timeout_meta_input_file="$(_goldfish_temp_file verifier-timeout-meta)"
  printf '%s\n' "$verifier_timeout_meta_json" > "$verifier_timeout_meta_input_file"
  jq -n \
    --arg status 'passed' \
    --arg report_file "$report_file" \
    --arg log_file "$log_file" \
    --arg branch "$verifier_branch" \
    --arg worktree "$verifier_worktree" \
    --slurpfile evidence "$verifier_timeout_meta_input_file" \
    '{status:$status,report_file:$report_file,log_file:$log_file,branch:$branch,worktree:$worktree,evidence:($evidence[0] // {})}'
  rm -f "$verifier_timeout_meta_input_file"
}

# ── Synthesis Step ────────────────────────────────────────────────────────────
_run_synthesis_step() {
  local ticket_file="$1" worktree="$2"
  local ticket_id prompt_file log_file synthesis_file synthesis_agent_id synthesis_rc

  [[ "$(_ticket_is_research "$ticket_file")" == "true" ]] || return 0

  mkdir -p "$(_run_scratchpad_dir)"
  ticket_id=$(_jq_text '.id' "$ticket_file")
  prompt_file="$RUN_DIR/tickets/${ticket_id}.synthesis.prompt.md"
  log_file="$RUN_DIR/logs/${ticket_id}.synthesis.log"
  synthesis_file="$(_run_synthesis_file)"
  synthesis_agent_id="$(_worker_agent_id "$ticket_id" 1 "synthesis")"
  _write_synthesis_prompt "$ticket_file" "$prompt_file" "$synthesis_file"

  _state_mark_ticket_phase "$ticket_id" 'synthesis' 'refresh_brief'
  if _run_synthesis_agent "$worktree" "$ticket_file" "$prompt_file" "$log_file" "$synthesis_agent_id" "$synthesis_file"; then
    synthesis_rc=0
  else
    synthesis_rc=$?
  fi
  if [[ "$synthesis_rc" -ne 0 ]]; then
    _state_mark_ticket_phase "$ticket_id" 'research' 'review_research'
    return "$synthesis_rc"
  fi

  _state_mark_ticket_phase "$ticket_id" 'research' 'queue_ready'
  return 0
}
