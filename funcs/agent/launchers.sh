#!/usr/bin/env bash
# launchers.sh — coding-agent launcher helpers for g8ldfish workers
#
# This module owns process launch, progress streaming, timeout steering, and
# timeout evidence harvest for coding-agent adapters. Prompt content is prepared
# elsewhere; launchers only execute the selected adapter command and preserve
# enough runtime evidence for retry and recovery.

# Timeout handling, managed-launcher plumbing, and agent execution helpers.

# ── Timeout Wrapper ───────────────────────────────────────────────────────────
# g8ldfish cannot rely on every agent launcher to implement time budgets. This
# wrapper enforces the outer wall clock and then gives process trees a short
# graceful stop before hard termination.
_timeout_is_positive_integer() {
  [[ "${1:-}" =~ ^[0-9]+$ ]] && [[ "$1" -gt 0 ]]
}

_timeout_wrap() {
  local timeout_seconds="$1"
  shift
  local command_pid=""
  local deadline_epoch=0
  local wrapup_deadline_epoch=0

  if ! _timeout_is_positive_integer "$timeout_seconds"; then
    "$@"
    return $?
  fi

  "$@" &
  command_pid=$!
  deadline_epoch=$(( $(date +%s) + timeout_seconds ))

  if _wait_for_background_command "$command_pid" "$deadline_epoch"; then
    wait "$command_pid"
    return $?
  fi

  _signal_pid_tree "$command_pid" TERM
  wrapup_deadline_epoch=$(( $(date +%s) + 10 ))
  if _wait_for_background_command "$command_pid" "$wrapup_deadline_epoch"; then
    wait "$command_pid" 2>/dev/null || true
    return 124
  fi

  _signal_pid_tree "$command_pid" KILL
  wait "$command_pid" 2>/dev/null || true
  return 124
}

# ── Timeout Evidence Files ────────────────────────────────────────────────────
_wrapup_timeout_seconds() {
  printf '%s\n' "${WORKER_WRAPUP_TIMEOUT:-120}"
}

_managed_coding_agent_parser_drain_seconds() {
  if _timeout_is_positive_integer "${MANAGED_CODING_AGENT_PARSER_DRAIN:-}"; then
    printf '%s\n' "$MANAGED_CODING_AGENT_PARSER_DRAIN"
  else
    printf '%s\n' '5'
  fi
}

_wait_for_managed_coding_agent_parser() {
  local parser_pid="$1" parser_drain_seconds=""

  parser_drain_seconds="$(_managed_coding_agent_parser_drain_seconds)"
  if _wait_for_background_command "$parser_pid" $(( $(date +%s) + parser_drain_seconds )); then
    wait "$parser_pid" 2>/dev/null || true
  else
    kill "$parser_pid" >/dev/null 2>&1 || true
    wait "$parser_pid" 2>/dev/null || true
  fi
}

_append_timeout_note() {
  local log_file="$1" label="$2" timeout_seconds="$3" wrapup_seconds="${4:-$(_wrapup_timeout_seconds)}"
  printf '\n[orchestrator] %s hit its %ss soft timeout. Entering a %ss wrap-up window.\n' "$label" "$timeout_seconds" "$wrapup_seconds" >> "$log_file"
}

_agent_events_file() {
  local agent_id="$1"
  printf '%s/%s_EVENTS.jsonl' "$(_agent_temp_root)" "$agent_id"
}

_agent_timeout_meta_file() {
  local agent_id="$1"
  printf '%s/%s_TIMEOUT.json' "$(_agent_temp_root)" "$agent_id"
}

_agent_session_file() {
  local agent_id="$1"
  printf '%s/%s_SESSION_ID.txt' "$(_agent_temp_root)" "$agent_id"
}

# ── Log Excerpts ──────────────────────────────────────────────────────────────
_json_arg_text_limit() {
  printf '4000\n'
}

_truncate_text_for_json_arg() {
  local text="${1:-}" limit="${2:-$(_json_arg_text_limit)}"

  [[ -n "$text" ]] || return 0
  if [[ "${#text}" -le "$limit" ]]; then
    printf '%s' "$text"
    return 0
  fi

  printf '[g8ldfish truncated text to last %s bytes]\n' "$limit"
  printf '%s' "$text" | tail -c "$limit"
}

_bounded_log_excerpt() {
  local log_file="$1" line_count="${2:-20}" byte_limit="${3:-$(_json_arg_text_limit)}"

  [[ -f "$log_file" ]] || return 0
  tail -n "$line_count" "$log_file" 2>/dev/null \
    | tail -c "$byte_limit" \
    | sed '/^[[:space:]]*$/d' \
    || true
}

_write_timeout_meta_file() {
  local meta_file="$1" steering_supported="$2" steering_attempted="$3" wrap_up_completed="$4" timed_out="$5"
  local events_file="$6" session_id="$7" harvest_source="$8" summary="$9" blocker="${10}" next_step="${11}" log_excerpt="${12}"

  summary="$(_truncate_text_for_json_arg "$summary")"
  blocker="$(_truncate_text_for_json_arg "$blocker")"
  next_step="$(_truncate_text_for_json_arg "$next_step")"
  log_excerpt="$(_truncate_text_for_json_arg "$log_excerpt")"

  jq -n \
    --argjson steering_supported "$steering_supported" \
    --argjson steering_attempted "$steering_attempted" \
    --argjson wrap_up_completed "$wrap_up_completed" \
    --argjson timed_out "$timed_out" \
    --arg events_file "$events_file" \
    --arg session_id "$session_id" \
    --arg timeout_harvest_source "$harvest_source" \
    --arg timeout_summary "$summary" \
    --arg timeout_blocker "$blocker" \
    --arg timeout_next_step "$next_step" \
    --arg timeout_log_excerpt "$log_excerpt" \
    '{
      steering_supported: $steering_supported,
      steering_attempted: $steering_attempted,
      wrap_up_completed: $wrap_up_completed,
      timed_out: $timed_out,
      events_file: (if $events_file == "" then null else $events_file end),
      session_id: (if $session_id == "" then null else $session_id end),
      timeout_harvest_source: $timeout_harvest_source,
      timeout_summary: (if $timeout_summary == "" then null else $timeout_summary end),
      timeout_blocker: (if $timeout_blocker == "" then null else $timeout_blocker end),
      timeout_next_step: (if $timeout_next_step == "" then null else $timeout_next_step end),
      timeout_log_excerpt: (if $timeout_log_excerpt == "" then null else $timeout_log_excerpt end)
    }' > "$meta_file"
}

_read_timeout_meta_file() {
  local meta_file="$1"
  if [[ -f "$meta_file" ]]; then
    cat "$meta_file"
  else
    jq -n '{
      steering_supported:false,
      steering_attempted:false,
      wrap_up_completed:false,
      timed_out:false,
      events_file:null,
      session_id:null,
      timeout_harvest_source:"none",
      timeout_summary:null,
      timeout_blocker:null,
      timeout_next_step:null,
      timeout_log_excerpt:null
    }'
  fi
}

_any_nonempty_file() {
  local file
  for file in "$@"; do
    [[ -n "$file" && -s "$file" ]] && return 0
  done
  return 1
}

# ── Process Registry ──────────────────────────────────────────────────────────
# Registered processes are what cancel/clean/retry can stop later. Keep entries
# scoped to g8ldfish runtime paths so project cancellation does not leak outward.
_process_registry_root() {
  printf '%s/runtime/processes' "$ORCHESTRATOR_ROOT"
}

_process_identity_token() {
  local pid="$1" proc_stat="" proc_rest="" start_time="" ps_start=""
  [[ "$pid" =~ ^[0-9]+$ ]] || return 1

  if [[ -r "/proc/$pid/stat" ]]; then
    IFS= read -r proc_stat < "/proc/$pid/stat" || proc_stat=""
    if [[ "$proc_stat" == *') '* ]]; then
      proc_rest="${proc_stat##*) }"
      start_time="$(printf '%s\n' "$proc_rest" | awk '{print $20}')"
      if [[ "$start_time" =~ ^[0-9]+$ ]]; then
        printf 'proc:%s\n' "$start_time"
        return 0
      fi
    fi
  fi

  ps_start="$(ps -p "$pid" -o lstart= 2>/dev/null || ps -o lstart= -p "$pid" 2>/dev/null || true)"
  ps_start="$(printf '%s\n' "$ps_start" | awk '{$1=$1; print}')"
  [[ "$ps_start" =~ [0-9]{2}:[0-9]{2}:[0-9]{2} ]] || return 1
  printf 'ps:%s\n' "$ps_start"
}

_process_identity_matches() {
  local pid="$1" expected_token="$2" current_token=""
  [[ -n "$expected_token" ]] || return 1
  current_token="$(_process_identity_token "$pid" 2>/dev/null)" || return 1
  [[ "$current_token" == "$expected_token" ]]
}

_process_identity_status() {
  local pid="$1" expected_token="${2:-}" current_token=""
  if ! [[ "$pid" =~ ^[0-9]+$ ]] || ! kill -0 "$pid" >/dev/null 2>&1; then
    printf 'not_live\n'
    return 0
  fi
  if [[ -z "$expected_token" ]]; then
    printf 'missing_identity\n'
    return 0
  fi
  if ! current_token="$(_process_identity_token "$pid" 2>/dev/null)"; then
    printf 'unverified\n'
    return 0
  fi
  if [[ "$current_token" == "$expected_token" ]]; then
    printf 'matched\n'
  else
    printf 'mismatched\n'
  fi
}

_register_launched_process() {
  local pid="$1" mode="$2" output_file="$3" command_str="$4"
  local registry_root record_file tmp_file process_identity

  [[ -n "${ORCHESTRATOR_ROOT:-}" && -n "$pid" ]] || return 0
  registry_root="$(_process_registry_root)"
  mkdir -p "$registry_root"
  record_file="$registry_root/${pid}.json"
  tmp_file="$record_file.tmp.$$"
  process_identity="$(_process_identity_token "$pid" 2>/dev/null || true)"

  jq -n \
    --arg pid "$pid" \
    --arg owner_pid "$$" \
    --arg mode "$mode" \
    --arg project_root "${PROJECT_ROOT:-}" \
    --arg config_root "${CONFIG_ROOT:-}" \
    --arg run_id "${RUN_ID:-}" \
    --arg run_dir "${RUN_DIR:-}" \
    --arg agent_id "${ORCHESTRATOR_AGENT_ID:-}" \
    --arg phase "${ORCHESTRATOR_EXECUTION_PHASE:-}" \
    --arg assigned_base_sha "${ORCHESTRATOR_ASSIGNED_BASE_SHA:-}" \
    --arg worktree "${ORCHESTRATOR_WORKTREE:-}" \
    --arg worker_branch "${ORCHESTRATOR_WORKER_BRANCH:-}" \
    --arg output_file "$output_file" \
    --arg command "$command_str" \
    --arg process_identity "$process_identity" \
    --arg started_at "$(_timestamp)" \
    '{
      pid: ($pid | tonumber),
      owner_pid: ($owner_pid | tonumber),
      mode: $mode,
      project_root: $project_root,
      config_root: $config_root,
      run_id: $run_id,
      run_dir: $run_dir,
      agent_id: $agent_id,
      phase: $phase,
      assigned_base_sha: $assigned_base_sha,
      worktree: $worktree,
      worker_branch: $worker_branch,
      output_file: $output_file,
      command: $command,
      process_identity: (if $process_identity == "" then null else $process_identity end),
      started_at: $started_at
    }' > "$tmp_file"
  mv "$tmp_file" "$record_file"
  ORCHESTRATOR_LAUNCHED_PROCESS_FILE="$record_file"
}

_unregister_launched_process() {
  local record_file="${1:-${ORCHESTRATOR_LAUNCHED_PROCESS_FILE:-}}"
  [[ -n "$record_file" ]] || return 0
  rm -f "$record_file" 2>/dev/null || true
}

_finish_launched_process_record() {
  local record_file="$1" exit_code="$2" tmp_file

  [[ -n "$record_file" && -f "$record_file" ]] || return 0
  if [[ -n "${ORCHESTRATOR_TICKET_ID:-}" && -n "${ORCHESTRATOR_WORKTREE:-}" ]]; then
    tmp_file="$record_file.tmp.$$"
    jq --arg status 'agent_exited' --arg exited_at "$(_timestamp)" --argjson exit_code "$exit_code" \
      '.process_status = $status | .exited_at = $exited_at | .exit_code = $exit_code' \
      "$record_file" > "$tmp_file"
    mv "$tmp_file" "$record_file"
  else
    _unregister_launched_process "$record_file"
  fi
}

_cleanup_completed_worker_process_records() {
  local run_id="$1" registry_root record_file

  registry_root="$(_process_registry_root)"
  [[ -d "$registry_root" ]] || return 0
  while IFS= read -r record_file; do
    [[ -f "$record_file" ]] || continue
    if jq -e --arg run_id "$run_id" \
      '(.run_id // "") == $run_id and (.process_status // "") == "agent_exited"' \
      "$record_file" >/dev/null 2>&1; then
      rm -f "$record_file"
    fi
  done < <(find "$registry_root" -maxdepth 1 -type f -name '*.json' | sort)
}

# ── Process Tree Signalling ───────────────────────────────────────────────────
_launcher_host_os_family() {
  case "$(uname -s 2>/dev/null || true)" in
    MINGW*|MSYS*|CYGWIN*) printf 'windows\n' ;;
    Darwin*) printf 'macos\n' ;;
    Linux*) printf 'linux\n' ;;
    *) printf 'posix\n' ;;
  esac
}

_child_pids_linux() {
  local pid="$1"
  ps -o pid= --ppid "$pid" 2>/dev/null | awk '{print $1}'
}

_child_pids_macos() {
  local pid="$1"
  ps -axo pid=,ppid= 2>/dev/null | awk -v target="$pid" '$2 == target { print $1 }'
}

_child_pids_windows() {
  local pid="$1"
  # Git Bash's `ps` does not support `-o ... --ppid`, but `ps -f` still
  # reports PID/PPID for MSYS child processes like foreground `sleep`.
  ps -f 2>/dev/null | awk -v target="$pid" 'NR > 1 && $3 == target { print $2 }'
}

