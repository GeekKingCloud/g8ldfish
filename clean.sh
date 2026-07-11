#!/usr/bin/env bash
# clean.sh — Close out run state while optionally retaining one recovery source
#
# Usage:
#   g8ldfish clean [options]
#
# Aliases: scavenge, sweep
#
# Options:
#   --keep RUN  Preserve one active run and its complete retry state (latest|RUN_ID)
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
keep_selector=''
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
    --keep)
      [[ $# -ge 2 && -n "${2:-}" && "${2:-}" != -* ]] || _error 'clean --keep requires latest or a run id.'
      keep_selector="$2"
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
    -*)
      _error "Unknown option for clean: $1" ;;
    *)
      _error "Unknown argument for clean: $1" ;;
  esac
done

# ── Setup project state ───────────────────────────────────────────────────────
_setup
_ensure_config
_load_config
_require_git_repo
stale_command_locks_json="$(_cleanup_stale_project_command_lock_json)"
stale_command_locks_count="$(printf '%s\n' "$stale_command_locks_json" | jq 'length')"
_acquire_project_command_lock clean true

kept_run_id=''
kept_ticket_ids_json='[]'
kept_retry_lineage_json=''
run_ids_json="$(_clean_all_run_ids_json)"
if [[ -n "$keep_selector" ]]; then
  if ! kept_run_id="$(_clean_resolve_kept_run_id "$keep_selector")"; then
    [[ -z "$kept_run_id" ]] || printf '%s\n' "$kept_run_id"
    exit 1
  fi
  if ! kept_ticket_ids_json="$(_clean_ticket_cohort_ids_json "$kept_run_id")"; then
    [[ -z "$kept_ticket_ids_json" ]] || printf '%s\n' "$kept_ticket_ids_json"
    exit 1
  fi
  if ! kept_retry_lineage_json="$(_retry_source_lineage_before_prep_json "$kept_run_id")"; then
    [[ -z "$kept_retry_lineage_json" ]] || printf '%s\n' "$kept_retry_lineage_json"
    exit 1
  fi
  _retry_validate_lineage_head "$kept_run_id" "$(printf '%s\n' "$kept_retry_lineage_json" | _jq_text '.source_commit_before_prep')"
  _clean_assert_kept_run_is_quiescent "$kept_run_id"
  _clean_assert_no_unregistered_kept_processes "$kept_run_id"
  run_ids_json="$(printf '%s\n' "$run_ids_json" | jq -c --arg kept "$kept_run_id" 'map(select(. != $kept))')"
fi

stale_process_records_json="$(_cleanup_stale_registered_project_processes_json "$kept_run_id")"
stale_process_records_count="$(printf '%s\n' "$stale_process_records_json" | jq 'length')"

if [[ "$dangerous_mode" != 'true' ]]; then
  if _clean_prompt_allowed; then
    if [[ -n "$kept_run_id" ]]; then
      _clean_prompt_yes_no "Clean other g8ldfish run state for $PROJECT_ROOT while preserving run $kept_run_id for retry?" 'n' || _error 'Clean cancelled.'
    else
      _clean_prompt_yes_no "Clean g8ldfish run history for $PROJECT_ROOT and remove unused g8ldfish branches?" 'n' || _error 'Clean cancelled.'
    fi
  else
    _error 'clean requires --dangerous in non-interactive mode.'
  fi
fi

if [[ "$dangerous_mode" == 'true' ]]; then
  ORCHESTRATOR_ACTIVE_POLICY_MODE='dangerous'
  export ORCHESTRATOR_ACTIVE_POLICY_MODE
fi

_restart_recover_incomplete_transactions destructive_clean "$kept_run_id" "$kept_ticket_ids_json"
_clean_recover_incomplete_ticket_prep "$kept_run_id" "$kept_ticket_ids_json"

# ── Clean runtime and ticket state ────────────────────────────────────────────
_run_logf 'Preparing clean across %s run(s).' "$(printf '%s\n' "$run_ids_json" | jq 'length')"
_clean_safe_startup_cleanup "$stale_process_records_count" "$stale_command_locks_count" "$kept_run_id"

clean_backlog_mode='failed'
if [[ "$clean_backlog" == 'true' ]]; then
  clean_backlog_mode='all'
fi

if ! clean_prep_json="$(_clean_prepare_all_runs_json "$clean_backlog_mode" "$clean_scale" "$run_ids_json" "$kept_ticket_ids_json")"; then
  [[ -z "$clean_prep_json" ]] || printf '%s\n' "$clean_prep_json"
  exit 1
fi

CLEAN_SUMMARY_JSON="$(jq -n \
  --arg project_root "$PROJECT_ROOT" \
  --arg config_root "$CONFIG_ROOT" \
  --arg kept_run_id "$kept_run_id" \
  --argjson kept_ticket_ids "$kept_ticket_ids_json" \
  --argjson prep "$clean_prep_json" \
  --argjson stale_process_records "$stale_process_records_json" \
  --argjson stale_command_locks "$stale_command_locks_json" \
  '{
    ok: true,
    project_root: $project_root,
    config_root: $config_root,
    kept_run_id: (if $kept_run_id == "" then null else $kept_run_id end),
    kept_ticket_ids: $kept_ticket_ids,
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
  print_field 'Kept run' "$(printf '%s\n' "$CLEAN_SUMMARY_JSON" | jq -r '.kept_run_id // "-"')"
  print_field 'Protected tickets' "$(printf '%s\n' "$CLEAN_SUMMARY_JSON" | jq -r 'if (.kept_ticket_ids | length) == 0 then "-" else (.kept_ticket_ids | join(", ")) end')"
  print_field 'Runs cleaned' "$(printf '%s\n' "$CLEAN_SUMMARY_JSON" | jq -r '.run_ids | join(", ")')"
  print_field 'Tickets prepared' "$(printf '%s\n' "$CLEAN_SUMMARY_JSON" | jq -r '.tickets | map(.id) | join(", ")')"
  print_field 'Archived runs' "$(printf '%s\n' "$CLEAN_SUMMARY_JSON" | jq -r '.actions.archived_runs_count')"
  print_field 'Deleted branches' "$(printf '%s\n' "$CLEAN_SUMMARY_JSON" | jq -r '.actions.deleted_branches | join(", ")')"
  print_field 'Timeout scale tickets' "$(printf '%s\n' "$CLEAN_SUMMARY_JSON" | jq -r '.actions.timeout_scale_ticket_ids | join(", ")')"
fi
