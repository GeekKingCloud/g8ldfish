#!/usr/bin/env bash
# adapter_operations.sh — adapter-operation helpers for g8ldfish orchestration
#
# This module is g8ldfish core's boundary to ticket-manager adapters. Core builds a
# canonical request JSON, prefers an adapter-owned deterministic operation runner
# when one exists, otherwise asks the selected coding-agent adapter to execute the
# selected ticket-manager guide. In both paths, core validates g8ldfish's canonical
# response shape before acting on adapter data.

: "${ORCHESTRATOR_DIR:=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"

# ── Dependencies ──────────────────────────────────────────────────────────────
# shellcheck source=funcs/prompts.sh
source "$ORCHESTRATOR_DIR/funcs/prompts.sh"

# ── Adapter Runtime Paths ─────────────────────────────────────────────────────
_adapter_operation_adapter_name() {
  _require_selected_adapter_name
}

_adapter_operation_root() {
  if [[ -n "${RUN_DIR:-}" ]]; then
    printf '%s/runtime/adapter\n' "$RUN_DIR"
  else
    printf '%s/runtime/adapter\n' "$ORCHESTRATOR_ROOT"
  fi
}

_adapter_operation_policy_cache_file() {
  printf '%s/policy.json\n' "$(_adapter_operation_root)"
}

_adapter_operation_worker_context_cache_file() {
  printf '%s/worker-context.json\n' "$(_adapter_operation_root)"
}

_adapter_operation_all_tickets_cache_file() {
  printf '%s/all-tickets.%s.json\n' "$(_adapter_operation_root)" "$$"
}

_adapter_operation_clear_all_tickets_cache() {
  rm -f "$(_adapter_operation_all_tickets_cache_file)" 2>/dev/null || true
}

_adapter_operation_update_all_tickets_cache_field() {
  local ticket_id="$1" field="$2" value="$3"
  local cache_file tmp_file

  cache_file="$(_adapter_operation_all_tickets_cache_file)"
  [[ -f "$cache_file" ]] || return 0
  jq -e 'type == "array"' "$cache_file" > /dev/null 2>&1 || return 0

  tmp_file="${cache_file}.tmp.$$"
  if jq -c --arg id "$ticket_id" --arg field "$field" --arg value "$value" '
    map(if (.id | tostring) == $id then . + {($field): $value} else . end)
  ' "$cache_file" > "$tmp_file"; then
    mv "$tmp_file" "$cache_file"
  else
    rm -f "$tmp_file"
    _adapter_operation_clear_all_tickets_cache
  fi
}

# ── Failure Counters ──────────────────────────────────────────────────────────
# Failure counts are g8ldfish-owned retry metadata, not adapter-native ticket state.
_adapter_operation_failure_counts_file() {
  printf '%s/failure-counts.json' "$ORCHESTRATOR_ROOT"
}

_adapter_operation_failure_counts() {
  local file="$(_adapter_operation_failure_counts_file)"
  if [[ -f "$file" ]]; then
    cat "$file"
  else
    printf '{}'
  fi
}

_adapter_operation_get_ticket_failures() {
  local ticket_id="$1"
  printf '%s\n' "$(_adapter_operation_failure_counts)" \
    | jq -r --arg id "$ticket_id" '.[$id] // 0'
}

_adapter_operation_set_ticket_failures() {
  local ticket_id="$1" count="$2"
  local file="$(_adapter_operation_failure_counts_file)"
  local payload
  payload="$(printf '%s\n' "$(_adapter_operation_failure_counts)" | jq -c --arg id "$ticket_id" --argjson count "$count" '. + {($id): $count}')"
  printf '%s\n' "$payload" > "$file"
}

_adapter_operation_increment_ticket_failures() {
  local ticket_id="$1"
  local count next_count
  count="$(_adapter_operation_get_ticket_failures "$ticket_id")"
  next_count=$((count + 1))
  _adapter_operation_set_ticket_failures "$ticket_id" "$next_count"
  printf '%s\n' "$next_count"
}

_adapter_operation_clear_ticket_failures() {
  local ticket_id="$1"
  local file="$(_adapter_operation_failure_counts_file)"
  local payload
  if [[ ! -f "$file" ]]; then
    return 0
  fi
  payload="$(printf '%s\n' "$(_adapter_operation_failure_counts)" | jq -c --arg id "$ticket_id" 'del(.[$id])')"
  printf '%s\n' "$payload" > "$file"
}

# ── Operation Request And Prompt Files ────────────────────────────────────────
_adapter_operation_token() {
  local operation="$1"
  printf '%s-%s-%s\n' "$(_adapter_operation_adapter_name)" "$operation" "$(( $(date +%s) ))-$$"
}