_child_pids_posix() {
  local pid="$1"
  {
    _child_pids_linux "$pid"
    _child_pids_macos "$pid"
  } | awk 'NF && !seen[$1]++ { print $1 }'
}

_child_pids() {
  case "$(_launcher_host_os_family)" in
    windows)
      _child_pids_windows "$@"
      ;;
    macos)
      _child_pids_macos "$@"
      ;;
    linux)
      _child_pids_linux "$@"
      ;;
    *)
      _child_pids_posix "$@"
      ;;
  esac
}

_signal_pid_tree_posix_common() {
  local pid="$1"
  local signal_name="$2"
  local child_pid="" child_pids=""

  [[ -n "$pid" ]] || return 0
  child_pids="$(_child_pids "$pid" 2>/dev/null || true)"
  for child_pid in $child_pids; do
    child_pid="${child_pid//$'\r'/}"
    [[ -n "$child_pid" ]] || continue
    [[ "$child_pid" == "$pid" ]] && continue
    _signal_pid_tree "$child_pid" "$signal_name"
  done

  kill -s "$signal_name" "$pid" >/dev/null 2>&1 || true
}

_signal_pid_tree_macos() {
  _signal_pid_tree_posix_common "$@"
}

_signal_pid_tree_linux() {
  _signal_pid_tree_posix_common "$@"
}

_signal_pid_tree_posix() {
  _signal_pid_tree_posix_common "$@"
}

_signal_pid_tree_windows() {
  local pid="$1"
  local signal_name="$2"
  local child_pid="" child_pids=""

  [[ -n "$pid" ]] || return 0
  child_pids="$(_child_pids "$pid" 2>/dev/null || true)"
  for child_pid in $child_pids; do
    child_pid="${child_pid//$'\r'/}"
    [[ -n "$child_pid" ]] || continue
    [[ "$child_pid" == "$pid" ]] && continue
    _signal_pid_tree_windows "$child_pid" "$signal_name"
  done

  if command -v taskkill >/dev/null 2>&1; then
    if [[ "$signal_name" == "KILL" ]]; then
      taskkill //PID "$pid" //T //F >/dev/null 2>&1 || true
    else
      taskkill //PID "$pid" //T >/dev/null 2>&1 || true
    fi
  fi

  kill -s "$signal_name" "$pid" >/dev/null 2>&1 || true
}

_signal_pid_tree() {
  case "$(_launcher_host_os_family)" in
    windows)
      _signal_pid_tree_windows "$@"
      ;;
    macos)
      _signal_pid_tree_macos "$@"
      ;;
    linux)
      _signal_pid_tree_linux "$@"
      ;;
    *)
      _signal_pid_tree_posix "$@"
      ;;
  esac
}

# ── Background Command Helpers ────────────────────────────────────────────────
_launch_background_command() {
  local command_str="$1" output_file="$2"
  local shell_path="${BASH:-bash}"

  "$shell_path" -c "$command_str" >> "$output_file" 2>&1 &
  ORCHESTRATOR_LAUNCHED_PID="$!"
  ORCHESTRATOR_LAUNCHED_MODE='single'
  _register_launched_process "$ORCHESTRATOR_LAUNCHED_PID" "$ORCHESTRATOR_LAUNCHED_MODE" "$output_file" "$command_str"
}

_signal_background_command() {
  local pid="$1" mode="$2" signal_name="$3"
  [[ -n "$mode" ]] || true
  _signal_pid_tree "$pid" "$signal_name"
}

_wait_for_background_command() {
  local pid="$1" deadline_epoch="$2"
  while kill -0 "$pid" >/dev/null 2>&1; do
    if (( $(date +%s) >= deadline_epoch )); then
      return 1
    fi
    sleep 1
  done
  return 0
}

# ── Progress Marker Streaming ─────────────────────────────────────────────────
# Workers write structured markers to stdout; g8ldfish streams the summaries to the
# operator while preserving full logs for debugging.
_extract_progress_markers_json() {
  local log_file="$1"
  if [[ ! -f "$log_file" ]]; then
    printf '[]\n'
    return 0
  fi
  sed -n 's/^\[\[orchestrator-progress\]\] //p' "$log_file" | jq -R -s '
    split("\n")
    | map(select(length > 0) | (try fromjson catch empty))
    | map(select(type == "object"))
    | map(
        if (.type // "") == "" and ((.kind // "") != "") then
          .type = .kind
        else
          .
        end
      )
  '
}

_progress_marker_log_line() {
  local marker_json="$1" label="$2"
  local marker_type phase status summary blocker next_step

  marker_type="$(jq -r '.type // .kind // empty' <<< "$marker_json" 2>/dev/null || true)"
  phase="$(jq -r '.phase // empty' <<< "$marker_json" 2>/dev/null || true)"
  status="$(jq -r '.status // empty' <<< "$marker_json" 2>/dev/null || true)"
  summary="$(jq -r '.summary // empty' <<< "$marker_json" 2>/dev/null || true)"
  blocker="$(jq -r '.blocker // empty' <<< "$marker_json" 2>/dev/null || true)"
  next_step="$(jq -r '.next_step // empty' <<< "$marker_json" 2>/dev/null || true)"

  [[ -n "$marker_type" && -n "$phase" && -n "$status" ]] || return 0
  [[ -n "$summary$blocker$next_step" ]] || return 0
  _run_logf '%s progress%s%s: %s%s%s' \
    "$label" \
    "$(if [[ -n "$phase" ]]; then printf ' [%s' "$phase"; fi)" \
    "$(if [[ -n "$phase$status" ]]; then if [[ -n "$phase" && -n "$status" ]]; then printf '/%s]' "$status"; elif [[ -n "$phase" ]]; then printf ']'; else printf ' [%s]' "$status"; fi; fi)" \
    "${summary:-working}" \
    "$(if [[ -n "$blocker" ]]; then printf ' | blocker: %s' "$blocker"; fi)" \
    "$(if [[ -n "$next_step" ]]; then printf ' | next: %s' "$next_step"; fi)"
}

_start_progress_log_stream() {
  local log_file="$1" label="$2"
  local stop_file

  ORCHESTRATOR_PROGRESS_STREAM_PID=''
  ORCHESTRATOR_PROGRESS_STREAM_STOP_FILE=''
  [[ "${ORCHESTRATOR_QUIET:-false}" == "true" ]] && return 0
  touch "$log_file"
  stop_file="$(mktemp "$(_agent_temp_root)/progress-stream.XXXXXX.stop")"
  rm -f "$stop_file"
  (
    local next_line=1 end_line line marker_json
    while [[ ! -f "$stop_file" ]]; do
      end_line="$(wc -l < "$log_file" 2>/dev/null | tr -d '[:space:]')"
      if [[ "$end_line" =~ ^[0-9]+$ && "$end_line" -ge "$next_line" ]]; then
        while IFS= read -r line || [[ -n "$line" ]]; do
          case "$line" in
            '[[orchestrator-progress]] '*)
              marker_json="${line#'[[orchestrator-progress]] '}"
              if jq -e . >/dev/null 2>&1 <<< "$marker_json"; then
                _progress_marker_log_line "$marker_json" "$label"
              fi
              ;;
          esac
        done < <(sed -n "${next_line},${end_line}p" "$log_file")
        next_line=$((end_line + 1))
      fi
      sleep 1
    done
  ) &
  ORCHESTRATOR_PROGRESS_STREAM_PID="$!"
  ORCHESTRATOR_PROGRESS_STREAM_STOP_FILE="$stop_file"
}

_stop_progress_log_stream() {
  local pid="${1:-}" stop_file="${2:-}"
  [[ -n "$pid" ]] || return 0
  [[ -n "$stop_file" ]] && : > "$stop_file"
  kill "$pid" 2>/dev/null || true
  wait "$pid" 2>/dev/null || true
  [[ -n "$stop_file" ]] && rm -f "$stop_file"
}

# ── Coding-Agent Event Rendering ──────────────────────────────────────────────
_extract_session_id_from_json_line() {
  local line="$1"
  local session_id=""

  if jq -e . >/dev/null 2>&1 <<< "$line"; then
    session_id="$(jq -r '
      first(
        .. | (
          .session_id? //
          .conversation_id? //
          .thread_id?
        ) | strings
      ) // empty
    ' <<< "$line" 2>/dev/null)"
  fi

  if [[ -z "$session_id" ]]; then
    session_id="$(grep -oE '[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}' <<< "$line" | head -n 1 || true)"
  fi

  printf '%s\n' "$session_id"
}

_render_coding_agent_event_line() {
  local line="$1"
  local rendered

  if ! jq -e . >/dev/null 2>&1 <<< "$line"; then
    printf '%s\n' "$line"
    return 0
  fi

  rendered="$(jq -r '
    [
      .payload.message?,
      .payload.text?,
      .item.text?,
      .message?,
      .text?,
      (.message.content[]?.text?),
      (.message.content[]?.output_text?),
      (.payload.content[]?.text?),
      (.payload.content[]?.output_text?),
      (.payload.output?),
      .result?,
      (.payload.name? | if . == null or . == "" then empty else "[coding-agent] function: " + . end)
    ]
    | map(select(type == "string" and length > 0))
    | .[0] // empty
  ' <<< "$line" 2>/dev/null)"

  if [[ -n "$rendered" ]]; then
    printf '%s\n' "$rendered"
  else
    printf '[coding-agent-json] %s\n' "$line"
  fi
}

# ── Adapter Capability Discovery ──────────────────────────────────────────────
_resolved_coding_agent_command() {
  local runner_file="${1:-${SELECTED_CODING_AGENT_RUNNER_FILE:-}}"

  if [[ -z "$runner_file" ]]; then
    printf '\n'
    return 0
  fi

  printf '%q\n' "$runner_file"
}

_launcher_self_test_enabled() {
  case "$(printf '%s' "${ORCHESTRATOR_LAUNCHER_SELF_TEST_ENABLED:-0}" | tr '[:upper:]' '[:lower:]')" in
    1|true|yes|on|enabled)
      return 0
      ;;
    *)
      return 1
      ;;
  esac
}

