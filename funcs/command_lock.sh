#!/usr/bin/env bash
# command_lock.sh — project-level command exclusivity for g8ldfish

# ── Lock Files ────────────────────────────────────────────────────────────────
_command_lock_root() {
  printf '%s/runtime/command-lock' "$ORCHESTRATOR_ROOT"
}

# ── Lock Holder Inspection ────────────────────────────────────────────────────
_pid_is_live() {
  local pid="$1"
  [[ "$pid" =~ ^[0-9]+$ ]] || return 1
  kill -0 "$pid" >/dev/null 2>&1
}

_command_lock_record_json() {
  local command_name="$1"
  jq -n \
    --arg pid "$$" \
    --arg command "$command_name" \
    --arg project_root "${PROJECT_ROOT:-}" \
    --arg config_root "${CONFIG_ROOT:-}" \
    --arg started_at "$(_timestamp)" \
    '{
      pid: ($pid | tonumber),
      command: $command,
      project_root: $project_root,
      config_root: $config_root,
      started_at: $started_at
    }'
}

_describe_command_lock_holder() {
  local lock_file="$1" pid command_name started_at
  pid="$(jq -r '.pid // empty' "$lock_file" 2>/dev/null || true)"
  command_name="$(jq -r '.command // "g8ldfish"' "$lock_file" 2>/dev/null || true)"
  started_at="$(jq -r '.started_at // empty' "$lock_file" 2>/dev/null || true)"

  if [[ -n "$pid" ]]; then
    printf 'pid %s' "$pid"
  else
    printf 'unknown pid'
  fi
  if [[ -n "$command_name" ]]; then
    printf ' (%s)' "$command_name"
  fi
  if [[ -n "$started_at" ]]; then
    printf ', started %s' "$started_at"
  fi
}

