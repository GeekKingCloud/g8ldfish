#!/usr/bin/env bash
# check.sh — Deterministic run diagnosis, issues, and recommended next steps
#
# Usage:
#   g8ldfish check [latest|RUN_ID] [options]
#
# Aliases: peek, ping
#
# Options:
#   --ticket <id>  Diagnose one ticket within the selected run
#   --fix          Run an eligible bounded recovery after writing the check report
# Options (Output):
#   --json|-j      Emit machine-readable output
#   --quiet|-q     Suppress human-readable output
#   --help|-h      Show check usage help and exit

# ── Setup ─────────────────────────────────────────────────────────────────────
set -euo pipefail

ORCHESTRATOR_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=funcs/helpers.sh
source "$ORCHESTRATOR_DIR/funcs/helpers.sh"

# ── Parse flags ───────────────────────────────────────────────────────────────
run_requested='latest'
run_selector_seen=false
fix=false
ticket_id=''

while [[ $# -gt 0 ]]; do
  case "$1" in
    --json|-j)
      ORCHESTRATOR_JSON=true
      export ORCHESTRATOR_JSON
      shift ;;
    --quiet|-q)
      ORCHESTRATOR_QUIET=true
      export ORCHESTRATOR_QUIET
      shift ;;
    --fix)
      fix=true
      shift ;;
    --ticket)
      [[ $# -lt 2 ]] && _error '--ticket requires a ticket id.'
      ticket_id="$2"
      shift 2 ;;
    --help|-h)
      _show_help "$0"
      exit 0 ;;
    *)
      if [[ "$run_selector_seen" == "true" ]]; then
        _error "Only one run id may be provided. Use: g8ldfish check [latest|RUN_ID]."
      fi
      if ! run_requested="$(_check_normalize_run_selector "$1")"; then
        _error "Unknown run id: $1. Use 'g8ldfish check', 'g8ldfish check latest', or 'g8ldfish check RUN_ID'."
      fi
      run_selector_seen=true
      shift ;;
  esac
done

_setup
_ensure_config
_load_config

# ── Build deterministic report input ──────────────────────────────────────────
RUN_ID="$(_check_run_selector "$run_requested")"
RUN_DIR="$(_orchestrator_runs_root)/$RUN_ID"
export RUN_ID RUN_DIR

[[ -d "$RUN_DIR" ]] || _error "Run id not found: $RUN_ID"

CHECK_REPORT_SNAPSHOT_JSON="$(_check_capture_report_snapshot_json "$RUN_ID" "$ticket_id")"
CHECK_REPORT_JSON="$(printf '%s\n' "$CHECK_REPORT_SNAPSHOT_JSON" | jq -c '.report')"
CHECK_REPORT_IDENTITY_JSON="$(printf '%s\n' "$CHECK_REPORT_SNAPSHOT_JSON" | jq -c '.input_identity')"
CHECK_REPORT_META_JSON="$(_check_ensure_deterministic_report_json \
  "$RUN_ID" "$CHECK_REPORT_JSON" "$fix" "$ticket_id" "$CHECK_REPORT_IDENTITY_JSON")"

# ── Optional bounded fix ──────────────────────────────────────────────────────
if [[ "$fix" == "true" ]]; then
  if printf '%s\n' "$CHECK_REPORT_META_JSON" \
    | jq -e 'type == "object" and (.ok != false)' > /dev/null 2>&1; then
    _acquire_project_command_lock check
    CHECK_FIX_RESULT_JSON="$(_check_run_bounded_fix_json "$RUN_ID" "$CHECK_REPORT_JSON")"
    _release_project_command_lock
    unset ORCHESTRATOR_PROJECT_COMMAND_LOCK_ROOT
    CHECK_REPORT_JSON="$(printf '%s\n' "$CHECK_FIX_RESULT_JSON" | jq -c '.report + {fix:.fix}')"
    CHECK_REPORT_IDENTITY_JSON="$(printf '%s\n' "$CHECK_FIX_RESULT_JSON" | jq -c '.input_identity')"
    CHECK_REPORT_IDENTITY_JSON="$(_check_report_input_identity_json \
      "$RUN_ID" "$CHECK_REPORT_JSON" "$CHECK_REPORT_IDENTITY_JSON")"
    CHECK_POST_FIX_REPORT_META_JSON="$(_check_generate_deterministic_report_json \
      "$RUN_ID" "$CHECK_REPORT_JSON" "$ticket_id" "$CHECK_REPORT_IDENTITY_JSON")"
    CHECK_REPORT_JSON="$(printf '%s\n%s\n%s\n' \
      "$CHECK_REPORT_JSON" "$CHECK_REPORT_META_JSON" "$CHECK_POST_FIX_REPORT_META_JSON" \
      | jq -s '.[0] as $report | .[1] as $pre | .[2] as $post | $report | .fix += {pre_fix_report:$pre,post_fix_report:$post}')"
    CHECK_REPORT_META_JSON="$CHECK_POST_FIX_REPORT_META_JSON"
  fi
fi
CHECK_REPORT_JSON="$(printf '%s\n%s\n' "$CHECK_REPORT_JSON" "$CHECK_REPORT_META_JSON" \
  | jq -s '.[0] + {check_report:.[1]}')"

# ── Output ────────────────────────────────────────────────────────────────────
if [[ "${ORCHESTRATOR_JSON:-false}" == "true" ]]; then
  printf '%s\n' "$CHECK_REPORT_JSON"
else
  _print_check_report "$CHECK_REPORT_JSON"
fi
