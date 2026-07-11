#!/usr/bin/env bash
# clean.sh — Prepare a project for a fresh g8ldfish run without launching workers
#
# Usage:
#   g8ldfish clean [options]
#
# Aliases: scavenge, sweep
#
# Options:
#   --backlog    Move all Backlog tickets back to Ready
#   --scale      Increase timeout-failed tickets by one size tier
#   --dangerous  Allow destructive cleanup in non-interactive mode
# Options (Output):
#   --json|-j    Emit machine-readable output
#   --quiet|-q   Suppress human-readable output
#   --help|-h    Show clean usage help and exit

# ── Setup ─────────────────────────────────────────────────────────────────────
set -euo pipefail

ORCHESTRATOR_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=funcs/helpers.sh
source "$ORCHESTRATOR_DIR/funcs/helpers.sh"

# ── Parse flags ───────────────────────────────────────────────────────────────
clean_backlog='false'
clean_scale='false'
dangerous_mode='false'
stale_process_records_json='[]'
stale_command_locks_json='[]'
stale_process_records_count=0
stale_command_locks_count=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --backlog)
      clean_backlog='true'
      shift ;;
    --scale)
      clean_scale='true'
      shift ;;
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
    -*)
      _error "Unknown option for clean: $1" ;;
    *)
      _error "Unknown argument for clean: $1" ;;
  esac
done

# ── Setup project state ───────────────────────────────────────────────────────
_setup
_ensure_config
stale_process_records_json="$(_cleanup_stale_registered_project_processes_json)"
stale_process_records_count="$(printf '%s\n' "$stale_process_records_json" | jq 'length')"
stale_command_locks_json="$(_cleanup_stale_project_command_lock_json)"
stale_command_locks_count="$(printf '%s\n' "$stale_command_locks_json" | jq 'length')"
_acquire_project_command_lock clean true
_load_config
_require_git_repo

if [[ "$dangerous_mode" != 'true' ]]; then
  if _clean_prompt_allowed; then
    _clean_prompt_yes_no "Clean g8ldfish run history for $PROJECT_ROOT and remove unused g8ldfish branches?" 'n' || _error 'Clean cancelled.'
  else
    _error 'clean requires --dangerous in non-interactive mode.'
  fi
fi

if [[ "$dangerous_mode" == 'true' ]]; then
  ORCHESTRATOR_ACTIVE_POLICY_MODE='dangerous'
  export ORCHESTRATOR_ACTIVE_POLICY_MODE
fi

_restart_recover_incomplete_transactions destructive_clean
_clean_recover_incomplete_ticket_prep

# ── Clean runtime and ticket state ────────────────────────────────────────────
run_ids_json="$(_clean_all_run_ids_json)"
_run_logf 'Preparing clean across %s run(s).' "$(printf '%s\n' "$run_ids_json" | jq 'length')"
_clean_safe_startup_cleanup "$stale_process_records_count" "$stale_command_locks_count"

clean_backlog_mode='failed'
if [[ "$clean_backlog" == 'true' ]]; then
  clean_backlog_mode='all'
fi

if ! clean_prep_json="$(_clean_prepare_all_runs_json "$clean_backlog_mode" "$clean_scale")"; then
  [[ -z "$clean_prep_json" ]] || printf '%s\n' "$clean_prep_json"
  exit 1
fi

CLEAN_SUMMARY_JSON="$(jq -n \
  --arg project_root "$PROJECT_ROOT" \
  --arg config_root "$CONFIG_ROOT" \
  --argjson prep "$clean_prep_json" \
  --argjson stale_process_records "$stale_process_records_json" \
  --argjson stale_command_locks "$stale_command_locks_json" \
  '{
    ok: true,
    project_root: $project_root,
    config_root: $config_root,
    run_ids: $prep.run_ids,
    tickets: $prep.tickets,
    actions: ($prep.actions + {
      stale_process_records: $stale_process_records,
      stale_process_records_count: ($stale_process_records | length),
      stale_command_locks: $stale_command_locks,
      stale_command_locks_count: ($stale_command_locks | length)
    })
  }')"

if [[ "${ORCHESTRATOR_JSON:-false}" == "true" ]]; then
  printf '%s\n' "$CLEAN_SUMMARY_JSON"
else
  print_banner 'g8ldfish clean'
  print_field 'Runs cleaned' "$(printf '%s\n' "$CLEAN_SUMMARY_JSON" | jq -r '.run_ids | join(", ")')"
  print_field 'Tickets prepared' "$(printf '%s\n' "$CLEAN_SUMMARY_JSON" | jq -r '.tickets | map(.id) | join(", ")')"
  print_field 'Archived runs' "$(printf '%s\n' "$CLEAN_SUMMARY_JSON" | jq -r '.actions.archived_runs_count')"
  print_field 'Deleted branches' "$(printf '%s\n' "$CLEAN_SUMMARY_JSON" | jq -r '.actions.deleted_branches | join(", ")')"
  print_field 'Timeout scale tickets' "$(printf '%s\n' "$CLEAN_SUMMARY_JSON" | jq -r '.actions.timeout_scale_ticket_ids | join(", ")')"
fi
