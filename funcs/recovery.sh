#!/usr/bin/env bash
# recovery.sh — recovery planning and follow-up helpers for g8ldfish runs

if [[ -n "${_ORCHESTRATOR_RECOVERY_SH_LOADED:-}" ]]; then
  return 0
fi
_ORCHESTRATOR_RECOVERY_SH_LOADED=1

# ── Recovery Context ──────────────────────────────────────────────────────────
_current_recovery_round() {
  if [[ -n "${ORCHESTRATOR_RECOVERY_ROUND:-}" ]]; then
    printf '%s\n' "${ORCHESTRATOR_RECOVERY_ROUND}"
    return 0
  fi
  if [[ -f "$RUN_DIR/run.json" ]]; then
    jq -r '.recovery.round // 0' "$RUN_DIR/run.json" 2>/dev/null || printf '0\n'
    return 0
  fi
  printf '0\n'
}

_current_recovery_parent_run_id() {
  if [[ -n "${ORCHESTRATOR_RECOVERY_PARENT_RUN_ID:-}" ]]; then
    printf '%s\n' "${ORCHESTRATOR_RECOVERY_PARENT_RUN_ID}"
    return 0
  fi
  if [[ -f "$RUN_DIR/run.json" ]]; then
    jq -r '.recovery.parent_run_id // empty' "$RUN_DIR/run.json" 2>/dev/null || true
    return 0
  fi
  printf '\n'
}

# ── Default Recovery Shapes ───────────────────────────────────────────────────
_default_run_recovery_json() {
  local status="${1:-not_needed}" reason="${2:-}"
  local round parent_run_id

  round="$(_current_recovery_round)"
  parent_run_id="$(_current_recovery_parent_run_id)"

  jq -nc \
    --arg status "$status" \
    --arg reason "$reason" \
    --arg round "$round" \
    --arg parent_run_id "$parent_run_id" \
    '{
      status: $status,
      reason: (if $reason == "" then null else $reason end),
      round: (($round | tonumber?) // 0),
      parent_run_id: (if $parent_run_id == "" then null else $parent_run_id end),
      error: null,
      recommended_fix: null,
      agent_fix_prompt: null
    }'
}

# ── Reevaluation Follow-Up ────────────────────────────────────────────────────
# Recovery assessment is advisory. Shell keeps the final status conservative and
# writes the durable assessment artifacts used by the run summary.
_goal_status_from_reevaluation_json() {
  local reevaluation_json="$1"
  case "$(printf '%s\n' "$reevaluation_json" | jq -r '.status // "not_accomplished"')" in
    accomplished) printf 'accomplished\n' ;;
    partially_accomplished) printf 'partially_accomplished\n' ;;
    unconfirmed|failed) printf 'unconfirmed\n' ;;
    *) printf 'not_accomplished\n' ;;
  esac
}

_write_recovery_artifacts_from_json() {
  local recovery_json="$1"

  printf '%s\n' "$recovery_json" > "$(_run_recovery_assessment_json_file)"
  _write_recovery_plan_from_json "$recovery_json" "$(_run_recovery_plan_file)"
}

_final_review_recovery_json() {
  local reevaluation_json="$1"
  local summary status log_file attempts_count last_attempt last_log error recommended_fix agent_fix_prompt

  status="$(printf '%s\n' "$reevaluation_json" | jq -r '.status // "failed"')"
  summary="$(printf '%s\n' "$reevaluation_json" | jq -r '.summary // "Final review did not complete."')"
  log_file="$(printf '%s\n' "$reevaluation_json" | jq -r '.log_file // empty')"
  attempts_count="$(printf '%s\n' "$reevaluation_json" | jq '(.attempts // []) | length')"
  last_attempt="$(printf '%s\n' "$reevaluation_json" | jq -r '(.attempts // []) | last // {} | .attempt // empty')"
  last_log="$(printf '%s\n' "$reevaluation_json" | jq -r '(.attempts // []) | last // {} | .log_file // empty')"
  [[ -n "$last_log" ]] || last_log="$log_file"
  error="$summary"
  if [[ "$attempts_count" -gt 0 ]]; then
    error="$summary Final review used ${attempts_count} attempt(s); last attempt ${last_attempt:-unknown} log: ${last_log:-not recorded}."
  fi
  recommended_fix='Rerun or repair the final review proof path, then confirm the durable integration branch against the spec before preparing a PR.'
  agent_fix_prompt="$(printf 'Inspect g8ldfish run %s final review artifacts. The integrated ticket work completed, but final review status is %s: %s. Read the spec, project context, changelog, run state, spec-reevaluation report, and final review logs. Fix any broken final-review harness or proof setup first; if product behavior is actually wrong, make the smallest product fix on the integration branch. Then rerun the final review and update the run evidence honestly.' "$RUN_ID" "$status" "$summary")"

  _default_run_recovery_json 'manual_review_required' "$summary" | jq -c \
    --arg error "$error" \
    --arg summary "$summary" \
    --arg recommended_fix "$recommended_fix" \
    --arg agent_fix_prompt "$agent_fix_prompt" \
    '.error = $error
     | .failure_mode = "verification_gap"
     | .summary = $summary
     | .unmet_goals = ["Final end-to-end review did not complete cleanly."]
     | .evidence = [$error]
     | .repairs = [$recommended_fix]
     | .rerun_ready = false
     | .recommended_fix = $recommended_fix
     | .agent_fix_prompt = $agent_fix_prompt'
}

_post_reevaluation_recovery_json() {
  local reevaluation_json="$1" processed_json="$2" failed_json="$3" blocked_json="$4"
  local recovery_json summary

  if [[ "$(printf '%s\n' "$reevaluation_json" | jq -r '.goal_accomplished')" == 'true' ]]; then
    printf '%s\n' "$(_default_run_recovery_json 'not_needed')"
    return 0
  fi

  case "$(printf '%s\n' "$reevaluation_json" | jq -r '.status // "failed"')" in
    unconfirmed|failed|not_run)
      recovery_json="$(_final_review_recovery_json "$reevaluation_json")"
      _write_recovery_artifacts_from_json "$recovery_json"
      printf '%s\n' "$recovery_json"
      return 0
      ;;
  esac

  recovery_json="$(_run_recovery_assessment "$INTEGRATION_DIR" "$reevaluation_json" "$processed_json" "$failed_json" "$blocked_json")"
  summary="$(printf '%s\n' "$recovery_json" | jq -r '.summary // "Manual follow-up is required."')"
  recovery_json="$(_default_run_recovery_json 'manual_review_required' "$summary")"
  _write_recovery_artifacts_from_json "$recovery_json"
  printf '%s\n' "$recovery_json"
}
