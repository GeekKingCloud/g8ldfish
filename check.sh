#!/usr/bin/env bash
# check.sh — Agent-assisted run diagnosis, issues, and recommended next steps
#
# Usage:
#   g8ldfish check [latest|RUN_ID] [options]
#
# Aliases: peek, ping
#
# Options:
#   --ticket <id>  — Diagnose one ticket within the selected run
#   --fix          — Allow the coding agent to attempt safe repairs after writing the check report
# Options (Output):
#   --json|-j      — Emit machine-readable output
#   --quiet|-q     — Suppress human-readable output
#   --help|-h      — Show check usage help and exit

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

# ── Build Deterministic Report Input ──────────────────────────────────────────
RUN_ID="$(_check_run_selector "$run_requested")"
RUN_DIR="$(_orchestrator_runs_root)/$RUN_ID"
export RUN_ID RUN_DIR

[[ -d "$RUN_DIR" ]] || _error "Run id not found: $RUN_ID"

if [[ -n "$ticket_id" ]]; then
  CHECK_REPORT_JSON="$(_check_ticket_report_json "$RUN_ID" "$ticket_id")"
else
  CHECK_REPORT_JSON="$(_check_report_json "$RUN_ID")"
fi
CHECK_REPORT_META_JSON="$(_check_ensure_agent_report_json "$RUN_ID" "$CHECK_REPORT_JSON" "$fix" "$ticket_id")"
CHECK_REPORT_JSON="$(jq -nc --argjson report "$CHECK_REPORT_JSON" --argjson check_report "$CHECK_REPORT_META_JSON" '$report + {check_report:$check_report}')"

# ── Optional Agent Fix ────────────────────────────────────────────────────────
if [[ "$fix" == "true" ]]; then
  CHECK_FIX_JSON="$(_check_run_agent_fix_json "$RUN_ID" "$CHECK_REPORT_JSON" "$CHECK_REPORT_META_JSON")"
  CHECK_REPORT_JSON="$(jq -nc --argjson report "$CHECK_REPORT_JSON" --argjson fix "$CHECK_FIX_JSON" '$report + {fix:$fix}')"
fi

# ── Output ────────────────────────────────────────────────────────────────────
if [[ "${ORCHESTRATOR_JSON:-false}" == "true" ]]; then
  printf '%s\n' "$CHECK_REPORT_JSON"
else
  _print_check_report "$CHECK_REPORT_JSON"
fi
