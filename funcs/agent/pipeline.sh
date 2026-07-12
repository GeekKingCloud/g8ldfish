#!/usr/bin/env bash
# pipeline.sh — worker execution pipeline helpers for g8ldfish agents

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
    quality_review_failed) printf 'Implementation finished, but the quality review found unresolved integration risk.' ;;
    quality_review_blocked) printf 'Implementation finished, but the quality review could not verify integration readiness.' ;;
    quality_review_timed_out) printf 'Implementation finished, but the quality review timed out before integration readiness was clear.' ;;
    independent_verify_failed) printf 'Implementation finished, but the fresh verification pass failed.' ;;
    independent_verify_timed_out) printf 'Implementation finished, but the fresh verification pass timed out.' ;;
    integration_verify_failed) printf 'Implementation finished, but integration verification failed.' ;;
    integration_verify_timed_out) printf 'Implementation finished, but integration verification timed out.' ;;
    coding_agent_unavailable) printf 'The configured coding agent rejected the request before ticket work could start.' ;;
    agent_failed) printf 'Agent execution failed before the ticket could be verified.' ;;
    agent_timed_out) printf 'Agent execution timed out before the ticket could be verified.' ;;
    worker_commit_failed) printf 'Worker verification passed, but g8ldfish could not create or read the integration candidate commit.' ;;
    worker_history_invalid) printf 'g8ldfish rejected worker state that no longer matches its assigned base, branch, or run-owned worktree.' ;;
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
    acceptance_incomplete) printf 'retry_continue' ;;
    target_runtime_verification_missing) printf 'await_target_runtime' ;;
    proof_harness_failure|proof_inconclusive) printf 'retry_continue' ;;
    product_behavior_failed) printf 'retry_continue' ;;
    invalid_capability_request) printf 'retry_fresh' ;;
    external_blocker) printf 'manual_review' ;;
    worker_verify_failed) printf 'retry_fresh' ;;
    quality_review_failed|quality_review_timed_out) printf 'retry_fresh' ;;
    quality_review_blocked) printf 'manual_review' ;;
    coding_agent_unavailable) printf 'fix_coding_agent_access' ;;
    agent_failed|agent_timed_out) printf 'retry_continue' ;;
    worker_commit_failed|worker_history_invalid) printf 'retry_fresh' ;;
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
# VERIFY_CMD remains shell-owned: workers can report proof, but g8ldfish decides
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

# ── Quality Review ────────────────────────────────────────────────────────────
_quality_review_add_reason_json() {
  local reasons_json="$1" reason="$2"
  jq -nc --argjson reasons "$reasons_json" --arg reason "$reason" '$reasons + [$reason] | unique'
}

_quality_review_medium_reasons_json() {
  local ticket_file="$1" result_file="$2"
  local size priority labels disciplines combined_text attempt verification_contract_json reasons_json='[]'

  size="$(jq -r '.size // "M"' "$ticket_file" | tr '[:lower:]' '[:upper:]')"
  priority="$(jq -r '.priority // "P2"' "$ticket_file" | tr '[:lower:]' '[:upper:]')"
  labels="$(jq -r '((.labels // []) | map(tostring | ascii_downcase) | join(" "))' "$ticket_file")"
  disciplines="$(jq -r '((.disciplines // []) | map(tostring | ascii_downcase) | join(" "))' "$ticket_file")"
  combined_text="$(jq -r '(.title // "") + "\n" + (.description // "")' "$ticket_file" | tr '[:upper:]' '[:lower:]')"
  attempt="$(jq -r '.attempt // 1' "$result_file")"
  [[ "$attempt" =~ ^[0-9]+$ ]] || attempt=1
  verification_contract_json="$(jq -c '.verification_contract // {}' "$result_file" 2>/dev/null || printf '{}')"

  if [[ "$attempt" -gt 1 ]]; then
    reasons_json="$(_quality_review_add_reason_json "$reasons_json" 'retry_attempt')"
  fi
  if [[ "$size" == 'L' || "$size" == 'XL' ]]; then
    reasons_json="$(_quality_review_add_reason_json "$reasons_json" "size:${size}")"
  fi
  if [[ "$priority" == 'P0' ]]; then
    reasons_json="$(_quality_review_add_reason_json "$reasons_json" 'priority:P0')"
  fi
  if [[ "$labels" == *'risk:high'* || "$labels" == *'verify:independent'* || "$labels" == *'security'* ]]; then
    reasons_json="$(_quality_review_add_reason_json "$reasons_json" 'risk_label')"
  fi
  if printf '%s\n' "$verification_contract_json" | jq -e '(.required // false) or ((.completion_mode // "") == "target_runtime_required") or (((.required_proof // []) | length) > 0)' >/dev/null 2>&1; then
    reasons_json="$(_quality_review_add_reason_json "$reasons_json" 'verification_contract')"
  fi
  if printf '%s\n' "$disciplines" | grep -Eqi '(^| )(frontend|ui|ux|security|qa|review|ops|devops|platform|runtime|infra|infrastructure)($| )'; then
    reasons_json="$(_quality_review_add_reason_json "$reasons_json" 'discipline_risk')"
  fi
  if printf '%s\n' "$combined_text" | grep -Eqi '(frontend|front-end|ui|user interface|css|layout|responsive|component|button|form|modal|screen|view)'; then
    reasons_json="$(_quality_review_add_reason_json "$reasons_json" 'ui_surface')"
  fi
  if printf '%s\n' "$combined_text" | grep -Eqi '(shell|bash|powershell|cmd\.exe|command|delete|remove|cleanup|clean|rm -rf|chmod|chown|archive|process|pid|signal)'; then
    reasons_json="$(_quality_review_add_reason_json "$reasons_json" 'shell_or_cleanup_surface')"
  fi
  if printf '%s\n' "$combined_text" | grep -Eqi '(auth|token|secret|credential|permission|session|env|config|dependency|package|lockfile|install|network|webhook|cors|csrf|xss|sql|injection|path traversal|ssrf|redirect|deserial|eval)'; then
    reasons_json="$(_quality_review_add_reason_json "$reasons_json" 'security_or_config_surface')"
  fi
  if printf '%s\n' "$combined_text" | grep -Eqi '(browser|device|server|runtime|android|ios|windows|macos|linux|daemon|service|background|desktop|mobile|electron|chrome|firefox)'; then
    reasons_json="$(_quality_review_add_reason_json "$reasons_json" 'runtime_surface')"
  fi

  printf '%s\n' "$reasons_json"
}

