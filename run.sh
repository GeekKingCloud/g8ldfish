#!/usr/bin/env bash
# run.sh — Orchestrate ready tickets with short-lived workers
#
# Usage:
#   g8ldfish run [options]
#
# Aliases: swim, execute
#
# Options:
#   --parallel <n>      Maximum concurrent workers (1-5)
#   --tickets <ids>     Comma-separated ticket ids to run
#   --verify <level>   Verification level: low, medium, or heavy
#   --dangerous         Auto-accept worker actions by forcing dangerous worker policy mode for this run
# Options (Output):
#   --json|-j           Emit machine-readable output
#   --quiet|-q          Suppress human-readable output
#   --help|-h           Show run usage help and exit

# ── Setup ─────────────────────────────────────────────────────────────────────
set -euo pipefail

ORCHESTRATOR_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=funcs/helpers.sh
source "$ORCHESTRATOR_DIR/funcs/helpers.sh"

# ── Parse flags ───────────────────────────────────────────────────────────────
run_requested=''
tickets_csv=''
max_parallel=''
verification_level_override=''
dangerous_mode='false'
internal_retry_launch='false'
internal_resume='false'
stale_process_records_json='[]'
stale_command_locks_json='[]'
stale_process_records_count=0
stale_command_locks_count=0
check_next_steps_json='[]'
stale_recovered_attempts_json='[]'
abandoned_scratch_json='[]'
abandoned_scratch_count=0

normalize_run_selector() {
  local selector="$1"
  case "$selector" in
    latest)
      printf '%s\n' "$selector"
      ;;
    ''|*[!0-9]*)
      return 1
      ;;
    *)
      printf '%03d\n' "$((10#$selector))"
      ;;
  esac
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --parallel)
      [[ $# -lt 2 ]] && _error '--parallel requires a value.'
      max_parallel="$2"
      shift 2 ;;
    --maxparallel|--project)
      _error "Unknown option for run: $1" ;;
    --tickets)
      [[ $# -lt 2 ]] && _error '--tickets requires a comma-separated ticket id list.'
      tickets_csv="$2"
      shift 2 ;;
    --only)
      _error 'Unknown option for run: --only. Use --tickets instead.' ;;
    --verify)
      [[ $# -lt 2 ]] && _error '--verify requires a level: low, medium, or heavy.'
      verification_level_override="$2"
      shift 2 ;;
    --dangerous)
      dangerous_mode='true'
      shift ;;
    --g8ldfish-internal-retry-launch)
      internal_retry_launch='true'
      shift ;;
    --g8ldfish-internal-resume)
      internal_resume='true'
      shift ;;
    --json|-j)
      ORCHESTRATOR_JSON=true
      export ORCHESTRATOR_JSON
      shift ;;
    --quiet|-q)
      ORCHESTRATOR_QUIET=true
      export ORCHESTRATOR_QUIET
      shift ;;
    --help|-h)
      _show_help "$0"
      exit 0 ;;
    *)
      if [[ -n "$run_requested" ]]; then
        _error "Only one run id may be provided. Use: g8ldfish resume [latest|RUN_ID]."
      fi
      if [[ "$internal_resume" != 'true' ]]; then
        _error 'Run ids are resumed with g8ldfish resume [latest|RUN_ID]. Use g8ldfish run to start a fresh run.'
      fi
      if ! run_requested="$(normalize_run_selector "$1")"; then
        _error "Unknown run id: $1. Use 'g8ldfish resume', 'g8ldfish resume latest', or 'g8ldfish resume RUN_ID'."
      fi
      shift ;;
  esac
done

G8LDFISH_INTERNAL_RETRY_LAUNCH="$internal_retry_launch"
export G8LDFISH_INTERNAL_RETRY_LAUNCH
unset INTEGRATION_BRANCH_OVERRIDE INTEGRATION_BASE_COMMIT

