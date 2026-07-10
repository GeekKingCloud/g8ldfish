#!/usr/bin/env bash
# Neutral adapter-operation stub for g8ldfish core tests.

# ── Fixture Storage Paths ─────────────────────────────────────────────────────
stub_adapter_store_file() {
  printf '%s\n' "${ORCHESTRATOR_TEST_ADAPTER_STORE_FILE:?missing ORCHESTRATOR_TEST_ADAPTER_STORE_FILE}"
}

stub_adapter_operation_log() {
  printf '%s\n' "${ORCHESTRATOR_TEST_ADAPTER_OPERATION_LOG:?missing ORCHESTRATOR_TEST_ADAPTER_OPERATION_LOG}"
}

stub_adapter_timestamp() {
  date -u +"%Y-%m-%dT%H:%M:%SZ"
}

# ── Store Mutation Helpers ────────────────────────────────────────────────────
# Store updates go through a temp file so tests do not observe partially-written
# ticket JSON when a jq expression fails.
stub_adapter_update_store() {
  local file="$1"
  shift
  jq "$@" "$file" > "$file.tmp"
  mv "$file.tmp" "$file"
}

# ── Actor Normalization ───────────────────────────────────────────────────────
# g8ldfish may pass numeric worker ids, agent-N names, or the generic [agent]
# sentinel. The stub mirrors adapter policy by preserving only numbered actors.
stub_adapter_actor() {
  local actor="${1:-}"
  case "$actor" in
    ''|'[agent]')
      printf '[agent]\n'
      ;;
    [1-9]*)
      if [[ "$actor" =~ ^[1-9][0-9]*$ ]]; then
        printf 'agent-%s\n' "$actor"
      else
        printf '[agent]\n'
      fi
      ;;
    agent-[1-9]*)
      if [[ "$actor" =~ ^agent-[1-9][0-9]*$ ]]; then
        printf '%s\n' "$actor"
      else
        printf '[agent]\n'
      fi
      ;;
    *)
      printf '[agent]\n'
      ;;
  esac
}

