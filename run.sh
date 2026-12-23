#!/usr/bin/env bash
# run.sh — Orchestrate ready tickets with short-lived workers
#
# Usage:
#   g8ldfish run [options]
#
# Aliases: swim, execute
#
# Options:
#   --rerun [RUN_ID|latest]   Restore the complete source cohort (default: latest)
#   --scan <source>           Refresh current-state context; repeat for multiple sources
#   --spec <source>           Refresh future-state context; repeat for multiple sources
#   --backlog                 Promote every current Backlog ticket to Ready before cohort selection
#   --parallel <n>            Maximum concurrent workers (1-5)
#   --tickets <ids>           Comma-separated ticket ids to run
#   --verify <level>          Verification level: low, medium, or heavy
#   --dangerous               Auto-accept worker actions by forcing dangerous worker policy mode for this run
# Options (Output):
#   --json|-j                 Emit machine-readable output
#   --quiet|-q                Suppress human-readable output
#   --help|-h                 Show run usage help and exit

# Execute the long-lived command from a private script snapshot. Bash can read
# top-level source incrementally, so replacing the installed run.sh during a
# multi-hour run can otherwise corrupt final parsing even after startup.
if [[ "${G8LDFISH_RUN_SCRIPT_SNAPSHOT:-false}" != 'true' ]]; then
  _run_source_file="${BASH_SOURCE[0]}"
  _run_source_dir="$(cd "$(dirname "$_run_source_file")" && pwd)"
  _run_snapshot_root="${TMPDIR:-${TEMP:-/tmp}}/g8ldfish-run-snapshots"
  if [[ ! -f "$_run_source_file" || -L "$_run_source_file" ]]; then
    printf 'Error: Goldfish refused to execute a linked or non-regular run script.\n' >&2
    exit 1
  fi
  (umask 077; mkdir -p "$_run_snapshot_root") || {
    printf 'Error: Goldfish could not create private run-script snapshot storage.\n' >&2
    exit 1
  }
  _run_snapshot_file="$(mktemp "$_run_snapshot_root/run.XXXXXX.sh" 2>/dev/null)" || {
    printf 'Error: Goldfish could not reserve a private run-script snapshot.\n' >&2
    exit 1
  }
  if ! cp -- "$_run_source_file" "$_run_snapshot_file"; then
    rm -f -- "$_run_snapshot_file"
    printf 'Error: Goldfish could not snapshot the run script.\n' >&2
    exit 1
  fi
  if [[ -n "${G8LDFISH_COMMAND_LOCK_EXEC_HANDOFF_TOKEN:-}" ]]; then
    G8LDFISH_RUN_SCRIPT_SNAPSHOT=true \
    G8LDFISH_RUN_SOURCE_DIR="$_run_source_dir" \
    G8LDFISH_RUN_SNAPSHOT_FILE="$_run_snapshot_file" \
      exec "${BASH:-bash}" "$_run_snapshot_file" "$@"
  fi
  G8LDFISH_RUN_SCRIPT_SNAPSHOT=true \
  G8LDFISH_RUN_SOURCE_DIR="$_run_source_dir" \
    "${BASH:-bash}" "$_run_snapshot_file" "$@"
  _run_snapshot_status=$?
  rm -f -- "$_run_snapshot_file" 2>/dev/null || true
  exit "$_run_snapshot_status"
fi

# Parse the snapshotted command body before executing it.
{

# ── Setup ─────────────────────────────────────────────────────────────────────
set -euo pipefail
if [[ -n "${G8LDFISH_RUN_SNAPSHOT_FILE:-}" ]]; then
  _active_snapshot="${BASH_SOURCE[0]}"
  _expected_snapshot_root="${TMPDIR:-${TEMP:-/tmp}}/g8ldfish-run-snapshots"
  case "$G8LDFISH_RUN_SNAPSHOT_FILE" in
    "$_expected_snapshot_root"/run.*.sh)
      if [[ "$G8LDFISH_RUN_SNAPSHOT_FILE" == "$_active_snapshot" \
        && -f "$G8LDFISH_RUN_SNAPSHOT_FILE" \
        && ! -L "$G8LDFISH_RUN_SNAPSHOT_FILE" ]]; then
        rm -f -- "$G8LDFISH_RUN_SNAPSHOT_FILE" 2>/dev/null || true
      fi
      ;;
  esac
  unset G8LDFISH_RUN_SNAPSHOT_FILE _active_snapshot _expected_snapshot_root
