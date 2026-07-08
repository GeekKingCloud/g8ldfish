#!/usr/bin/env bash
# operations.sh — deterministic Atoshell CLI operations for g8ldfish

set -euo pipefail

# ── Setup ─────────────────────────────────────────────────────────────────────
request_file="${ORCHESTRATOR_ADAPTER_REQUEST_FILE:?missing adapter request file}"
output_file="${ORCHESTRATOR_ADAPTER_OUTPUT_FILE:?missing adapter output file}"
project_root="${ORCHESTRATOR_PROJECT_ROOT:?missing project root}"
temp_files=()

cleanup_temp_files() {
  if [[ "${#temp_files[@]}" -gt 0 ]]; then
    rm -f "${temp_files[@]}" 2>/dev/null || true
  fi
}
trap cleanup_temp_files EXIT

# ── Response Helpers ──────────────────────────────────────────────────────────
write_response() {
  printf '%s\n' "$1" > "$output_file"
}

write_failure() {
  local message="$1"
  jq -nc --arg error "$message" '{ok:false,error:$error}' > "$output_file"
}

# ── Atoshell Command Resolution ────────────────────────────────────────────────
path_entry_as_shell_path() {
  local entry="$1"
  if command -v cygpath >/dev/null 2>&1; then
    cygpath -u "$entry" 2>/dev/null || printf '%s\n' "$entry"
  else
    printf '%s\n' "$entry"
  fi
}

find_atoshell_command() {
  local entry dir name
  local -a names

  if command -v atoshell >/dev/null 2>&1; then
    command -v atoshell
    return 0
  fi

  if command -v atoshell.cmd >/dev/null 2>&1; then
    command -v atoshell.cmd
    return 0
  fi

  if [[ "${OSTYPE:-}" == msys* || "${OSTYPE:-}" == cygwin* ]]; then
    names=(atoshell.cmd atoshell.exe atoshell.bat atoshell)
  else
    names=(atoshell atoshell.cmd atoshell.exe atoshell.bat)
  fi

  while IFS= read -r entry; do
    [[ -n "$entry" ]] || continue
    dir="$(path_entry_as_shell_path "$entry")"
    for name in "${names[@]}"; do
      if [[ -f "$dir/$name" ]]; then
        printf '%s\n' "$dir/$name"
        return 0
      fi
    done
  done < <(jq -r '.environment.path_entries[]? // empty' "$request_file")

  return 1
}

atoshell_cmd="$(find_atoshell_command)" || {
  write_failure "Atoshell CLI was not found on PATH. Install atoshell or make it available before running g8ldfish."
  exit 1
}

# ── Atoshell Invocation ────────────────────────────────────────────────────────
run_atoshell_capture() {
  local stdout_file="${output_file}.stdout.$$"
  local stderr_file="${output_file}.stderr.$$"
  local rc=0

  temp_files+=("$stdout_file" "$stderr_file")
  "$atoshell_cmd" "$@" > "$stdout_file" 2> "$stderr_file" < /dev/null || rc=$?
  if [[ "$rc" -ne 0 ]]; then
    printf '%s\n%s\n' "$(cat "$stderr_file" 2>/dev/null || true)" "$(cat "$stdout_file" 2>/dev/null || true)"
    rm -f "$stdout_file" "$stderr_file"
    return "$rc"
  fi

  cat "$stdout_file"
  rm -f "$stdout_file" "$stderr_file"
}

run_atoshell_json_array() {
  local operation="$1"
  shift
  local output normalized

  if ! output="$(run_atoshell_capture "$@")"; then
    write_failure "atoshell $operation operation failed: $output"
    return 1
  fi

  if ! normalized="$(printf '%s\n' "$output" | jq -c 'if type == "array" then . else error("expected ticket array") end' 2>/dev/null)"; then
    write_failure "atoshell $operation operation returned malformed JSON."
    return 1
  fi

  printf '%s\n' "$normalized"
}

run_atoshell_json_object() {
  local operation="$1"
  shift
  local output normalized

  if ! output="$(run_atoshell_capture "$@")"; then
    write_failure "atoshell $operation operation failed: $output"
    return 1
  fi

  if ! normalized="$(printf '%s\n' "$output" | jq -c 'if type == "object" then . else error("expected ticket object") end' 2>/dev/null)"; then
    write_failure "atoshell $operation operation returned malformed JSON."
    return 1
  fi

  printf '%s\n' "$normalized"
}

run_atoshell_mutation() {
  local operation="$1"
  shift
  local output

  if ! output="$(run_atoshell_capture "$@")"; then
    write_failure "atoshell $operation operation failed: $output"
    return 1
  fi
}

# ── Payload Helpers ───────────────────────────────────────────────────────────
actor_args_from_payload() {
  local actor
  actor="$(jq -r '.payload.actor // empty' "$request_file")"
  if [[ "$actor" =~ ^[1-9][0-9]*$ || "$actor" =~ ^agent-[1-9][0-9]*$ ]]; then
    printf '%s\n%s\n' --as "$actor"
  fi
}