_launcher_capabilities_json() {

  local cmd="$1"
  local output="" shell_path="${BASH:-bash}"

  _launcher_self_test_enabled || return 1

  output="$(ORCHESTRATOR_LAUNCHER_SELF_TEST=1 "$shell_path" -c "$cmd" 2>/dev/null)" || return 1
  if ! printf '%s\n' "$output" | jq -e '
    type == "object"
    and ((.managed // false) | type == "boolean")
    and ((.json_stream // false) | type == "boolean")
    and ((.session_resume // false) | type == "boolean")
  ' > /dev/null 2>&1; then
    return 1
  fi

  printf '%s\n' "$output" | jq -c '.'
}

_final_review_adapter_capabilities_json() (
  local output shell_path

  _load_orchestrator_coding_agent
  shell_path="${BASH:-bash}"
  output="$(ORCHESTRATOR_LAUNCHER_SELF_TEST=1 "$shell_path" "$SELECTED_CODING_AGENT_RUNNER_FILE" 2>/dev/null)" || return 1
  printf '%s\n' "$output" | jq -ce '
    select(
      type == "object"
      and (.read_only_containment == true)
      and ((.read_only_containment_kind // "") | type == "string" and length > 0 and . != "none")
    )
  '
)

# ── Managed Coding-Agent Commands ─────────────────────────────────────────────
_build_managed_coding_agent_command() {
  local cmd="$1"
  local capabilities_json=""

  capabilities_json="$(_launcher_capabilities_json "$cmd")" || return 1
  if [[ "$(printf '%s\n' "$capabilities_json" | jq -r '.managed // false')" != 'true' ]]; then
    return 1
  fi
  if [[ "$(printf '%s\n' "$capabilities_json" | jq -r '.json_stream // false')" != 'true' ]]; then
    return 1
  fi

  printf '%s\n' "$cmd"
}

_managed_coding_agent_supported() {
  local cmd="$1"
  _build_managed_coding_agent_command "$cmd" >/dev/null 2>&1
}

_build_managed_coding_agent_resume_command() {
  local cmd="$1" session_id="$2"
  local capabilities_json=""

  capabilities_json="$(_launcher_capabilities_json "$cmd")" || return 1
  if [[ "$(printf '%s\n' "$capabilities_json" | jq -r '.managed // false')" != 'true' ]]; then
    return 1
  fi
  if [[ "$(printf '%s\n' "$capabilities_json" | jq -r '.session_resume // false')" != 'true' ]]; then
    return 1
  fi

  printf 'ORCHESTRATOR_CODING_AGENT_RESUME_SESSION_ID=%q %s\n' "$session_id" "$cmd"
}

# ── Timeout Wrap-Up Prompting ─────────────────────────────────────────────────
# Managed agents can be resumed after timeout to write the required completion
# report and salvage retry context. Generic launchers fall back to log harvest.
_wrapup_prompt_for_phase() {
  local phase="$1" primary_report_file="${2:-}" secondary_report_file="${3:-}"
  local prompt_asset

  case "$phase" in
    implement)    prompt_asset='prompts/worker/WRAP_UP_IMPLEMENT.md' ;;
    verify)       prompt_asset='prompts/worker/WRAP_UP_VERIFY.md' ;;
    synthesize)   prompt_asset='prompts/worker/WRAP_UP_SYNTHESIZE.md' ;;
    reevaluate)   prompt_asset='prompts/worker/WRAP_UP_REEVALUATE.md' ;;
    recover)      prompt_asset='prompts/worker/WRAP_UP_RECOVER.md' ;;
    *)            prompt_asset='prompts/worker/WRAP_UP_VERIFY.md' ;;
  esac

  _prompt_render_file_with_replacements "$prompt_asset" \
    '__PHASE__' "$phase" \
    '__PRIMARY_REPORT_FILE__' "$primary_report_file" \
    '__SECONDARY_REPORT_FILE__' "$secondary_report_file"
}

_harvest_timeout_context() {
  local phase="$1" log_file="$2" primary_report_file="${3:-}" secondary_report_file="${4:-}"
  local markers_json marker_count source summary blocker next_step wrap_up_completed log_excerpt

  markers_json="$(_extract_progress_markers_json "$log_file")"
  marker_count="$(printf '%s\n' "$markers_json" | jq 'length')"
  summary="$(printf '%s\n' "$markers_json" | jq -r '[.[] | select((.summary // "") != "")] | last.summary // empty')"
  blocker="$(printf '%s\n' "$markers_json" | jq -r '
    (
      [.[] | select((.type // .kind // "") == "blocker" and (.blocker // "") != "")] | last.blocker
    ) // (
      [.[] | select((.blocker // "") != "")] | last.blocker
    ) // empty
  ')"
  next_step="$(printf '%s\n' "$markers_json" | jq -r '[.[] | select((.next_step // "") != "")] | last.next_step // empty')"
  wrap_up_completed="$(printf '%s\n' "$markers_json" | jq -r 'any(.[]; (.type // .kind // "") == "wrap_up" or (.status // "") == "stopping" or (.status // "") == "wrapping_up")')"
  summary="$(_truncate_text_for_json_arg "$summary")"
  blocker="$(_truncate_text_for_json_arg "$blocker")"
  next_step="$(_truncate_text_for_json_arg "$next_step")"
  log_excerpt="$(_bounded_log_excerpt "$log_file" 20)"

  if _any_nonempty_file "$primary_report_file" "$secondary_report_file"; then
    source='worker_files'
    wrap_up_completed='true'
  elif (( marker_count > 0 )); then
    source='markers'
  elif [[ -n "${log_excerpt//[[:space:]]/}" ]]; then
    source='log_tail'
  else
    source='none'
  fi

  if [[ -n "$primary_report_file" && ! -s "$primary_report_file" && "$source" != 'none' ]]; then
    {
      printf -- '- Timeout during `%s`.\n' "$phase"
      if [[ -n "$summary" ]]; then
        printf -- '- Last reported summary: %s\n' "$summary"
      fi
      if [[ -n "$blocker" ]]; then
        printf -- '- Reported blocker: %s\n' "$blocker"
      fi
      if [[ -n "$next_step" ]]; then
        printf -- '- Suggested next step: %s\n' "$next_step"
      fi
      if [[ "$source" == 'log_tail' ]]; then
        printf -- '- No structured progress markers were captured before timeout.\n'
      fi
      if [[ -n "${log_excerpt//[[:space:]]/}" ]]; then
        printf '\nRecent log tail:\n\n```\n%s\n```\n' "$log_excerpt"
      fi
    } > "$primary_report_file"
  fi

  jq -n \
    --arg timeout_harvest_source "$source" \
    --arg timeout_summary "$summary" \
    --arg timeout_blocker "$blocker" \
    --arg timeout_next_step "$next_step" \
    --arg timeout_log_excerpt "$log_excerpt" \
    --argjson wrap_up_completed "$wrap_up_completed" \
    '{
      timeout_harvest_source:$timeout_harvest_source,
      timeout_summary:(if $timeout_summary == "" then null else $timeout_summary end),
      timeout_blocker:(if $timeout_blocker == "" then null else $timeout_blocker end),
      timeout_next_step:(if $timeout_next_step == "" then null else $timeout_next_step end),
      timeout_log_excerpt:(if $timeout_log_excerpt == "" then null else $timeout_log_excerpt end),
      wrap_up_completed:$wrap_up_completed
    }'
}

# ── Worker Timeout Sizing ─────────────────────────────────────────────────────
_worker_timeout_fail_buffer_seconds() {
  if _timeout_is_positive_integer "${WORKER_TIMEOUT_FAIL_BUFFER:-}"; then
    printf '%s\n' "$WORKER_TIMEOUT_FAIL_BUFFER"
  else
    printf '300\n'
  fi
}

_ticket_worker_timeout_retry_count() {
  local previous_result_file="${1:-}" previous_reason="" previous_count=""

  if [[ -z "$previous_result_file" || ! -f "$previous_result_file" ]]; then
    printf '0\n'
    return 0
  fi

  previous_reason="$(jq -r '.reason // empty' "$previous_result_file" 2>/dev/null || true)"
  if [[ "$previous_reason" != 'agent_timed_out' ]]; then
    printf '0\n'
    return 0
  fi

  previous_count="$(jq -r '.evidence.worker_timeout_retry_count // 0' "$previous_result_file" 2>/dev/null || printf '0')"
  [[ "$previous_count" =~ ^[0-9]+$ ]] || previous_count=0
  previous_count=$((previous_count + 1))
  printf '%s\n' "$previous_count"
}

_ticket_worker_base_timeout_seconds() {
  local ticket_file="$1"
  local size

  size="$(jq -r '.size // "M"' "$ticket_file" | tr '[:lower:]' '[:upper:]')"
  case "$size" in
    XS) printf '%s\n' "${WORKER_TIMEOUT_XS:-300}" ;;
    S) printf '%s\n' "${WORKER_TIMEOUT_S:-600}" ;;
    L) printf '%s\n' "${WORKER_TIMEOUT_L:-1800}" ;;
    XL) printf '%s\n' "${WORKER_TIMEOUT_XL:-2700}" ;;
    *) printf '%s\n' "${WORKER_TIMEOUT_M:-1200}" ;;
  esac
}

_ticket_worker_timeout_seconds() {
  local ticket_file="$1" previous_result_file="${2:-}"
  local base_timeout buffer retry_count

  base_timeout="$(_ticket_worker_base_timeout_seconds "$ticket_file")"
  buffer="$(_worker_timeout_fail_buffer_seconds)"
  retry_count="$(_ticket_worker_timeout_retry_count "$previous_result_file")"
  printf '%s\n' "$((base_timeout + (buffer * retry_count)))"
}

# ── Agent Command Execution ───────────────────────────────────────────────────
_run_managed_coding_agent_stream() {
  local command_str="$1" events_file="$2" log_file="$3" session_file="$4" timeout_seconds="$5" label="$6"
  local stream_dir stream_file parser_pid command_pid command_mode command_record_file deadline rc session_id

  stream_dir="$(mktemp -d "$(_agent_temp_root)/coding-agent-stream.XXXXXX")"
  stream_file="$stream_dir/events.fifo"
  mkfifo "$stream_file"

  {
    while IFS= read -r line || [[ -n "$line" ]]; do
      printf '%s\n' "$line" >> "$events_file"
      if [[ ! -s "$session_file" ]]; then
        session_id="$(_extract_session_id_from_json_line "$line")"
        if [[ -n "$session_id" ]]; then
          printf '%s\n' "$session_id" > "$session_file"
        fi
      fi
      _render_coding_agent_event_line "$line" >> "$log_file"
    done < "$stream_file"
  } &
  parser_pid=$!

  _launch_background_command "$command_str" "$stream_file"
  command_pid="${ORCHESTRATOR_LAUNCHED_PID:-}"
  command_mode="${ORCHESTRATOR_LAUNCHED_MODE:-single}"
  command_record_file="${ORCHESTRATOR_LAUNCHED_PROCESS_FILE:-}"

  deadline=$(( $(date +%s) + timeout_seconds ))
  if _wait_for_background_command "$command_pid" "$deadline"; then
    wait "$command_pid"
    rc=$?
    _finish_launched_process_record "$command_record_file" "$rc"
    _wait_for_managed_coding_agent_parser "$parser_pid"
    rm -rf "$stream_dir"
    return "$rc"
  fi

  _append_timeout_note "$log_file" "$label" "$timeout_seconds"
  _signal_background_command "$command_pid" "$command_mode" INT
  _wait_for_background_command "$command_pid" $(( $(date +%s) + 5 )) || _signal_background_command "$command_pid" "$command_mode" TERM
  _wait_for_background_command "$command_pid" $(( $(date +%s) + 5 )) || _signal_background_command "$command_pid" "$command_mode" KILL
  wait "$command_pid" 2>/dev/null || true
  _finish_launched_process_record "$command_record_file" 124
  wait "$parser_pid" 2>/dev/null || true
  rm -rf "$stream_dir"
  return 124
}

_run_managed_coding_agent_command() {
  local resolved_command="$1" soft_timeout_seconds="$2" log_file="$3" agent_id="$4" phase="$5" primary_report_file="${6:-}" secondary_report_file="${7:-}" label="$8" meta_file="$9"
  local events_file session_file command_str resume_command wrapup_prompt wrapup_timeout_seconds
  local steering_attempted wrap_up_completed timed_out harvest_json session_id rc wrapup_rc
  local harvest_source timeout_summary timeout_blocker timeout_next_step timeout_log_excerpt
  local progress_stream_pid='' progress_stream_stop_file=''
  local had_errexit=0

  events_file="$(_agent_events_file "$agent_id")"
  session_file="$(_agent_session_file "$agent_id")"
  wrapup_timeout_seconds="$(_wrapup_timeout_seconds)"
  steering_attempted='false'
  wrap_up_completed='false'
  timed_out='false'
  : > "$events_file"
  : > "$log_file"
  rm -f "$session_file"
  _start_progress_log_stream "$log_file" "$label"
  progress_stream_pid="${ORCHESTRATOR_PROGRESS_STREAM_PID:-}"
  progress_stream_stop_file="${ORCHESTRATOR_PROGRESS_STREAM_STOP_FILE:-}"
  _activity_start "$label is thinking..."
  _activity_install_traps

  command_str="$(_build_managed_coding_agent_command "$resolved_command")"
  if [[ "$-" == *e* ]]; then
    had_errexit=1
    set +e
  fi
  _run_managed_coding_agent_stream "$command_str" "$events_file" "$log_file" "$session_file" "$soft_timeout_seconds" "$label"
  rc=$?
  if [[ "$had_errexit" -eq 1 ]]; then
    set -e
  fi
  _activity_restore_traps

  if [[ "$rc" -eq 124 ]]; then
    timed_out='true'
    if [[ -s "$session_file" ]]; then
      session_id="$(sed -n '1p' "$session_file")"
    elif [[ -s "$events_file" ]]; then
      session_id="$(_extract_session_id_from_json_line "$(sed -n '1,120p' "$events_file")")"
    fi

    if [[ -n "$session_id" ]]; then
      steering_attempted='true'
      resume_command="$(_build_managed_coding_agent_resume_command "$resolved_command" "$session_id")"
      wrapup_prompt="$(_wrapup_prompt_for_phase "$phase" "$primary_report_file" "$secondary_report_file")"
      if printf '%s\n' "$wrapup_prompt" | _timeout_wrap "$wrapup_timeout_seconds" "${BASH:-bash}" -c "$resume_command" >> "$events_file" 2>&1; then
        while IFS= read -r line || [[ -n "$line" ]]; do
          _render_coding_agent_event_line "$line" >> "$log_file"
        done < <(tail -n 200 "$events_file")
        wrapup_rc=0
      else
        wrapup_rc=$?
      fi
      if [[ "$wrapup_rc" -eq 0 ]]; then
        wrap_up_completed='true'
      fi
    fi

    harvest_json="$(_harvest_timeout_context "$phase" "$log_file" "$primary_report_file" "$secondary_report_file")"
    harvest_source="$(printf '%s\n' "$harvest_json" | jq -r '.timeout_harvest_source')"
    timeout_summary="$(printf '%s\n' "$harvest_json" | jq -r '.timeout_summary // empty')"
    timeout_blocker="$(printf '%s\n' "$harvest_json" | jq -r '.timeout_blocker // empty')"
    timeout_next_step="$(printf '%s\n' "$harvest_json" | jq -r '.timeout_next_step // empty')"
    timeout_log_excerpt="$(printf '%s\n' "$harvest_json" | jq -r '.timeout_log_excerpt // empty')"
    if [[ "$(printf '%s\n' "$harvest_json" | jq -r '.wrap_up_completed')" == 'true' ]]; then
      wrap_up_completed='true'
    fi
  else
    harvest_source='none'
    timeout_summary=''
    timeout_blocker=''
    timeout_next_step=''
    timeout_log_excerpt=''
    session_id="$(sed -n '1p' "$session_file" 2>/dev/null || true)"
  fi

  _stop_progress_log_stream "$progress_stream_pid" "$progress_stream_stop_file"
  _write_timeout_meta_file "$meta_file" true "$steering_attempted" "$wrap_up_completed" "$timed_out" "$events_file" "${session_id:-}" "${harvest_source:-none}" "${timeout_summary:-}" "${timeout_blocker:-}" "${timeout_next_step:-}" "${timeout_log_excerpt:-}"
  return "$rc"
}

_run_generic_agent_command() {
  local resolved_command="$1" soft_timeout_seconds="$2" log_file="$3" agent_id="$4" phase="$5" primary_report_file="${6:-}" secondary_report_file="${7:-}" label="$8" meta_file="$9"
  local command_pid command_mode command_record_file deadline wrapup_timeout_seconds harvest_json rc
  local wrap_up_completed timed_out harvest_source timeout_summary timeout_blocker timeout_next_step timeout_log_excerpt
  local progress_stream_pid='' progress_stream_stop_file=''

  wrapup_timeout_seconds="$(_wrapup_timeout_seconds)"
  wrap_up_completed='false'
  timed_out='false'
  : > "$log_file"
  _start_progress_log_stream "$log_file" "$label"
  progress_stream_pid="${ORCHESTRATOR_PROGRESS_STREAM_PID:-}"
  progress_stream_stop_file="${ORCHESTRATOR_PROGRESS_STREAM_STOP_FILE:-}"
  _activity_start "$label is thinking..."
  _activity_install_traps

  _launch_background_command "$resolved_command" "$log_file"
  command_pid="${ORCHESTRATOR_LAUNCHED_PID:-}"
  command_mode="${ORCHESTRATOR_LAUNCHED_MODE:-single}"
  command_record_file="${ORCHESTRATOR_LAUNCHED_PROCESS_FILE:-}"

  deadline=$(( $(date +%s) + soft_timeout_seconds ))
  if _wait_for_background_command "$command_pid" "$deadline"; then
    wait "$command_pid"
    rc=$?
    _finish_launched_process_record "$command_record_file" "$rc"
    _activity_restore_traps
    _stop_progress_log_stream "$progress_stream_pid" "$progress_stream_stop_file"
    _write_timeout_meta_file "$meta_file" false false false false '' '' 'none' '' '' '' ''
    return "$rc"
  fi

  timed_out='true'
  _activity_restore_traps
  _append_timeout_note "$log_file" "$label" "$soft_timeout_seconds" "$wrapup_timeout_seconds"
  _signal_background_command "$command_pid" "$command_mode" TERM
  if _wait_for_background_command "$command_pid" $(( $(date +%s) + wrapup_timeout_seconds )); then
    wait "$command_pid" 2>/dev/null || true
  else
    _signal_background_command "$command_pid" "$command_mode" KILL
    wait "$command_pid" 2>/dev/null || true
  fi
  _finish_launched_process_record "$command_record_file" 124

  harvest_json="$(_harvest_timeout_context "$phase" "$log_file" "$primary_report_file" "$secondary_report_file")"
  harvest_source="$(printf '%s\n' "$harvest_json" | jq -r '.timeout_harvest_source')"
  timeout_summary="$(printf '%s\n' "$harvest_json" | jq -r '.timeout_summary // empty')"
  timeout_blocker="$(printf '%s\n' "$harvest_json" | jq -r '.timeout_blocker // empty')"
  timeout_next_step="$(printf '%s\n' "$harvest_json" | jq -r '.timeout_next_step // empty')"
  timeout_log_excerpt="$(printf '%s\n' "$harvest_json" | jq -r '.timeout_log_excerpt // empty')"
  if [[ "$(printf '%s\n' "$harvest_json" | jq -r '.wrap_up_completed')" == 'true' ]]; then
    wrap_up_completed='true'
  fi

  _write_timeout_meta_file "$meta_file" false false "$wrap_up_completed" "$timed_out" '' '' "$harvest_source" "$timeout_summary" "$timeout_blocker" "$timeout_next_step" "$timeout_log_excerpt"
  _stop_progress_log_stream "$progress_stream_pid" "$progress_stream_stop_file"
  return 124
}

_run_ai_agent_command() {
  local soft_timeout_seconds="$1" log_file="$2" agent_id="$3" phase="$4" primary_report_file="${5:-}" secondary_report_file="${6:-}" label="$7"
  local meta_file resolved_command

  meta_file="$(_agent_timeout_meta_file "$agent_id")"
  mkdir -p "$(_agent_temp_root)"
  resolved_command="$(_resolved_coding_agent_command)"

  if _managed_coding_agent_supported "$resolved_command"; then
    _run_managed_coding_agent_command "$resolved_command" "$soft_timeout_seconds" "$log_file" "$agent_id" "$phase" "$primary_report_file" "$secondary_report_file" "$label" "$meta_file"
    return $?
  fi

  _run_generic_agent_command "$resolved_command" "$soft_timeout_seconds" "$log_file" "$agent_id" "$phase" "$primary_report_file" "$secondary_report_file" "$label" "$meta_file"
}

_run_ai_agent_command_cleaning_integration_worktree() {
  local worktree="$1" soft_timeout_seconds="$2" log_file="$3" agent_id="$4" phase="$5" primary_report_file="${6:-}" secondary_report_file="${7:-}" label="$8"
  local rc=0 cleanup_worktree='false' mutation_detected='false'

  case "$worktree" in
    "$ORCHESTRATOR_ROOT"/worktrees/*/integration)
      cleanup_worktree='true'
      ;;
  esac

  if [[ "$cleanup_worktree" == 'true' ]] && ! _git_worktree_is_clean "$worktree"; then
    printf 'Error: %s requires a clean integration worktree; existing changes were preserved.\n' "$label" >> "$log_file"
    return 87
  fi

  if _run_ai_agent_command "$soft_timeout_seconds" "$log_file" "$agent_id" "$phase" "$primary_report_file" "$secondary_report_file" "$label"; then
    rc=0
  else
    rc=$?
  fi
  if [[ "$cleanup_worktree" == 'true' && ( -d "$worktree/.git" || -f "$worktree/.git" ) ]] && ! _git_worktree_is_clean "$worktree"; then
    mutation_detected='true'
    if ! git -C "$worktree" reset --hard HEAD > /dev/null 2>&1 \
      || ! git -C "$worktree" clean -fd > /dev/null 2>&1 \
      || ! _git_worktree_is_clean "$worktree"; then
      printf 'Error: %s modified the integration worktree and Goldfish could not restore the exact reviewed commit.\n' "$label" >> "$log_file"
      return 88
    fi
  fi
  if [[ "$mutation_detected" == 'true' ]]; then
    printf 'Error: %s modified the integration worktree; its result was rejected and the owned worktree was restored.\n' "$label" >> "$log_file"
    return 86
  fi
  return "$rc"
}

# ── Phase Launchers ───────────────────────────────────────────────────────────
_run_worker_agent() {
  local worktree="$1" ticket_file="$2" prompt_file="$3" log_file="$4" agent_id="$5" agent_changelog_file="$6" agent_lessons_file="$7" completion_report_file="$8"
  local attempt="${9:-1}" retry_mode="${10:-fresh}" execution_phase="${11:-implement}"
  local previous_result_file="${12:-}"
  local ticket_id ticket_title ticket_scratchpad_dir timeout_seconds bootstrap_context_json request_dir temp_root execution_mode

  ticket_id=$(_jq_text '.id' "$ticket_file")
  ticket_title=$(_jq_text '.title' "$ticket_file")
  ticket_scratchpad_dir="$(_ticket_scratchpad_dir "$ticket_id")"
  timeout_seconds="$(_ticket_worker_timeout_seconds "$ticket_file" "$previous_result_file")"
  bootstrap_context_json="$(_bootstrap_worker_context_json "$worktree" "$ticket_id" "$attempt")"
  request_dir="$(printf '%s\n' "$bootstrap_context_json" | jq -r '.request_dir // empty')"
  temp_root="$(printf '%s\n' "$bootstrap_context_json" | jq -r '.temp_root // empty')"
  execution_mode="$(printf '%s\n' "$bootstrap_context_json" | jq -r '.execution_mode // "approval-aware"')"

  [[ -n "${CODING_AGENT_DEFAULT:-}" ]] || _error 'Set CODING_AGENT_DEFAULT in .g8ldfish/config.env to execute workers.'
  mkdir -p "$ticket_scratchpad_dir"

  (
    _load_coding_agent_for_ticket "$ticket_file"
    export ORCHESTRATOR_PROJECT_ROOT="$PROJECT_ROOT"
    export ORCHESTRATOR_CONFIG_ROOT="$CONFIG_ROOT"
    export ORCHESTRATOR_RUN_ID="$RUN_ID"
    export ORCHESTRATOR_RUN_DIR="$RUN_DIR"
    export ORCHESTRATOR_RUN_STATE_FILE="$(_run_state_file)"
    export ORCHESTRATOR_SCRATCHPAD_DIR="$(_run_scratchpad_dir)"
    export ORCHESTRATOR_TICKET_SCRATCHPAD_DIR="$ticket_scratchpad_dir"
    export ORCHESTRATOR_SYNTHESIS_FILE="$(_run_synthesis_file)"
    export ORCHESTRATOR_WORKTREE="$worktree"
    export ORCHESTRATOR_WORKER_BRANCH
    ORCHESTRATOR_WORKER_BRANCH="$(git -C "$worktree" branch --show-current)"
    export ORCHESTRATOR_TICKET_JSON="$ticket_file"
    export ORCHESTRATOR_TICKET_ID="$ticket_id"
    export ORCHESTRATOR_TICKET_TITLE="$ticket_title"
    export ORCHESTRATOR_PROMPT_FILE="$prompt_file"
    export ORCHESTRATOR_AGENT_ID="$agent_id"
    export ORCHESTRATOR_CODING_AGENT ORCHESTRATOR_CODING_AGENT_MODEL
    export ORCHESTRATOR_AGENT_CHANGELOG_FILE="$agent_changelog_file"
    export ORCHESTRATOR_AGENT_LESSONS_FILE="$agent_lessons_file"
    export ORCHESTRATOR_COMPLETION_REPORT_FILE="$completion_report_file"
    export ORCHESTRATOR_PROJECT_CONTEXT_FILE="$(_shared_project_context_current_file)"
    export ORCHESTRATOR_PROJECT_CONTEXT_METADATA_FILE="$(_shared_project_context_metadata_file)"
    export ORCHESTRATOR_SPEC_FILE="$(_shared_spec_file)"
    export ORCHESTRATOR_SHARED_CHANGELOG_FILE="$(_shared_changelog_file)"
    export ORCHESTRATOR_SHARED_LESSONS_FILE="$(_shared_lessons_file)"
    export ORCHESTRATOR_RESEARCH_CONTEXT_FILE="$(_shared_research_file)"
    export ORCHESTRATOR_ADAPTER="$ADAPTER"
    export ORCHESTRATOR_ADAPTER_GUIDE_FILE="${SELECTED_ADAPTER_GUIDE_FILE:-}"
    export ORCHESTRATOR_ADAPTER_CONFIG_TEMPLATE="${SELECTED_ADAPTER_CONFIG_TEMPLATE:-}"
    export ORCHESTRATOR_ADAPTER_RUNTIME_CONFIG_FILE="${SELECTED_ADAPTER_RUNTIME_CONFIG_FILE:-}"
    export ORCHESTRATOR_EXECUTION_PHASE="$execution_phase"
    export ORCHESTRATOR_ATTEMPT="$attempt"
    export ORCHESTRATOR_RETRY_MODE="$retry_mode"
    export ORCHESTRATOR_TIMEOUT="$timeout_seconds"
    export ORCHESTRATOR_REQUESTS_DIR="$request_dir"
    export ORCHESTRATOR_ACTIVE_POLICY_MODE="$execution_mode"
    export ORCHESTRATOR_TEMP_ROOT="$temp_root"
    export ORCHESTRATOR_RUNTIME_LOCK_DIR="$(_runtime_lock_root)"
    _export_git_safe_directories "$PROJECT_ROOT" "$worktree" "${RUN_DIR:-}" "$ORCHESTRATOR_DIR"
    while IFS='=' read -r key value; do
      [[ -n "$key" ]] || continue
      export "$key=$value"
    done < <(_adapter_operation_worker_context_env_lines)
    if [[ -n "$temp_root" ]]; then
      export TMPDIR="$temp_root"
      export TMP="$temp_root"
      export TEMP="$temp_root"
      mkdir -p "$temp_root/gradle-home" "$temp_root/android-home"
      export GRADLE_USER_HOME="$temp_root/gradle-home"
      export ANDROID_USER_HOME="$temp_root/android-home"
    fi
    cd "$worktree"
    _run_ai_agent_command "$timeout_seconds" "$log_file" "$agent_id" "$execution_phase" "$agent_lessons_file" "$agent_changelog_file" "Worker ticket $ticket_id"
  )
}

_run_synthesis_agent() {
  local worktree="$1" ticket_file="$2" prompt_file="$3" log_file="$4" agent_id="$5" synthesis_file="$6"
  local ticket_id ticket_title

  ticket_id=$(_jq_text '.id' "$ticket_file")
  ticket_title=$(_jq_text '.title' "$ticket_file")

  [[ -n "${CODING_AGENT_DEFAULT:-}" ]] || _error 'Set CODING_AGENT_DEFAULT in .g8ldfish/config.env to execute workers.'
  mkdir -p "$(_run_scratchpad_dir)"

  (
    _load_coding_agent_for_ticket "$ticket_file"
    export ORCHESTRATOR_PROJECT_ROOT="$PROJECT_ROOT"
    export ORCHESTRATOR_CONFIG_ROOT="$CONFIG_ROOT"
    export ORCHESTRATOR_RUN_ID="$RUN_ID"
    export ORCHESTRATOR_RUN_DIR="$RUN_DIR"
    export ORCHESTRATOR_RUN_STATE_FILE="$(_run_state_file)"
    export ORCHESTRATOR_SCRATCHPAD_DIR="$(_run_scratchpad_dir)"
    export ORCHESTRATOR_SYNTHESIS_FILE="$synthesis_file"
    export ORCHESTRATOR_SPEC_FILE="$(_shared_spec_file)"
    export ORCHESTRATOR_WORKTREE="$worktree"
    export ORCHESTRATOR_TICKET_JSON="$ticket_file"
    export ORCHESTRATOR_TICKET_ID="$ticket_id"
    export ORCHESTRATOR_TICKET_TITLE="$ticket_title"
    export ORCHESTRATOR_PROMPT_FILE="$prompt_file"
    export ORCHESTRATOR_AGENT_ID="$agent_id"
    export ORCHESTRATOR_CODING_AGENT ORCHESTRATOR_CODING_AGENT_MODEL
    export ORCHESTRATOR_EXECUTION_PHASE="synthesize"
    export ORCHESTRATOR_TIMEOUT="${SYNTHESIS_TIMEOUT:-300}"
    cd "$worktree"
    _run_ai_agent_command_cleaning_integration_worktree "$worktree" "${SYNTHESIS_TIMEOUT:-300}" "$log_file" "$agent_id" 'synthesize' "$synthesis_file" '' 'Synthesis worker'
  )
}

_run_verifier_agent() {
  local worktree="$1" ticket_file="$2" prompt_file="$3" log_file="$4" agent_id="$5" verify_report_file="$6" attempt="${7:-1}"
  local ticket_id ticket_title timeout_seconds verifier_temp_root

  ticket_id=$(_jq_text '.id' "$ticket_file")
  ticket_title=$(_jq_text '.title' "$ticket_file")
  timeout_seconds="$(_ticket_worker_timeout_seconds "$ticket_file")"
  verifier_temp_root="$(_bootstrap_temp_root "$ticket_id")/verify-attempt-${attempt}"

  [[ -n "${CODING_AGENT_DEFAULT:-}" ]] || _error 'Set CODING_AGENT_DEFAULT in .g8ldfish/config.env to execute workers.'

  (
    _load_coding_agent_for_ticket "$ticket_file"
    export ORCHESTRATOR_PROJECT_ROOT="$PROJECT_ROOT"
    export ORCHESTRATOR_CONFIG_ROOT="$CONFIG_ROOT"
    export ORCHESTRATOR_RUN_ID="$RUN_ID"
    export ORCHESTRATOR_RUN_DIR="$RUN_DIR"
    export ORCHESTRATOR_RUN_STATE_FILE="$(_run_state_file)"
    export ORCHESTRATOR_SCRATCHPAD_DIR="$(_run_scratchpad_dir)"
    export ORCHESTRATOR_SYNTHESIS_FILE="$(_run_synthesis_file)"
    export ORCHESTRATOR_SPEC_FILE="$(_shared_spec_file)"
    export ORCHESTRATOR_WORKTREE="$worktree"
    export ORCHESTRATOR_TICKET_JSON="$ticket_file"
    export ORCHESTRATOR_TICKET_ID="$ticket_id"
    export ORCHESTRATOR_TICKET_TITLE="$ticket_title"
    export ORCHESTRATOR_PROMPT_FILE="$prompt_file"
    export ORCHESTRATOR_AGENT_ID="$agent_id"
    export ORCHESTRATOR_CODING_AGENT ORCHESTRATOR_CODING_AGENT_MODEL
    export ORCHESTRATOR_VERIFY_REPORT_FILE="$verify_report_file"
    export ORCHESTRATOR_TEMP_ROOT="$verifier_temp_root"
    export ORCHESTRATOR_EXECUTION_PHASE="verify"
    export ORCHESTRATOR_ATTEMPT="$attempt"
    export ORCHESTRATOR_TIMEOUT="$timeout_seconds"
    mkdir -p "$verifier_temp_root/gradle-home" "$verifier_temp_root/android-home"
    export TMPDIR="$verifier_temp_root"
    export TMP="$verifier_temp_root"
    export TEMP="$verifier_temp_root"
    export GRADLE_USER_HOME="$verifier_temp_root/gradle-home"
    export ANDROID_USER_HOME="$verifier_temp_root/android-home"
    cd "$worktree"
    _run_ai_agent_command "$timeout_seconds" "$log_file" "$agent_id" 'verify' "$verify_report_file" '' 'Independent verification worker'
  )
}

_final_review_packet_path() {
  local attempt="$1"
  [[ "$attempt" =~ ^[1-9][0-9]*$ ]] || return 1
  printf '%s/tmp/final-review/attempt-%s\n' "$RUN_DIR" "$attempt"
}

_final_review_copy_input() {
  local source_file="$1" destination_file="$2"

  _path_has_symlink_component_below_project "$source_file" && return 1
  [[ ! -L "$source_file" ]] || return 1
  if [[ -e "$source_file" ]]; then
    [[ -f "$source_file" ]] || return 1
    _final_review_publish_file "$source_file" "$destination_file"
  else
    printf '' | _final_review_atomic_replace_artifact "$destination_file"
  fi
}

_final_review_files_content_seal() {
  local label path content_hash

  (($# > 0 && $# % 2 == 0)) || return 1
  while (($# > 0)); do
    label="$1"
    path="$2"
    shift 2
    _path_has_symlink_component_below_project "$path" && return 1
    [[ ! -L "$path" ]] || return 1
    if [[ -e "$path" ]]; then
      [[ -f "$path" ]] || return 1
      content_hash="$(git hash-object --no-filters -- "$path")" || return 1
    else
      content_hash="$(printf '' | git hash-object --stdin)" || return 1
    fi
    printf '%s\0%s\0' "$label" "$content_hash"
  done | git hash-object --stdin
}

_final_review_source_inputs_content_seal() {
  _final_review_files_content_seal \
    spec "$(_shared_spec_file)" \
    project_context "$(_shared_project_context_current_file)" \
    changelog "$(_shared_changelog_file)" \
    research "$(_shared_research_file)" \
    state "$(_run_state_file)" \
    synthesis "$(_run_synthesis_file)"
}

_final_review_packet_inputs_content_seal() {
  local packet_root="$1"
  _final_review_files_content_seal \
    spec "$packet_root/input/spec.md" \
    project_context "$packet_root/input/project-context.md" \
    changelog "$packet_root/input/changelog.md" \
    research "$packet_root/input/research.md" \
    state "$packet_root/input/state.json" \
    synthesis "$packet_root/input/synthesis.md"
}

_final_review_source_inputs_safety_error() {
  local path
  local -a paths=(
    "$(_shared_spec_file)"
    "$(_shared_project_context_current_file)"
    "$(_shared_changelog_file)"
    "$(_shared_research_file)"
    "$(_run_state_file)"
    "$(_run_synthesis_file)"
  )

  for path in "${paths[@]}"; do
    if _path_has_symlink_component_below_project "$path" || [[ -L "$path" ]]; then
      printf 'Canonical final-review input crossed or became a symbolic link: %s' "$path"
      return 0
    fi
    if [[ -e "$path" && ! -f "$path" ]]; then
      printf 'Canonical final-review input became non-regular: %s' "$path"
      return 0
    fi
  done
  printf ''
}

_final_review_packet_prelaunch_safety_error() {
  local packet_root="$1" path symlink_path
  local -a required_paths=(
    'prompt.md'
    'input/spec.md'
    'input/project-context.md'
    'input/changelog.md'
    'input/research.md'
    'input/state.json'
    'input/synthesis.md'
    'output/reevaluation.json'
    'output/reevaluation.md'
    'output/reviewer.log'
  )

  if _path_has_symlink_component_below_project "$packet_root" || [[ -L "$packet_root" || ! -d "$packet_root" ]]; then
    printf 'Final-review packet root was replaced, linked, or removed.'
    return 0
  fi
  symlink_path="$(find "$packet_root" -type l -print -quit 2>/dev/null)" || {
    printf 'Final-review packet inventory could not be inspected safely.'
    return 0
  }
  if [[ -n "$symlink_path" ]]; then
    printf 'Final-review packet contained a symbolic link: %s' "$symlink_path"
    return 0
  fi
  for path in "${required_paths[@]}"; do
    if [[ ! -f "$packet_root/$path" || -L "$packet_root/$path" ]]; then
      printf 'Final-review packet file was replaced, linked, or removed: %s' "$path"
      return 0
    fi
  done
  printf ''
}

_final_review_capture_prelaunch_value() {
  local output_name="$1" label="$2" error_file="$3"
  shift 3
  local value rc=0 detail=''

  : > "$error_file" || return 1
  value="$("$@" 2>"$error_file")" || rc=$?
  if [[ "$rc" -eq 0 && -n "$value" ]]; then
    printf -v "$output_name" '%s' "$value"
    return 0
  fi
  detail="$(sed -n '1p' "$error_file" 2>/dev/null || true)"
  detail="$(_terminal_safe_line "$detail")"
  FINAL_REVIEW_PREFLIGHT_ERROR="$label failed at ${1##*/} (exit $rc${detail:+: $detail})"
  return 1
}

