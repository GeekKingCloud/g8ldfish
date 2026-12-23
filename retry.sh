#!/usr/bin/env bash
# retry.sh — Create a new run from a failed g8ldfish run's failure boundary
#
# Usage:
#   g8ldfish retry [latest|RUN_ID] [options]
#
# Aliases: loop, stim
#
# Options:
#   --dangerous         Renew dangerous worker-policy authorization when the source run requires it
# Options (Output):
#   --json|-j           Emit machine-readable output
#   --quiet|-q          Suppress human-readable output
#   --help|-h           Show retry usage help and exit

# ── Setup ─────────────────────────────────────────────────────────────────────
set -euo pipefail

ORCHESTRATOR_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=funcs/helpers.sh
source "$ORCHESTRATOR_DIR/funcs/helpers.sh"
G8LDFISH_INTERNAL_RETRY_LAUNCH=false
export G8LDFISH_INTERNAL_RETRY_LAUNCH
unset G8LDFISH_INTERNAL_RETRY_SOURCE_RUN_ID G8LDFISH_INTERNAL_RETRY_SOURCE_BRANCH
unset G8LDFISH_INTERNAL_RETRY_SOURCE_COMMIT G8LDFISH_INTERNAL_RETRY_BASELINE_KIND

# ── Parse flags ───────────────────────────────────────────────────────────────
run_requested='latest'
run_selector_set='false'
dangerous_mode='false'

