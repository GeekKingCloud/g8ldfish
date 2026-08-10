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
  local command_name="$1" process_identity=""
  process_identity="$(_process_identity_token "$$" 2>/dev/null || true)"
  jq -n \
    --arg pid "$$" \
    --arg command "$command_name" \
    --arg project_root "${PROJECT_ROOT:-}" \
    --arg config_root "${CONFIG_ROOT:-}" \
    --arg process_identity "$process_identity" \
    --arg started_at "$(_timestamp)" \
    '{
      pid: ($pid | tonumber),
      command: $command,
      project_root: $project_root,
      config_root: $config_root,
      process_identity: (if $process_identity == "" then null else $process_identity end),
      started_at: $started_at
    }'
}

_command_lock_token_hash() {
  local token="$1"
  printf '%s' "$token" | git hash-object --stdin
}

_command_lock_enable_context_handoff() {
  local lock_root="${ORCHESTRATOR_PROJECT_COMMAND_LOCK_ROOT:-}" lock_file temp_file
  local owner_pid owner_command owner_identity token token_hash
  [[ -n "$lock_root" ]] || _error 'Run context handoff requires the active project command lock.'
  lock_file="$lock_root/info.json"
  [[ -f "$lock_file" ]] || _error 'Run context handoff requires a valid project command lock record.'

  owner_pid="$(jq -r '.pid // empty' "$lock_file" 2>/dev/null || true)"
  owner_command="$(jq -r '.command // empty' "$lock_file" 2>/dev/null || true)"
  owner_identity="$(jq -r '.process_identity // empty' "$lock_file" 2>/dev/null || true)"
  [[ "$owner_pid" == "$$" && "$owner_command" == 'run' ]] \
    || _error 'Run context handoff is not owned by the active run command.'
  [[ "$(_process_identity_status "$owner_pid" "$owner_identity")" == 'matched' ]] \
    || _error 'Run context handoff could not verify the active run process identity.'

  token="$(od -An -N32 -tx1 /dev/urandom 2>/dev/null | tr -d '[:space:]')"
  [[ "$token" =~ ^[0-9a-fA-F]{64}$ ]] || _error 'Could not create a secure run context handoff token.'
  token_hash="$(_command_lock_token_hash "$token")"
  temp_file="$lock_root/info.json.tmp.$$"
  if ! jq --arg token_hash "$token_hash" '.context_handoff_token_hash=$token_hash' "$lock_file" > "$temp_file"; then
    rm -f "$temp_file"
    _error 'Could not prepare the run context handoff lock record.'
  fi
  mv "$temp_file" "$lock_file"
  G8LDFISH_CONTEXT_HANDOFF_TOKEN="$token"
  export G8LDFISH_CONTEXT_HANDOFF_TOKEN
}

_command_lock_prepare_exec_handoff() {
  local source_command="$1" target_command="$2" binding="${3:-}" lock_root="${ORCHESTRATOR_PROJECT_COMMAND_LOCK_ROOT:-}" lock_file temp_file
  local owner_pid owner_identity owner_command token token_hash binding_hash
  [[ -n "$lock_root" && -n "$source_command" && -n "$target_command" ]] || _error 'Command lock exec handoff requires an active lock, source command, and target command.'
  lock_file="$lock_root/info.json"
  [[ -f "$lock_file" && ! -L "$lock_file" ]] || _error 'Command lock exec handoff requires a valid lock record.'
  owner_pid="$(jq -r '.pid // empty' "$lock_file" 2>/dev/null || true)"
  owner_identity="$(jq -r '.process_identity // empty' "$lock_file" 2>/dev/null || true)"
  owner_command="$(jq -r '.command // empty' "$lock_file" 2>/dev/null || true)"
  [[ "$owner_pid" == "$$" && "$owner_command" == "$source_command" \
    && "$(_process_identity_status "$owner_pid" "$owner_identity")" == 'matched' ]] \
    || _error 'Command lock exec handoff could not verify the current lock owner and source command.'
  token="$(od -An -N32 -tx1 /dev/urandom 2>/dev/null | tr -d '[:space:]')"
  [[ "$token" =~ ^[0-9a-fA-F]{64}$ ]] || _error 'Could not create a secure command lock exec handoff token.'
  token_hash="$(_command_lock_token_hash "$token")"
  binding_hash="$(_command_lock_token_hash "$binding")"
  temp_file="$lock_root/info.json.tmp.$$"
  if ! jq --arg source "$source_command" --arg target "$target_command" --arg token_hash "$token_hash" --arg binding_hash "$binding_hash" \
    '.exec_handoff={source_command:$source,target_command:$target,token_hash:$token_hash,binding_hash:$binding_hash}' "$lock_file" > "$temp_file"; then
    rm -f "$temp_file"
    _error 'Could not prepare the command lock exec handoff record.'
  fi
  mv "$temp_file" "$lock_file"
  G8LDFISH_COMMAND_LOCK_EXEC_HANDOFF_TOKEN="$token"
  export G8LDFISH_COMMAND_LOCK_EXEC_HANDOFF_TOKEN
}