# ── Adapter Operation Dispatcher ──────────────────────────────────────────────
# This implements g8ldfish's canonical adapter-operation contract against the
# temporary fixture store used by core tests.
run_test_adapter_operation() {
  local request_file="${ORCHESTRATOR_ADAPTER_REQUEST_FILE:?missing adapter request file}"
  local operation payload store_file log_file ticket_id value body actor ts occurrence fail_occurrences

  operation="$(jq -r '.operation' "$request_file")"
  payload="$(jq -c '.payload // {}' "$request_file")"
  store_file="$(stub_adapter_store_file)"
  log_file="$(stub_adapter_operation_log)"
  ts="$(stub_adapter_timestamp)"

  mkdir -p "$(dirname "$store_file")" "$(dirname "$log_file")"
  [[ -f "$store_file" ]] || printf '{"tickets":[]}\n' > "$store_file"
  jq -nc --arg operation "$operation" --argjson payload "$payload" '{operation:$operation,payload:$payload}' >> "$log_file"

  # Durable failure injection exercises adapter rollback without replacing the
  # production operation path in individual tests.
  if [[ "${ORCHESTRATOR_TEST_ADAPTER_FAIL_OPERATION:-}" == "$operation" ]]; then
    occurrence="$(jq -s --arg operation "$operation" '[.[] | select(.operation == $operation)] | length' "$log_file")"
    fail_occurrences=",${ORCHESTRATOR_TEST_ADAPTER_FAIL_OCCURRENCES:-},"
    if [[ "$fail_occurrences" == *",$occurrence,"* ]]; then
      jq -nc --arg operation "$operation" --argjson occurrence "$occurrence" \
        '{ok:false,error:("Injected " + $operation + " failure at occurrence " + ($occurrence | tostring) + ".")}' \
        > "$ORCHESTRATOR_ADAPTER_OUTPUT_FILE"
      return 0
    fi
  fi

  case "$operation" in
    list_tickets)
      if [[ -n "${ORCHESTRATOR_TEST_ADAPTER_LIST_ERROR:-}" ]]; then
        jq -nc --arg error "$ORCHESTRATOR_TEST_ADAPTER_LIST_ERROR" '{ok:false,error:$error}' > "$ORCHESTRATOR_ADAPTER_OUTPUT_FILE"
        return 0
      fi
      jq -c --arg status "$(printf '%s\n' "$payload" | jq -r '.status // empty')" '
        {
          ok: true,
          tickets: [
            .tickets[]?
            | select($status == "" or (.status // "") == $status)
          ]
        }
      ' "$store_file" > "$ORCHESTRATOR_ADAPTER_OUTPUT_FILE"
      ;;
    get_ticket)
      ticket_id="$(printf '%s\n' "$payload" | jq -r '.ticket_id')"
      jq -c --arg id "$ticket_id" '
        [.tickets[]? | select((.id | tostring) == $id)][0] as $ticket
        | if $ticket then {ok:true,ticket:$ticket} else {ok:false,error:("Ticket not found: " + $id)} end
      ' "$store_file" > "$ORCHESTRATOR_ADAPTER_OUTPUT_FILE"
      ;;
    ticket_policy)
      jq -nc '{ok:true,complete_statuses:["Done"],integrated_success_status:"Done",ready_status:"Ready",backlog_status:"Backlog",in_progress_status:"In Progress",worker_notes:"Stub adapter for g8ldfish core tests.",env:{}}' > "$ORCHESTRATOR_ADAPTER_OUTPUT_FILE"
      ;;
    set_ticket_status)
      ticket_id="$(printf '%s\n' "$payload" | jq -r '.ticket_id')"
      value="$(printf '%s\n' "$payload" | jq -r '.status')"
      actor="$(stub_adapter_actor "$(printf '%s\n' "$payload" | jq -r '.actor // empty')")"
      stub_adapter_update_store "$store_file" --arg id "$ticket_id" --arg status "$value" --arg actor "$actor" --arg ts "$ts" '
        .tickets |= map(
          if ((.id | tostring) == $id) then
            .status = $status
            | .updated_by = $actor
            | .updated_at = $ts
          else
            .
          end
        )
      '
      if [[ "${ORCHESTRATOR_TEST_ADAPTER_FAIL_AFTER_OPERATION:-}" == "$operation" ]]; then
        occurrence="$(jq -s --arg operation "$operation" '[.[] | select(.operation == $operation)] | length' "$log_file")"
        fail_occurrences=",${ORCHESTRATOR_TEST_ADAPTER_FAIL_AFTER_OCCURRENCES:-},"
        if [[ "$fail_occurrences" == *",$occurrence,"* ]]; then
          jq -nc --arg operation "$operation" --argjson occurrence "$occurrence" \
            '{ok:false,error:("Injected post-mutation " + $operation + " failure at occurrence " + ($occurrence | tostring) + ".")}' \
            > "$ORCHESTRATOR_ADAPTER_OUTPUT_FILE"
          return 0
        fi
      fi
      jq -nc --arg ticket_id "$ticket_id" --arg status "$value" '{ok:true,summary:("Set ticket " + $ticket_id + " to " + $status + ".")}' > "$ORCHESTRATOR_ADAPTER_OUTPUT_FILE"
      ;;
    set_ticket_size)
      ticket_id="$(printf '%s\n' "$payload" | jq -r '.ticket_id')"
      value="$(printf '%s\n' "$payload" | jq -r '.size')"
      actor="$(stub_adapter_actor "$(printf '%s\n' "$payload" | jq -r '.actor // empty')")"
      stub_adapter_update_store "$store_file" --arg id "$ticket_id" --arg size "$value" --arg actor "$actor" --arg ts "$ts" '
        .tickets |= map(
          if ((.id | tostring) == $id) then
            .size = $size
            | .updated_by = $actor
            | .updated_at = $ts
          else
            .
          end
        )
      '
      jq -nc --arg ticket_id "$ticket_id" --arg size "$value" '{ok:true,summary:("Set ticket " + $ticket_id + " size to " + $size + ".")}' > "$ORCHESTRATOR_ADAPTER_OUTPUT_FILE"
      ;;
    post_ticket_comment)
      ticket_id="$(printf '%s\n' "$payload" | jq -r '.ticket_id')"
      body="$(printf '%s\n' "$payload" | jq -r '.body')"
      actor="$(stub_adapter_actor "$(printf '%s\n' "$payload" | jq -r '.actor // empty')")"
      stub_adapter_update_store "$store_file" --arg id "$ticket_id" --arg body "$body" --arg actor "$actor" --arg ts "$ts" '
        .tickets |= map(
          if ((.id | tostring) == $id) then
            .comments = ((.comments // []) + [{author:$actor,text:$body,created_at:$ts}])
            | .updated_by = $actor
            | .updated_at = $ts
          else
            .
          end
        )
      '
      jq -nc --arg ticket_id "$ticket_id" '{ok:true,summary:("Posted ticket comment for " + $ticket_id + ".")}' > "$ORCHESTRATOR_ADAPTER_OUTPUT_FILE"
      ;;
    worker_adapter_context)
      jq -nc '{ok:true,worker_notes:"Stub adapter context for g8ldfish core tests.",env:{}}' > "$ORCHESTRATOR_ADAPTER_OUTPUT_FILE"
      ;;
    *)
      jq -nc --arg operation "$operation" '{ok:false,error:("Unsupported stub adapter operation: " + $operation)}' > "$ORCHESTRATOR_ADAPTER_OUTPUT_FILE"
      return 1
      ;;
  esac
}
