#!/usr/bin/env bash
# Test worker adapter body for the Atoshell adapter fixture.

atoshell_test_root() {
  printf '%s/.atoshell\n' "$ORCHESTRATOR_PROJECT_ROOT"
}

atoshell_test_log_failure() {
  local operation="$1" message="$2"
  write_adapter_output "$(jq -nc --arg operation "$operation" --arg message "$message" '{ok:false,error:("Atoshell " + $operation + " failed: " + $message)}')"
}

atoshell_test_actor_arg() {
  local actor="${1:-}"
  case "$actor" in
    [1-9]*)
      [[ "$actor" =~ ^[1-9][0-9]*$ ]] && printf '%s\n' "$actor"
      ;;
    agent-[1-9]*)
      [[ "$actor" =~ ^agent-[1-9][0-9]*$ ]] && printf '%s\n' "$actor"
      ;;
  esac
}

atoshell_test_run_json() {
  local operation="$1"
  shift
  local output
  if ! output="$(atoshell "$@" 2>&1 </dev/null)"; then
    atoshell_test_log_failure "$operation" "$output"
    return 1
  fi
  printf '%s\n' "$output"
}

atoshell_test_run_mutation() {
  local operation="$1"
  shift
  local output
  if ! output="$(atoshell "$@" 2>&1 </dev/null)"; then
    atoshell_test_log_failure "$operation" "$output"
    return 1
  fi
  return 0
}

atoshell_test_list_payload() {
  local request_file="$1"
  local status scope tickets_json queue_json backlog_json done_json
  status="$(jq -r '.payload.status // empty' "$request_file")"
  scope="$(jq -r '.payload.scope // empty' "$request_file")"

  if [[ -n "$status" ]]; then
    tickets_json="$(atoshell_test_run_json list_tickets list --status "$status" --json)" || return 1
  elif [[ -n "$scope" ]]; then
    tickets_json="$(atoshell_test_run_json list_tickets list "$scope" --json)" || return 1
  else
    queue_json="$(atoshell_test_run_json list_tickets list --json)" || return 1
    backlog_json="$(atoshell_test_run_json list_tickets list backlog --json)" || return 1
    done_json="$(atoshell_test_run_json list_tickets list done --json)" || return 1
    tickets_json="$(printf '%s\n%s\n%s\n' "$queue_json" "$backlog_json" "$done_json" | jq -sc 'add')" || return 1
  fi
  write_adapter_output "$(printf '%s\n' "$tickets_json" | jq -c '{ok:true,tickets:.}')"
}

atoshell_test_mutation_args_with_actor() {
  local request_file="$1"
  local actor
  actor="$(atoshell_test_actor_arg "$(jq -r '.payload.actor // empty' "$request_file")")"
  if [[ -n "$actor" ]]; then
    printf '%s\n' --as "$actor"
  fi
}

atoshell_test_read_actor_args() {
  local request_file="$1" value
  actor_args=()
  while IFS= read -r value; do
    actor_args+=("$value")
  done < <(atoshell_test_mutation_args_with_actor "$request_file")
  return 0
}

run_test_adapter_operation() {
  local request_file="${ORCHESTRATOR_ADAPTER_REQUEST_FILE:?missing adapter request file}"
  local operation adapter ticket_id value comment_text ticket_json
  local -a actor_args

  operation="$(jq -r '.operation' "$request_file")"
  adapter="${ORCHESTRATOR_ADAPTER:-$(jq -r '.adapter' "$request_file")}"
  if [[ "$adapter" != "atoshell" ]]; then
    write_adapter_output "$(jq -nc --arg adapter "$adapter" '{ok:false,error:("Unsupported adapter in Atoshell test worker: " + $adapter)}')"
    return 1
  fi

  if [[ -n "${TEST_BIN_ROOT:-}" ]]; then
    export PATH="$TEST_BIN_ROOT:$PATH"
  fi
  cd "$ORCHESTRATOR_PROJECT_ROOT"
  case "$operation" in
    list_tickets)
      atoshell_test_list_payload "$request_file"
      ;;
    get_ticket)
      ticket_id="$(jq -r '.payload.ticket_id' "$request_file")"
      ticket_json="$(atoshell_test_run_json get_ticket show "$ticket_id" --json)" || return 1
      write_adapter_output "$(printf '%s\n' "$ticket_json" | jq -c '{ok:true,ticket:.}')"
      ;;
    ticket_policy)
      write_adapter_output "$(jq -nc --arg root "$(atoshell_test_root)" '{ok:true,complete_statuses:["Done"],integrated_success_status:"Done",ready_status:"Ready",backlog_status:"Backlog",in_progress_status:"In Progress",worker_notes:"Atoshell adapter reads and updates tickets through the local atoshell CLI on the same machine.",env:{ATOSHELL_STATE_ROOT:$root}}')"
      ;;
    set_ticket_status)
      ticket_id="$(jq -r '.payload.ticket_id' "$request_file")"
      value="$(jq -r '.payload.status' "$request_file")"
      atoshell_test_read_actor_args "$request_file"
      atoshell_test_run_mutation set_ticket_status move "$ticket_id" "$value" "${actor_args[@]}" || return 1
      write_adapter_output "$(jq -nc --arg ticket_id "$ticket_id" --arg status "$value" '{ok:true,summary:("Moved Atoshell ticket " + $ticket_id + " to " + $status + ".")}')"
      ;;
    set_ticket_size)
      ticket_id="$(jq -r '.payload.ticket_id' "$request_file")"
      value="$(jq -r '.payload.size' "$request_file")"
      atoshell_test_read_actor_args "$request_file"
      atoshell_test_run_mutation set_ticket_size edit "$ticket_id" --size "$value" "${actor_args[@]}" || return 1
      write_adapter_output "$(jq -nc --arg ticket_id "$ticket_id" --arg size "$value" '{ok:true,summary:("Set Atoshell ticket " + $ticket_id + " size to " + $size + ".")}')"
      ;;
    post_ticket_comment)
      ticket_id="$(jq -r '.payload.ticket_id' "$request_file")"
      comment_text="$(jq -r '.payload.body' "$request_file")"
      atoshell_test_read_actor_args "$request_file"
      atoshell_test_run_mutation post_ticket_comment comment "$ticket_id" "$comment_text" "${actor_args[@]}" || return 1
      write_adapter_output "$(jq -nc --arg ticket_id "$ticket_id" '{ok:true,summary:("Posted Atoshell ticket comment for " + $ticket_id + ".")}')"
      ;;
    worker_adapter_context)
      write_adapter_output "$(jq -nc --arg root "$(atoshell_test_root)" '{ok:true,worker_notes:"Atoshell adapter state must be read and updated through the local atoshell CLI; do not directly edit .atoshell JSON files.",env:{ATOSHELL_STATE_ROOT:$root}}')"
      ;;
    *)
      write_adapter_output "$(jq -nc --arg operation "$operation" '{ok:false,error:("Unsupported Atoshell adapter operation: " + $operation)}')"
      return 1
      ;;
  esac
}