_adapter_operation_path_entries_json() {
  local entry converted
  local old_ifs="$IFS"
  local -a path_entries=()

  IFS=':'
  read -r -a path_entries <<< "${PATH:-}"
  IFS="$old_ifs"

  for entry in "${path_entries[@]}"; do
    [[ -n "$entry" ]] || continue
    converted="$entry"
    if [[ "$entry" =~ ^/([A-Za-z])/(.*)$ ]]; then
      converted="${BASH_REMATCH[1]^^}:/${BASH_REMATCH[2]}"
    fi
    printf '%s\n' "$converted"
  done | jq -R -s -c 'split("\n") | map(select(. != ""))'
}

_adapter_operation_runner_file() {
  local adapter_dir="${SELECTED_ADAPTER_DIR:-}" runner_file

  [[ -n "$adapter_dir" ]] || return 1
  runner_file="$adapter_dir/operations.sh"
  [[ -f "$runner_file" ]] || return 1
  printf '%s\n' "$runner_file"
}

_adapter_operation_write_operation_request_file() {
  local operation="$1" payload_json="$2" output_file="$3" request_file="$4"
  local path_entries_json
  path_entries_json="$(_adapter_operation_path_entries_json)"
  printf '%s\n' "$payload_json" | jq -c \
    --arg operation "$operation" \
    --arg adapter "$(_adapter_operation_adapter_name)" \
    --arg project_root "$PROJECT_ROOT" \
    --arg config_root "$CONFIG_ROOT" \
    --arg output_file "$output_file" \
    --argjson path_entries "$path_entries_json" \
    '{
      operation: $operation,
      adapter: $adapter,
      project_root: $project_root,
      config_root: $config_root,
      payload: .,
      output_file: $output_file,
      environment: {
        path_entries: $path_entries
      }
    }' > "$request_file"
}

_adapter_operation_write_operation_prompt_file() {
  local request_file="$1" output_file="$2" prompt_file="$3"
  local adapter_guide_file="${SELECTED_ADAPTER_GUIDE_FILE:-}"
  local adapter_config_template="${SELECTED_ADAPTER_CONFIG_TEMPLATE:-}"
  local adapter_runtime_config="${SELECTED_ADAPTER_RUNTIME_CONFIG_FILE:-}"

  _prompt_write_base_file "$prompt_file" 'prompts/adapter/OPERATION.md'
  {
    printf '\n## Operation Request Path\n\n`%s`\n\n' "$request_file"
    printf '## Operation Request JSON\n\n%s\n\n' "$(cat "$request_file")"
    printf '## Output File\n\n`%s`\n\n' "$output_file"
    if [[ -f "$adapter_guide_file" ]]; then
      printf '\n## Adapter Guide Path\n\n`%s`\n\n' "$adapter_guide_file"
      printf '## Adapter Guide\n\n%s\n\n' "$(cat "$adapter_guide_file")"
    fi
    if [[ -f "$adapter_config_template" ]]; then
      printf '## Adapter Config Template\n\n%s\n\n' "$(cat "$adapter_config_template")"
    fi
    if [[ -f "$adapter_runtime_config" ]]; then
      printf '## Project Adapter Override Keys\n\n%s\n\n' "$(_config_redacted_file "$adapter_runtime_config")"
    fi
  } >> "$prompt_file"
}

# The selected coding-agent adapter receives ORCHESTRATOR_PROMPT_FILE plus the
# request/output paths and must write the adapter operation JSON response.
_adapter_operation_run_agent_operation() {
  local operation="$1" request_file="$2" output_file="$3" prompt_file="$4" log_file="$5" agent_id="$6" timeout_seconds="$7"
  local rc

  [[ -n "${SELECTED_CODING_AGENT:-}" ]] || _error 'Set CODING_AGENT_DEFAULT in .g8ldfish/config.env to execute adapter operations.'

  rc=0
  (
    export ORCHESTRATOR_PROJECT_ROOT="$PROJECT_ROOT"
    export ORCHESTRATOR_CONFIG_ROOT="$CONFIG_ROOT"
    export ORCHESTRATOR_RUN_ID="${RUN_ID:-}"
    export ORCHESTRATOR_RUN_DIR="${RUN_DIR:-}"
    if [[ -n "${RUN_DIR:-}" ]]; then
      export ORCHESTRATOR_RUN_STATE_FILE="$(_run_state_file)"
    fi
    export ORCHESTRATOR_PROMPT_FILE="$prompt_file"
    export ORCHESTRATOR_AGENT_ID="$agent_id"
    export ORCHESTRATOR_EXECUTION_PHASE="adapter"
    export ORCHESTRATOR_TIMEOUT="$timeout_seconds"
    export ORCHESTRATOR_ADAPTER="$(_adapter_operation_adapter_name)"
    export ORCHESTRATOR_ADAPTER_GUIDE_FILE="${SELECTED_ADAPTER_GUIDE_FILE:-}"
    export ORCHESTRATOR_ADAPTER_CONFIG_TEMPLATE="${SELECTED_ADAPTER_CONFIG_TEMPLATE:-}"
    export ORCHESTRATOR_ADAPTER_RUNTIME_CONFIG_FILE="${SELECTED_ADAPTER_RUNTIME_CONFIG_FILE:-}"
    export ORCHESTRATOR_ADAPTER_REQUEST_FILE="$request_file"
    export ORCHESTRATOR_ADAPTER_OUTPUT_FILE="$output_file"
    _export_git_safe_directories "$PROJECT_ROOT" "${RUN_DIR:-}" "$ORCHESTRATOR_DIR"
    cd "$PROJECT_ROOT"
    _run_ai_agent_command "$timeout_seconds" "$log_file" "$agent_id" 'adapter' "$output_file" '' "Adapter operation $operation"
  ) || rc=$?

  return "$rc"
}