# ── Registered Process Cleanup ────────────────────────────────────────────────
# Command locks and registered worker processes interact: stale process records
# are cleaned before g8ldfish decides whether another command is genuinely active.
_live_registered_project_processes_json() {
  local registry_root record_file pid process_status live_json='[]'
  registry_root="$(_process_registry_root)"
  [[ -d "$registry_root" ]] || {
    printf '[]\n'
    return 0
  }

  for record_file in "$registry_root"/*.json; do
    [[ -f "$record_file" ]] || continue
    process_status="$(jq -r '.process_status // empty' "$record_file" 2>/dev/null || true)"
    if [[ "$process_status" == 'agent_exited' ]]; then
      continue
    fi
    pid="$(jq -r '.pid // empty' "$record_file" 2>/dev/null || true)"
    if _pid_is_live "$pid"; then
      live_json="$(jq -nc \
        --argjson existing "$live_json" \
        --slurpfile record "$record_file" \
        '$existing + [$record[0]]')"
    else
      if [[ "${G8LDFISH_PRESERVE_STALE_PROCESS_RECORDS:-false}" != 'true' ]]; then
        rm -f "$record_file" 2>/dev/null || true
      fi
    fi
  done

  printf '%s\n' "$live_json"
}

_cleanup_stale_registered_project_processes_json() {
  local registry_root record_file pid process_status record_json cleaned_json='[]'

  registry_root="$(_process_registry_root)"
  [[ -d "$registry_root" ]] || {
    printf '[]\n'
    return 0
  }

  for record_file in "$registry_root"/*.json; do
    [[ -f "$record_file" ]] || continue
    pid="$(jq -r '.pid // empty' "$record_file" 2>/dev/null || true)"
    process_status="$(jq -r '.process_status // empty' "$record_file" 2>/dev/null || true)"
    if [[ "$process_status" == 'agent_exited' ]]; then
      record_json="$(jq -c --arg record_path "$record_file" '. + {record_path:$record_path, action:"handoff_preserved"}' "$record_file" 2>/dev/null || true)"
      [[ -n "$record_json" ]] && cleaned_json="$(jq -nc --argjson existing "$cleaned_json" --argjson record "$record_json" '$existing + [$record]')"
      continue
    fi
    if _pid_is_live "$pid"; then
      continue
    fi
    record_json="$(jq -c --arg record_path "$record_file" '. + {record_path:$record_path, action:"stale_record_removed"}' "$record_file" 2>/dev/null || jq -nc --arg pid "$pid" --arg record_path "$record_file" '{pid:(if ($pid | test("^[0-9]+$")) then ($pid | tonumber) else null end),record_path:$record_path,action:"stale_record_removed"}')"
    rm -f "$record_file" 2>/dev/null || true
    cleaned_json="$(jq -nc --argjson existing "$cleaned_json" --argjson record "$record_json" '$existing + [$record]')"
  done
  rmdir "$registry_root" 2>/dev/null || true

  printf '%s\n' "$cleaned_json"
}

_cleanup_stale_project_command_lock_json() {
  local lock_root lock_file pid command_name

  lock_root="$(_command_lock_root)"
  lock_file="$lock_root/info.json"
  [[ -f "$lock_file" ]] || {
    printf '[]\n'
    return 0
  }

  pid="$(jq -r '.pid // empty' "$lock_file" 2>/dev/null || true)"
  if _pid_is_live "$pid"; then
    printf '[]\n'
    return 0
  fi

  command_name="$(jq -r '.command // empty' "$lock_file" 2>/dev/null || true)"
  rm -f "$lock_file" 2>/dev/null || true
  rmdir "$lock_root" 2>/dev/null || true
  jq -n \
    --arg pid "$pid" \
    --arg command "$command_name" \
    --arg record_path "$lock_file" \
    '[{pid:(if ($pid | test("^[0-9]+$")) then ($pid | tonumber) else null end), command:(if $command == "" then null else $command end), record_path:$record_path, action:"stale_lock_removed"}]'
}

_assert_no_live_registered_project_processes() {
  local live_json live_count first_pid first_run first_agent
  live_json="$(_live_registered_project_processes_json)"
  live_count="$(printf '%s\n' "$live_json" | jq 'length')"
  [[ "$live_count" -eq 0 ]] && return 0

  first_pid="$(printf '%s\n' "$live_json" | jq -r '.[0].pid // empty')"
  first_run="$(printf '%s\n' "$live_json" | jq -r '.[0].run_id // empty')"
  first_agent="$(printf '%s\n' "$live_json" | jq -r '.[0].agent_id // empty')"
  _error "Another g8ldfish process is already active for this project (pid ${first_pid:-unknown}, run ${first_run:-unknown}, agent ${first_agent:-unknown}). Wait for it to finish before starting another g8ldfish command."
}

# ── Lock Acquisition And Release ──────────────────────────────────────────────
_release_project_command_lock() {
  local lock_root="${ORCHESTRATOR_PROJECT_COMMAND_LOCK_ROOT:-}" lock_file pid
  [[ -n "$lock_root" ]] || return 0
  lock_file="$lock_root/info.json"
  if [[ -f "$lock_file" ]]; then
    pid="$(jq -r '.pid // empty' "$lock_file" 2>/dev/null || true)"
    [[ "$pid" == "$$" ]] || return 0
  fi
  rm -f "$lock_file" 2>/dev/null || true
  rmdir "$lock_root" 2>/dev/null || true
}

_acquire_project_command_lock() {
  local command_name="$1" lock_root lock_file existing_pid
  lock_root="$(_command_lock_root)"
  lock_file="$lock_root/info.json"

  _assert_no_live_registered_project_processes

  if mkdir "$lock_root" 2>/dev/null; then
    _command_lock_record_json "$command_name" > "$lock_file"
    ORCHESTRATOR_PROJECT_COMMAND_LOCK_ROOT="$lock_root"
    export ORCHESTRATOR_PROJECT_COMMAND_LOCK_ROOT
    trap _release_project_command_lock EXIT
    return 0
  fi

  existing_pid="$(jq -r '.pid // empty' "$lock_file" 2>/dev/null || true)"
  if [[ "$existing_pid" == "$$" ]]; then
    ORCHESTRATOR_PROJECT_COMMAND_LOCK_ROOT="$lock_root"
    export ORCHESTRATOR_PROJECT_COMMAND_LOCK_ROOT
    trap _release_project_command_lock EXIT
    return 0
  fi

  if ! _pid_is_live "$existing_pid"; then
    rm -rf "$lock_root" 2>/dev/null || true
    if mkdir "$lock_root" 2>/dev/null; then
      _command_lock_record_json "$command_name" > "$lock_file"
      ORCHESTRATOR_PROJECT_COMMAND_LOCK_ROOT="$lock_root"
      export ORCHESTRATOR_PROJECT_COMMAND_LOCK_ROOT
      trap _release_project_command_lock EXIT
      return 0
    fi
  fi

  _error "Another g8ldfish command is already running for this project ($(_describe_command_lock_holder "$lock_file")). Wait for it to finish before starting another g8ldfish command."
}
