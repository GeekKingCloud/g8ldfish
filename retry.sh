#!/usr/bin/env bash
# retry.sh — Prepare and rerun a failed g8ldfish run or selected tickets
#
# Usage:
#   g8ldfish retry [latest|RUN_ID] [options]
#
# Aliases: loop, stim
#
# Options:
#   --tickets <ids>     Choose failed, blocked, in-progress, or approval-pending ticket ids explicitly
#   --backlog           Move all Backlog tickets back to Ready
#   --leave             Leave Backlog tickets alone
#   --reset             Stop live work, archive non-temp evidence, and remove run tmp/worktrees and unused branches
#   --scale             Increase timeout-failed tickets by one size tier
#   --parallel <n>      Maximum concurrent workers for the launched run (1-5)
#   --verify <level>   Verification level for the launched run: low, medium, or heavy
#   --dangerous         Auto-accept worker actions for the launched run
# Options (Output):
#   --json|-j           Emit machine-readable output
#   --quiet|-q          Suppress human-readable output
#   --help|-h           Show retry usage help and exit

# ── Setup ─────────────────────────────────────────────────────────────────────
set -euo pipefail

ORCHESTRATOR_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=funcs/helpers.sh
source "$ORCHESTRATOR_DIR/funcs/helpers.sh"

# ── Parse flags ───────────────────────────────────────────────────────────────
run_requested='latest'
retry_tickets_csv=''
retry_backlog_mode='failed'
retry_backlog_all_seen='false'
retry_leave_seen='false'
retry_reset='false'
retry_scale='false'
max_parallel=''
verification_level_override=''
dangerous_mode='false'

while [[ $# -gt 0 ]]; do
  case "$1" in
    --tickets)
      [[ $# -lt 2 ]] && _error '--tickets requires a comma-separated ticket id list.'
      retry_tickets_csv="$2"
      shift 2 ;;
    --ticket)
      _error 'Unknown option for retry: --ticket. Use --tickets instead.' ;;
    --run|--move-ready|--bump-size|--size|--yes|-y|--no-run|--maxparallel)
      _error "Unknown option for retry: $1" ;;
    --backlog)
      retry_backlog_mode='all'
      retry_backlog_all_seen='true'
      shift ;;
    --leave)
      retry_backlog_mode='leave'
      retry_leave_seen='true'
      shift ;;
    --reset)
      retry_reset='true'
      shift ;;
    --scale)
      retry_scale='true'
      shift ;;
    --parallel)
      [[ $# -lt 2 ]] && _error '--parallel requires a value.'
      max_parallel="$2"
      shift 2 ;;
    --verify)
      [[ $# -lt 2 ]] && _error '--verify requires a level: low, medium, or heavy.'
      verification_level_override="$2"
      shift 2 ;;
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
    *)
      if [[ -n "$run_requested" && "$run_requested" != 'latest' ]]; then
        _error "Only one run id may be provided. Use: g8ldfish retry [latest|RUN_ID]."
      fi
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

if [[ "$retry_backlog_all_seen" == 'true' && "$retry_leave_seen" == 'true' ]]; then
  _error 'Cannot combine --backlog and --leave.'
fi
if [[ "$retry_backlog_mode" == 'leave' && -n "$retry_tickets_csv" ]]; then
  _error 'Cannot use --leave with --tickets. If g8ldfish leaves the tickets in Backlog, they cannot be worked on.'
fi

if [[ -n "$max_parallel" ]]; then
  if ! [[ "$max_parallel" =~ ^[0-9]+$ ]] || [[ "$max_parallel" -lt 1 || "$max_parallel" -gt 5 ]]; then
    _error "Invalid parallel value: $max_parallel. Use a number from 1 to 5."
  fi
fi

# ── Setup project state ───────────────────────────────────────────────────────
_setup
_ensure_config
_acquire_project_command_lock retry
_load_config
if [[ -n "$verification_level_override" ]]; then
  VERIFICATION_LEVEL="$(_validate_verification_level "$verification_level_override" '--verify')"
  export VERIFICATION_LEVEL
fi
_require_git_repo

if [[ "$run_requested" == 'latest' && -z "$(_latest_run_id)" ]]; then
  _error 'No previous runs found.'
elif [[ -n "$run_requested" && "$run_requested" != 'latest' && ! -d "$(_orchestrator_runs_root)/$run_requested" ]]; then
  _error "Run id not found: $run_requested"
fi

RUN_REQUESTED="$run_requested"
RETRY_TICKETS_CSV="$retry_tickets_csv"
RETRY_BACKLOG_MODE="$retry_backlog_mode"
RETRY_RESET="$retry_reset"
RETRY_SCALE="$retry_scale"
export RUN_REQUESTED RETRY_TICKETS_CSV RETRY_BACKLOG_MODE RETRY_RESET RETRY_SCALE

# Reset can stop process trees and remove unused worker branches, so it requires
# explicit danger acknowledgement when g8ldfish cannot ask interactively.

if [[ "$retry_reset" == 'true' && "$dangerous_mode" != 'true' ]]; then
  if _clean_prompt_allowed; then
    _clean_prompt_yes_no "Reset g8ldfish run history for $PROJECT_ROOT and remove unused g8ldfish branches?" 'n' || _error 'Reset cancelled.'
  else
    _error 'retry --reset requires --dangerous in non-interactive mode.'
  fi
fi

if [[ "$dangerous_mode" == 'true' ]]; then
  ORCHESTRATOR_ACTIVE_POLICY_MODE='dangerous'
  export ORCHESTRATOR_ACTIVE_POLICY_MODE
fi

# ── Delegate cleanup then launch ──────────────────────────────────────────────
_run_retry_prep
next_run_id="$(_next_fresh_run_id)"
_run_logf \
  'Retry prepared %s ticket(s) from run %s; launching fresh run %s.' \
  "$(printf '%s\n' "$RETRY_SUMMARY_JSON" | jq '.tickets | length')" \
  "$(printf '%s\n' "$RETRY_SUMMARY_JSON" | jq -r '.run_id')" \
  "$next_run_id"

run_args=()
run_args+=(--g8ldfish-internal-retry-launch)
if [[ -n "$retry_tickets_csv" ]]; then
  run_args+=(--tickets "$retry_tickets_csv")
fi
if [[ -n "$max_parallel" ]]; then
  run_args+=(--parallel "$max_parallel")
fi
if [[ -n "$verification_level_override" ]]; then
  run_args+=(--verify "$VERIFICATION_LEVEL")
fi
if [[ "$dangerous_mode" == 'true' ]]; then
  run_args+=(--dangerous)
fi
if [[ "${ORCHESTRATOR_JSON:-false}" == "true" ]]; then
  run_args+=(--json)
fi
if [[ "${ORCHESTRATOR_QUIET:-false}" == "true" ]]; then
  run_args+=(--quiet)
fi

exec "${BASH:-bash}" "$ORCHESTRATOR_DIR/run.sh" "${run_args[@]}"