# Adapter-owned operation runners keep deterministic CLI adapters out of core while
# avoiding a coding-agent round trip for tiny, schema-bound ticket-manager calls.
_adapter_operation_run_registered_runner_command() {
  local command_str="$1" log_file="$2" timeout_seconds="$3"
  local command_pid command_mode command_record_file deadline rc process_identity identity_status

  _launch_background_command "$command_str" "$log_file"
  command_pid="${ORCHESTRATOR_LAUNCHED_PID:-}"
  command_mode="${ORCHESTRATOR_LAUNCHED_MODE:-single}"
  command_record_file="${ORCHESTRATOR_LAUNCHED_PROCESS_FILE:-}"

  if ! _timeout_is_positive_integer "$timeout_seconds"; then
    if wait "$command_pid"; then
      rc=0
    else
      rc=$?
    fi
    _finish_launched_process_record "$command_record_file" "$rc"
    return "$rc"
  fi

  deadline=$(( $(date +%s) + timeout_seconds ))
  if _wait_for_background_command "$command_pid" "$deadline"; then
    if wait "$command_pid"; then
      rc=0
    else
      rc=$?
    fi
    _finish_launched_process_record "$command_record_file" "$rc"
    return "$rc"
  fi

  process_identity="$(jq -r '.process_identity // empty' "$command_record_file" 2>/dev/null || true)"
  identity_status="$(_process_identity_status "$command_pid" "$process_identity")"
  case "$identity_status" in
    matched)
      _signal_background_command "$command_pid" "$command_mode" TERM
      ;;
    not_live|mismatched)
      _unregister_launched_process "$command_record_file"
      wait "$command_pid" 2>/dev/null || true
      return 124
      ;;
    *)
      return 124
      ;;
  esac
  if ! _wait_for_background_command "$command_pid" $(( $(date +%s) + 10 )); then
    identity_status="$(_process_identity_status "$command_pid" "$process_identity")"
    case "$identity_status" in
      matched)
        _signal_background_command "$command_pid" "$command_mode" KILL
        ;;
      not_live|mismatched)
        ;;
      *)
        return 124
        ;;
    esac
  fi
  wait "$command_pid" 2>/dev/null || true
  _finish_launched_process_record "$command_record_file" 124
  return 124
}

_adapter_operation_run_adapter_runner() {
  local operation="$1" request_file="$2" output_file="$3" prompt_file="$4" log_file="$5" agent_id="$6" runner_file="$7" timeout_seconds="$8"
  local command_str rc

  rc=0
  (
    export ORCHESTRATOR_PROJECT_ROOT="$PROJECT_ROOT"
    export ORCHESTRATOR_CONFIG_ROOT="$CONFIG_ROOT"
    export ORCHESTRATOR_RUN_ID="${RUN_ID:-}"
    export ORCHESTRATOR_RUN_DIR="${RUN_DIR:-}"
    if [[ -n "${RUN_DIR:-}" ]]; then
      export ORCHESTRATOR_RUN_STATE_FILE="$(_run_state_file)"
    fi
    export ORCHESTRATOR_PROMPT_FILE="$prompt_file"
    export ORCHESTRATOR_AGENT_ID="$agent_id"
    export ORCHESTRATOR_EXECUTION_PHASE="adapter"
    export ORCHESTRATOR_ADAPTER="$(_adapter_operation_adapter_name)"
    export ORCHESTRATOR_ADAPTER_GUIDE_FILE="${SELECTED_ADAPTER_GUIDE_FILE:-}"
    export ORCHESTRATOR_ADAPTER_CONFIG_TEMPLATE="${SELECTED_ADAPTER_CONFIG_TEMPLATE:-}"
    export ORCHESTRATOR_ADAPTER_RUNTIME_CONFIG_FILE="${SELECTED_ADAPTER_RUNTIME_CONFIG_FILE:-}"
    export ORCHESTRATOR_ADAPTER_REQUEST_FILE="$request_file"
    export ORCHESTRATOR_ADAPTER_OUTPUT_FILE="$output_file"
    export ORCHESTRATOR_TIMEOUT="$timeout_seconds"
    _export_git_safe_directories "$PROJECT_ROOT" "${RUN_DIR:-}" "$ORCHESTRATOR_DIR"
    cd "$PROJECT_ROOT"
    printf -v command_str \
      'ORCHESTRATOR_PROJECT_ROOT=%q ORCHESTRATOR_RUN_ID=%q ORCHESTRATOR_RUN_DIR=%q ORCHESTRATOR_ADAPTER_OUTPUT_FILE=%q exec %q %q' \
      "$PROJECT_ROOT" \
      "${RUN_ID:-}" \
      "${RUN_DIR:-}" \
      "$output_file" \
      "${BASH:-bash}" \
      "$runner_file"
    _adapter_operation_run_registered_runner_command "$command_str" "$log_file" "$timeout_seconds"
  ) || rc=$?

  return "$rc"
}