# ── Setup project state ───────────────────────────────────────────────────────
_setup
_ensure_config
stale_process_records_json="$(_cleanup_stale_registered_project_processes_json)"
stale_process_records_count="$(printf '%s\n' "$stale_process_records_json" | jq 'length')"
stale_command_locks_json="$(_cleanup_stale_project_command_lock_json)"
stale_command_locks_count="$(printf '%s\n' "$stale_command_locks_json" | jq 'length')"
_load_config
if [[ -n "$verification_level_override" ]]; then
  VERIFICATION_LEVEL="$(_validate_verification_level "$verification_level_override" '--verify')"
  export VERIFICATION_LEVEL
fi
_require_git_repo
_acquire_project_command_lock run

if [[ "$internal_retry_launch" == 'true' ]]; then
  [[ "${G8LDFISH_INTERNAL_RETRY_SOURCE_RUN_ID:-}" =~ ^[0-9]+$ ]] \
    || _error "Retry launch is missing its source run id. Start retries with 'g8ldfish retry'."
  [[ "${G8LDFISH_INTERNAL_RETRY_SOURCE_COMMIT:-}" =~ ^[0-9a-fA-F]{40,64}$ ]] \
    || _error "Retry launch has an invalid source integration commit. Start retries with 'g8ldfish retry'."
  [[ "${G8LDFISH_INTERNAL_RETRY_BASELINE_KIND:-}" == 'integration_branch' || "${G8LDFISH_INTERNAL_RETRY_BASELINE_KIND:-}" == 'inherited_retry' || "${G8LDFISH_INTERNAL_RETRY_BASELINE_KIND:-}" == 'base_branch' ]] \
    || _error "Retry launch has an invalid source baseline kind. Start retries with 'g8ldfish retry'."
  if [[ -n "${G8LDFISH_INTERNAL_RETRY_SOURCE_BRANCH:-}" ]]; then
    git check-ref-format --branch "$G8LDFISH_INTERNAL_RETRY_SOURCE_BRANCH" > /dev/null 2>&1 \
      || _error "Retry launch has an invalid source integration branch. Start retries with 'g8ldfish retry'."
  fi
  git -C "$PROJECT_ROOT" cat-file -e "${G8LDFISH_INTERNAL_RETRY_SOURCE_COMMIT}^{commit}" 2>/dev/null \
    || _error "Retry source commit '${G8LDFISH_INTERNAL_RETRY_SOURCE_COMMIT}' is unavailable. Restore the selected source run branch before retrying."
elif [[ -n "${G8LDFISH_INTERNAL_RETRY_SOURCE_RUN_ID:-}${G8LDFISH_INTERNAL_RETRY_SOURCE_COMMIT:-}" ]]; then
  _error "Retry lineage was provided without an internal retry launch. Start retries with 'g8ldfish retry'."
fi

# Startup repair runs before scheduling so stale records can become real result
# files instead of stranding tickets in "running" forever.

if [[ "$run_requested" == 'latest' && -z "$(_latest_run_id)" ]]; then
  _error 'No previous runs found.'
elif [[ -n "$run_requested" && "$run_requested" != 'latest' && ! -d "$(_orchestrator_runs_root)/$run_requested" ]]; then
  _error "Run id not found: $run_requested"
fi

_run_context_preflight

stale_recovered_attempts_json="$(_stale_attempt_recover_records_json "$stale_process_records_json")"
if [[ "$(printf '%s\n' "$stale_recovered_attempts_json" | jq '[.[]? | select(.status == "recovered")] | length')" -gt 0 ]]; then
  _run_logf 'Recovered %s stale completed worker attempt(s) before starting run.' "$(printf '%s\n' "$stale_recovered_attempts_json" | jq '[.[]? | select(.status == "recovered")] | length')"
fi

if [[ "$dangerous_mode" == 'true' ]]; then
  ORCHESTRATOR_ACTIVE_POLICY_MODE='dangerous'
  export ORCHESTRATOR_ACTIVE_POLICY_MODE
fi

# ── Run orchestration ─────────────────────────────────────────────────────────
_log 'Loading tickets from the selected adapter...'
if ! initial_tickets_json="$(_adapter_operation_load_all_tickets)"; then
  [[ -n "${initial_tickets_json:-}" ]] && printf '%s\n' "$initial_tickets_json"
  exit 1