_command_lock_retry_exec_binding() {
  local execution_canonical execution_digest
  execution_canonical="$(printf '%s\n' "${G8LDFISH_INTERNAL_EXECUTION_JSON:-}" | jq -cS '.' 2>/dev/null || printf '%s' "${G8LDFISH_INTERNAL_EXECUTION_JSON:-}")"
  execution_digest="$(_command_lock_token_hash "$execution_canonical")"
  jq -nc \
    --arg source_run_id "${G8LDFISH_INTERNAL_RETRY_SOURCE_RUN_ID:-}" \
    --arg source_branch "${G8LDFISH_INTERNAL_RETRY_SOURCE_BRANCH:-}" \
    --arg source_commit "${G8LDFISH_INTERNAL_RETRY_SOURCE_COMMIT:-}" \
    --arg baseline_kind "${G8LDFISH_INTERNAL_RETRY_BASELINE_KIND:-}" \
    --arg target_run_id "${G8LDFISH_INTERNAL_RETRY_TARGET_RUN_ID:-}" \
    --arg execution_digest "$execution_digest" \
    '{source_run_id:$source_run_id,source_branch:$source_branch,source_commit:$source_commit,baseline_kind:$baseline_kind,target_run_id:$target_run_id,execution_digest:$execution_digest}'
}

