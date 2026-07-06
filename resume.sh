#!/usr/bin/env bash
# resume.sh — Resume an existing g8ldfish run without retry prep
#
# Usage:
#   g8ldfish resume [latest|RUN_ID] [options]
#
# Aliases: awaken, unpause
#
# Options:
#   --parallel <n>      Maximum concurrent workers (1-5)
#   --tickets <ids>     Comma-separated ticket ids to run
#   --quality <profile> Quality gate profile: fast, balanced, or strict
#   --dangerous         Auto-accept worker actions by forcing dangerous worker policy mode for this run
# Options (Output):
#   --json|-j           Emit machine-readable output
#   --quiet|-q          Suppress human-readable output
#   --help|-h           Show resume usage help and exit

# ── Setup ─────────────────────────────────────────────────────────────────────
set -euo pipefail

ORCHESTRATOR_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=funcs/helpers.sh
source "$ORCHESTRATOR_DIR/funcs/helpers.sh"

# ── Parse flags ───────────────────────────────────────────────────────────────
run_requested='latest'
run_selector_seen='false'
run_args=(--g8ldfish-internal-resume)

while [[ $# -gt 0 ]]; do
  case "$1" in
    --parallel|--tickets|--quality)
      [[ $# -lt 2 ]] && _error "$1 requires a value."
      run_args+=("$1" "$2")
      shift 2 ;;
    --dangerous|--json|-j|--quiet|-q)
      run_args+=("$1")
      shift ;;
    --help|-h)
      _show_help "$0"
      exit 0 ;;
    --*)
      _error "Unknown option for resume: $1" ;;
    *)
      if [[ "$run_selector_seen" == 'true' ]]; then
        _error 'Only one run id may be provided. Use: g8ldfish resume [latest|RUN_ID].'
      fi
      case "$1" in
        latest)
          run_requested='latest'
          ;;
        ''|*[!0-9]*)
          _error "Unknown run id: $1. Use 'g8ldfish resume', 'g8ldfish resume latest', or 'g8ldfish resume RUN_ID'."
          ;;
        *)
          run_requested="$(printf '%03d\n' "$((10#$1))")"
          ;;
      esac
      run_selector_seen='true'
      shift ;;
  esac
done

# ── Delegate To Run ───────────────────────────────────────────────────────────
run_args+=("$run_requested")
exec "${BASH:-bash}" "$ORCHESTRATOR_DIR/run.sh" "${run_args[@]}"