fi
RUN_REQUESTED="$run_requested"
export RUN_REQUESTED
_validate_selected_ticket_dependencies "$initial_tickets_json" "$tickets_csv"
_clean_safe_startup_cleanup "$stale_process_records_count" "$stale_command_locks_count"
if [[ -z "$run_requested" && "$internal_retry_launch" != 'true' ]]; then
  abandoned_scratch_json="$(_clean_abandon_run_scratch_json "$(_clean_all_run_ids_json)")"
  abandoned_scratch_count="$(printf '%s\n' "$abandoned_scratch_json" | jq 'length')"
  if [[ "$abandoned_scratch_count" -gt 0 ]]; then
    _run_logf 'Fresh run removed scratch from %s previous run(s).' "$abandoned_scratch_count"
  fi
fi
_create_run "$run_requested" "$initial_tickets_json"
if [[ "$internal_retry_launch" == 'true' ]]; then
  INTEGRATION_BRANCH="$(_integration_branch_name "$RUN_ID")"
  INTEGRATION_DIR="$(_orchestrator_worktrees_root)/$RUN_ID/integration"
  export INTEGRATION_BRANCH INTEGRATION_DIR
  _write_run_metadata
  unset INTEGRATION_BRANCH INTEGRATION_DIR
fi
max_parallel="${max_parallel:-${MAX_PARALLEL:-1}}"
if ! [[ "$max_parallel" =~ ^[0-9]+$ ]] || [[ "$max_parallel" -lt 1 || "$max_parallel" -gt 5 ]]; then
  _error "Invalid parallel value: $max_parallel. Use a number from 1 to 5."
fi
if [[ -n "$tickets_csv" ]]; then
  _run_logf 'Starting orchestration (parallel=%s, verification=%s, ticket_scope=%s).' "$max_parallel" "$VERIFICATION_LEVEL" "$tickets_csv"
else
  _run_logf 'Starting orchestration (parallel=%s, verification=%s).' "$max_parallel" "$VERIFICATION_LEVEL"
fi
_run_orchestration "$tickets_csv" "$max_parallel"
if [[ -f "$RUN_DIR/capability-preflight.json" ]]; then
  SUMMARY_JSON="$(jq -c \
    --argjson stale_recovery "$stale_recovered_attempts_json" \
    --slurpfile capability_preflight "$RUN_DIR/capability-preflight.json" \
    '. + {
      stale_recovery: {
        items: $stale_recovery,
        recovered_count: ([ $stale_recovery[]? | select(.status == "recovered") ] | length),
        error_count: ([ $stale_recovery[]? | select(.status == "error") ] | length),
        errors: [ $stale_recovery[]? | select(.status == "error") ]
      },
      capability_preflight: (.capability_preflight // ($capability_preflight[0] // null))
    }' <<< "$SUMMARY_JSON")"
else
  SUMMARY_JSON="$(jq -c \
    --argjson stale_recovery "$stale_recovered_attempts_json" \
    '. + {
      stale_recovery: {
        items: $stale_recovery,
        recovered_count: ([ $stale_recovery[]? | select(.status == "recovered") ] | length),
        error_count: ([ $stale_recovery[]? | select(.status == "error") ] | length),
        errors: [ $stale_recovery[]? | select(.status == "error") ]
      },
      capability_preflight: (.capability_preflight // null)
    }' <<< "$SUMMARY_JSON")"
fi
printf '%s\n' "$SUMMARY_JSON" > "$RUN_DIR/summary.json"
if [[ "$(printf '%s\n' "$SUMMARY_JSON" | jq -r '.status // empty')" == 'completed' ]]; then
  _clean_abandon_run_scratch_json "$(jq -nc --arg id "$RUN_ID" '[$id]')" > /dev/null
fi
_run_logf 'Finished orchestration with status %s.' "$(printf '%s\n' "$SUMMARY_JSON" | jq -r '.status')"

if [[ "${ORCHESTRATOR_JSON:-false}" == "true" ]]; then
  printf '%s\n' "$SUMMARY_JSON"