_final_review_reserve_canonical_artifact() {
  local target="$1"

  _path_has_symlink_component_below_project "$target" && return 1
  [[ ! -L "$target" ]] || return 1
  if [[ -e "$target" ]]; then
    [[ -f "$target" ]]
    return $?
  fi
  mkdir -p "$(dirname "$target")" 2>/dev/null || return 1
  _path_has_symlink_component_below_project "$target" && return 1
  (umask 077; set -o noclobber; : > "$target") 2>/dev/null
}

_final_review_atomic_replace_artifact() {
  local target="$1" tmp

  _path_has_symlink_component_below_project "$target" && return 1
  [[ ! -L "$target" ]] || return 1
  if [[ -e "$target" && ! -f "$target" ]]; then
    return 1
  fi
  mkdir -p "$(dirname "$target")" 2>/dev/null || return 1
  tmp="$(mktemp "${target}.final-review.XXXXXX" 2>/dev/null)" || return 1
  [[ -f "$tmp" && ! -L "$tmp" ]] || { rm -f "$tmp" 2>/dev/null; return 1; }
  if ! cat > "$tmp"; then
    rm -f "$tmp" 2>/dev/null
    return 1
  fi
  if _path_has_symlink_component_below_project "$target" || [[ -L "$target" ]] || [[ -e "$target" && ! -f "$target" ]]; then
    rm -f "$tmp" 2>/dev/null
    return 1
  fi
  mv -f "$tmp" "$target" 2>/dev/null
}