while [[ $# -gt 0 ]]; do
  case "$1" in
    --dangerous)
      dangerous_mode='true'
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
    --*)
      _error "Unknown option for retry: $1" ;;
    *)
      if [[ "$run_selector_set" == 'true' ]]; then
        _error "Only one run id may be provided. Use: g8ldfish retry [latest|RUN_ID]."
      fi
      run_selector_set='true'
      case "$1" in
        latest)
          run_requested='latest'
          ;;
        ''|*[!0-9]*)
          _error "Unknown run id: $1. Use 'g8ldfish retry', 'g8ldfish retry latest', or 'g8ldfish retry RUN_ID'."
          ;;
        *)
          run_requested="$(printf '%03d\n' "$((10#$1))")"
          ;;
      esac
      shift ;;
  esac
done

# ── Setup project state ───────────────────────────────────────────────────────
_setup
_ensure_config
_acquire_project_command_lock retry true
_load_config
_require_git_repo
if [[ "$dangerous_mode" == 'true' ]]; then
  ORCHESTRATOR_ACTIVE_POLICY_MODE='dangerous'
  export ORCHESTRATOR_ACTIVE_POLICY_MODE
fi

_rerun_recover_incomplete_transactions
_clean_recover_incomplete_ticket_prep

if [[ "$run_requested" == 'latest' && -z "$(_latest_run_id)" ]]; then
  _error 'No previous runs found.'
elif [[ -n "$run_requested" && "$run_requested" != 'latest' && ! -d "$(_orchestrator_runs_root)/$run_requested" ]]; then
  _error "Run id not found: $run_requested"
fi

RUN_REQUESTED="$run_requested"
export RUN_REQUESTED

# ── Resolve lineage, delegate prep, then launch ───────────────────────────────
retry_source_run_id="$(_retry_run_selector "$RUN_REQUESTED")"
if ! G8LDFISH_INTERNAL_EXECUTION_JSON="$(_run_execution_contract_json "$retry_source_run_id")"; then
  [[ -z "$G8LDFISH_INTERNAL_EXECUTION_JSON" ]] || printf '%s\n' "$G8LDFISH_INTERNAL_EXECUTION_JSON"
  exit 1
fi
recorded_policy_mode="$(printf '%s\n' "$G8LDFISH_INTERNAL_EXECUTION_JSON" | jq -r '.policy_mode')"
if [[ "$recorded_policy_mode" == 'dangerous' && "$dangerous_mode" != 'true' ]]; then
  _error "Run $retry_source_run_id used dangerous worker policy. Pass --dangerous again to authorize retry."
elif [[ "$recorded_policy_mode" == 'approval-aware' && "$dangerous_mode" == 'true' ]]; then
  _error 'Retry cannot change an approval-aware run to dangerous policy. Start a fresh run with --dangerous instead.'
fi
export G8LDFISH_INTERNAL_EXECUTION_JSON
if ! retry_lineage_json="$(_retry_source_lineage_before_prep_json "$retry_source_run_id")"; then
  [[ -z "$retry_lineage_json" ]] || printf '%s\n' "$retry_lineage_json"
  exit 1
fi
next_run_id="$(_next_fresh_run_id)"
_retry_validate_fresh_target "$next_run_id"
_retry_validate_lineage_head "$retry_source_run_id" "$(printf '%s\n' "$retry_lineage_json" | _jq_text '.source_commit_before_prep')"
_require_final_review_adapter
G8LDFISH_RETRY_HANDOFF_PENDING='true'
G8LDFISH_RETRY_TARGET_RUN_ID="$next_run_id"
export G8LDFISH_RETRY_HANDOFF_PENDING G8LDFISH_RETRY_TARGET_RUN_ID
_clean_arm_retry_handoff_exit_guard
_run_retry_prep
if ! retry_lineage_json="$(_retry_source_lineage_after_prep_json "$retry_lineage_json" "$RETRY_SUMMARY_JSON")"; then
  [[ -z "$retry_lineage_json" ]] || printf '%s\n' "$retry_lineage_json"
  exit 1
fi
_retry_validate_lineage_head "$retry_source_run_id" "$(printf '%s\n' "$retry_lineage_json" | _jq_text '.source_commit')"
G8LDFISH_INTERNAL_RETRY_SOURCE_RUN_ID="$(printf '%s\n' "$retry_lineage_json" | _jq_text '.source_run_id')"
G8LDFISH_INTERNAL_RETRY_SOURCE_BRANCH="$(printf '%s\n' "$retry_lineage_json" | _jq_text '.source_integration_branch // empty')"
G8LDFISH_INTERNAL_RETRY_SOURCE_COMMIT="$(printf '%s\n' "$retry_lineage_json" | _jq_text '.source_commit')"
G8LDFISH_INTERNAL_RETRY_BASELINE_KIND="$(printf '%s\n' "$retry_lineage_json" | _jq_text '.baseline_kind')"
retry_ticket_ids_json="$(printf '%s\n' "$RETRY_SUMMARY_JSON" | jq -c '[.tickets[]?.id | tostring]')"
[[ "$(printf '%s\n' "$retry_ticket_ids_json" | jq 'length')" -gt 0 ]] \
  || _error "Run $retry_source_run_id has no unfinished tickets left to retry. Start a fresh run when new Ready tickets are available."
G8LDFISH_INTERNAL_EXECUTION_JSON="$(printf '%s\n' "$G8LDFISH_INTERNAL_EXECUTION_JSON" | jq -c --argjson ids "$retry_ticket_ids_json" '.ticket_ids = $ids')"
export G8LDFISH_INTERNAL_RETRY_SOURCE_RUN_ID G8LDFISH_INTERNAL_RETRY_SOURCE_BRANCH
export G8LDFISH_INTERNAL_RETRY_SOURCE_COMMIT G8LDFISH_INTERNAL_RETRY_BASELINE_KIND
export G8LDFISH_INTERNAL_EXECUTION_JSON
G8LDFISH_INTERNAL_RETRY_TARGET_RUN_ID="$next_run_id"
export G8LDFISH_INTERNAL_RETRY_TARGET_RUN_ID
_run_logf \
  'Retry prepared %s ticket(s) from run %s; launching fresh run %s.' \
  "$(printf '%s\n' "$RETRY_SUMMARY_JSON" | jq '.tickets | length')" \
  "$(printf '%s\n' "$RETRY_SUMMARY_JSON" | _jq_text '.run_id')" \
  "$next_run_id"

run_args=()
run_args+=(--g8ldfish-internal-retry-launch)
if [[ "$dangerous_mode" == 'true' ]]; then
  run_args+=(--dangerous)
fi
if [[ "${ORCHESTRATOR_JSON:-false}" == "true" ]]; then
  run_args+=(--json)
fi
if [[ "${ORCHESTRATOR_QUIET:-false}" == "true" ]]; then
  run_args+=(--quiet)
fi

retry_handoff_binding="$(_command_lock_retry_exec_binding)"
_command_lock_prepare_exec_handoff retry run "$retry_handoff_binding"
exec "${BASH:-bash}" "$ORCHESTRATOR_DIR/run.sh" "${run_args[@]}"