else
  print_banner 'g8ldfish run'
  print_field 'Run' "$RUN_ID"
  print_field 'Status' "$(printf '%s\n' "$SUMMARY_JSON" | jq -r '.status')"
  print_field 'Completed' "$(printf '%s\n' "$SUMMARY_JSON" | jq -r 'if ((.processed // []) | length) == 0 then "-" else ((.processed // []) | join(", ")) end')"
  print_field 'Failed' "$(printf '%s\n' "$SUMMARY_JSON" | jq -r 'if ((.failed // []) | length) == 0 then "-" else ((.failed // []) | join(", ")) end')"
  print_field 'Blocked' "$(printf '%s\n' "$SUMMARY_JSON" | jq -r 'if ((.blocked // []) | length) == 0 then "-" else ((.blocked // []) | join(", ")) end')"
  print_field 'Pending proof' "$(printf '%s\n' "$SUMMARY_JSON" | jq -r 'if ((.pending_proof // []) | length) == 0 then "-" else ((.pending_proof // []) | join(", ")) end')"
  print_field 'Awaiting approval' "$(printf '%s\n' "$SUMMARY_JSON" | jq -r 'if ((.approval_needed // []) | length) == 0 then "-" else ((.approval_needed // []) | join(", ")) end')"
  print_field 'Integration branch' "$(printf '%s\n' "$SUMMARY_JSON" | jq -r '.integration_branch // "-"')"
  print_field 'Final review' "$(printf '%s\n' "$SUMMARY_JSON" | jq -r '.spec_reevaluation.status // "-"')"
  print_field 'PR readiness' "$(printf '%s\n' "$SUMMARY_JSON" | jq -r 'if .ready_for_pr == true then "ready" else "not ready" end')"
  if [[ "$(printf '%s\n' "$SUMMARY_JSON" | jq -r '.recovery.status // "not_needed"')" != 'not_needed' ]]; then
    print_field 'Manual follow-up' "$(printf '%s\n' "$SUMMARY_JSON" | jq -r '.recovery.status')"
  fi
  if [[ "$(printf '%s\n' "$SUMMARY_JSON" | jq -r '.pr_message_file // empty')" != '' ]]; then
    _out ''
    print_section 'PR Message'
    printf '%s\n' "$SUMMARY_JSON" | jq -r '.spec_reevaluation.pr_summary // "No PR summary was generated."'
    print_field 'PR message file' "$(printf '%s\n' "$SUMMARY_JSON" | jq -r '.pr_message_file')"
  fi
  if [[ "$(printf '%s\n' "$SUMMARY_JSON" | jq -r '.recovery.status // "not_needed"')" != 'not_needed' ]]; then
    _out ''
    print_section 'Recovery Guidance'
    if [[ "$(printf '%s\n' "$SUMMARY_JSON" | jq -r '.recovery.error // empty')" != '' ]]; then
      print_field 'Error' "$(printf '%s\n' "$SUMMARY_JSON" | jq -r '.recovery.error')"
    fi
    if [[ "$(printf '%s\n' "$SUMMARY_JSON" | jq -r '.recovery.recommended_fix // empty')" != '' ]]; then
      print_field 'Recommended fix' "$(printf '%s\n' "$SUMMARY_JSON" | jq -r '.recovery.recommended_fix')"
    fi
    if [[ "$(printf '%s\n' "$SUMMARY_JSON" | jq -r '.recovery.agent_fix_prompt // empty')" != '' ]]; then
      _out ''
      print_section 'Agent Fix Prompt'
      printf '%s\n' "$SUMMARY_JSON" | jq -r '.recovery.agent_fix_prompt'
    fi
  fi
  check_next_steps_json="$(_check_next_steps_json "$RUN_ID" "$SUMMARY_JSON")"
  CHECK_REPORT_JSON="$(jq -nc --argjson summary "$SUMMARY_JSON" --argjson next_steps "$check_next_steps_json" '$summary + {next_steps:$next_steps, summary:$summary}')"
  _print_check_issues "$CHECK_REPORT_JSON"
  _print_check_next_steps "$CHECK_REPORT_JSON"
fi
