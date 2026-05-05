#!/usr/bin/env bash
# review.sh — Dispatch a targeted worker for pull-request review feedback
#
# Usage:
#   goldfish review --pr 123 [options] [project-path]
#
# Options:
#   --pr <number>    — Pull request number to inspect and address
#   --run ID|latest  — Use or create the requested run id
#   --json|-j        — Emit machine-readable output
#   --quiet|-q       — Suppress human-readable output

# ── Setup ─────────────────────────────────────────────────────────────────────
set -euo pipefail

ORCHESTRATOR_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=funcs/helpers.sh
source "$ORCHESTRATOR_DIR/funcs/helpers.sh"

# ── Parse flags ───────────────────────────────────────────────────────────────
project_arg=''
run_requested=''
review_pr_number=''
while [[ $# -gt 0 ]]; do
  case "$1" in
    --pr)
      [[ $# -ge 2 && "${2:-}" != --* ]] || _error 'Missing value for --pr'
      review_pr_number="$2"
      shift 2 ;;
    --run)
      [[ $# -ge 2 && "${2:-}" != --* ]] || _error 'Missing value for --run'
      run_requested="$2"
      shift 2 ;;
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
      _error "Unknown option: $1" ;;
    *)
      [[ -z "$project_arg" ]] || _error "Unexpected argument: $1"
      project_arg="$1"
      shift ;;
  esac
done

[[ -n "$review_pr_number" ]] || _error 'Missing --pr'

# ── Setup project state ───────────────────────────────────────────────────────
_setup "$project_arg"
_ensure_config
_acquire_project_command_lock review
_load_config
_require_git_repo
RUN_REQUESTED="$run_requested"
REVIEW_PR_NUMBER="$review_pr_number"
export RUN_REQUESTED
export REVIEW_PR_NUMBER
_run_review_dispatch

if [[ "${ORCHESTRATOR_JSON:-false}" == "true" ]]; then
  printf '%s\n' "$REVIEW_SUMMARY_JSON"
else
  print_banner 'Goldfish review'
  print_field 'Status' "$(printf '%s\n' "$REVIEW_SUMMARY_JSON" | jq -r '.status')"
  print_field 'Run' "$(printf '%s\n' "$REVIEW_SUMMARY_JSON" | jq -r '.run_id // ""')"
fi