_assert_internal_run_context_handoff() {
  local lock_file owner_pid owner_command owner_identity expected_hash actual_hash
  lock_file="$(_command_lock_root)/info.json"
  [[ -f "$lock_file" ]] || _error 'Internal context aggregation requires the active run lock.'
  owner_pid="$(jq -r '.pid // empty' "$lock_file" 2>/dev/null || true)"
  owner_command="$(jq -r '.command // empty' "$lock_file" 2>/dev/null || true)"
  owner_identity="$(jq -r '.process_identity // empty' "$lock_file" 2>/dev/null || true)"
  expected_hash="$(jq -r '.context_handoff_token_hash // empty' "$lock_file" 2>/dev/null || true)"
  [[ "$owner_pid" =~ ^[0-9]+$ && "$PPID" == "$owner_pid" && "$owner_command" == 'run' ]] \
    || _error 'Internal context aggregation is not a direct child of the active run command.'
  [[ "$(_process_identity_status "$owner_pid" "$owner_identity")" == 'matched' ]] \
    || _error 'Internal context aggregation could not verify the active run process identity.'
  [[ -n "${G8LDFISH_CONTEXT_HANDOFF_TOKEN:-}" && -n "$expected_hash" ]] \
    || _error 'Internal context aggregation is missing its run handoff token.'
  actual_hash="$(_command_lock_token_hash "$G8LDFISH_CONTEXT_HANDOFF_TOKEN")"
  [[ "$actual_hash" == "$expected_hash" ]] \
    || _error 'Internal context aggregation received an invalid run handoff token.'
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
  local registry_root record_file pid process_status process_identity identity_status live_json='[]'
  registry_root="$(_process_registry_root)"
  [[ -d "$registry_root" ]] || {
    printf '[]\n'
    return 0
  }

  for record_file in "$registry_root"/*.json; do
    [[ -f "$record_file" ]] || continue
    process_status="$(jq -r '.process_status // empty' "$record_file" 2>/dev/null || true)"
    if [[ "$process_status" == 'agent_exited' ]]; then
      pid="$(jq -r '.pid // empty' "$record_file" 2>/dev/null || true)"
      process_identity="$(jq -r '.process_identity // empty' "$record_file" 2>/dev/null || true)"
      if [[ "$(_process_identity_status "$pid" "$process_identity")" == 'mismatched' && "${G8LDFISH_PRESERVE_STALE_PROCESS_RECORDS:-false}" != 'true' ]]; then
        rm -f "$record_file" 2>/dev/null || true
      fi
      continue
    fi
    pid="$(jq -r '.pid // empty' "$record_file" 2>/dev/null || true)"
    process_identity="$(jq -r '.process_identity // empty' "$record_file" 2>/dev/null || true)"
    identity_status="$(_process_identity_status "$pid" "$process_identity")"
    if [[ "$identity_status" == 'matched' || "$identity_status" == 'missing_identity' || "$identity_status" == 'unverified' ]]; then
      live_json="$(jq -nc \
        --argjson existing "$live_json" \
        --slurpfile record "$record_file" \
        --arg identity_status "$identity_status" \
        '$existing + [($record[0] + {identity_status:$identity_status})]')"
    else
      if [[ "${G8LDFISH_PRESERVE_STALE_PROCESS_RECORDS:-false}" != 'true' ]]; then
        rm -f "$record_file" 2>/dev/null || true
      fi
    fi
  done

  printf '%s\n' "$live_json"
}

_cleanup_stale_registered_project_processes_json() {
  local protected_run_ids_arg="${1:-[]}" protected_run_ids_json registry_root record_file pid run_id process_status process_identity identity_status action record_json cleaned_json='[]'

  if jq -e 'type == "array"' >/dev/null 2>&1 <<< "$protected_run_ids_arg"; then
    protected_run_ids_json="$protected_run_ids_arg"
  elif [[ -n "$protected_run_ids_arg" ]]; then
    protected_run_ids_json="$(jq -nc --arg id "$protected_run_ids_arg" '[$id]')"
  else
    protected_run_ids_json='[]'
  fi

  registry_root="$(_process_registry_root)"
  [[ -d "$registry_root" ]] || {
    printf '[]\n'
    return 0
  }

  for record_file in "$registry_root"/*.json; do
    [[ -f "$record_file" ]] || continue
    run_id="$(jq -r '.run_id // empty' "$record_file" 2>/dev/null || true)"
    if printf '%s\n' "$protected_run_ids_json" | jq -e --arg id "$run_id" 'index($id) != null' >/dev/null; then
      continue
    fi
    pid="$(jq -r '.pid // empty' "$record_file" 2>/dev/null || true)"
    process_status="$(jq -r '.process_status // empty' "$record_file" 2>/dev/null || true)"
    if [[ "$process_status" == 'agent_exited' ]]; then
      process_identity="$(jq -r '.process_identity // empty' "$record_file" 2>/dev/null || true)"
      identity_status="$(_process_identity_status "$pid" "$process_identity")"
      if [[ "$identity_status" == 'mismatched' ]]; then
        record_json="$(jq -c --arg record_path "$record_file" '. + {record_path:$record_path, action:"stale_pid_reuse", identity_status:"mismatched"}' "$record_file" 2>/dev/null || true)"
        rm -f "$record_file" 2>/dev/null || true
        [[ -n "$record_json" ]] && cleaned_json="$(jq -nc --argjson existing "$cleaned_json" --argjson record "$record_json" '$existing + [$record]')"
        continue
      fi
      record_json="$(jq -c --arg record_path "$record_file" '. + {record_path:$record_path, action:"handoff_preserved"}' "$record_file" 2>/dev/null || true)"
      [[ -n "$record_json" ]] && cleaned_json="$(jq -nc --argjson existing "$cleaned_json" --argjson record "$record_json" '$existing + [$record]')"
      continue
    fi
    process_identity="$(jq -r '.process_identity // empty' "$record_file" 2>/dev/null || true)"
    identity_status="$(_process_identity_status "$pid" "$process_identity")"
    if [[ "$identity_status" == 'matched' || "$identity_status" == 'missing_identity' || "$identity_status" == 'unverified' ]]; then
      continue
    fi
    action='stale_record_removed'
    [[ "$identity_status" == 'mismatched' ]] && action='stale_pid_reuse'
    record_json="$(jq -c --arg record_path "$record_file" --arg action "$action" --arg identity_status "$identity_status" '. + {record_path:$record_path, action:$action, identity_status:$identity_status}' "$record_file" 2>/dev/null || jq -nc --arg pid "$pid" --arg record_path "$record_file" --arg action "$action" --arg identity_status "$identity_status" '{pid:(if ($pid | test("^[0-9]+$")) then ($pid | tonumber) else null end),record_path:$record_path,action:$action,identity_status:$identity_status}')"
    rm -f "$record_file" 2>/dev/null || true
    cleaned_json="$(jq -nc --argjson existing "$cleaned_json" --argjson record "$record_json" '$existing + [$record]')"
  done
  rmdir "$registry_root" 2>/dev/null || true

  printf '%s\n' "$cleaned_json"
}

_cleanup_stale_project_command_lock_json() {
  local lock_root lock_file pid command_name process_identity identity_status action

  lock_root="$(_command_lock_root)"
  lock_file="$lock_root/info.json"
  [[ -f "$lock_file" ]] || {
    printf '[]\n'
    return 0
  }

  pid="$(jq -r '.pid // empty' "$lock_file" 2>/dev/null || true)"
  process_identity="$(jq -r '.process_identity // empty' "$lock_file" 2>/dev/null || true)"
  identity_status="$(_process_identity_status "$pid" "$process_identity")"
  if [[ "$identity_status" == 'matched' || "$identity_status" == 'missing_identity' || "$identity_status" == 'unverified' ]]; then
    printf '[]\n'
    return 0
  fi

  command_name="$(jq -r '.command // empty' "$lock_file" 2>/dev/null || true)"
  rm -f "$lock_file" 2>/dev/null || true
  rmdir "$lock_root" 2>/dev/null || true
  action='stale_lock_removed'
  [[ "$identity_status" == 'mismatched' ]] && action='stale_pid_reuse'
  jq -n \
    --arg pid "$pid" \
    --arg command "$command_name" \
    --arg record_path "$lock_file" \
    --arg action "$action" \
    --arg identity_status "$identity_status" \
    '[{pid:(if ($pid | test("^[0-9]+$")) then ($pid | tonumber) else null end), command:(if $command == "" then null else $command end), record_path:$record_path, action:$action, identity_status:$identity_status}]'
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
  local lock_root="${ORCHESTRATOR_PROJECT_COMMAND_LOCK_ROOT:-}" lock_file pid process_identity
  [[ -n "$lock_root" ]] || return 0
  lock_file="$lock_root/info.json"
  if [[ -f "$lock_file" ]]; then
    pid="$(jq -r '.pid // empty' "$lock_file" 2>/dev/null || true)"
    [[ "$pid" == "$$" ]] || return 0
    process_identity="$(jq -r '.process_identity // empty' "$lock_file" 2>/dev/null || true)"
    [[ "$(_process_identity_status "$pid" "$process_identity")" == 'matched' ]] || return 0
  fi
  rm -f "$lock_file" 2>/dev/null || true
  rmdir "$lock_root" 2>/dev/null || true
}

_acquire_project_command_lock() {
  local command_name="$1" allow_registered_processes="${2:-false}" handoff_binding="${3:-}" required_handoff_source="${4:-}" lock_root lock_file existing_pid existing_identity existing_command identity_status
  local handoff_source handoff_target handoff_hash handoff_binding_hash supplied_hash supplied_binding_hash temp_file source_matches
  lock_root="$(_command_lock_root)"
  lock_file="$lock_root/info.json"

  [[ "$allow_registered_processes" == 'true' ]] || _assert_no_live_registered_project_processes

  if mkdir "$lock_root" 2>/dev/null; then
    if [[ -n "$required_handoff_source" ]]; then
      rmdir "$lock_root" 2>/dev/null || true
      _error 'Internal retry launch requires an authenticated retry command handoff.'
    fi
    _command_lock_record_json "$command_name" > "$lock_file"
    ORCHESTRATOR_PROJECT_COMMAND_LOCK_ROOT="$lock_root"
    export ORCHESTRATOR_PROJECT_COMMAND_LOCK_ROOT
    trap _release_project_command_lock EXIT
    return 0
  fi

  existing_pid="$(jq -r '.pid // empty' "$lock_file" 2>/dev/null || true)"
  existing_identity="$(jq -r '.process_identity // empty' "$lock_file" 2>/dev/null || true)"
  existing_command="$(jq -r '.command // empty' "$lock_file" 2>/dev/null || true)"
  if [[ -n "${G8LDFISH_COMMAND_LOCK_EXEC_HANDOFF_TOKEN:-}" && "$existing_pid" == "$$" ]]; then
    handoff_source="$(jq -r '.exec_handoff.source_command // empty' "$lock_file" 2>/dev/null || true)"
    handoff_target="$(jq -r '.exec_handoff.target_command // empty' "$lock_file" 2>/dev/null || true)"
    handoff_hash="$(jq -r '.exec_handoff.token_hash // empty' "$lock_file" 2>/dev/null || true)"
    handoff_binding_hash="$(jq -r '.exec_handoff.binding_hash // empty' "$lock_file" 2>/dev/null || true)"
    supplied_hash="$(_command_lock_token_hash "$G8LDFISH_COMMAND_LOCK_EXEC_HANDOFF_TOKEN")"
    supplied_binding_hash="$(_command_lock_token_hash "$handoff_binding")"
    identity_status="$(_process_identity_status "$existing_pid" "$existing_identity")"
    source_matches='false'
    if [[ "$handoff_source" == "$existing_command" && -n "$handoff_source" ]] \
      && { [[ -z "$required_handoff_source" ]] || [[ "$handoff_source" == "$required_handoff_source" ]]; }; then
      source_matches='true'
    fi
    if [[ "$source_matches" == 'true' \
      && "$handoff_target" == "$command_name" && "$identity_status" == 'matched' \
      && -n "$handoff_hash" && "$supplied_hash" == "$handoff_hash" \
      && -n "$handoff_binding_hash" && "$supplied_binding_hash" == "$handoff_binding_hash" ]]; then
      temp_file="$lock_root/info.json.tmp.$$"
      _command_lock_record_json "$command_name" > "$temp_file"
      mv "$temp_file" "$lock_file"
      unset G8LDFISH_COMMAND_LOCK_EXEC_HANDOFF_TOKEN
      ORCHESTRATOR_PROJECT_COMMAND_LOCK_ROOT="$lock_root"
      export ORCHESTRATOR_PROJECT_COMMAND_LOCK_ROOT
      trap _release_project_command_lock EXIT
      return 0
    fi
    _error 'Command lock exec handoff token, binding, target, source, or owner identity is invalid.'
  fi
  if [[ -n "$required_handoff_source" ]]; then
    _error 'Internal retry launch requires an authenticated retry command handoff.'
  fi
  identity_status="$(_process_identity_status "$existing_pid" "$existing_identity")"
  if [[ "$existing_pid" == "$$" && "$identity_status" == 'matched' ]]; then
    ORCHESTRATOR_PROJECT_COMMAND_LOCK_ROOT="$lock_root"
    export ORCHESTRATOR_PROJECT_COMMAND_LOCK_ROOT
    trap _release_project_command_lock EXIT
    return 0
  fi

  if [[ "$identity_status" == 'not_live' || "$identity_status" == 'mismatched' ]]; then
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