_quality_review_decision_json() {
  local ticket_file="$1" result_file="$2"
  local profile reasons_json required='false'

  profile="$(_normalize_verification_level "${VERIFICATION_LEVEL:-medium}" 2>/dev/null || printf 'medium')"
  if [[ "$profile" == 'low' ]]; then
    jq -nc --arg profile "$profile" '{profile:$profile,required:false,reasons:["verification_level:low"]}'
    return 0
  fi
  if [[ "$(_ticket_is_research "$ticket_file")" == 'true' ]]; then
    jq -nc --arg profile "$profile" '{profile:$profile,required:false,reasons:["research_ticket"]}'
    return 0
  fi
  if [[ "$profile" == 'heavy' ]]; then
    jq -nc --arg profile "$profile" '{profile:$profile,required:true,reasons:["verification_level:heavy"]}'
    return 0
  fi

  reasons_json="$(_quality_review_medium_reasons_json "$ticket_file" "$result_file")"
  if [[ "$(printf '%s\n' "$reasons_json" | jq 'length')" -gt 0 ]]; then
    required='true'
  fi
  jq -nc --arg profile "$profile" --argjson required "$required" --argjson reasons "$reasons_json" \
    '{profile:$profile,required:$required,reasons:$reasons}'
}

_run_quality_review() {
  local ticket_file="$1" result_file="$2"
  local decision_json profile required reasons_json review_worktree completion_report_file completion_report_json verification_contract_json
  local report_dir request_file output_file prompt_file log_file task_root review_json review_rc=0 reason

  decision_json="$(_quality_review_decision_json "$ticket_file" "$result_file")"
  profile="$(printf '%s\n' "$decision_json" | jq -r '.profile')"
  required="$(printf '%s\n' "$decision_json" | jq -r '.required')"
  reasons_json="$(printf '%s\n' "$decision_json" | jq -c '.reasons // []')"

  if [[ "$required" != 'true' ]]; then
    jq -nc \
      --arg profile "$profile" \
      --argjson reasons "$reasons_json" \
      '{ok:true,status:"skipped",profile:$profile,required:false,reasons:$reasons,summary:"Quality review was not required for this ticket."}'
    return 0
  fi

  task_root="${RUN_DIR:-$ORCHESTRATOR_ROOT}/agent_tasks"
  report_dir="$(_agent_task_next_dir 'quality_review' "$task_root")"
  request_file="$report_dir/request.json"
  output_file="$report_dir/output.json"
  prompt_file="$report_dir/prompt.md"
  log_file="$report_dir/agent.log"
  review_worktree="$(jq -r '.worktree // empty' "$result_file")"
  [[ -n "$review_worktree" && -d "$review_worktree" ]] || review_worktree="${INTEGRATION_DIR:-$PROJECT_ROOT}"
  completion_report_file="$(jq -r '.completion_report_file // empty' "$result_file")"
  if [[ -n "$completion_report_file" && -f "$completion_report_file" ]]; then
    completion_report_json="$(_read_completion_report_json "$completion_report_file")"
  else
    completion_report_json="$(jq -c '.completion_report // {}' "$result_file" 2>/dev/null || printf '{}')"
  fi
  verification_contract_json="$(jq -c '.verification_contract // {}' "$result_file" 2>/dev/null || printf '{}')"

  mkdir -p "$report_dir"
  jq -n \
    --slurpfile ticket "$ticket_file" \
    --slurpfile result "$result_file" \
    --arg project_root "$PROJECT_ROOT" \
    --arg worktree "$review_worktree" \
    --arg result_file "$result_file" \
    --arg completion_report_file "$completion_report_file" \
    --arg verification_level "$profile" \
    --arg project_context_file "$(_shared_project_context_current_file)" \
    --arg project_context_metadata_file "$(_shared_project_context_metadata_file)" \
    --arg spec_file "$(_shared_spec_file)" \
    --arg research_context_file "$(_shared_research_file)" \
    --arg adapter_guide_file "${SELECTED_ADAPTER_GUIDE_FILE:-}" \
    --argjson reasons "$reasons_json" \
    --argjson verification_contract "$verification_contract_json" \
    --argjson completion_report "$completion_report_json" \
    '{
      task:"quality_review",
      project_root:$project_root,
      worktree:$worktree,
      result_file:$result_file,
      completion_report_file:$completion_report_file,
      project_context_file:$project_context_file,
      project_context_metadata_file:$project_context_metadata_file,
      spec_file:$spec_file,
      research_context_file:$research_context_file,
      adapter_guide_file:$adapter_guide_file,
      verification_level:$verification_level,
      trigger_reasons:$reasons,
      ticket:$ticket[0],
      result:$result[0],
      verification_contract:$verification_contract,
      completion_report:$completion_report
    }' > "$request_file"

  if _agent_task_run \
    'quality_review' \
    "$(_agent_task_quality_review_prompt_asset)" \
    "$request_file" "$output_file" "$prompt_file" "$log_file" "$review_worktree" "${SYNTHESIS_TIMEOUT:-300}" "$ticket_file"; then
    review_rc=0
  else
    review_rc=$?
  fi

  review_json="$(_agent_task_validate_quality_review "$output_file")"
  reason='quality_review_failed'
  if [[ "$review_rc" -eq 124 ]]; then
    reason='quality_review_timed_out'
  elif [[ "$(printf '%s\n' "$review_json" | jq -r '.status // "failed"')" == 'blocked' ]]; then
    reason='quality_review_blocked'
  fi

  jq -nc \
    --arg profile "$profile" \
    --arg reason "$reason" \
    --arg report_file "$output_file" \
    --arg json_file "$output_file" \
    --arg prompt_file "$prompt_file" \
    --arg log_file "$log_file" \
    --argjson required true \
    --argjson reasons "$reasons_json" \
    --argjson agent_exit_code "$review_rc" \
    --argjson review "$review_json" \
    '$review
    | .raw_status = ($review.status // "failed")
    | .status = (if ($agent_exit_code != 0 and (($review.status // "") == "passed")) then "failed" else ($review.status // "failed") end)
    | .summary = (if ($agent_exit_code != 0 and (($review.status // "") == "passed")) then "Quality review runner exited unsuccessfully after writing a passing result." else (.summary // "") end)
    | . + {
      profile:$profile,
      required:$required,
      reasons:$reasons,
      agent_exit_code:$agent_exit_code,
      reason:(if ((.status // "") == "passed" and $agent_exit_code == 0) then "" else $reason end),
      report_file:$report_file,
      json_file:$json_file,
      prompt_file:$prompt_file,
      log_file:$log_file
    }'
  local emit_rc=$?
  [[ "$emit_rc" -eq 0 ]] || return "$emit_rc"
  return "$review_rc"
}

# ── Independent Verification ──────────────────────────────────────────────────
_should_run_independent_verify() {
  local ticket_file="$1" attempt="$2"
  local size priority labels level

  level="$(_normalize_verification_level "${VERIFICATION_LEVEL:-medium}" 2>/dev/null || printf 'medium')"
  [[ "$level" != 'low' ]] || return 1
  [[ "$(_ticket_is_research "$ticket_file")" == "false" ]] || return 1

  [[ "$level" != 'heavy' ]] || return 0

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
    verifier_timeout_meta_input_file="$(_g8ldfish_temp_file verifier-timeout-meta)"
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
  verifier_timeout_meta_input_file="$(_g8ldfish_temp_file verifier-timeout-meta)"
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