_final_review_publish_file() {
  local source_file="$1" target="$2"

  _path_has_symlink_component_below_project "$source_file" && return 1
  [[ -f "$source_file" && ! -L "$source_file" ]] || return 1
  _final_review_atomic_replace_artifact "$target" < "$source_file"
}

_final_review_append_text() {
  local target="$1" text="$2"

  _path_has_symlink_component_below_project "$target" && return 1
  [[ -f "$target" && ! -L "$target" ]] || return 1
  {
    cat "$target" || exit 1
    printf '%s' "$text"
  } | _final_review_atomic_replace_artifact "$target"
}

_final_review_append_file() {
  local target="$1" source_file="$2"

  _path_has_symlink_component_below_project "$source_file" && return 1
  [[ -f "$source_file" && ! -L "$source_file" ]] || return 1
  _path_has_symlink_component_below_project "$target" && return 1
  [[ -f "$target" && ! -L "$target" ]] || return 1
  {
    cat "$target" || exit 1
    cat "$source_file" || exit 1
  } | _final_review_atomic_replace_artifact "$target"
}

_final_review_write_report_from_json() {
  local reevaluation_json="$1" target="$2" tmp

  _final_review_reserve_canonical_artifact "$target" || return 1
  tmp="$(mktemp "${target}.render.XXXXXX" 2>/dev/null)" || return 1
  if ! _write_spec_reevaluation_report_from_json "$reevaluation_json" "$tmp" \
    || ! _final_review_publish_file "$tmp" "$target"; then
    rm -f "$tmp" 2>/dev/null
    return 1
  fi
  rm -f "$tmp"
}

_prepare_final_review_packet() {
  local attempt="$1" packet_root packet_parent source_seal_before source_seal_after packet_source_seal

  packet_root="$(_final_review_packet_path "$attempt")" || return 1
  packet_parent="$(dirname "$packet_root")"
  _path_has_symlink_component_below_project "$packet_root" && return 1
  [[ ! -e "$packet_root" && ! -L "$packet_root" ]] || return 1
  mkdir -p "$packet_parent" 2>/dev/null || return 1
  _path_has_symlink_component_below_project "$packet_root" && return 1
  mkdir "$packet_root" 2>/dev/null || return 1
  mkdir "$packet_root/input" "$packet_root/output" "$packet_root/temp" 2>/dev/null || return 1

  source_seal_before="$(_final_review_source_inputs_content_seal)" || {
    _remove_final_review_packet "$attempt" "$packet_root" || true
    return 1
  }

  if ! {
    _final_review_copy_input "$(_shared_spec_file)" "$packet_root/input/spec.md" \
      && _final_review_copy_input "$(_shared_project_context_current_file)" "$packet_root/input/project-context.md" \
      && _final_review_copy_input "$(_shared_changelog_file)" "$packet_root/input/changelog.md" \
      && _final_review_copy_input "$(_shared_research_file)" "$packet_root/input/research.md" \
      && _final_review_copy_input "$(_run_state_file)" "$packet_root/input/state.json" \
      && _final_review_copy_input "$(_run_synthesis_file)" "$packet_root/input/synthesis.md"
  }; then
    _remove_final_review_packet "$attempt" "$packet_root" || true
    return 1
  fi

  packet_source_seal="$(_final_review_packet_inputs_content_seal "$packet_root")" || {
    _remove_final_review_packet "$attempt" "$packet_root" || true
    return 1
  }
  source_seal_after="$(_final_review_source_inputs_content_seal)" || {
    _remove_final_review_packet "$attempt" "$packet_root" || true
    return 1
  }
  if [[ "$source_seal_before" != "$source_seal_after" || "$source_seal_before" != "$packet_source_seal" ]]; then
    _remove_final_review_packet "$attempt" "$packet_root" || true
    return 1
  fi

  printf '%s\n' "$packet_root"
}

_write_private_final_review_prompt() {
  local source_prompt="$1" destination_prompt="$2" packet_root="$3"
  local rendered

  rendered="$(cat "$source_prompt")" || return 1
  rendered="${rendered//"$(_shared_spec_file)"/"$packet_root/input/spec.md"}"
  rendered="${rendered//"$(_shared_project_context_current_file)"/"$packet_root/input/project-context.md"}"
  rendered="${rendered//"$(_shared_changelog_file)"/"$packet_root/input/changelog.md"}"
  rendered="${rendered//"$(_shared_research_file)"/"$packet_root/input/research.md"}"
  rendered="${rendered//"$(_run_state_file)"/"$packet_root/input/state.json"}"
  rendered="${rendered//"$(_run_synthesis_file)"/"$packet_root/input/synthesis.md"}"
  printf '%s\n' "$rendered" | _final_review_atomic_replace_artifact "$destination_prompt"
}

_final_review_packet_seal() {
  local packet_root="$1" relative path prompt_hash prompt_mode input_mode input_fingerprint
  local -a immutable_paths=(
    'prompt.md'
    'input/spec.md'
    'input/project-context.md'
    'input/changelog.md'
    'input/research.md'
    'input/state.json'
    'input/synthesis.md'
  )

  for relative in "${immutable_paths[@]}"; do
    path="$packet_root/$relative"
    _path_has_symlink_component_below_project "$path" && return 1
    [[ -f "$path" && ! -L "$path" ]] || return 1
  done
  input_fingerprint="$(_filesystem_boundary_fingerprint "$packet_root/input")" || return 1
  input_mode="$(_path_mode_bits "$packet_root/input")" || return 1
  prompt_hash="$(git hash-object --no-filters -- "$packet_root/prompt.md")" || return 1
  prompt_mode="$(_path_mode_bits "$packet_root/prompt.md")" || return 1
  printf 'input\0%s\0%s\0prompt\0%s\0%s\0' "$input_mode" "$input_fingerprint" "$prompt_mode" "$prompt_hash" \
    | git hash-object --stdin
}

_final_review_packet_integrity_error() {
  local packet_root="$1" json_file="$2" report_file="$3" expected_seal="${4:-}"
  local symlink_path actual_seal

  _path_has_symlink_component_below_project "$packet_root" && {
    printf 'Final review packet path crossed a symbolic link.'
    return 0
  }
  [[ -d "$packet_root" && ! -L "$packet_root" ]] || {
    printf 'Final review packet directory was replaced or removed.'
    return 0
  }
  symlink_path="$(find "$packet_root" -type l -print -quit 2>/dev/null)" || {
    printf 'Final review packet inventory could not be inspected.'
    return 0
  }
  if [[ -n "$symlink_path" ]]; then
    printf 'Final reviewer created a symbolic link in coordinator-owned output or temp state.'
    return 0
  fi
  if [[ -e "$json_file" && ! -f "$json_file" ]] || [[ -e "$report_file" && ! -f "$report_file" ]]; then
    printf 'Final reviewer replaced a coordinator-owned output with a non-regular file.'
    return 0
  fi
  actual_seal="$(_final_review_packet_seal "$packet_root" 2>/dev/null || true)"
  if [[ -z "$expected_seal" || -z "$actual_seal" || "$actual_seal" != "$expected_seal" ]]; then
    printf 'Final reviewer changed or obscured sealed packet inputs or prompt.'
    return 0
  fi
  printf ''
}

