#!/usr/bin/env bash
# cancel.sh — Stop live g8ldfish work recorded for this project
#
# Usage:
#   g8ldfish cancel [--json|-j] [--quiet|-q]
#
# Aliases: forget, terminate
#
# Options (Output):
#   --json|-j   Emit machine-readable output
#   --quiet|-q  Suppress human-readable output
#   --help|-h   Show cancel usage help and exit

# ── Setup ─────────────────────────────────────────────────────────────────────
set -euo pipefail

ORCHESTRATOR_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=funcs/helpers.sh
source "$ORCHESTRATOR_DIR/funcs/helpers.sh"

# ── Parse flags ───────────────────────────────────────────────────────────────
json='false'

while [[ $# -gt 0 ]]; do
  case "$1" in
    --json|-j)
      json='true'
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
      _error "Unknown option for cancel: $1" ;;
    *)
      _error "Unknown argument for cancel: $1" ;;
  esac
done

_setup
_ensure_config
_configure_output_mode

# ── Cancellation state ────────────────────────────────────────────────────────
CANCEL_ITEMS_JSON='[]'
declare -A CANCEL_HANDLED_PIDS=()

# Cancel is intentionally independent of the normal command lock: it is the
# escape hatch when that lock belongs to the run being stopped.

_cancel_grace_seconds() {
  printf '5'
}

_cancel_add_item() {
  local kind="$1" pid="$2" action="$3" command_name="$4" stage="$5" run_id="$6" log_path="$7" record_path="$8"

  CANCEL_ITEMS_JSON="$(jq -nc \
    --argjson existing "$CANCEL_ITEMS_JSON" \
    --arg kind "$kind" \
    --arg pid "$pid" \
    --arg action "$action" \
    --arg command "$command_name" \
    --arg stage "$stage" \
    --arg run_id "$run_id" \
    --arg log_path "$log_path" \
    --arg record_path "$record_path" \
    '$existing + [{
      kind: $kind,
      pid: (if $pid == "" then null else ($pid | tonumber) end),
      command: (if $command == "" then null else $command end),
      stage: (if $stage == "" then null else $stage end),
      run_id: (if $run_id == "" then null else $run_id end),
      action: $action,
      log_path: (if $log_path == "" then null else $log_path end),
      record_path: (if $record_path == "" then null else $record_path end)
    }]')"
}

# ── Stop registered pids ──────────────────────────────────────────────────────
_cancel_wait_until_not_live() {
  local pid="$1" deadline_epoch="$2"

  while _pid_is_live "$pid"; do
    if (( $(date +%s) >= deadline_epoch )); then
      return 1
    fi
    sleep 1
  done

  return 0
}

_cancel_stop_pid() {
  local pid="$1" expected_identity="${2:-}"
  local action='stale_record_removed'
  local deadline_epoch=0 identity_status='not_live'

  if ! [[ "$pid" =~ ^[0-9]+$ ]]; then
    printf '%s' "$action"
    return 0
  fi

  if [[ -n "${CANCEL_HANDLED_PIDS[$pid]:-}" ]]; then
    printf 'not_live'
    return 0
  fi

  identity_status="$(_process_identity_status "$pid" "$expected_identity")"
  case "$identity_status" in
    not_live)
      printf '%s' "$action"
      return 0
      ;;
    mismatched)
      printf 'stale_pid_reuse'
      return 0
      ;;
    missing_identity|unverified)
      printf 'stop_failed'
      return 0
      ;;
  esac

  if [[ "$identity_status" == 'matched' ]]; then
    if ! _process_identity_matches "$pid" "$expected_identity"; then
      if _pid_is_live "$pid"; then
        printf 'stale_pid_reuse'
      else
        printf '%s' "$action"
      fi
      return 0
    fi
    CANCEL_HANDLED_PIDS[$pid]=1
    action='terminated'
    _signal_pid_tree "$pid" TERM
    deadline_epoch=$(( $(date +%s) + $(_cancel_grace_seconds) ))
    if ! _cancel_wait_until_not_live "$pid" "$deadline_epoch"; then
      identity_status="$(_process_identity_status "$pid" "$expected_identity")"
      if [[ "$identity_status" == 'matched' ]]; then
        _signal_pid_tree "$pid" KILL
        deadline_epoch=$(( $(date +%s) + 2 ))
        if _cancel_wait_until_not_live "$pid" "$deadline_epoch"; then
          action='killed'
        else
          action='stop_failed'
        fi
      elif [[ "$identity_status" == 'not_live' || "$identity_status" == 'mismatched' ]]; then
        action='terminated'
      else
        action='stop_failed'
      fi
    fi
  fi

  printf '%s' "$action"
}