# ── Operation Execution ───────────────────────────────────────────────────────
_adapter_operation_is_mutation() {
  case "$1" in
    set_ticket_status|set_ticket_size|post_ticket_comment)
      return 0
      ;;
    *)
      return 1
      ;;
  esac
}

# Common operation launcher. It always writes durable request, prompt, output,
# and log files before executing so failed adapter operations are inspectable.
_adapter_operation_run_operation_raw() {
  local operation="$1"
  local payload_json="${2-}"
  local op_root token request_file output_file prompt_file log_file agent_id timeout_seconds rc response_ok response_error runner_file

  [[ -n "$payload_json" ]] || payload_json='{}'

  op_root="$(_adapter_operation_root)"
  mkdir -p "$op_root"

  token="$(_adapter_operation_token "$operation")"
  agent_id="adapter-$token"
  request_file="$op_root/${token}-request.json"
  output_file="$op_root/${token}-output.json"
  prompt_file="$op_root/${token}-prompt.md"
  log_file="$op_root/${token}.log"
  timeout_seconds="${ADAPTER_TIMEOUT:-300}"

  _adapter_operation_write_operation_request_file "$operation" "$payload_json" "$output_file" "$request_file"
  _adapter_operation_write_operation_prompt_file "$request_file" "$output_file" "$prompt_file"

  rc=0
  if runner_file="$(_adapter_operation_runner_file)"; then
    if _adapter_operation_run_adapter_runner "$operation" "$request_file" "$output_file" "$prompt_file" "$log_file" "$agent_id" "$runner_file" "$timeout_seconds"; then
      rc=0
    else
      rc=$?
    fi
  elif _adapter_operation_run_agent_operation "$operation" "$request_file" "$output_file" "$prompt_file" "$log_file" "$agent_id" "$timeout_seconds"; then
    rc=0
  else
    rc=$?
  fi

  if [[ ! -f "$output_file" ]]; then
    _run_logf 'Adapter operation: %s failed (missing output).' "$operation"
    _error "Adapter operation '$operation' did not write $output_file."
  fi
  if [[ "$rc" -ne 0 ]] && jq -e 'type == "object" and has("ok") and (.ok | type == "boolean")' "$output_file" > /dev/null 2>&1; then
    rc=0
  fi

  response_ok="$(jq -r 'if type == "object" and has("ok") and (.ok | type == "boolean") then (.ok | tostring) else "invalid" end' "$output_file" 2>/dev/null || printf 'invalid')"
  if [[ "$rc" -eq 0 && "$response_ok" == 'true' ]]; then
    _run_verbose_logf 'Adapter operation: %s successful.' "$operation"
  elif [[ "$response_ok" == 'false' ]]; then
    response_error="$(jq -r '.error // empty' "$output_file" 2>/dev/null || true)"
    if _adapter_operation_is_mutation "$operation"; then
      _run_logf 'Adapter operation: %s failed.' "$operation"
    else
      _run_logf 'Adapter operation: %s failed%s.' \
        "$operation" \
        "$(if [[ -n "$response_error" ]]; then printf ' (%s)' "$response_error"; fi)"
    fi
  elif [[ "$response_ok" == 'invalid' ]]; then
    _run_logf 'Adapter operation: %s failed (invalid response).' "$operation"
  else
    _run_logf 'Adapter operation: %s failed (exit code %s).' "$operation" "$rc"
  fi
  cat "$output_file"
  return "$rc"
}

# ── Response Validation ───────────────────────────────────────────────────────
# Agents are flexible at execution time, but the object they write must match
# g8ldfish's operation-specific schema before shell acts on it.
_adapter_operation_require_success_response() {
  local response="$1" operation="$2"
  local error_message
  if ! printf '%s\n' "$response" | jq -e 'type == "object" and has("ok") and (.ok | type == "boolean")' > /dev/null 2>&1; then
    _error "Adapter operation '$operation' returned invalid JSON."
  fi
  if [[ "$(printf '%s\n' "$response" | jq -r '.ok')" != 'true' ]]; then
    error_message="$(printf '%s\n' "$response" | jq -r '.error // "Adapter operation failed."')"
    case "$error_message" in
      *'The system cannot find the file specified.'*|*'No such file or directory'*|*'command not found'*|*'not recognized as '*)
        _error "Adapter operation '$operation' could not start a required ticket-manager CLI command for adapter '$(_adapter_operation_adapter_name)'. Ensure the adapter CLI is installed and available on PATH before running g8ldfish. Original error: $error_message"
        ;;
      *)
        _error "$error_message"
        ;;
    esac
  fi
}