_remove_final_review_packet() {
  local attempt="$1" packet_root="$2" expected

  expected="$(_final_review_packet_path "$attempt")" || return 1
  [[ "$(_path_identity_abs "$packet_root")" == "$(_path_identity_abs "$expected")" ]] || return 1
  _path_has_symlink_component_below_project "$packet_root" && return 1
  [[ ! -L "$packet_root" ]] || return 1
  rm -rf "$packet_root" >/dev/null 2>&1 || return 1
  [[ ! -e "$packet_root" && ! -L "$packet_root" ]]
}

_run_reevaluation_agent() {
  local worktree="$1" prompt_file="$2" log_file="$3" agent_id="$4" reevaluation_json_file="$5" reevaluation_report_file="$6" timeout_seconds="${7:-${SYNTHESIS_TIMEOUT:-300}}" packet_root="$8" attempt="${9:-1}" reviewed_commit_sha="${10:-}"

  [[ -n "${SELECTED_CODING_AGENT:-}" ]] || _error 'Set CODING_AGENT_DEFAULT in .g8ldfish/config.env to execute workers.'

  (
    _load_orchestrator_coding_agent
    PROJECT_ROOT="$worktree"
    CONFIG_ROOT="$packet_root/input"
    ORCHESTRATOR_ROOT="$packet_root/runtime"
    RUN_DIR="$packet_root"
    INTEGRATION_DIR=''
    INTEGRATION_BRANCH=''
    G8LDFISH_ROOT="$packet_root/config"
    CONFIG_FILE="$packet_root/config.env"
    WORKER_ROOT="$packet_root/runtime/worker"
    AGENT_TEMP_ROOT="$packet_root/runtime/worker/temp"
    mkdir -p "$ORCHESTRATOR_ROOT" "$WORKER_ROOT" "$AGENT_TEMP_ROOT"
    export -n PROJECT_ROOT CONFIG_ROOT ORCHESTRATOR_ROOT RUN_DIR INTEGRATION_DIR INTEGRATION_BRANCH 2>/dev/null || true
    export -n G8LDFISH_ROOT CONFIG_FILE WORKER_ROOT AGENT_TEMP_ROOT 2>/dev/null || true
    unset ORCHESTRATOR_AGENT_TASK_OUTPUT_FILE ORCHESTRATOR_REQUESTS_DIR ORCHESTRATOR_TICKET_SCRATCHPAD_DIR
    export ORCHESTRATOR_PROJECT_ROOT="$worktree"
    export ORCHESTRATOR_CONFIG_ROOT="$packet_root/input"
    export ORCHESTRATOR_RUN_ID="$RUN_ID"
    export ORCHESTRATOR_RUN_DIR="$packet_root"
    export ORCHESTRATOR_RUN_STATE_FILE="$packet_root/input/state.json"
    export ORCHESTRATOR_SCRATCHPAD_DIR="$packet_root/temp"
    export ORCHESTRATOR_SYNTHESIS_FILE="$packet_root/input/synthesis.md"
    export ORCHESTRATOR_SPEC_FILE="$packet_root/input/spec.md"
    export ORCHESTRATOR_REEVALUATION_JSON_FILE="$reevaluation_json_file"
    export ORCHESTRATOR_REEVALUATION_REPORT_FILE="$reevaluation_report_file"
    export ORCHESTRATOR_WORKTREE="$worktree"
    export ORCHESTRATOR_PROMPT_FILE="$prompt_file"
    export ORCHESTRATOR_AGENT_ID="$agent_id"
    export ORCHESTRATOR_CODING_AGENT ORCHESTRATOR_CODING_AGENT_MODEL
    export ORCHESTRATOR_EXECUTION_PHASE="reevaluate"
    export ORCHESTRATOR_ATTEMPT="$attempt"
    export ORCHESTRATOR_REVIEWED_COMMIT_SHA="$reviewed_commit_sha"
    export ORCHESTRATOR_ACTIVE_POLICY_MODE="approval-aware"
    export ORCHESTRATOR_TEMP_ROOT="$packet_root/temp"
    export ORCHESTRATOR_TIMEOUT="$timeout_seconds"
    export TMPDIR="$packet_root/temp"
    export TMP="$packet_root/temp"
    export TEMP="$packet_root/temp"
    _export_git_safe_directories "$worktree" "$packet_root"
    cd "$worktree"
    _run_ai_agent_command "$timeout_seconds" "$log_file" "$agent_id" 'reevaluate' "$reevaluation_report_file" '' 'Spec reevaluation worker'
  )
}

_run_recovery_agent() {
  local worktree="$1" prompt_file="$2" log_file="$3" agent_id="$4" recovery_json_file="$5" recovery_plan_file="$6"

  [[ -n "${SELECTED_CODING_AGENT:-}" ]] || _error 'Set CODING_AGENT_DEFAULT in .g8ldfish/config.env to execute workers.'

  (
    _load_orchestrator_coding_agent
    export ORCHESTRATOR_PROJECT_ROOT="$PROJECT_ROOT"
    export ORCHESTRATOR_CONFIG_ROOT="$CONFIG_ROOT"
    export ORCHESTRATOR_RUN_ID="$RUN_ID"
    export ORCHESTRATOR_RUN_DIR="$RUN_DIR"
    export ORCHESTRATOR_RUN_STATE_FILE="$(_run_state_file)"
    export ORCHESTRATOR_SCRATCHPAD_DIR="$(_run_scratchpad_dir)"
    export ORCHESTRATOR_SYNTHESIS_FILE="$(_run_synthesis_file)"
    export ORCHESTRATOR_SPEC_FILE="$(_shared_spec_file)"
    export ORCHESTRATOR_RECOVERY_ASSESSMENT_JSON_FILE="$recovery_json_file"
    export ORCHESTRATOR_RECOVERY_PLAN_FILE="$recovery_plan_file"
    export ORCHESTRATOR_WORKTREE="$worktree"
    export ORCHESTRATOR_PROMPT_FILE="$prompt_file"
    export ORCHESTRATOR_AGENT_ID="$agent_id"
    export ORCHESTRATOR_CODING_AGENT ORCHESTRATOR_CODING_AGENT_MODEL
    export ORCHESTRATOR_EXECUTION_PHASE="recover"
    export ORCHESTRATOR_TIMEOUT="${SYNTHESIS_TIMEOUT:-300}"
    cd "$worktree"
    _run_ai_agent_command_cleaning_integration_worktree "$worktree" "${SYNTHESIS_TIMEOUT:-300}" "$log_file" "$agent_id" 'recover' "$recovery_plan_file" '' 'Recovery assessment worker'
  )
}

_run_batch_assessment_agent() {
  local worktree="$1" prompt_file="$2" log_file="$3" agent_id="$4" candidates_file="$5" assessment_json_file="$6"

  [[ -n "${SELECTED_CODING_AGENT:-}" ]] || _error 'Set CODING_AGENT_DEFAULT in .g8ldfish/config.env to execute workers.'

  (
    _load_orchestrator_coding_agent
    export ORCHESTRATOR_PROJECT_ROOT="$PROJECT_ROOT"
    export ORCHESTRATOR_CONFIG_ROOT="$CONFIG_ROOT"
    export ORCHESTRATOR_RUN_ID="$RUN_ID"
    export ORCHESTRATOR_RUN_DIR="$RUN_DIR"
    export ORCHESTRATOR_RUN_STATE_FILE="$(_run_state_file)"
    export ORCHESTRATOR_SCRATCHPAD_DIR="$(_run_scratchpad_dir)"
    export ORCHESTRATOR_SYNTHESIS_FILE="$(_run_synthesis_file)"
    export ORCHESTRATOR_SPEC_FILE="$(_shared_spec_file)"
    export ORCHESTRATOR_BATCH_CANDIDATES_FILE="$candidates_file"
    export ORCHESTRATOR_BATCH_ASSESSMENT_JSON_FILE="$assessment_json_file"
    export ORCHESTRATOR_WORKTREE="$worktree"
    export ORCHESTRATOR_PROMPT_FILE="$prompt_file"
    export ORCHESTRATOR_AGENT_ID="$agent_id"
    export ORCHESTRATOR_CODING_AGENT ORCHESTRATOR_CODING_AGENT_MODEL
    export ORCHESTRATOR_EXECUTION_PHASE="batch_assess"
    export ORCHESTRATOR_TIMEOUT="${SYNTHESIS_TIMEOUT:-300}"
    cd "$worktree"
    _run_ai_agent_command_cleaning_integration_worktree "$worktree" "${SYNTHESIS_TIMEOUT:-300}" "$log_file" "$agent_id" 'batch_assess' "$assessment_json_file" '' 'Batch conflict assessment worker'
  )
}

_reevaluation_timeout_seconds() {
  local attempt="$1" configured=""
  case "$attempt" in
    1) configured="${REEVALUATION_TIMEOUT_ATTEMPT_1:-}" ;;
    2) configured="${REEVALUATION_TIMEOUT_ATTEMPT_2:-}" ;;
    3) configured="${REEVALUATION_TIMEOUT_ATTEMPT_3:-}" ;;
    *) configured="${REEVALUATION_TIMEOUT_ATTEMPT_3:-}" ;;
  esac

  if _timeout_is_positive_integer "$configured"; then
    printf '%s\n' "$configured"
  elif _timeout_is_positive_integer "${SYNTHESIS_TIMEOUT:-}"; then
    printf '%s\n' "$SYNTHESIS_TIMEOUT"
  else
    printf '300\n'
  fi
}

_final_review_next_attempt_number() {
  local attempt packet_root review_checkout path occupied
  local -a paths

  for ((attempt = 1; attempt <= 1000; attempt++)); do
    packet_root="$(_final_review_packet_path "$attempt")" || return 1
    review_checkout="$(_final_review_checkout_path "$RUN_ID" "$attempt")" || return 1
    paths=(
      "$RUN_DIR/spec-reevaluation.attempt-${attempt}.json"
      "$RUN_DIR/spec-reevaluation.attempt-${attempt}.md"
      "$packet_root"
      "$review_checkout"
    )
    if [[ "$attempt" -eq 1 ]]; then
      paths+=(
        "$RUN_DIR/notes/spec-reevaluation.prompt.md"
        "$RUN_DIR/logs/spec-reevaluation.log"
      )
    else
      paths+=(
        "$RUN_DIR/notes/spec-reevaluation.attempt-${attempt}.prompt.md"
        "$RUN_DIR/logs/spec-reevaluation.attempt-${attempt}.log"
      )
    fi

    occupied='false'
    for path in "${paths[@]}"; do
      if [[ -e "$path" || -L "$path" ]]; then
        occupied='true'
        break
      fi
    done
    if [[ "$occupied" == 'false' ]]; then
      printf '%s\n' "$attempt"
      return 0
    fi
  done
  return 1
}

