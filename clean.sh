#!/usr/bin/env bash
# clean.sh — Close out eligible run state while optionally retaining recovery sources
#
# Usage:
#   g8ldfish clean [options]
#
# Aliases: scavenge, sweep
#
# Options:
#   --keep RUN... Explicitly preserve active runs (repeatable; comma/space separated)
#   --completed   Include finalized runs in clean eligibility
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
keep_selectors_json='[]'
include_completed='false'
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
      shift
      while [[ $# -gt 0 && "$1" != -* ]]; do
        [[ "$1" != ,* && "$1" != *, && "$1" != *,,* ]] || _error 'clean --keep contains an empty run selector.'
        IFS=',' read -r -a keep_parts <<< "$1"
        for keep_part in "${keep_parts[@]}"; do
          [[ -n "$keep_part" ]] || _error 'clean --keep contains an empty run selector.'
          keep_selectors_json="$(printf '%s\n' "$keep_selectors_json" | jq -c --arg selector "$keep_part" '. + [$selector]')"
        done
        shift
      done ;;
    --completed)
      include_completed='true'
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
_load_config
_require_git_repo
stale_command_locks_json="$(_cleanup_stale_project_command_lock_json)"
stale_command_locks_count="$(printf '%s\n' "$stale_command_locks_json" | jq 'length')"
_acquire_project_command_lock clean true

run_snapshot_json="$(_clean_run_snapshot_json)"
eligible_run_ids_json="$(_clean_eligible_run_ids_json "$run_snapshot_json" "$include_completed")"
all_run_ids_json="$(printf '%s\n' "$run_snapshot_json" | jq -c 'map(.id)')"
if ! explicit_kept_run_ids_json="$(_clean_resolve_kept_run_ids_json "$keep_selectors_json" "$all_run_ids_json")"; then
  [[ -z "$explicit_kept_run_ids_json" ]] || printf '%s\n' "$explicit_kept_run_ids_json"
  exit 1
fi

run_ids_json='[]'
declined_run_ids_json='[]'
if [[ "$dangerous_mode" == 'true' ]]; then
  run_ids_json="$(jq -nc --argjson eligible "$eligible_run_ids_json" --argjson kept "$explicit_kept_run_ids_json" '$eligible | map(. as $id | select(($kept | index($id)) == null))')"
else
  _clean_prompt_allowed || _error 'clean requires --dangerous in non-interactive mode.'
  interactive_selection_json="$(_clean_interactive_run_selection_json "$eligible_run_ids_json" "$explicit_kept_run_ids_json")"
  run_ids_json="$(printf '%s\n' "$interactive_selection_json" | jq -c '.clean_run_ids')"
  declined_run_ids_json="$(printf '%s\n' "$interactive_selection_json" | jq -c '.declined_run_ids')"
fi

automatically_excluded_run_ids_json="$(jq -nc --argjson all "$all_run_ids_json" --argjson eligible "$eligible_run_ids_json" --argjson explicit "$explicit_kept_run_ids_json" '$all | map(. as $id | select(($eligible | index($id)) == null and ($explicit | index($id)) == null))')"
protected_run_ids_json="$(jq -nc --argjson all "$all_run_ids_json" --argjson cleaning "$run_ids_json" '$all | map(. as $id | select(($cleaning | index($id)) == null))')"
protected_ticket_ids_json='[]'
explicit_kept_ticket_ids_json='[]'
while IFS= read -r protected_run_id; do
  [[ -n "$protected_run_id" ]] || continue
  if ! protected_cohort_json="$(_clean_ticket_cohort_ids_json "$protected_run_id")"; then
    [[ -z "$protected_cohort_json" ]] || printf '%s\n' "$protected_cohort_json"
    exit 1
  fi
  protected_ticket_ids_json="$(jq -nc --argjson existing "$protected_ticket_ids_json" --argjson cohort "$protected_cohort_json" '$existing + $cohort | unique')"
done < <(printf '%s\n' "$protected_run_ids_json" | _jq_text '.[]')

while IFS= read -r kept_run_id; do
  [[ -n "$kept_run_id" ]] || continue
  kept_cohort_json="$(_clean_ticket_cohort_ids_json "$kept_run_id")"
  explicit_kept_ticket_ids_json="$(jq -nc --argjson existing "$explicit_kept_ticket_ids_json" --argjson cohort "$kept_cohort_json" '$existing + $cohort | unique')"
  kept_finalization_state="$(printf '%s\n' "$run_snapshot_json" | jq -r --arg id "$kept_run_id" 'map(select(.id == $id))[0].finalization_state // "unknown"')"
  [[ "$kept_finalization_state" != 'finalized' ]] || continue
  if ! kept_retry_lineage_json="$(_retry_source_lineage_before_prep_json "$kept_run_id")"; then
    [[ -z "$kept_retry_lineage_json" ]] || printf '%s\n' "$kept_retry_lineage_json"
    exit 1
  fi
  _retry_validate_lineage_head "$kept_run_id" "$(printf '%s\n' "$kept_retry_lineage_json" | _jq_text '.source_commit_before_prep')"
done < <(printf '%s\n' "$explicit_kept_run_ids_json" | _jq_text '.[]')

clean_backlog_mode='failed'
if [[ "$clean_backlog" == 'true' ]]; then
  clean_backlog_mode='all'
fi

# Validate selected cohorts and the complete ticket/scale plan before process
# records, recovery transactions, archives, tickets, or Git state can change.
if ! clean_preflight_json="$(_clean_ticket_plan_json "$run_ids_json" '[]' "$clean_backlog_mode" "$clean_scale" true true '[]' "$protected_ticket_ids_json")"; then
  [[ -z "$clean_preflight_json" ]] || printf '%s\n' "$clean_preflight_json"
  exit 1
fi

if [[ "$(printf '%s\n' "$protected_run_ids_json" | jq 'length')" -gt 0 ]]; then
  _clean_assert_kept_run_is_quiescent "$protected_run_ids_json"
  _clean_assert_no_unregistered_kept_processes "$protected_run_ids_json"
fi

stale_process_records_json="$(_cleanup_stale_registered_project_processes_json "$protected_run_ids_json")"
stale_process_records_count="$(printf '%s\n' "$stale_process_records_json" | jq 'length')"

if [[ "$dangerous_mode" == 'true' ]]; then
  ORCHESTRATOR_ACTIVE_POLICY_MODE='dangerous'
  export ORCHESTRATOR_ACTIVE_POLICY_MODE
fi

_restart_recover_incomplete_transactions destructive_clean "$protected_run_ids_json" "$protected_ticket_ids_json"
_clean_recover_incomplete_ticket_prep "$protected_run_ids_json" "$protected_ticket_ids_json"

# ── Clean runtime and ticket state ────────────────────────────────────────────
_run_logf 'Preparing clean across %s run(s).' "$(printf '%s\n' "$run_ids_json" | jq 'length')"
_clean_safe_startup_cleanup "$stale_process_records_count" "$stale_command_locks_count" "$protected_run_ids_json"

if ! clean_prep_json="$(_clean_prepare_all_runs_json "$clean_backlog_mode" "$clean_scale" "$run_ids_json" "$protected_ticket_ids_json")"; then
  [[ -z "$clean_prep_json" ]] || printf '%s\n' "$clean_prep_json"
  exit 1
fi

CLEAN_SUMMARY_JSON="$(jq -n \
  --arg project_root "$PROJECT_ROOT" \
  --arg config_root "$CONFIG_ROOT" \
  --argjson protected_run_ids "$protected_run_ids_json" \
  --argjson explicit_kept_run_ids "$explicit_kept_run_ids_json" \
  --argjson declined_run_ids "$declined_run_ids_json" \
  --argjson automatically_excluded_run_ids "$automatically_excluded_run_ids_json" \
  --argjson protected_ticket_ids "$protected_ticket_ids_json" \
  --argjson kept_ticket_ids "$explicit_kept_ticket_ids_json" \
  --argjson prep "$clean_prep_json" \
  --argjson stale_process_records "$stale_process_records_json" \
  --argjson stale_command_locks "$stale_command_locks_json" \
  '{
    ok: true,
    project_root: $project_root,
    config_root: $config_root,
    protected_run_ids: $protected_run_ids,
    explicit_kept_run_ids: $explicit_kept_run_ids,
    declined_run_ids: $declined_run_ids,
    automatically_excluded_run_ids: $automatically_excluded_run_ids,
    kept_run_ids: $explicit_kept_run_ids,
    protected_ticket_ids: $protected_ticket_ids,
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
  print_field 'Protected runs' "$(printf '%s\n' "$CLEAN_SUMMARY_JSON" | jq -r 'if (.protected_run_ids | length) == 0 then "-" else (.protected_run_ids | join(", ")) end')"
  print_field 'Protected tickets' "$(printf '%s\n' "$CLEAN_SUMMARY_JSON" | jq -r 'if (.protected_ticket_ids | length) == 0 then "-" else (.protected_ticket_ids | join(", ")) end')"
  print_field 'Runs cleaned' "$(printf '%s\n' "$CLEAN_SUMMARY_JSON" | jq -r '.run_ids | join(", ")')"
  print_field 'Tickets prepared' "$(printf '%s\n' "$CLEAN_SUMMARY_JSON" | jq -r '.tickets | map(.id) | join(", ")')"
  print_field 'Archived runs' "$(printf '%s\n' "$CLEAN_SUMMARY_JSON" | jq -r '.actions.archived_runs_count')"
  print_field 'Deleted branches' "$(printf '%s\n' "$CLEAN_SUMMARY_JSON" | jq -r '.actions.deleted_branches | join(", ")')"
  print_field 'Timeout scale tickets' "$(printf '%s\n' "$CLEAN_SUMMARY_JSON" | jq -r '.actions.timeout_scale_ticket_ids | join(", ")')"
fi