read_actor_args() {
  local value
  actor_args=()
  while IFS= read -r value; do
    actor_args+=("$value")
  done < <(actor_args_from_payload)
}

state_root_json() {
  local state_root="$project_root/.atoshell"
  if command -v cygpath >/dev/null 2>&1; then
    state_root="$(cygpath -m "$state_root" 2>/dev/null || printf '%s' "$state_root")"
  fi
  printf '%s\n' "$state_root"
}

# ── Operations ────────────────────────────────────────────────────────────────
operation="$(jq -r '.operation // empty' "$request_file")"
cd "$project_root"

case "$operation" in
  list_tickets)
    status="$(jq -r '.payload.status // empty' "$request_file")"
    scope="$(jq -r '.payload.scope // empty' "$request_file")"
    if [[ -n "$status" ]]; then
      tickets_json="$(run_atoshell_json_array list_tickets list --status "$status" --json)" || exit 1
    elif [[ -n "$scope" ]]; then
      tickets_json="$(run_atoshell_json_array list_tickets list "$scope" --json)" || exit 1
    else
      queue_json="$(run_atoshell_json_array list_tickets list --json)" || exit 1
      backlog_json="$(run_atoshell_json_array list_tickets list backlog --json)" || exit 1
      done_json="$(run_atoshell_json_array list_tickets list done --json)" || exit 1
      tickets_json="$(printf '%s\n%s\n%s\n' "$queue_json" "$backlog_json" "$done_json" | jq -sc 'add')"
    fi
    write_response "$(printf '%s\n' "$tickets_json" | jq -c '{ok:true,tickets:.}')"
    ;;
  get_ticket)
    ticket_id="$(jq -r '.payload.ticket_id // empty' "$request_file")"
    [[ -n "$ticket_id" ]] || {
      write_failure "get_ticket requires payload.ticket_id."
      exit 1
    }
    ticket_json="$(run_atoshell_json_object get_ticket show "$ticket_id" --json)" || exit 1
    write_response "$(printf '%s\n' "$ticket_json" | jq -c '{ok:true,ticket:.}')"
    ;;
  ticket_policy)
    root="$(state_root_json)"
    write_response "$(jq -nc --arg root "$root" '{ok:true,complete_statuses:["Done"],integrated_success_status:"Done",ready_status:"Ready",backlog_status:"Backlog",in_progress_status:"In Progress",worker_notes:"Atoshell adapter reads and updates tickets through the local atoshell CLI on the same machine.",env:{ATOSHELL_STATE_ROOT:$root}}')"
    ;;
  worker_adapter_context)
    root="$(state_root_json)"
    write_response "$(jq -nc --arg root "$root" '{ok:true,worker_notes:"Atoshell adapter state must be read and updated through the local atoshell CLI; do not directly edit .atoshell JSON files.",env:{ATOSHELL_STATE_ROOT:$root}}')"
    ;;
  set_ticket_status)
    ticket_id="$(jq -r '.payload.ticket_id // empty' "$request_file")"
    status_value="$(jq -r '.payload.status // empty' "$request_file")"
    [[ -n "$ticket_id" && -n "$status_value" ]] || {
      write_failure "set_ticket_status requires payload.ticket_id and payload.status."
      exit 1
    }
    read_actor_args
    run_atoshell_mutation set_ticket_status move "$ticket_id" "$status_value" "${actor_args[@]}" || exit 1
    write_response "$(jq -nc --arg ticket_id "$ticket_id" --arg status "$status_value" '{ok:true,summary:("Moved Atoshell ticket " + $ticket_id + " to " + $status + ".")}')"
    ;;
  set_ticket_size)
    ticket_id="$(jq -r '.payload.ticket_id // empty' "$request_file")"
    size_value="$(jq -r '.payload.size // empty' "$request_file")"
    [[ -n "$ticket_id" && -n "$size_value" ]] || {
      write_failure "set_ticket_size requires payload.ticket_id and payload.size."
      exit 1
    }
    read_actor_args
    run_atoshell_mutation set_ticket_size edit "$ticket_id" --size "$size_value" "${actor_args[@]}" || exit 1
    write_response "$(jq -nc --arg ticket_id "$ticket_id" --arg size "$size_value" '{ok:true,summary:("Set Atoshell ticket " + $ticket_id + " size to " + $size + ".")}')"
    ;;
  post_ticket_comment)
    ticket_id="$(jq -r '.payload.ticket_id // empty' "$request_file")"
    body="$(jq -r '.payload.body // empty' "$request_file")"
    if [[ -z "$ticket_id" ]] || ! jq -e '.payload | has("body")' "$request_file" > /dev/null; then
      write_failure "post_ticket_comment requires payload.ticket_id and payload.body."
      exit 1
    fi
    read_actor_args
    run_atoshell_mutation post_ticket_comment comment "$ticket_id" "$body" "${actor_args[@]}" || exit 1
    write_response "$(jq -nc --arg ticket_id "$ticket_id" '{ok:true,summary:("Posted Atoshell ticket comment for " + $ticket_id + ".")}')"
    ;;
  *)
    write_failure "Unsupported Atoshell adapter operation: $operation"
    exit 1
    ;;
esac