fi
# Internal authorization state is reconstructed below from parsed flags or a
# validated recorded execution contract; ambient callers cannot grant policy.
unset ORCHESTRATOR_ACTIVE_POLICY_MODE G8LDFISH_COMMAND_LOCK_EXEC_HANDOFF_CONSUMED

ORCHESTRATOR_DIR="${G8LDFISH_RUN_SOURCE_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)}"
# shellcheck source=funcs/helpers.sh
source "$ORCHESTRATOR_DIR/funcs/helpers.sh"

# ── Parse flags ───────────────────────────────────────────────────────────────
run_requested=''
rerun_requested=''
tickets_csv=''
max_parallel=''
verification_level_override=''
tickets_override_provided='false'
parallel_override_provided='false'
verification_override_provided='false'
dangerous_mode='false'
run_backlog='false'
run_scan_inputs=()
run_spec_inputs=()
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
resume_run_id=''
resume_run_file=''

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

_run_final_review_human_summary() {
  case "${1:-}" in
    accomplished) printf 'Final review passed for the recorded integration commit.\n' ;;
    partially_accomplished) printf 'Final review found remaining product or proof work; inspect the run artifacts before opening a PR.\n' ;;
    not_accomplished) printf 'Final review found that the recorded integration commit does not meet the product goal.\n' ;;
    unconfirmed) printf 'Final review could not produce a trusted verdict; the branch is not PR-ready.\n' ;;
    *) printf 'Final review has not produced a PR-ready verdict.\n' ;;
  esac
}