_adapter_operation_require_mutation_success_response() {
  local response="$1" operation="$2"
  local adapter
  adapter="$(_adapter_operation_adapter_name)"
  if ! printf '%s\n' "$response" | jq -e 'type == "object" and has("ok") and (.ok | type == "boolean")' > /dev/null 2>&1; then
    _error "Adapter operation '$operation' failed for adapter '$adapter'; the adapter could not complete the mutation."
  fi
  if [[ "$(printf '%s\n' "$response" | jq -r '.ok')" != 'true' ]]; then
    _error "Adapter operation '$operation' failed for adapter '$adapter'; the adapter could not complete the mutation."
  fi
}

# ── Mutation Actor Attribution ────────────────────────────────────────────────
# Adapter guides receive an actor only when g8ldfish can map a worker to a numbered
# agent identity. Generic "[agent]" must not become adapter-native authorship.
_adapter_operation_normalize_mutation_actor() {
  local actor="${1:-}"
  case "$actor" in
    ''|'[agent]')
      return 0
      ;;
  esac
  if [[ "$actor" =~ ^[1-9][0-9]*$ ]]; then
    printf '%s\n' "$actor"
  elif [[ "$actor" =~ ^agent-[1-9][0-9]*$ ]]; then
    printf '%s\n' "$actor"
  fi
}

_adapter_operation_mutation_payload_with_actor() {
  local payload_json="$1" actor="${2:-}" normalized_actor
  normalized_actor="$(_adapter_operation_normalize_mutation_actor "$actor")"
  if [[ -n "$normalized_actor" ]]; then
    printf '%s\n' "$payload_json" | jq -c --arg actor "$normalized_actor" '. + {actor:$actor}'
  else
    printf '%s\n' "$payload_json"
  fi
}

_adapter_operation_mutation_actor_from_worker_agent_id() {
  local agent_id="${1:-}"
  if [[ "$agent_id" =~ ^[1-9][0-9]*$ || "$agent_id" =~ ^agent-[1-9][0-9]*$ ]]; then
    _adapter_operation_normalize_mutation_actor "$agent_id"
  elif [[ "$agent_id" =~ ^[^-]+-([1-9][0-9]*)(-r[1-9][0-9]*)?$ ]]; then
    printf '%s\n' "${BASH_REMATCH[1]}"
  fi
}

_adapter_operation_mutation_actor_from_ticket_id() {
  _adapter_operation_normalize_mutation_actor "${1:-}"
}

_adapter_operation_mutation_actor_from_result_file() {
  local result_file="${1:-}" agent_id
  [[ -n "$result_file" && -f "$result_file" ]] || return 0
  agent_id="$(jq -r '.agent_id // empty' "$result_file")"
  _adapter_operation_mutation_actor_from_worker_agent_id "$agent_id"
}

# ── Canonical Ticket Contract ─────────────────────────────────────────────────
_adapter_operation_list_tickets_schema_error() {
  local detail="${1:-}"
  if [[ -n "$detail" ]]; then
    _error "Adapter operation 'list_tickets' did not produce the canonical ticket schema: $detail"
  fi
  _error "Adapter operation 'list_tickets' did not produce the canonical ticket schema."
}

_adapter_operation_response_tickets_are_canonical() {
  local response="$1"

  printf '%s\n' "$response" | jq -e '
    (.tickets | type == "array")
    and all(.tickets[]?;
      (type == "object")
      and (has("body") | not)
      and (has("discipline") | not)
      and (has("depends_on") | not)
      and (.id != null)
      and (.title | type == "string")
      and (.description | type == "string")
      and (.status | type == "string")
      and (.type | type == "string")
      and (.priority | type == "string")
      and (.size | type == "string")
      and (.disciplines | type == "array")
      and (.accountable | type == "array")
      and (.dependencies | type == "array")
      and (.comments | type == "array")
      and all(.comments[]?;
        (type == "object")
        and (has("body") | not)
        and (.author | type == "string")
        and (.text | type == "string")
        and (.created_at | type == "string")
      )
    )
  ' > /dev/null 2>&1
}

_adapter_operation_tickets_have_runtime_safe_ids() {
  local tickets_json="$1"

  printf '%s\n' "$tickets_json" | jq -e '
    type == "array"
    and all(.[]?;
      (.id | type == "string")
      and (.id | test("^[A-Za-z0-9][A-Za-z0-9._-]{0,79}$"))
    )
  ' > /dev/null 2>&1
}