_run_spec_reevaluation() {
  local worktree="$1" processed_json="$2" failed_json="$3" blocked_json="$4"
  local prompt_file log_file reevaluation_json_file reevaluation_report_file reevaluation_agent_id
  local attempt_json_file attempt_report_file
  local reevaluation_rc reevaluation_json timeout_meta_file timeout_meta_json summary_text pr_summary infrastructure_error
  local max_attempts attempt attempt_sequence attempt_base timeout_seconds attempts_json attempt_json attempt_status
  local packet_root private_prompt_file private_json_file private_report_file private_log_file review_checkout review_head prepare_error_file
  local checkout_error packet_error source_safety_error packet_safety_error authoritative_head authoritative_fingerprint_before authoritative_fingerprint_after
  local repository_fingerprint_before repository_fingerprint_after
  local review_metadata_fingerprint review_tracked_fingerprint review_filesystem_fingerprint packet_seal boundary_fingerprint_before boundary_fingerprint_after timeout_meta_root
  local source_prompt_file source_seal source_seal_after_review packet_source_seal adapter_capabilities_json containment_kind canonical_artifacts_safe='true' attempt_artifacts_safe
  local probe_error_file
  local standalone_checkout_ready packet_sealed authoritative_boundary_ready prelaunch_snapshot_failed
  local -a prelaunch_failures=()

  reevaluation_json_file="$(_run_spec_reevaluation_json_file)"
  reevaluation_report_file="$(_run_spec_reevaluation_report_file)"
  attempts_json='[]'
  attempt_base="$(_final_review_next_attempt_number)" \
    || _error 'Final review could not allocate a fresh bounded attempt identifier.'
  max_attempts="${REEVALUATION_MAX_ATTEMPTS:-3}"
  if ! _timeout_is_positive_integer "$max_attempts"; then
    max_attempts=3
  fi

  if ! _final_review_reserve_canonical_artifact "$reevaluation_json_file" \
    || ! _final_review_reserve_canonical_artifact "$reevaluation_report_file"; then
    canonical_artifacts_safe='false'
  fi

  for ((attempt_sequence = 1; attempt_sequence <= max_attempts; attempt_sequence++)); do
    attempt=$((attempt_base + attempt_sequence - 1))
    timeout_seconds="$(_reevaluation_timeout_seconds "$attempt_sequence")"
    reevaluation_agent_id="${RUN_ID}-spec-reevaluation-attempt-${attempt}"
    timeout_meta_file="$(_agent_timeout_meta_file "$reevaluation_agent_id")"
    attempt_json_file="$RUN_DIR/spec-reevaluation.attempt-${attempt}.json"
    attempt_report_file="$RUN_DIR/spec-reevaluation.attempt-${attempt}.md"
    if [[ "$attempt" -eq 1 ]]; then
      prompt_file="$RUN_DIR/notes/spec-reevaluation.prompt.md"
      log_file="$RUN_DIR/logs/spec-reevaluation.log"
    else
      prompt_file="$RUN_DIR/notes/spec-reevaluation.attempt-${attempt}.prompt.md"
      log_file="$RUN_DIR/logs/spec-reevaluation.attempt-${attempt}.log"
    fi

    rm -f "$timeout_meta_file"
    attempt_artifacts_safe='true'
    if ! _final_review_reserve_canonical_artifact "$prompt_file" \
      || ! _final_review_reserve_canonical_artifact "$log_file" \
      || ! _final_review_reserve_canonical_artifact "$attempt_json_file" \
      || ! _final_review_reserve_canonical_artifact "$attempt_report_file"; then
      attempt_artifacts_safe='false'
      canonical_artifacts_safe='false'
    else
      printf '' | _final_review_atomic_replace_artifact "$log_file" || attempt_artifacts_safe='false'
      printf '' | _final_review_atomic_replace_artifact "$attempt_json_file" || attempt_artifacts_safe='false'
      printf '' | _final_review_atomic_replace_artifact "$attempt_report_file" || attempt_artifacts_safe='false'
    fi
    _run_logf 'Final spec reevaluation attempt %s/%s started (artifact attempt %s, budget=%ss).' "$attempt_sequence" "$max_attempts" "$attempt" "$timeout_seconds"

    reevaluation_rc=89
    infrastructure_error=''
    review_checkout=''
    packet_root=''
    standalone_checkout_ready='false'
    packet_sealed='false'
    authoritative_boundary_ready='false'
    prelaunch_snapshot_failed='false'
    prelaunch_failures=()
    review_metadata_fingerprint=''
    review_tracked_fingerprint=''
    review_filesystem_fingerprint=''
    packet_seal=''
    source_seal=''
    source_seal_after_review=''
    packet_source_seal=''
    repository_fingerprint_before=''
    repository_fingerprint_after=''
    boundary_fingerprint_before=''
    boundary_fingerprint_after=''
    authoritative_fingerprint_after=''
    FINAL_REVIEW_PREFLIGHT_ERROR=''
    authoritative_head="$(git -C "$worktree" rev-parse --verify 'HEAD^{commit}' 2>/dev/null || true)"
    authoritative_fingerprint_before=''
    adapter_capabilities_json="$(_final_review_adapter_capabilities_json 2>/dev/null || true)"
    containment_kind="$(printf '%s\n' "$adapter_capabilities_json" | jq -r '.read_only_containment_kind // empty' 2>/dev/null || true)"
    if [[ "$canonical_artifacts_safe" != 'true' || "$attempt_artifacts_safe" != 'true' ]]; then
      infrastructure_error='Final review refused a linked or non-regular canonical report, prompt, or log path.'
      reevaluation_rc=89
    elif [[ -z "$adapter_capabilities_json" ]]; then
      infrastructure_error='Final review requires a coding-agent adapter that attests enforced read-only containment.'
      _final_review_append_text "$log_file" "Error: $infrastructure_error"$'\n' || true
      reevaluation_rc=89
    elif [[ -n "$authoritative_head" ]] && packet_root="$(_prepare_final_review_packet "$attempt")"; then
      private_prompt_file="$packet_root/prompt.md"
      private_json_file="$packet_root/output/reevaluation.json"
      private_report_file="$packet_root/output/reevaluation.md"
      private_log_file="$packet_root/output/reviewer.log"
      if ! _final_review_reserve_canonical_artifact "$private_json_file" \
        || ! _final_review_reserve_canonical_artifact "$private_report_file" \
        || ! _final_review_reserve_canonical_artifact "$private_log_file"; then
        infrastructure_error='Final review could not reserve private output paths safely.'
        _final_review_append_text "$log_file" "Error: $infrastructure_error"$'\n' || true
        reevaluation_rc=89
      fi
      source_prompt_file="$packet_root/temp/source-prompt.md"
      _write_spec_reevaluation_prompt "$source_prompt_file" "$private_json_file" "$private_report_file" "$processed_json" "$failed_json" "$blocked_json"
      if ! _final_review_publish_file "$source_prompt_file" "$prompt_file"; then
        infrastructure_error='Final review canonical prompt could not be published safely.'
        _final_review_append_text "$log_file" "Error: $infrastructure_error"$'\n' || true
        reevaluation_rc=89
      fi
      prepare_error_file="$packet_root/temp/checkout-prepare-error.txt"
      if [[ "$reevaluation_rc" -eq 89 && -n "$infrastructure_error" ]]; then
        :
      elif ! _write_private_final_review_prompt "$source_prompt_file" "$private_prompt_file" "$packet_root"; then
        infrastructure_error='Final review private prompt could not be created.'
        _final_review_append_text "$log_file" "Error: $infrastructure_error"$'\n' || true
        reevaluation_rc=89
      elif ! review_checkout="$(_prepare_final_review_checkout "$RUN_ID" "$attempt" "$authoritative_head" 2>"$prepare_error_file")"; then
        infrastructure_error="$(sed -n '1p' "$prepare_error_file" 2>/dev/null || true)"
        infrastructure_error="${infrastructure_error:-Final review standalone checkout could not be prepared.}"
        _final_review_append_text "$log_file" "Error: $infrastructure_error"$'\n' || true
        reevaluation_rc=89
      else
        standalone_checkout_ready='true'
        review_head="$authoritative_head"
        probe_error_file="$packet_root/temp/prelaunch-probe-error.txt"
        source_safety_error="$(_final_review_source_inputs_safety_error)"
        packet_safety_error="$(_final_review_packet_prelaunch_safety_error "$packet_root")"
        checkout_error="$(_final_review_checkout_topology_error "$review_checkout")"
        if [[ -n "$source_safety_error" || -n "$packet_safety_error" || -n "$checkout_error" ]]; then
          infrastructure_error="${source_safety_error:-${packet_safety_error:-$checkout_error}}"
          _final_review_append_text "$log_file" "Error: $infrastructure_error"$'\n' || true
          reevaluation_rc=89
        else
          _final_review_capture_prelaunch_value review_metadata_fingerprint 'standalone checkout metadata' "$probe_error_file" \
            _final_review_checkout_metadata_fingerprint "$review_checkout" \
            || prelaunch_failures+=("$FINAL_REVIEW_PREFLIGHT_ERROR")
          _final_review_capture_prelaunch_value review_tracked_fingerprint 'standalone checkout files' "$probe_error_file" \
            _final_review_tracked_checkout_fingerprint "$review_checkout" "$review_head" \
            || prelaunch_failures+=("$FINAL_REVIEW_PREFLIGHT_ERROR")
          _final_review_capture_prelaunch_value review_filesystem_fingerprint 'standalone checkout filesystem' "$probe_error_file" \
            _filesystem_boundary_fingerprint "$review_checkout" "$review_checkout/.git" \
            || prelaunch_failures+=("$FINAL_REVIEW_PREFLIGHT_ERROR")
          _final_review_capture_prelaunch_value packet_seal 'review packet' "$probe_error_file" \
            _final_review_packet_seal "$packet_root" \
            || prelaunch_failures+=("$FINAL_REVIEW_PREFLIGHT_ERROR")
          _final_review_capture_prelaunch_value source_seal 'canonical review inputs' "$probe_error_file" \
            _final_review_source_inputs_content_seal \
            || prelaunch_failures+=("$FINAL_REVIEW_PREFLIGHT_ERROR")
          _final_review_capture_prelaunch_value packet_source_seal 'copied review inputs' "$probe_error_file" \
            _final_review_packet_inputs_content_seal "$packet_root" \
            || prelaunch_failures+=("$FINAL_REVIEW_PREFLIGHT_ERROR")
          _final_review_capture_prelaunch_value authoritative_fingerprint_before 'integration checkout' "$probe_error_file" \
            _git_worktree_inventory_fingerprint "$worktree" \
            || prelaunch_failures+=("$FINAL_REVIEW_PREFLIGHT_ERROR")
          _final_review_capture_prelaunch_value repository_fingerprint_before 'repository metadata' "$probe_error_file" \
            _final_review_repository_metadata_fingerprint \
            || prelaunch_failures+=("$FINAL_REVIEW_PREFLIGHT_ERROR")
          _final_review_capture_prelaunch_value boundary_fingerprint_before 'project files' "$probe_error_file" \
            _final_review_project_boundary_fingerprint \
            || prelaunch_failures+=("$FINAL_REVIEW_PREFLIGHT_ERROR")
        fi

        if [[ -n "$source_seal" && -n "$packet_source_seal" && "$source_seal" != "$packet_source_seal" ]]; then
          prelaunch_failures+=('canonical inputs changed while the review packet was prepared')
        fi

        if [[ -n "$packet_seal" && -n "$source_seal" && "$source_seal" == "$packet_source_seal" ]]; then
          packet_sealed='true'
        fi
        if [[ -n "$authoritative_fingerprint_before" && -n "$repository_fingerprint_before" && -n "$boundary_fingerprint_before" ]]; then
          authoritative_boundary_ready='true'
        fi

        if [[ "$reevaluation_rc" -eq 89 && -n "$infrastructure_error" ]]; then
          :
        elif [[ "${#prelaunch_failures[@]}" -gt 0 ]]; then
          infrastructure_error="Final review preflight could not establish a stable snapshot for: $(IFS=', '; printf '%s' "${prelaunch_failures[*]}")."
          _final_review_append_text "$log_file" "Error: $infrastructure_error"$'\n' || true
          # Nothing untrusted has run yet. Rebuild every disposable artifact
          # and retry rather than misclassifying a transient snapshot failure
          # as planted or reviewer-mutated state.
          prelaunch_snapshot_failed='true'
          reevaluation_rc=1
        else
          timeout_meta_root="$packet_root/runtime/worker/temp"
          timeout_meta_file="$timeout_meta_root/${reevaluation_agent_id}_TIMEOUT.json"
          if _run_reevaluation_agent "$review_checkout" "$private_prompt_file" "$private_log_file" "$reevaluation_agent_id" "$private_json_file" "$private_report_file" "$timeout_seconds" "$packet_root" "$attempt" "$authoritative_head"; then
            reevaluation_rc=0
          else
            reevaluation_rc=$?
          fi

          boundary_fingerprint_after="$(_final_review_project_boundary_fingerprint 2>/dev/null || true)"
          repository_fingerprint_after="$(_final_review_repository_metadata_fingerprint 2>/dev/null || true)"
          source_seal_after_review="$(_final_review_source_inputs_content_seal 2>/dev/null || true)"
          checkout_error="$(_final_review_checkout_integrity_error "$review_checkout" "$review_head" "$review_metadata_fingerprint" "$review_tracked_fingerprint" "$review_filesystem_fingerprint")"
          packet_error="$(_final_review_packet_integrity_error "$packet_root" "$private_json_file" "$private_report_file" "$packet_seal")"
          authoritative_fingerprint_after="$(_git_worktree_inventory_fingerprint "$worktree" 2>/dev/null || true)"
          if [[ -z "$packet_error" && -f "$private_log_file" && ! -L "$private_log_file" ]]; then
            _final_review_append_file "$log_file" "$private_log_file" || {
              packet_error='Final review log could not be published safely.'
            }
          fi
          if [[ -z "$boundary_fingerprint_after" || "$boundary_fingerprint_after" != "$boundary_fingerprint_before" \
            || -z "$repository_fingerprint_after" || "$repository_fingerprint_after" != "$repository_fingerprint_before" ]]; then
            _final_review_append_text "$log_file" 'Error: final review changed authoritative project or runtime state; Goldfish detected the mutation but did not restore authoritative files.'$'\n' || true
            reevaluation_rc=88
          elif [[ -z "$source_seal_after_review" || "$source_seal_after_review" != "$source_seal" ]]; then
            _final_review_append_text "$log_file" 'Error: final review changed or obscured canonical spec, context, state, or synthesis inputs; Goldfish detected the mutation but did not restore authoritative files.'$'\n' || true
            reevaluation_rc=88
          elif [[ -n "$packet_error" ]]; then
            _final_review_append_text "$log_file" "Error: $packet_error"$'\n' || true
            reevaluation_rc=89
          elif [[ -z "$authoritative_fingerprint_after" || "$authoritative_fingerprint_after" != "$authoritative_fingerprint_before" ]]; then
            _final_review_append_text "$log_file" 'Error: final review changed authoritative integration state; exact restoration was not proven.'$'\n' || true
            reevaluation_rc=88
          elif [[ -n "$checkout_error" ]]; then
            _final_review_append_text "$log_file" "Error: $checkout_error The disposable review checkout was rejected."$'\n' || true
            reevaluation_rc=86
          else
            if [[ -s "$private_json_file" ]] && ! _final_review_publish_file "$private_json_file" "$attempt_json_file"; then
              _final_review_append_text "$log_file" 'Error: final review JSON could not be published safely.'$'\n' || true
              reevaluation_rc=89
            fi
            if [[ -s "$private_report_file" ]] && ! _final_review_publish_file "$private_report_file" "$attempt_report_file"; then
              _final_review_append_text "$log_file" 'Error: final review report could not be published safely.'$'\n' || true
              reevaluation_rc=89
            fi
          fi
        fi
      fi

      if [[ -n "$review_checkout" ]]; then
        if ! _remove_final_review_checkout "$RUN_ID" "$attempt" "$review_checkout"; then
          _final_review_append_text "$log_file" 'Error: Goldfish could not remove the disposable final-review checkout.'$'\n' || true
          reevaluation_rc=88
        fi
      fi
    else
      if [[ "$attempt_artifacts_safe" == 'true' ]]; then
        _final_review_append_text "$log_file" 'Error: final review could not snapshot authoritative state or refused a planted output/temp path.'$'\n' || true
      fi
      reevaluation_rc=89
    fi

    timeout_meta_json="$(_read_timeout_meta_file "$timeout_meta_file")"
    if [[ -n "$packet_root" ]] && ! _remove_final_review_packet "$attempt" "$packet_root"; then
      _final_review_append_text "$log_file" 'Error: Goldfish could not remove the disposable final-review packet.'$'\n' || true
      reevaluation_rc=88
    fi
    if [[ "$reevaluation_rc" -ge 86 && "$reevaluation_rc" -le 89 && "$attempt_artifacts_safe" == 'true' ]]; then
      infrastructure_error="$(grep '^Error:' "$log_file" 2>/dev/null | tail -n 1 | sed 's/^Error: //' || true)"
    fi
    attempt_json="$(jq -nc \
      --argjson attempt "$attempt" \
      --argjson attempt_sequence "$attempt_sequence" \
      --argjson timeout "$timeout_seconds" \
      --argjson rc "$reevaluation_rc" \
      --arg log_file "$log_file" \
      --arg json_file "$attempt_json_file" \
      --arg report_file "$attempt_report_file" \
      --arg infrastructure_error "$infrastructure_error" \
      --argjson standalone_checkout "$standalone_checkout_ready" \
      --argjson sealed_packet "$packet_sealed" \
      --argjson authoritative_mutation_detection "$authoritative_boundary_ready" \
      --argjson prelaunch_snapshot_failed "$prelaunch_snapshot_failed" \
      --arg containment_kind "$containment_kind" \
      --argjson timeout_meta "$timeout_meta_json" \
      '{
        attempt:$attempt,
        attempt_sequence:$attempt_sequence,
        timeout_seconds:$timeout,
        exit_code:$rc,
        log_file:$log_file,
        json_file:$json_file,
        report_file:$report_file,
        infrastructure_error:(if $infrastructure_error == "" then null else $infrastructure_error end),
        containment:{
          standalone_checkout:$standalone_checkout,
          sealed_packet:$sealed_packet,
          authoritative_mutation_detection:$authoritative_mutation_detection,
          read_only_containment:($containment_kind != ""),
          containment_kind:(if $containment_kind == "" then null else $containment_kind end),
          os_sandbox_enforced:($containment_kind != "")
        },
        prelaunch_snapshot_failed:$prelaunch_snapshot_failed,
        timed_out:($rc == 124),
        timeout_meta:$timeout_meta
      }')"
    attempts_json="$(jq -nc --argjson existing "$attempts_json" --argjson attempt_json "$attempt_json" '$existing + [$attempt_json]')"

    if [[ "$reevaluation_rc" -eq 0 ]]; then
      reevaluation_json="$(_read_spec_reevaluation_json "$attempt_json_file")"
      attempt_status="$(printf '%s\n' "$reevaluation_json" | jq -r '.validation_status // empty')"
      if [[ "$attempt_status" == 'invalid_json' || "$attempt_status" == 'missing_json' ]]; then
        attempts_json="$(jq -nc --argjson attempts "$attempts_json" --argjson attempt "$attempt" --arg validation_status "$attempt_status" '[
          $attempts[]
          | if .attempt == $attempt then . + {validation_status:$validation_status} else . end
        ]')"
        _final_review_write_report_from_json "$reevaluation_json" "$attempt_report_file" || {
          reevaluation_rc=89
          infrastructure_error='Final review invalid-artifact report could not be published safely.'
          break
        }
        _run_logf 'Final spec reevaluation attempt %s/%s produced invalid or missing JSON; retrying if budget remains.' "$attempt_sequence" "$max_attempts"
        reevaluation_rc=1
        continue
      fi
      if [[ ! -s "$attempt_report_file" ]]; then
        _final_review_write_report_from_json "$reevaluation_json" "$attempt_report_file" || {
          reevaluation_rc=89
          infrastructure_error='Final review report could not be derived and published safely.'
          break
        }
      fi
      reevaluation_json="$(printf '%s\n' "$reevaluation_json" | jq -c --argjson attempts "$attempts_json" --arg containment_kind "$containment_kind" '
        .attempts = $attempts
        | .final_review_attempt = ($attempts[-1].attempt // null)
        | .final_review_attempts = ($attempts | length)
        | .final_review_budget_seconds = ($attempts[-1].timeout_seconds // null)
        | .review_infrastructure_status = "completed"
          | .review_containment = ($attempts[-1].containment // {
              standalone_checkout:false,
              sealed_packet:false,
              authoritative_mutation_detection:false,
              read_only_containment:false,
              containment_kind:null,
              os_sandbox_enforced:false
            })
        ')"
      _final_review_publish_file "$attempt_report_file" "$reevaluation_report_file" || {
        reevaluation_rc=89
        infrastructure_error='Final review canonical report could not be published safely.'
        break
      }
      _run_logf 'Final spec reevaluation attempt %s/%s finished cleanly.' "$attempt_sequence" "$max_attempts"
      break
    fi

    _run_logf 'Final spec reevaluation attempt %s/%s failed with exit code %s.' "$attempt_sequence" "$max_attempts" "$reevaluation_rc"
    # Exit 86-89 are review-policy violations. Retrying with the same review
    # environment cannot make those ownership conditions safer.
    if [[ "$reevaluation_rc" -ge 86 && "$reevaluation_rc" -le 89 ]]; then
      break
    fi
  done

  if [[ "$reevaluation_rc" -ne 0 ]]; then
    summary_text='Final review could not confirm whether the integrated branch satisfies the shared spec.'
    pr_summary='The run integrated all scheduled tickets, but g8ldfish could not complete the final review. Treat the branch as implementation-complete but not PR-ready until an agent or human reruns the end-to-end spec review.'
    if [[ "$reevaluation_rc" -eq 124 ]]; then
      summary_text='Final review timed out before it could confirm whether the integrated branch satisfies the shared spec.'
      pr_summary='The run integrated all scheduled tickets, but the final review timed out. Treat the branch as implementation-complete but not PR-ready until an agent or human reruns the end-to-end spec review.'
    elif [[ "$reevaluation_rc" -eq 86 ]]; then
      summary_text='Final review was rejected because the reviewer modified its disposable checkout.'
      pr_summary='The run integrated all scheduled tickets, but the final reviewer changed the isolated code it was meant to inspect. Goldfish discarded that checkout and rejected the review without changing the integration worktree. Treat the branch as implementation-complete but not PR-ready until final review runs read-only.'
    elif [[ "$reevaluation_rc" -eq 87 ]]; then
      summary_text='Final review was not started because the integration worktree already contained uncommitted changes.'
      pr_summary='The run integrated all scheduled tickets, but Goldfish preserved pre-existing integration-worktree changes and did not run final review. Treat the branch as not PR-ready until those changes are resolved deliberately.'
    elif [[ "$reevaluation_rc" -eq 88 ]]; then
      summary_text='Final review detected authoritative project or runtime mutation, or could not prove exact disposable-state cleanup.'
      pr_summary='The run integrated all scheduled tickets, but Goldfish detected an authoritative project/runtime mismatch or could not prove exact cleanup of its disposable review state. Goldfish did not restore authoritative files. Treat the branch as not PR-ready and inspect the reported paths before continuing.'
    elif [[ "$reevaluation_rc" -eq 89 ]]; then
      summary_text='Final review was blocked because its disposable checkout, output, or temp path was unsafe.'
      pr_summary='The run integrated all scheduled tickets, but Goldfish found a planted path, symbolic link, or replaced coordinator-owned review output. It stopped without retrying or trusting reviewer output. Treat the branch as implementation-complete but not PR-ready until the unsafe review state is inspected.'
    elif [[ "$reevaluation_rc" -eq 1 && "$prelaunch_snapshot_failed" == 'true' ]]; then
      summary_text='Final review could not establish a stable isolated review snapshot after exhausting its retries.'
      pr_summary='The run integrated all scheduled tickets, but Goldfish could not establish a stable final-review snapshot. No untrusted reviewer was launched for the failed preflight attempts. Treat the branch as implementation-complete but not PR-ready until bounded final-review recovery succeeds.'
    fi
    reevaluation_json="$(_default_spec_reevaluation_json 'unconfirmed' "$summary_text" "$pr_summary")"
    reevaluation_json="$(printf '%s\n' "$reevaluation_json" | jq -c --argjson attempts "$attempts_json" --arg containment_kind "$containment_kind" '
      .attempts = $attempts
      | .final_review_attempt = ($attempts[-1].attempt // null)
      | .final_review_attempts = ($attempts | length)
      | .final_review_budget_seconds = ($attempts[-1].timeout_seconds // null)
      | .review_infrastructure_status = "failed"
        | .review_containment = ($attempts[-1].containment // {
            standalone_checkout:false,
            sealed_packet:false,
            authoritative_mutation_detection:false,
            read_only_containment:false,
            containment_kind:null,
            os_sandbox_enforced:false
          })
      | .evidence += ($attempts | map(
          "Final review attempt " + (.attempt | tostring) + " exited " + (.exit_code | tostring)
          + " after a " + (.timeout_seconds | tostring) + "s budget."
          + (if ((.validation_status // "") != "") then " Artifact validation: " + .validation_status + "." else "" end)
          + (if ((.timeout_meta.timeout_summary // "") != "") then " " + .timeout_meta.timeout_summary else "" end)
          + (if ((.infrastructure_error // "") != "") then " " + .infrastructure_error else "" end)
        ))
    ')"
    if [[ "$reevaluation_rc" -eq 86 ]]; then
      reevaluation_json="$(printf '%s\n' "$reevaluation_json" | jq -c '. + {failure_reason:"reviewer_mutated_worktree"}')"
    elif [[ "$reevaluation_rc" -eq 87 ]]; then
      reevaluation_json="$(printf '%s\n' "$reevaluation_json" | jq -c '. + {failure_reason:"integration_worktree_dirty"}')"
    elif [[ "$reevaluation_rc" -eq 88 ]]; then
      reevaluation_json="$(printf '%s\n' "$reevaluation_json" | jq -c '. + {failure_reason:"reviewer_cleanup_unconfirmed"}')"
    elif [[ "$reevaluation_rc" -eq 89 ]]; then
      reevaluation_json="$(printf '%s\n' "$reevaluation_json" | jq -c '. + {failure_reason:"reviewer_environment_unsafe"}')"
    elif [[ "$reevaluation_rc" -eq 1 && "$prelaunch_snapshot_failed" == 'true' ]]; then
      reevaluation_json="$(printf '%s\n' "$reevaluation_json" | jq -c '. + {failure_reason:"review_preflight_unstable"}')"
    fi
  fi

  if [[ "$canonical_artifacts_safe" == 'true' && ! -s "$reevaluation_report_file" ]]; then
    _final_review_write_report_from_json "$reevaluation_json" "$reevaluation_report_file" || canonical_artifacts_safe='false'
  fi

  jq -n \
    --arg report_file "$reevaluation_report_file" \
    --arg json_file "$reevaluation_json_file" \
    --arg log_file "$log_file" \
    --argjson reevaluation "$reevaluation_json" \
    '$reevaluation + {
      report_file: $report_file,
      json_file: $json_file,
      log_file: $log_file
    }'
}

_run_recovery_assessment() {
  local worktree="$1" spec_reevaluation_json="$2" processed_json="$3" failed_json="$4" blocked_json="$5"
  local prompt_file log_file recovery_json_file recovery_plan_file recovery_agent_id timeout_meta_file
  local recovery_rc recovery_json timeout_meta_json summary_text

  prompt_file="$RUN_DIR/notes/recovery.prompt.md"
  log_file="$RUN_DIR/logs/recovery.log"
  recovery_json_file="$(_run_recovery_assessment_json_file)"
  recovery_plan_file="$(_run_recovery_plan_file)"
  recovery_agent_id="${RUN_ID}-recovery"
  timeout_meta_file="$(_agent_timeout_meta_file "$recovery_agent_id")"

  rm -f "$recovery_json_file" "$timeout_meta_file"
  : > "$recovery_plan_file"
  if ! _final_review_reserve_canonical_artifact "$(_run_spec_reevaluation_json_file)" \
    || ! printf '%s\n' "$spec_reevaluation_json" | _final_review_atomic_replace_artifact "$(_run_spec_reevaluation_json_file)"; then
    recovery_json="$(_default_recovery_assessment_json 'manual_review_required' 'review_artifact_unsafe' 'Recovery assessment was not started because the canonical final-review JSON path was linked or non-regular.')"
    jq -n \
      --arg report_file "$recovery_plan_file" \
      --arg json_file "$recovery_json_file" \
      --arg log_file "$log_file" \
      --argjson recovery "$recovery_json" \
      '$recovery + {report_file:$report_file,json_file:$json_file,log_file:$log_file}'
    return 0
  fi
  _write_recovery_prompt "$prompt_file" "$recovery_json_file" "$recovery_plan_file" "$(_run_spec_reevaluation_json_file)" "$processed_json" "$failed_json" "$blocked_json"

  if _run_recovery_agent "$worktree" "$prompt_file" "$log_file" "$recovery_agent_id" "$recovery_json_file" "$recovery_plan_file"; then
    recovery_rc=0
  else
    recovery_rc=$?
  fi

  if [[ "$recovery_rc" -ne 0 ]]; then
    timeout_meta_json="$(_read_timeout_meta_file "$timeout_meta_file")"
    summary_text='Recovery assessment did not complete cleanly enough to launch an automatic child run.'
    if [[ "$recovery_rc" -eq 124 ]]; then
      summary_text='Recovery assessment timed out before it could produce a safe child-run plan.'
    fi
    recovery_json="$(_default_recovery_assessment_json 'manual_review_required' 'unknown' "$summary_text")"
    if [[ "$(printf '%s\n' "$timeout_meta_json" | jq -r '.timeout_summary // empty')" != '' ]]; then
      recovery_json="$(printf '%s\n' "$recovery_json" | jq -c --arg timeout_summary "$(printf '%s\n' "$timeout_meta_json" | jq -r '.timeout_summary // empty')" '.evidence += [$timeout_summary]')"
    fi
    printf '%s\n' "$recovery_json" > "$recovery_json_file"
  else
    recovery_json="$(_read_recovery_assessment_json "$recovery_json_file")"
    printf '%s\n' "$recovery_json" > "$recovery_json_file"
  fi

  if [[ ! -s "$recovery_plan_file" ]]; then
    _write_recovery_plan_from_json "$recovery_json" "$recovery_plan_file"
  fi

  jq -n \
    --arg report_file "$recovery_plan_file" \
    --arg json_file "$recovery_json_file" \
    --arg log_file "$log_file" \
    --argjson recovery "$recovery_json" \
    '$recovery + {
      report_file: $report_file,
      json_file: $json_file,
      log_file: $log_file
    }'
}