_print_run_final_review_recovery() {
  local run_id="$1" attempts="$2"

  [[ "$attempts" =~ ^[0-9]+$ ]] || attempts=0
  _out ''
  print_section 'Recovery Guidance'
  print_field 'What happened' 'The final review did not produce a trusted PR-ready verdict.' 19
  print_field 'What Goldfish tried' "Goldfish completed $attempts bounded final-review attempt(s) and preserved the run evidence." 19
  print_field 'What remains' 'The integration commit still needs a trusted final-review verdict.' 19
  print_field 'Recommended fix' 'Inspect the deterministic check result, then use bounded final-review recovery only when it is eligible.' 19
  _out ''
  print_section 'Reusable Agent Prompt'
  _out "Inspect g8ldfish run $run_id final-review evidence without trusting agent-authored prose or serialized paths. Preserve repository state, resolve only the recorded final-review blocker, then run: g8ldfish check $run_id --fix"
  print_field 'Next command' "g8ldfish check $run_id --fix" 19
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --rerun)
      if [[ $# -ge 2 && "$2" != --* ]]; then
        rerun_requested="$2"
        shift 2
      else
        rerun_requested='latest'
        shift
      fi ;;
    --scan)
      [[ $# -ge 2 && "${2:-}" != --* ]] || _error '--scan requires a path or source hint.'
      run_scan_inputs+=("$2")
      shift 2 ;;
    --spec)
      [[ $# -ge 2 && "${2:-}" != --* ]] || _error '--spec requires a path or source hint.'
      run_spec_inputs+=("$2")
      shift 2 ;;
    --backlog)
      run_backlog='true'
      shift ;;
    --parallel)
      [[ $# -lt 2 ]] && _error '--parallel requires a value.'
      max_parallel="$2"
      parallel_override_provided='true'
      shift 2 ;;
    --tickets)
      [[ $# -ge 2 && "$2" =~ [^,[:space:]] ]] || _error '--tickets requires a comma-separated ticket id list.'
      tickets_csv="$2"
      tickets_override_provided='true'
      shift 2 ;;
    --verify)
      [[ $# -lt 2 ]] && _error '--verify requires a level: low, medium, or heavy.'
      verification_level_override="$2"
      verification_override_provided='true'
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
    --*)
      _error "Unknown option for run: $1" ;;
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

if [[ -n "$rerun_requested" || "$internal_retry_launch" == 'true' || "$internal_resume" == 'true' ]]; then
  [[ "${#run_scan_inputs[@]}" -eq 0 ]] || _error '--scan is only valid for fresh runs.'
  [[ "${#run_spec_inputs[@]}" -eq 0 ]] || _error '--spec is only valid for fresh runs.'
  [[ "$run_backlog" != 'true' ]] || _error '--backlog is only valid for fresh runs.'
fi
if [[ -n "$rerun_requested" && ( "$tickets_override_provided" == 'true' || "$parallel_override_provided" == 'true' || "$verification_override_provided" == 'true' ) ]]; then
  _error 'run --rerun replays the selected run exactly and cannot be combined with --tickets, --parallel, or --verify.'
fi

G8LDFISH_INTERNAL_RETRY_LAUNCH="$internal_retry_launch"
export G8LDFISH_INTERNAL_RETRY_LAUNCH
unset INTEGRATION_BRANCH_OVERRIDE INTEGRATION_BASE_COMMIT
unset G8LDFISH_INTERNAL_RERUN_SOURCE_RUN_ID G8LDFISH_INTERNAL_RERUN_BASE_REF
unset G8LDFISH_INTERNAL_RERUN_BASE_COMMIT G8LDFISH_INTERNAL_RERUN_RESTORED_IDS_JSON
unset G8LDFISH_INTERNAL_RERUN_SELECTED_IDS_JSON G8LDFISH_INTERNAL_RERUN_PLAN_FILE

if [[ -n "$rerun_requested" && ( "$internal_retry_launch" == 'true' || "$internal_resume" == 'true' ) ]]; then
  _error '--rerun cannot be combined with internal retry or resume execution.'
fi

# ── Setup project state ───────────────────────────────────────────────────────
_setup
_ensure_config
if [[ -n "$rerun_requested" ]]; then
  stale_process_records_json='[]'
else
  stale_process_records_json="$(_cleanup_stale_registered_project_processes_json)"
fi
stale_process_records_count="$(printf '%s\n' "$stale_process_records_json" | jq '[.[]? | select(.action == "stale_record_removed")] | length')"
stale_command_locks_json="$(_cleanup_stale_project_command_lock_json)"
stale_command_locks_count="$(printf '%s\n' "$stale_command_locks_json" | jq 'length')"
_load_config
execution_contract_json=''
execution_source_run_id=''
_require_git_repo
if [[ -n "$rerun_requested" ]]; then
  G8LDFISH_PRESERVE_STALE_PROCESS_RECORDS='true'
  export G8LDFISH_PRESERVE_STALE_PROCESS_RECORDS
fi
allow_registered_process_recovery='false'
if [[ -f "$(_clean_ticket_prep_transaction_file)" ]] || _rerun_has_nonterminal_transaction; then
  allow_registered_process_recovery='true'
fi
retry_handoff_binding=''
required_handoff_source=''
if [[ "$internal_retry_launch" == 'true' ]]; then
  retry_handoff_binding="$(_command_lock_retry_exec_binding)"
  required_handoff_source='retry'
fi
_acquire_project_command_lock run "$allow_registered_process_recovery" "$retry_handoff_binding" "$required_handoff_source"
_command_lock_enable_context_handoff
if [[ "$internal_retry_launch" == 'true' ]]; then
  _clean_arm_retry_handoff_exit_guard
fi
if [[ "$dangerous_mode" == 'true' ]]; then
  ORCHESTRATOR_ACTIVE_POLICY_MODE='dangerous'
  export ORCHESTRATOR_ACTIVE_POLICY_MODE
fi

_rerun_recover_incomplete_transactions
if [[ "$internal_retry_launch" != 'true' ]]; then
  _clean_recover_incomplete_ticket_prep
fi
_assert_no_live_registered_project_processes

# Recover interrupted ownership transfers before validating an existing run.
# A rerun may have written immutable target metadata immediately before losing
# power; recovery finalizes that handoff rather than rejecting its pending plan.
if [[ "$internal_resume" == 'true' ]]; then
  execution_source_run_id="$run_requested"
  [[ "$execution_source_run_id" == 'latest' ]] && execution_source_run_id="$(_latest_run_id)"
  if ! execution_contract_json="$(_run_execution_contract_json "$execution_source_run_id")"; then
    [[ -z "$execution_contract_json" ]] || printf '%s\n' "$execution_contract_json"
    exit 1
  fi
  _run_apply_recorded_identity "$execution_source_run_id" \
    || _error "Run $execution_source_run_id has invalid recorded integration identity and cannot be resumed safely."
elif [[ -n "$rerun_requested" ]]; then
  execution_source_run_id="$(_rerun_run_selector "$rerun_requested")"
  if ! execution_contract_json="$(_run_execution_contract_json "$execution_source_run_id")"; then
    [[ -z "$execution_contract_json" ]] || printf '%s\n' "$execution_contract_json"
    exit 1
  fi
elif [[ "$internal_retry_launch" == 'true' ]]; then
  execution_source_run_id="${G8LDFISH_INTERNAL_RETRY_SOURCE_RUN_ID:-}"
  execution_contract_json="${G8LDFISH_INTERNAL_EXECUTION_JSON:-}"
  printf '%s\n' "$execution_contract_json" | jq -e '
    type == "object"
    and .schema_version == "1"
    and (.ticket_ids | type == "array" and all(.[]; type == "string" and length > 0))
    and (.max_parallel | type == "number" and . >= 1 and . <= 5 and floor == .)
    and (.verification_level == "low" or .verification_level == "medium" or .verification_level == "heavy")
    and (.policy_mode == "approval-aware" or .policy_mode == "dangerous")
    and (.backlog | type == "boolean")
  ' >/dev/null 2>&1 || _error 'Retry launch is missing valid recorded execution settings.'
fi
if [[ -n "$execution_contract_json" ]]; then
  tickets_override_provided='true'
  tickets_csv="$(printf '%s\n' "$execution_contract_json" | jq -r '.ticket_ids | join(",")')"
  max_parallel="$(printf '%s\n' "$execution_contract_json" | jq -r '.max_parallel')"
  VERIFICATION_LEVEL="$(printf '%s\n' "$execution_contract_json" | jq -r '.verification_level')"
  recorded_policy_mode="$(printf '%s\n' "$execution_contract_json" | jq -r '.policy_mode')"
  if [[ "$recorded_policy_mode" == 'dangerous' && "$dangerous_mode" != 'true' ]]; then
    _error "Run ${execution_source_run_id:-unknown} used dangerous worker policy. Pass --dangerous again to authorize this lifecycle command."
  elif [[ -z "$rerun_requested" && "$recorded_policy_mode" == 'approval-aware' && "$dangerous_mode" == 'true' ]]; then
    _error 'This lifecycle command cannot change an approval-aware run to dangerous policy. Start a fresh run with --dangerous instead.'
  fi
  ORCHESTRATOR_ACTIVE_POLICY_MODE="$recorded_policy_mode"
  export VERIFICATION_LEVEL ORCHESTRATOR_ACTIVE_POLICY_MODE
elif [[ -n "$verification_level_override" ]]; then
  VERIFICATION_LEVEL="$(_validate_verification_level "$verification_level_override" '--verify')"
  export VERIFICATION_LEVEL
fi
max_parallel="${max_parallel:-${MAX_PARALLEL:-1}}"
if ! [[ "$max_parallel" =~ ^[0-9]+$ ]] || [[ "$max_parallel" -lt 1 || "$max_parallel" -gt 5 ]]; then
  _error "Invalid parallel value: $max_parallel. Use a number from 1 to 5."
fi

if [[ "$internal_resume" == 'true' ]]; then
  resume_run_file="$(_orchestrator_runs_root)/$execution_source_run_id/run.json"
  RUN_BASE_REF="$(_jq_text '.base.ref' "$resume_run_file")"
  RUN_BASE_COMMIT="$(_jq_text '.base.commit' "$resume_run_file")"
  INTEGRATION_BASE_COMMIT="$RUN_BASE_COMMIT"
  git -C "$PROJECT_ROOT" cat-file -e "$RUN_BASE_COMMIT^{commit}" 2>/dev/null \
    || _error "Run $execution_source_run_id recorded base commit '$RUN_BASE_COMMIT', but that commit is unavailable."
elif [[ -z "$rerun_requested" ]]; then
  RUN_BASE_REF="$(_base_ref)"
  RUN_BASE_COMMIT="$(git -C "$PROJECT_ROOT" rev-parse --verify "$RUN_BASE_REF^{commit}")" \
    || _error "Could not resolve run base commit '$RUN_BASE_REF'."
fi
if [[ "$internal_retry_launch" == 'true' ]]; then
  RUN_BASE_REF="${G8LDFISH_INTERNAL_RETRY_SOURCE_BRANCH:-${G8LDFISH_INTERNAL_RETRY_SOURCE_COMMIT:-}}"
  RUN_BASE_COMMIT="${G8LDFISH_INTERNAL_RETRY_SOURCE_COMMIT:-}"
  INTEGRATION_BASE_COMMIT="$RUN_BASE_COMMIT"
fi
export RUN_BASE_REF RUN_BASE_COMMIT INTEGRATION_BASE_COMMIT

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

if [[ -n "$rerun_requested" && "$dangerous_mode" != 'true' ]]; then
  if _clean_prompt_allowed; then
    _clean_prompt_yes_no "Restore the complete ticket cohort from run $rerun_requested and discard that run's implementation?" 'n' \
      || _error 'Rerun cancelled.'
  else
    _error 'run --rerun requires --dangerous in non-interactive mode.'
  fi
fi

if [[ -n "$rerun_requested" ]]; then
  _run_rerun_static_preflight "$rerun_requested" "$tickets_csv" || exit $?
fi

# Startup repair runs before scheduling so stale records can become real result
# files instead of stranding tickets in "running" forever.

if [[ "$run_requested" == 'latest' && -z "$(_latest_run_id)" ]]; then
  _error 'No previous runs found.'
elif [[ -n "$run_requested" && "$run_requested" != 'latest' && ! -d "$(_orchestrator_runs_root)/$run_requested" ]]; then
  _error "Run id not found: $run_requested"
fi

_require_final_review_adapter
_run_context_preflight

_run_promote_current_backlog_tickets() {
  local backlog_status ready_status tickets_json backlog_ids_json transaction_file
  local ticket_id actor mutation_error ticket_before_json planned_ticket_json verification_failures_json
  backlog_status="$(_adapter_operation_backlog_status)" || return $?
  ready_status="$(_adapter_operation_ready_status)" || return $?
  tickets_json="$(_adapter_operation_load_all_tickets)" || return $?
  actor="$(_adapter_operation_normalize_mutation_actor "${ORCHESTRATOR_AGENT_ID:-}")"
  backlog_ids_json="$(printf '%s\n' "$tickets_json" | jq -c --arg status "$backlog_status" '[.[]? | select(.status == $status) | .id | tostring] | unique')"
  [[ "$(printf '%s\n' "$backlog_ids_json" | jq 'length')" -gt 0 ]] || {
    _run_logf 'Fresh-run backlog opt-in promoted 0 ticket(s) from %s to %s.' "$backlog_status" "$ready_status"
    return 0
  }
  _clean_begin_ticket_prep_transaction_json '[]' "$backlog_ids_json" 'run --backlog' >/dev/null
  transaction_file="$(_clean_ticket_prep_transaction_file)"

  while IFS= read -r ticket_id; do
    ticket_id="${ticket_id%$'\r'}"
    [[ -n "$ticket_id" ]] || continue
    ticket_before_json="$(printf '%s\n' "$tickets_json" | jq -c --arg id "$ticket_id" '.[] | select((.id | tostring) == $id) | {id:(.id | tostring),status:(.status // ""),size:(.size // "")}')"
    planned_ticket_json="$(jq -nc --argjson before "$ticket_before_json" --arg status "$ready_status" '
      {
        id:$before.id,
        before:$before,
        after:{status:$status,size:$before.size},
        actions:{status:"promoted",size:"unchanged"}
      }
    ')"
    if ! _clean_update_ticket_prep_transaction "$transaction_file" '
      .in_flight_ticket_id=$id
      | .applied_tickets = ((.applied_tickets // []) + [$value])
    ' "$ticket_id" "$planned_ticket_json"; then
      _clean_abort_ticket_prep "$transaction_file" "run --backlog could not record ticket $ticket_id before promotion."
    fi
    if ! mutation_error="$(_adapter_operation_set_ticket_status "$ticket_id" "$ready_status" "$actor" 2>&1)"; then
      _clean_abort_ticket_prep "$transaction_file" "run --backlog failed while promoting ticket $ticket_id. $mutation_error"
    fi
    if ! _clean_update_ticket_prep_transaction "$transaction_file" '
      .applied_ticket_ids = ((.applied_ticket_ids // []) + [$id] | unique)
      | .in_flight_ticket_id=null
    ' "$ticket_id"; then
      _clean_abort_ticket_prep "$transaction_file" "run --backlog could not record ticket $ticket_id after promotion."
    fi
  done < <(printf '%s\n' "$backlog_ids_json" | jq -r '.[]')

  _adapter_operation_clear_all_tickets_cache
  tickets_json="$(_adapter_operation_load_all_tickets)" \
    || _clean_abort_ticket_prep "$transaction_file" 'run --backlog could not verify promoted tickets.'
  verification_failures_json="$(jq -nc --argjson ids "$backlog_ids_json" --argjson tickets "$tickets_json" --arg status "$ready_status" '[ $ids[] as $id | select(([ $tickets[]? | select((.id | tostring) == $id and .status == $status) ] | length) != 1) | $id ]')"
  if [[ "$(printf '%s\n' "$verification_failures_json" | jq 'length')" -gt 0 ]]; then
    _clean_abort_ticket_prep "$transaction_file" "run --backlog could not verify the Ready status for ticket(s) $verification_failures_json."
  fi
  _clean_update_ticket_prep_transaction "$transaction_file" '.status="committed" | .in_flight_ticket_id=null' \
    || _clean_abort_ticket_prep "$transaction_file" 'run --backlog could not commit ticket promotion state.'
  rm -f "$transaction_file" || _error 'run --backlog could not clear committed ticket promotion state.'

  _run_logf 'Fresh-run backlog opt-in promoted %s ticket(s) from %s to %s.' "$(printf '%s\n' "$backlog_ids_json" | jq 'length')" "$backlog_status" "$ready_status"
}

if [[ "$run_backlog" == 'true' ]]; then
  _run_promote_current_backlog_tickets
fi

if [[ -n "$rerun_requested" ]]; then
  stale_recovered_attempts_json='[]'
else
  stale_recovered_attempts_json="$(_stale_attempt_recover_records_json "$stale_process_records_json")"
fi
if [[ "$(printf '%s\n' "$stale_recovered_attempts_json" | jq '[.[]? | select(.status == "recovered")] | length')" -gt 0 ]]; then
  _run_logf 'Recovered %s stale completed worker attempt(s) before starting run.' "$(printf '%s\n' "$stale_recovered_attempts_json" | jq '[.[]? | select(.status == "recovered")] | length')"
fi

# ── Run orchestration ─────────────────────────────────────────────────────────
_log 'Loading tickets from the selected adapter...'
if ! initial_tickets_json="$(_adapter_operation_load_all_tickets)"; then
  [[ -n "${initial_tickets_json:-}" ]] && printf '%s\n' "$initial_tickets_json"
  exit 1
fi
RUN_REQUESTED="$run_requested"
export RUN_REQUESTED
_clean_safe_startup_cleanup "$stale_process_records_count" "$stale_command_locks_count"
if [[ -z "$run_requested" && "$internal_retry_launch" != 'true' && -z "$rerun_requested" ]]; then
  abandoned_scratch_json="$(_clean_abandon_run_scratch_json "$(_clean_all_run_ids_json)")"
  abandoned_scratch_count="$(printf '%s\n' "$abandoned_scratch_json" | jq 'length')"
  if [[ "$abandoned_scratch_count" -gt 0 ]]; then
    _run_logf 'Fresh run removed scratch from %s previous run(s).' "$abandoned_scratch_count"
  fi
fi
if [[ -n "$rerun_requested" ]]; then
  _run_rerun_prepare "$rerun_requested" "$tickets_csv" || exit $?
  tickets_csv="$RERUN_EFFECTIVE_TICKETS_CSV"
  _adapter_operation_clear_all_tickets_cache
  initial_tickets_json="$(_adapter_operation_load_all_tickets)"
else
  _validate_selected_ticket_dependencies "$initial_tickets_json" "$tickets_csv"
fi
if [[ -z "${RUN_ID:-}" ]]; then
  if [[ "$internal_retry_launch" == 'true' ]]; then
    [[ "${G8LDFISH_INTERNAL_RETRY_TARGET_RUN_ID:-}" =~ ^[0-9]{3}$ ]] \
      || _error 'Retry launch is missing its reserved target run id.'
    _create_run "$G8LDFISH_INTERNAL_RETRY_TARGET_RUN_ID"
  else
    _create_run "$run_requested" "$initial_tickets_json"
  fi
fi
if [[ "$internal_retry_launch" != 'true' && "$internal_resume" != 'true' ]]; then
  _write_default_research_file "$(_shared_research_file)"
fi
if [[ "$internal_retry_launch" == 'true' ]]; then
  _retry_install_context_artifacts \
    "$G8LDFISH_INTERNAL_RETRY_SOURCE_RUN_ID" \
    "$RUN_DIR" \
    "$(printf '%s\n' "$execution_contract_json" | jq -c '.ticket_ids')"
  _write_run_ticket_cohort \
    "$initial_tickets_json" \
    "$(printf '%s\n' "$execution_contract_json" | jq -c '.ticket_ids')"
  INTEGRATION_BRANCH="$(_integration_branch_name "$RUN_ID")"
  INTEGRATION_DIR="$(_orchestrator_worktrees_root)/$RUN_ID/integration"
  export INTEGRATION_BRANCH INTEGRATION_DIR
  _write_run_metadata
  _clean_finalize_retry_handoff \
    "$RUN_ID" \
    "$(jq -c '.ticket_ids | map(tostring)' "$(_run_ticket_cohort_file_for_id "$RUN_ID")")"
fi
if [[ -z "${INTEGRATION_BRANCH:-}" ]]; then
  INTEGRATION_BRANCH="$(_integration_branch_name "$RUN_ID")"
fi
if [[ -z "${INTEGRATION_DIR:-}" ]]; then
  INTEGRATION_DIR="$(_canonical_run_integration_worktree_path "$RUN_ID")" \
    || _error "Run $RUN_ID could not establish its canonical integration worktree path."
fi
export INTEGRATION_BRANCH INTEGRATION_DIR
_state_init
_state_prepare_run_finalization
if [[ -n "$tickets_csv" ]]; then
  _run_logf 'Starting orchestration (parallel=%s, verification=%s, ticket_scope=%s).' "$max_parallel" "$VERIFICATION_LEVEL" "$tickets_csv"
else
  _run_logf 'Starting orchestration (parallel=%s, verification=%s).' "$max_parallel" "$VERIFICATION_LEVEL"
fi
_run_orchestration "$tickets_csv" "$max_parallel" "$tickets_override_provided"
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
finalized_reviewed_commit_sha="$(printf '%s\n' "$SUMMARY_JSON" | jq -r '.spec_reevaluation.reviewed_commit_sha // empty')"
if [[ -n "$finalized_reviewed_commit_sha" ]]; then
  _assert_canonical_final_review_commit "$finalized_reviewed_commit_sha"
fi
printf '%s\n' "$SUMMARY_JSON" | _atomic_replace_canonical_file "$RUN_DIR/summary.json" 'run summary'
if [[ -n "$finalized_reviewed_commit_sha" ]]; then
  _assert_canonical_final_review_commit "$finalized_reviewed_commit_sha"
  _assert_canonical_final_review_artifacts "$finalized_reviewed_commit_sha"
  # Keep state non-ready while cleanup removes the disposable canonical worktree.
  # The durable branch and canonical artifacts are revalidated afterward.
  _cleanup_finalized_git_state
  _assert_canonical_final_review_branch_commit "$finalized_reviewed_commit_sha"
  _assert_canonical_final_review_artifacts "$finalized_reviewed_commit_sha"
  _state_record_run_final_outcome "$RUN_SPEC_REEVALUATION_JSON" "$RUN_GOAL_STATUS" "$RUN_READY_FOR_PR" "$RUN_RECOVERY_JSON"
else
  _state_record_run_final_outcome "$RUN_SPEC_REEVALUATION_JSON" "$RUN_GOAL_STATUS" "$RUN_READY_FOR_PR" "$RUN_RECOVERY_JSON"
  _cleanup_finalized_git_state
fi
if [[ "$(printf '%s\n' "$SUMMARY_JSON" | jq -r '.status // empty')" == 'completed' ]]; then
  _clean_abandon_run_scratch_json "$(jq -nc --arg id "$RUN_ID" '[$id]')" > /dev/null
fi
_run_logf 'Finished orchestration with status %s.' "$(printf '%s\n' "$SUMMARY_JSON" | jq -r '.status')"

if [[ "${ORCHESTRATOR_JSON:-false}" == "true" ]]; then
  printf '%s\n' "$SUMMARY_JSON"
else
  raw_run_status="$(printf '%s\n' "$SUMMARY_JSON" | jq -r '.status // empty')"
  raw_review_status="$(printf '%s\n' "$SUMMARY_JSON" | jq -r '.spec_reevaluation.status // empty')"
  print_banner 'g8ldfish run'
  print_field 'Run' "$RUN_ID" 18
  print_field 'Status' "$(_check_human_run_status "$raw_run_status")" 18
  print_field 'Integrated' "$(printf '%s\n' "$SUMMARY_JSON" | jq -r 'if ((.processed // []) | length) == 0 then "-" else ((.processed // []) | join(", ")) end')" 18
  print_field 'Failed' "$(printf '%s\n' "$SUMMARY_JSON" | jq -r 'if ((.failed // []) | length) == 0 then "-" else ((.failed // []) | join(", ")) end')" 18
  print_field 'Blocked' "$(printf '%s\n' "$SUMMARY_JSON" | jq -r 'if ((.blocked // []) | length) == 0 then "-" else ((.blocked // []) | join(", ")) end')" 18
  print_field 'Pending proof' "$(printf '%s\n' "$SUMMARY_JSON" | jq -r 'if ((.pending_proof // []) | length) == 0 then "-" else ((.pending_proof // []) | join(", ")) end')" 18
  print_field 'Awaiting approval' "$(printf '%s\n' "$SUMMARY_JSON" | jq -r 'if ((.approval_needed // []) | length) == 0 then "-" else ((.approval_needed // []) | join(", ")) end')" 18
  print_field 'Integration branch' "$(printf '%s\n' "$SUMMARY_JSON" | jq -r '.integration_branch // "-"')" 18
  print_field 'Final review' "$(_check_human_review_status "$raw_review_status")" 18
  print_field 'PR readiness' "$(printf '%s\n' "$SUMMARY_JSON" | jq -r 'if .ready_for_pr == true then "ready" else "not ready" end')" 18
  if [[ "$(printf '%s\n' "$SUMMARY_JSON" | jq -r '.recovery.status // "not_needed"')" != 'not_needed' ]]; then
    print_field 'Recovery' 'needs attention' 18
  fi
  if [[ "$(printf '%s\n' "$SUMMARY_JSON" | jq -r '.pr_message_file // empty')" != '' ]]; then
    _out ''
    print_section 'PR Message'
    _out "$(_run_final_review_human_summary "$raw_review_status")"
    pr_message_path="$(printf '%s\n' "$SUMMARY_JSON" | jq -r '.pr_message_file')"
    if _path_within_dir "$pr_message_path" "$PROJECT_ROOT" \
      && ! _path_has_symlink_component_below_project "$pr_message_path"; then
      pr_message_path="$(_path_relative_to "$PROJECT_ROOT" "$pr_message_path")"
    else
      pr_message_path='stored in canonical run artifacts'
    fi
    print_field 'PR message file' "$(_terminal_safe_line "$pr_message_path")" 15
  fi
  check_next_steps_json="$(_check_next_steps_json "$RUN_ID" "$SUMMARY_JSON")"
  raw_check_report_json="$(printf '%s\n%s\n' "$SUMMARY_JSON" "$check_next_steps_json" | jq -sc '.[0] as $summary | $summary + {next_steps:.[1], summary:$summary}')"
  CHECK_REPORT_JSON="$(_check_normalize_report_json "$RUN_ID" "$raw_check_report_json")"
  if [[ "$(printf '%s\n' "$SUMMARY_JSON" | jq -r '.recovery.status // "not_needed"')" != 'not_needed' ]]; then
    _print_run_final_review_recovery "$RUN_ID" "$(printf '%s\n' "$SUMMARY_JSON" | jq -r '.spec_reevaluation.final_review_attempts // 0')"
  fi
  _print_check_issues "$CHECK_REPORT_JSON"
  _print_check_next_steps "$CHECK_REPORT_JSON"
fi

}