_adapter_operation_env_prefix_for_adapter() {
  local adapter_name="${1:-${ADAPTER:-}}"
  printf '%s' "$adapter_name" \
    | tr '[:lower:]' '[:upper:]' \
    | sed 's/[^A-Z0-9]/_/g' \
    | sed 's/__*/_/g' \
    | sed 's/^_\|_$//g'
}

# ── Adapter Policy And Worker Context ─────────────────────────────────────────
# Policy/context are cached per run because they should be stable adapter facts,
# not data that changes between individual ticket operations.
_adapter_operation_policy_json() {
  local cache_file="$(_adapter_operation_policy_cache_file)"
  local response

  if [[ -f "$cache_file" ]] && jq -e 'type == "object" and .ok == true' "$cache_file" > /dev/null 2>&1; then
    cat "$cache_file"
    return 0
  fi

  response="$(_adapter_operation_run_operation_raw 'ticket_policy' '{}')"
  _adapter_operation_require_success_response "$response" 'ticket_policy'
  if ! printf '%s\n' "$response" | jq -e '
    (.complete_statuses | type == "array")
    and (.integrated_success_status | type == "string")
    and ((.ready_status // "Ready") | type == "string")
    and ((.backlog_status // "Backlog") | type == "string")
    and ((.in_progress_status // "In Progress") | type == "string")
    and ((.worker_notes // "") | type == "string")
    and ((.env // {}) | type == "object")
  ' > /dev/null 2>&1; then
    _error "Adapter operation 'ticket_policy' returned an invalid policy object."
  fi
  printf '%s\n' "$response" > "$cache_file"
  printf '%s\n' "$response"
}

_adapter_operation_worker_context_json() {
  local cache_file="$(_adapter_operation_worker_context_cache_file)"
  local response

  if [[ -f "$cache_file" ]] && jq -e 'type == "object" and .ok == true' "$cache_file" > /dev/null 2>&1; then
    cat "$cache_file"
    return 0
  fi

  response="$(_adapter_operation_run_operation_raw 'worker_adapter_context' '{}')"
  _adapter_operation_require_success_response "$response" 'worker_adapter_context'
  if ! printf '%s\n' "$response" | jq -e '
    ((.worker_notes // "") | type == "string")
    and ((.env // {}) | type == "object")
  ' > /dev/null 2>&1; then
    _error "Adapter operation 'worker_adapter_context' returned an invalid context object."
  fi
  printf '%s\n' "$response" > "$cache_file"
  printf '%s\n' "$response"
}

_adapter_operation_worker_context_env_lines() {
  local context_json="${1:-$(_adapter_operation_worker_context_json)}"
  local adapter_prefix
  adapter_prefix="$(_adapter_operation_env_prefix_for_adapter)"
  printf '%s\n' "$context_json" | jq -r --arg adapter_prefix "$adapter_prefix" '
    def reserved_key:
      test("^(ORCHESTRATOR_|G8LDFISH_|GOLDFISH_|CODING_AGENT_|GIT_|LD_|DYLD_)")
      or test("^(PATH|HOME|SHELL|BASH_ENV|ENV|SHELLOPTS|BASHOPTS|IFS|CDPATH|PWD|OLDPWD)$")
      or test("^(PROJECT_ROOT|CONFIG_ROOT|RUN_ID|RUN_DIR)$")
      or test("^(TMPDIR|TMP|TEMP|GRADLE_USER_HOME|ANDROID_USER_HOME)$")
      or test("^(PYTHONPATH|PYTHONHOME|NODE_OPTIONS|RUBYOPT|PERL5OPT)$");
    (.env // {})
    | to_entries[]?
    | select(.key | test("^[A-Za-z_][A-Za-z0-9_]*$"))
    | select(.key | reserved_key | not)
    | select($adapter_prefix == "" or (.key | startswith($adapter_prefix + "_")))
    | (.value | tostring) as $value
    | select($value | test("[\r\n]") | not)
    | "\(.key)=\($value)"
  '
}

_adapter_operation_complete_statuses_json() {
  local policy_json
  policy_json="$(_adapter_operation_policy_json)" || return $?
  printf '%s\n' "$policy_json" | jq -c '.complete_statuses'
}

_adapter_operation_integrated_success_status() {
  local policy_json
  policy_json="$(_adapter_operation_policy_json)" || return $?
  printf '%s\n' "$policy_json" | jq -r '.integrated_success_status'
}

_adapter_operation_ready_status() {
  local policy_json
  policy_json="$(_adapter_operation_policy_json)" || return $?
  printf '%s\n' "$policy_json" | jq -r '.ready_status // "Ready"'
}

_adapter_operation_backlog_status() {
  local policy_json
  policy_json="$(_adapter_operation_policy_json)" || return $?
  printf '%s\n' "$policy_json" | jq -r '.backlog_status // "Backlog"'
}

_adapter_operation_in_progress_status() {
  local policy_json
  policy_json="$(_adapter_operation_policy_json)" || return $?
  printf '%s\n' "$policy_json" | jq -r '.in_progress_status // "In Progress"'
}

_adapter_operation_status_is_complete() {
  local status="$1"
  local complete_statuses_json
  complete_statuses_json="$(_adapter_operation_complete_statuses_json)" || return $?
  printf '%s\n' "$complete_statuses_json" \
    | jq -e --arg status "$status" 'index($status) != null' > /dev/null 2>&1
}

# ── Ticket Reads ──────────────────────────────────────────────────────────────
_adapter_operation_list_tickets() {
  local payload_json="${1:-}"
  local response tickets_json
  [[ -n "$payload_json" ]] || payload_json='{}'
  response="$(_adapter_operation_run_operation_raw 'list_tickets' "$payload_json")"
  _adapter_operation_require_success_response "$response" 'list_tickets'
  if ! printf '%s\n' "$response" | jq -e '(.tickets | type == "array")' > /dev/null 2>&1; then
    _error "Adapter operation 'list_tickets' returned an invalid tickets payload."
  fi
  if printf '%s\n' "$response" | jq -e 'any(.tickets[]?; type == "array")' > /dev/null 2>&1; then
    _adapter_operation_list_tickets_schema_error 'tickets must be one flat array of ticket objects, not nested queue/backlog/done arrays.'
  fi
  if ! _adapter_operation_response_tickets_are_canonical "$response"; then
    _adapter_operation_list_tickets_schema_error
  fi
  tickets_json="$(printf '%s\n' "$response" | jq '.tickets' | _normalize_ticket_json | _sort_ticket_array)"
  if ! printf '%s\n' "$tickets_json" | jq -e '
    type == "array"
    and all(.[];
      (.id | tostring | length > 0)
      and (.title | type == "string")
      and (.description | type == "string")
      and (.status | type == "string")
      and (.type | type == "string")
      and (.priority | type == "string")
      and (.size | type == "string")
      and (.disciplines | type == "array")
      and (.accountable | type == "array")
      and (.dependencies | type == "array")
      and (.comments | type == "array")
    )
  ' > /dev/null 2>&1; then
    _adapter_operation_list_tickets_schema_error
  fi
  if ! _adapter_operation_tickets_have_runtime_safe_ids "$tickets_json"; then
    _error "Adapter operation 'list_tickets' produced ticket ids that are unsafe for g8ldfish runtime paths."
  fi
  printf '%s\n' "$tickets_json"
}

_adapter_operation_load_all_tickets() {
  local cache_file tickets_json
  cache_file="$(_adapter_operation_all_tickets_cache_file)"
  if [[ -f "$cache_file" ]] && jq -e 'type == "array"' "$cache_file" > /dev/null 2>&1; then
    cat "$cache_file"
    return 0
  fi

  if ! tickets_json="$(_adapter_operation_list_tickets '{}')"; then
    [[ -z "$tickets_json" ]] || printf '%s\n' "$tickets_json"
    return 1
  fi
  mkdir -p "$(dirname "$cache_file")"
  printf '%s\n' "$tickets_json" > "$cache_file"
  printf '%s\n' "$tickets_json"
}

_adapter_operation_get_ticket() {
  local ticket_id="$1"
  local payload response ticket_json normalized_ticket_json
  payload="$(jq -nc --arg ticket_id "$ticket_id" '{ticket_id:$ticket_id}')"
  response="$(_adapter_operation_run_operation_raw 'get_ticket' "$payload")"
  _adapter_operation_require_success_response "$response" 'get_ticket'
  if ! printf '%s\n' "$response" | jq -e '(.ticket | type == "object")' > /dev/null 2>&1; then
    _error "Adapter operation 'get_ticket' returned an invalid ticket payload."
  fi
  ticket_json="$(printf '%s\n' "$response" | jq -c '{tickets:[.ticket]}')"
  if ! _adapter_operation_response_tickets_are_canonical "$ticket_json"; then
    _error "Adapter operation 'get_ticket' did not produce the canonical ticket schema."
  fi
  normalized_ticket_json="$(printf '%s\n' "$ticket_json" | jq '.tickets' | _normalize_ticket_json)"
  if ! _adapter_operation_tickets_have_runtime_safe_ids "$normalized_ticket_json"; then
    _error "Adapter operation 'get_ticket' produced a ticket id that is unsafe for g8ldfish runtime paths."
  fi
  printf '%s\n' "$response" | jq -c --argjson normalized "$(printf '%s\n' "$normalized_ticket_json" | jq -c '.[0]')" '.ticket + $normalized'
}

_adapter_operation_write_ticket_file() {
  local ticket_id="$1" ticket_file="$2"
  local ticket_dir tmp_file

  ticket_dir="$(dirname "$ticket_file")"
  mkdir -p "$ticket_dir"
  tmp_file="${ticket_file}.tmp.$$"
  rm -f "$tmp_file"

  if ! ( _adapter_operation_get_ticket "$ticket_id" > "$tmp_file" ); then
    rm -f "$tmp_file"
    _error "Could not read ticket #$ticket_id from adapter '$(_adapter_operation_adapter_name)'. No partial ticket cache was saved; run 'g8ldfish check latest' for adapter log details."
  fi

  if [[ ! -s "$tmp_file" ]] || ! jq -e --arg id "$ticket_id" 'type == "object" and (.id | tostring) == $id' "$tmp_file" >/dev/null 2>&1; then
    rm -f "$tmp_file"
    _error "Adapter operation 'get_ticket' produced an invalid cache payload for ticket #$ticket_id. No partial ticket cache was saved."
  fi

  mv "$tmp_file" "$ticket_file"
}

# ── Stale Ticket Recovery ─────────────────────────────────────────────────────
_adapter_operation_recover_stale_in_progress_tickets() {
  local tickets_json recovered_count run_id actor in_progress_status ready_status
  in_progress_status="$(_adapter_operation_in_progress_status)" || return $?
  ready_status="$(_adapter_operation_ready_status)" || return $?
  tickets_json="$(_adapter_operation_list_tickets "$(jq -nc --arg status "$in_progress_status" '{status:$status}')")" || return $?
  run_id="${RUN_ID:-unknown}"
  actor="$(_adapter_operation_normalize_mutation_actor "${ORCHESTRATOR_AGENT_ID:-}")"
  recovered_count=0
  while IFS= read -r ticket_id; do
    [[ -n "$ticket_id" ]] || continue
    _run_logf 'Recovering stale %s ticket #%s before scheduling.' "$in_progress_status" "$ticket_id"
    _adapter_operation_set_ticket_status "$ticket_id" "$ready_status" "$actor"
    _adapter_operation_post_ticket_comment "$ticket_id" "Recovered from stale $in_progress_status state before orchestrator run $run_id." "$actor"
    recovered_count=$((recovered_count + 1))
  done < <(printf '%s\n' "$tickets_json" | jq -r --arg status "$in_progress_status" '.[]? | select((.status // "") == $status) | .id | tostring' | tr -d '\r')
  printf '%s\n' "$recovered_count"
}

# ── Ticket Mutations ──────────────────────────────────────────────────────────
_adapter_operation_set_ticket_status() {
  local ticket_id="$1" new_status="$2" actor="${3:-}"
  local payload response
  payload="$(jq -nc --arg ticket_id "$ticket_id" --arg status "$new_status" '{ticket_id:$ticket_id,status:$status}')"
  payload="$(_adapter_operation_mutation_payload_with_actor "$payload" "$actor")"
  response="$(_adapter_operation_run_operation_raw 'set_ticket_status' "$payload")"
  _adapter_operation_require_mutation_success_response "$response" 'set_ticket_status'
  _adapter_operation_update_all_tickets_cache_field "$ticket_id" status "$new_status"
  _run_verbose_logf 'Ticket #%s status set to %s.' "$ticket_id" "$new_status"
}

_adapter_operation_set_ticket_size() {
  local ticket_id="$1" new_size="$2" actor="${3:-}"
  local payload response
  new_size="$(_ticket_normalize_size "$new_size")" || _error "Unsupported ticket size: $new_size"
  payload="$(jq -nc --arg ticket_id "$ticket_id" --arg size "$new_size" '{ticket_id:$ticket_id,size:$size}')"
  payload="$(_adapter_operation_mutation_payload_with_actor "$payload" "$actor")"
  response="$(_adapter_operation_run_operation_raw 'set_ticket_size' "$payload")"
  _adapter_operation_require_mutation_success_response "$response" 'set_ticket_size'
  _adapter_operation_update_all_tickets_cache_field "$ticket_id" size "$new_size"
  _run_verbose_logf 'Ticket #%s size set to %s.' "$ticket_id" "$new_size"
}

_adapter_operation_post_ticket_comment() {
  local ticket_id="$1" body="$2" actor="${3:-}"
  local payload response
  payload="$(jq -nc --arg ticket_id "$ticket_id" --arg body "$body" '{ticket_id:$ticket_id,body:$body}')"
  payload="$(_adapter_operation_mutation_payload_with_actor "$payload" "$actor")"
  response="$(_adapter_operation_run_operation_raw 'post_ticket_comment' "$payload")"
  _adapter_operation_require_mutation_success_response "$response" 'post_ticket_comment'
  _adapter_operation_clear_all_tickets_cache
  _run_verbose_logf 'Posted ticket #%s progress comment.' "$ticket_id"
}

# ── Worker Prompt Context ─────────────────────────────────────────────────────
_worker_adapter_runtime_notes() {
  printf '%s\n' "$(_adapter_operation_worker_context_json)" | jq -r '.worker_notes // ""'
}