# ── Runtime registry and lock cleanup ─────────────────────────────────────────
_cancel_registry_records() {
  local registry_root="" record_file="" pid="" process_identity="" command_name="" stage="" run_id="" log_path="" action=""

  registry_root="$(_process_registry_root)"
  [[ -d "$registry_root" ]] || return 0

  for record_file in "$registry_root"/*.json; do
    [[ -f "$record_file" ]] || continue
    pid="$(jq -r '.pid // empty' "$record_file" 2>/dev/null || true)"
    process_identity="$(jq -r '.process_identity // empty' "$record_file" 2>/dev/null || true)"
    command_name="$(jq -r '.command // empty' "$record_file" 2>/dev/null || true)"
    stage="$(jq -r '.phase // empty' "$record_file" 2>/dev/null || true)"
    run_id="$(jq -r '.run_id // empty' "$record_file" 2>/dev/null || true)"
    log_path="$(jq -r '.output_file // empty' "$record_file" 2>/dev/null || true)"
    action="$(_cancel_stop_pid "$pid" "$process_identity")"
    [[ "$action" == 'stop_failed' ]] || rm -f "$record_file" 2>/dev/null || true
    _cancel_add_item 'registry' "$pid" "$action" "$command_name" "$stage" "$run_id" "$log_path" "$record_file"
  done
  rmdir "$registry_root" 2>/dev/null || true
}

_cancel_command_lock() {
  local lock_root="" lock_file="" pid="" process_identity="" command_name="" action=""

  lock_root="$(_command_lock_root)"
  lock_file="$lock_root/info.json"
  [[ -f "$lock_file" ]] || return 0

  pid="$(jq -r '.pid // empty' "$lock_file" 2>/dev/null || true)"
  process_identity="$(jq -r '.process_identity // empty' "$lock_file" 2>/dev/null || true)"
  command_name="$(jq -r '.command // empty' "$lock_file" 2>/dev/null || true)"
  action="$(_cancel_stop_pid "$pid" "$process_identity")"

  case "$action" in
    terminated|killed|stale_record_removed|stale_pid_reuse|not_live)
      rm -f "$lock_file" 2>/dev/null || true
      rmdir "$lock_root" 2>/dev/null || true
      ;;
  esac

  _cancel_add_item 'command_lock' "$pid" "$action" "$command_name" '' '' '' "$lock_file"
}

# ── Scoped unregistered process cleanup ───────────────────────────────────────
# This is a last pass over command lines that mention this project's g8ldfish runtime
# paths; it must not stop unrelated user processes.
_cancel_unregistered_runtime_processes() {
  local runtime_items_json
  runtime_items_json="$(_runtime_cleanup_unregistered_processes_json '[]')"
  CANCEL_ITEMS_JSON="$(jq -nc \
    --argjson existing "$CANCEL_ITEMS_JSON" \
    --argjson runtime_items "$runtime_items_json" \
    '$existing + $runtime_items')"
}

_cancel_registry_records
_cancel_command_lock
_cancel_unregistered_runtime_processes

# ── Result summary ────────────────────────────────────────────────────────────
cancelled_count="$(jq '[.[] | select(.action == "terminated" or .action == "killed")] | length' <<< "$CANCEL_ITEMS_JSON")"
stale_count="$(jq '[.[] | select(.action == "stale_record_removed" or .action == "stale_pid_reuse" or .action == "not_live")] | length' <<< "$CANCEL_ITEMS_JSON")"
failed_count="$(jq '[.[] | select(.action == "stop_failed")] | length' <<< "$CANCEL_ITEMS_JSON")"
status='idle'
if [[ "$failed_count" -gt 0 && $((cancelled_count + stale_count)) -gt 0 ]]; then
  status='partial_failure'
elif [[ "$failed_count" -gt 0 ]]; then
  status='failed'
elif [[ "$cancelled_count" -gt 0 ]]; then
  status='cancelled'
elif [[ "$stale_count" -gt 0 ]]; then
  status='cleaned'
fi

if [[ "$json" == 'true' ]]; then
  jq -n \
    --argjson ok "$(if [[ "$failed_count" -eq 0 ]]; then printf 'true'; else printf 'false'; fi)" \
    --arg status "$status" \
    --arg project_root "$PROJECT_ROOT" \
    --argjson cancelled_count "$cancelled_count" \
    --argjson stale_count "$stale_count" \
    --argjson failed_count "$failed_count" \
    --argjson items "$CANCEL_ITEMS_JSON" \
    '{
      ok: $ok,
      status: $status,
      cancelled_count: $cancelled_count,
      stale_count: $stale_count,
      failed_count: $failed_count,
      items: $items,
      project_root: $project_root
    }'
else
  if [[ "$(jq 'length' <<< "$CANCEL_ITEMS_JSON")" -eq 0 ]]; then
    _out 'No live or stale g8ldfish work found for this project.'
  else
    if [[ "$failed_count" -gt 0 && "$cancelled_count" -gt 0 && "$stale_count" -gt 0 ]]; then
      _out "Stopped $cancelled_count live g8ldfish process(es), removed $stale_count stale record(s), and failed to stop $failed_count g8ldfish runtime process(es)."
    elif [[ "$failed_count" -gt 0 && "$cancelled_count" -gt 0 ]]; then
      _out "Stopped $cancelled_count live g8ldfish process(es), but failed to stop $failed_count g8ldfish runtime process(es)."
    elif [[ "$failed_count" -gt 0 && "$stale_count" -gt 0 ]]; then
      _out "Removed $stale_count stale g8ldfish record(s), but failed to stop $failed_count g8ldfish runtime process(es)."
    elif [[ "$failed_count" -gt 0 ]]; then
      _out "Failed to stop $failed_count g8ldfish runtime process(es)."
    elif [[ "$cancelled_count" -gt 0 && "$stale_count" -gt 0 ]]; then
      _out "Stopped $cancelled_count live g8ldfish process(es) and removed $stale_count stale record(s)."
    elif [[ "$cancelled_count" -gt 0 ]]; then
      _out "Stopped $cancelled_count live g8ldfish process(es)."
    else
      _out "Removed $stale_count stale g8ldfish record(s)."
    fi

    while IFS= read -r line; do
      _out "$line"
    done < <(jq -r '
      def value($label; $value):
        if $value == null or $value == "" then empty else "    " + $label + ": " + ($value | tostring) end;
      .[]
      | (
          if .action == "stale_record_removed" then
            if .kind == "command_lock" then
              "  - Removed stale command lock: recorded PID \(.pid // "unknown") was not running."
            else
              "  - Removed stale process record: recorded PID \(.pid // "unknown") was not running."
            end
          elif .action == "stale_pid_reuse" then
            "  - Removed stale record without signalling reused PID \(.pid // "unknown")."
          elif .action == "not_live" then
            "  - Removed duplicate stale record: PID \(.pid // "unknown") had already been handled."
          elif .action == "terminated" then
            "  - Stopped live g8ldfish process: PID \(.pid // "unknown") exited after TERM."
          elif .action == "killed" then
            "  - Killed live g8ldfish process: PID \(.pid // "unknown") did not exit after TERM."
          elif .action == "stop_failed" then
            "  - Failed to stop g8ldfish runtime process: PID \(.pid // "unknown")."
          else
            "  - Recorded cancel action \(.action) for PID \(.pid // "unknown")."
          end
        ),
        value("Source"; .kind),
        value("Run"; .run_id),
        value("Command"; .command),
        value("Phase"; .stage),
        value("Log"; .log_path)
    ' <<< "$CANCEL_ITEMS_JSON")
  fi
fi

if [[ "$failed_count" -gt 0 ]]; then
  exit 1
fi
