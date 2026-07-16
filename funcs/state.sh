#!/usr/bin/env bash
# state.sh — run-state ledger helpers for g8ldfish orchestration

# ── Run Paths ─────────────────────────────────────────────────────────────────
_run_state_file() {
  printf '%s/state.json' "$RUN_DIR"
}

_run_scratchpad_dir() {
  printf '%s/scratchpad' "$RUN_DIR"
}

_run_synthesis_file() {
  printf '%s/implementation-brief.md' "$(_run_scratchpad_dir)"
}

_ticket_scratchpad_dir() {
  local ticket_id="$1"
  printf '%s/ticket-%s' "$(_run_scratchpad_dir)" "$ticket_id"
}

_atomic_replace_canonical_file() {
  local target="$1" label="${2:-runtime artifact}" tmp

  tmp="${target}.tmp"
  _path_has_symlink_component_below_project "$target" \
    && _error "Refusing to write $label through a symbolic-link path: $target"
  [[ ! -L "$target" ]] || _error "Refusing to replace symbolic-link $label: $target"
  [[ ! -L "$tmp" ]] || _error "Refusing to use symbolic-link temporary file for $label: $tmp"
  if [[ -e "$tmp" ]]; then
    [[ -f "$tmp" ]] || _error "Refusing to replace non-file temporary path for $label: $tmp"
    rm -f "$tmp"
  fi
  if ! (umask 077; set -o noclobber; : > "$tmp") 2>/dev/null; then
    _error "Could not reserve the canonical temporary file for $label: $tmp"
  fi
  if ! cat > "$tmp"; then
    rm -f "$tmp"
    _error "Could not write temporary $label: $tmp"
  fi
  mv "$tmp" "$target"
}

# ── Ledger Initialization ─────────────────────────────────────────────────────
# The state file is the durable coordinator ledger. Helpers in this module write
# through jq temp files so shell callers do not hand-edit nested JSON.
_state_is_enabled() {
  [[ -n "${RUN_DIR:-}" ]]
}

_state_init() {
  _state_is_enabled || return 0

  mkdir -p "$RUN_DIR"
  mkdir -p "$(_run_scratchpad_dir)"
  _path_has_symlink_component_below_project "$(_run_state_file)" \
    && _error "Refusing to use run state through a symbolic-link path: $(_run_state_file)"
  [[ ! -L "$(_run_state_file)" ]] || _error "Refusing to use symbolic-link run state: $(_run_state_file)"

  if [[ -s "$(_run_state_file)" ]] && jq -e 'type == "object"' "$(_run_state_file)" > /dev/null 2>&1; then
    return 0
  fi

  jq -n \
    --arg run_id "$RUN_ID" \
    --arg run_dir "$RUN_DIR" \
    --arg integration_branch "${INTEGRATION_BRANCH:-}" \
    --arg integration_dir "${INTEGRATION_DIR:-}" \
    --arg scratchpad_dir "$(_run_scratchpad_dir)" \
    --arg verification_level "${VERIFICATION_LEVEL:-medium}" \
    '{
      run_id: $run_id,
      run_dir: $run_dir,
      integration_branch: (if $integration_branch == "" then null else $integration_branch end),
      integration_dir: (if $integration_dir == "" then null else $integration_dir end),
      scratchpad_dir: $scratchpad_dir,
      config: {
        synthesis_step: true,
        verification_level: $verification_level,
        scratchpad: true
      },
      run_verification: {},
      tickets: {}
    }' | _atomic_replace_canonical_file "$(_run_state_file)" 'run state'
}

_state_with_run_metadata() {
  [[ -f "$(_run_state_file)" ]] || _state_init
  jq \
    --arg integration_branch "${INTEGRATION_BRANCH:-}" \
    --arg integration_dir "${INTEGRATION_DIR:-}" \
    '.integration_branch = (if $integration_branch == "" then .integration_branch else $integration_branch end)
     | .integration_dir = (if $integration_dir == "" then .integration_dir else $integration_dir end)' \
    "$(_run_state_file)" | _atomic_replace_canonical_file "$(_run_state_file)" 'run state'
}

# ── Ticket Field Access ───────────────────────────────────────────────────────
_state_get_ticket_attempt() {
  local ticket_id="$1"
  if [[ ! -f "$(_run_state_file)" ]]; then
    printf '0\n'
    return 0
  fi
  jq -r --arg id "$ticket_id" '.tickets[$id].attempt // 0' "$(_run_state_file)"
}

_state_get_ticket_field() {
  local ticket_id="$1" field="$2"
  [[ -f "$(_run_state_file)" ]] || return 0
  jq -r --arg id "$ticket_id" --arg field "$field" '.tickets[$id][$field] // empty' "$(_run_state_file)"
}

# ── Timing Helpers ────────────────────────────────────────────────────────────
_format_duration_seconds() {
  local total_seconds="$1"
  local days hours minutes seconds

  [[ "$total_seconds" =~ ^[0-9]+$ ]] || return 1
  days=$((total_seconds / 86400))
  hours=$(((total_seconds % 86400) / 3600))
  minutes=$(((total_seconds % 3600) / 60))
  seconds=$((total_seconds % 60))

  if (( days > 0 )); then
    printf '%sd %sh %sm %ss\n' "$days" "$hours" "$minutes" "$seconds"
  elif (( hours > 0 )); then
    printf '%sh %sm %ss\n' "$hours" "$minutes" "$seconds"
  elif (( minutes > 0 )); then
    printf '%sm %ss\n' "$minutes" "$seconds"
  else
    printf '%ss\n' "$seconds"
  fi
}

_state_ticket_elapsed_seconds() {
  local ticket_id="$1" worker_interval_cap quality_interval_cap
  [[ -f "$(_run_state_file)" ]] || return 0
  worker_interval_cap="$((${WORKER_TIMEOUT_XL:-2700} + ${WORKER_TIMEOUT_FAIL_BUFFER:-300} + 10))"
  quality_interval_cap="$((${QUALITY_REVIEW_TIMEOUT:-600} + 10))"
  jq -r \
    --arg id "$ticket_id" \
    --argjson worker_interval_cap "$worker_interval_cap" \
    --argjson quality_interval_cap "$quality_interval_cap" '
    def parse_ts:
      if type != "string" then
        null
      elif test("Z$") then
        try fromdateiso8601 catch null
      elif test("^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}[+-][0-9]{2}:[0-9]{2}$") then
        try (
          capture("^(?<date>[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2})(?<sign>[+-])(?<hours>[0-9]{2}):(?<minutes>[0-9]{2})$")
          | ((if .sign == "+" then 1 else -1 end) * ((.hours | tonumber) * 3600 + (.minutes | tonumber) * 60)) as $offset
          | (.date + "Z" | fromdateiso8601) - $offset
        ) catch null
      else
        null
      end;
    (.tickets[$id] // {}) as $ticket
    | (($ticket.phase_history // [])
      | if type == "array" then . else [] end
      | map(select(type == "object") | {
          phase: (.phase // ""),
          next_action: (.next_action // ""),
          timestamp: (.timestamp | parse_ts),
          max_duration_seconds: (
            if ((.max_duration_seconds // null) | type) == "number" and .max_duration_seconds > 0
            then .max_duration_seconds
            else null end
          )
        })
      | map(select(.timestamp != null))) as $events
    | if ($events | length) < 2 then
        empty
      else
        reduce range(0; ($events | length) - 1) as $index (
          0;
          . + (
            if ($events[$index].next_action == "running"
                or ($events[$index].phase == "implement" and $events[$index].next_action == "")) then
              (($events[$index + 1].timestamp - $events[$index].timestamp) | floor | if . < 0 then 0 else . end) as $elapsed
              | if $events[$index].next_action != "running" then
                  $elapsed
                else
                  ($events[$index].max_duration_seconds
                    // (if $events[$index].phase == "verify" then $quality_interval_cap else $worker_interval_cap end)) as $cap
                  | if $elapsed > $cap then $cap else $elapsed end
                end
            else 0 end
          )
        )
      end
  ' "$(_run_state_file)"
}

_state_get_ticket_proof_auto_repair_count() {
  local ticket_id="$1"
  if [[ ! -f "$(_run_state_file)" ]]; then
    printf '0\n'
    return 0
  fi
  jq -r --arg id "$ticket_id" '.tickets[$id].proof_auto_repair_count // 0' "$(_run_state_file)"
}

_state_scheduled_ticket_proof_auto_repair_ids() {
  if [[ ! -f "$(_run_state_file)" ]]; then
    printf '[]\n'
    return 0
  fi
  jq -c '[
    .tickets // {} | to_entries[]
    | select(.value.proof_auto_repair_scheduled == true)
    | .key
  ]' "$(_run_state_file)"
}

_state_schedule_ticket_proof_auto_repair() {
  local ticket_id="$1" allowed="${2:-0}" policy_source="${3:-unknown}" timestamp
  [[ -f "$(_run_state_file)" ]] || _state_init
  timestamp="$(_timestamp)"
  [[ "$allowed" =~ ^[0-9]+$ ]] || allowed=0
  jq --arg id "$ticket_id" --arg timestamp "$timestamp" --arg policy_source "$policy_source" --argjson allowed "$allowed" '
    .tickets[$id].proof_auto_repair_scheduled_count = ((.tickets[$id].proof_auto_repair_scheduled_count // 0) + 1)
    | .tickets[$id].proof_auto_repair_allowed = $allowed
    | .tickets[$id].proof_auto_repair_policy_source = $policy_source
    | .tickets[$id].phase = "retrying"
    | .tickets[$id].next_action = "retry_continue"
    | .tickets[$id].proof_auto_repair_scheduled = true
    | .tickets[$id].updated_at = $timestamp
    | .tickets[$id].phase_history += [{
        phase:"retrying",
        next_action:"retry_continue",
        timestamp:$timestamp
      }]
  ' "$(_run_state_file)" | _atomic_replace_canonical_file "$(_run_state_file)" 'run state'
}

_state_mark_ticket_proof_auto_repair_started() {
  local ticket_id="$1" attempt="${2:-}" timestamp attempt_id
  [[ -f "$(_run_state_file)" ]] || return 0
  [[ "$attempt" =~ ^[0-9]+$ ]] || return 1
  timestamp="$(_timestamp)"
  attempt_id="${ticket_id}:${attempt}"
  jq --arg id "$ticket_id" --arg timestamp "$timestamp" --arg attempt_id "$attempt_id" '
    if .tickets[$id].proof_auto_repair_scheduled == true
      and (.tickets[$id].proof_auto_repair_attempt_id // "") != $attempt_id then
      .tickets[$id].proof_auto_repair_scheduled = false
      | .tickets[$id].proof_auto_repair_count = ((.tickets[$id].proof_auto_repair_count // 0) + 1)
      | .tickets[$id].proof_auto_repair_attempt_id = $attempt_id
      | .tickets[$id].proof_auto_repair_started_at = $timestamp
    else . end
  ' "$(_run_state_file)" | _atomic_replace_canonical_file "$(_run_state_file)" 'run state'
}

_state_ticket_elapsed_text() {
  local ticket_id="$1" seconds
  seconds="$(_state_ticket_elapsed_seconds "$ticket_id")"
  [[ "$seconds" =~ ^[0-9]+$ ]] || return 1
  _format_duration_seconds "$seconds"
}

# ── Ticket Lifecycle Writes ───────────────────────────────────────────────────
_state_register_ticket() {
  local ticket_file="$1" phase="$2" next_action="$3" attempt="${4:-0}" execution_policy_json="${5:-null}"
  [[ -f "$(_run_state_file)" ]] || _state_init

  jq \
    --argjson ticket "$(jq -c '.' "$ticket_file")" \
    --arg phase "$phase" \
    --arg next_action "$next_action" \
    --arg timestamp "$(_timestamp)" \
    --argjson attempt "$attempt" \
    --argjson execution_policy "$execution_policy_json" \
    '
      ($ticket.id | tostring) as $ticket_id
      | .tickets[$ticket_id] = (
        (.tickets[$ticket_id] // {
          id: $ticket_id,
          title: $ticket.title,
          verification: {},
          history: [],
          phase_history: []
        })
        | .title = $ticket.title
        | .execution_policy = (.execution_policy // $execution_policy)
        | .phase = $phase
        | .attempt = (if $attempt > 0 then $attempt else (.attempt // 0) end)
        | .next_action = $next_action
        | .updated_at = $timestamp
        | .phase_history += [{
            phase: $phase,
            next_action: $next_action,
            timestamp: $timestamp
          }]
      )
    ' "$(_run_state_file)" | _atomic_replace_canonical_file "$(_run_state_file)" 'run state'
}

_state_record_ticket_contract_snapshot() {
  local ticket_id="$1" attempt="$2" ticket_contract_oid="$3" verification_contract_json="$4" execution_policy_json="$5"
  local existing_oid existing_verification_contract existing_execution_policy existing_attempt_contract
  [[ -f "$(_run_state_file)" ]] || _state_init
  [[ "$attempt" =~ ^[0-9]+$ && "$attempt" -gt 0 ]] \
    || _error "Cannot record ticket #$ticket_id contract snapshot with invalid attempt '$attempt'."
  [[ "$ticket_contract_oid" =~ ^[0-9a-fA-F]{40,64}$ ]] \
    || _error "Cannot record ticket #$ticket_id contract snapshot with an invalid object id."
  printf '%s\n' "$verification_contract_json" | jq -e 'type == "object"' >/dev/null 2>&1 \
    || _error "Cannot record ticket #$ticket_id contract snapshot with an invalid verification contract."
  printf '%s\n' "$execution_policy_json" | jq -e 'type == "object"' >/dev/null 2>&1 \
    || _error "Cannot record ticket #$ticket_id contract snapshot with an invalid execution policy."
  existing_oid="$(jq -r --arg id "$ticket_id" '.tickets[$id].ticket_contract_oid // empty' "$(_run_state_file)")"
  [[ -z "$existing_oid" || "$existing_oid" == "$ticket_contract_oid" ]] \
    || _error "Ticket #$ticket_id contract changed between attempts; refusing to reopen its verification or execution policy."
  if [[ -n "$existing_oid" ]]; then
    existing_verification_contract="$(jq -cS --arg id "$ticket_id" '.tickets[$id].verification_contract' "$(_run_state_file)")"
    existing_execution_policy="$(jq -cS --arg id "$ticket_id" '.tickets[$id].execution_policy' "$(_run_state_file)")"
    [[ "$existing_verification_contract" == "$(printf '%s\n' "$verification_contract_json" | jq -cS '.')" ]] \
      || _error "Ticket #$ticket_id verification contract changed between attempts."
    [[ "$existing_execution_policy" == "$(printf '%s\n' "$execution_policy_json" | jq -cS '.')" ]] \
      || _error "Ticket #$ticket_id execution policy changed between attempts."
  fi
  existing_attempt_contract="$(jq -c --arg id "$ticket_id" --arg attempt "$attempt" '.tickets[$id].attempt_contracts[$attempt] // empty' "$(_run_state_file)")"
  if [[ -n "$existing_attempt_contract" ]]; then
    printf '%s\n' "$existing_attempt_contract" | jq -e \
      --arg oid "$ticket_contract_oid" \
      --argjson verification_contract "$verification_contract_json" \
      --argjson execution_policy "$execution_policy_json" \
      '.ticket_contract_oid == $oid and .verification_contract == $verification_contract and .execution_policy == $execution_policy' >/dev/null \
      || _error "Ticket #$ticket_id attempt $attempt contract snapshot conflicts with its recorded state."
  fi

  jq \
    --arg id "$ticket_id" \
    --arg attempt "$attempt" \
    --arg ticket_contract_oid "$ticket_contract_oid" \
    --arg timestamp "$(_timestamp)" \
    --argjson verification_contract "$verification_contract_json" \
    --argjson execution_policy "$execution_policy_json" \
    '
      .tickets[$id] = (
        (.tickets[$id] // {id:$id,title:$id,verification:{},history:[],phase_history:[]})
        | .execution_policy = (.execution_policy // $execution_policy)
        | .verification_contract = $verification_contract
        | .ticket_contract_oid = $ticket_contract_oid
        | .attempt_contracts = ((.attempt_contracts // {}) + {
            ($attempt): {
              ticket_contract_oid:$ticket_contract_oid,
              verification_contract:$verification_contract,
              execution_policy:$execution_policy,
              recorded_at:$timestamp
            }
          })
        | .updated_at = $timestamp
      )
    ' "$(_run_state_file)" | _atomic_replace_canonical_file "$(_run_state_file)" 'run state'
}

_state_record_ticket_attempt() {
  local ticket_id="$1" attempt="$2" phase="$3" next_action="$4"
  [[ -f "$(_run_state_file)" ]] || _state_init

  jq \
    --arg id "$ticket_id" \
    --arg phase "$phase" \
    --arg next_action "$next_action" \
    --arg timestamp "$(_timestamp)" \
    --argjson attempt "$attempt" \
    '
      def valid_execution_timestamp:
        type == "string"
        and test("^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(Z|[+-][0-9]{2}:[0-9]{2})$");
      .tickets[$id] = (
        (.tickets[$id] // {
          id: $id,
          title: $id,
          verification: {},
          history: [],
          phase_history: []
        })
        | .phase = $phase
        | .attempt = $attempt
        | .implementation_attempt_count = (
            if $phase == "implement" then
              ((.implementation_attempt_count // 0) + 1)
            else
              (.implementation_attempt_count // 0)
            end
          )
        | .next_action = $next_action
        | .updated_at = $timestamp
        | if $next_action == "running" and ((.execution_started_at | valid_execution_timestamp) | not) then
            .execution_started_at = $timestamp
          else . end
        | .phase_history += [{
            phase: $phase,
            next_action: $next_action,
            timestamp: $timestamp
          }]
      )
    ' "$(_run_state_file)" | _atomic_replace_canonical_file "$(_run_state_file)" 'run state'
}

# ── Worker And Verification Results ───────────────────────────────────────────
_state_record_worker() {
  local ticket_id="$1" phase="$2" next_action="$3" result_file="$4"
  [[ -f "$(_run_state_file)" ]] || _state_init

  jq \
    --arg id "$ticket_id" \
    --arg phase "$phase" \
    --arg next_action "$next_action" \
    --arg timestamp "$(_timestamp)" \
    --argjson result "$(jq -c '.' "$result_file")" \
    '
      .tickets[$id] = (
        (.tickets[$id] // {
          id: $id,
          title: ($result.title // $id),
          verification: {},
          history: [],
          phase_history: []
        })
        | .title = ($result.title // .title)
        | .phase = $phase
        | .attempt = ($result.attempt // .attempt // 0)
        | .next_action = $next_action
        | .worker = {
            agent_id: ($result.agent_id // empty),
            branch: ($result.branch // empty),
            worktree: ($result.worktree // empty)
          }
        | .updated_at = $timestamp
        | .phase_history += [{
            phase: $phase,
            next_action: $next_action,
            timestamp: $timestamp
          }]
        | .history += [{
            attempt: ($result.attempt // .attempt // 0),
            phase: ($result.phase // $phase),
            status: ($result.status // "unknown"),
            reason: ($result.reason // ""),
            summary: ($result.summary // ""),
            recommended_next_step: ($result.recommended_next_step // $next_action),
            branch: ($result.branch // ""),
            worktree: ($result.worktree // ""),
            timestamp: $timestamp
          }]
      )
    ' "$(_run_state_file)" | _atomic_replace_canonical_file "$(_run_state_file)" 'run state'
}

_state_record_verification() {
  local ticket_id="$1" verification_kind="$2" verification_status="$3" evidence_file="${4:-}" next_action="${5:-}"
  [[ -f "$(_run_state_file)" ]] || _state_init

  jq \
    --arg id "$ticket_id" \
    --arg verification_kind "$verification_kind" \
    --arg verification_status "$verification_status" \
    --arg evidence_file "$evidence_file" \
    --arg next_action "$next_action" \
    --arg timestamp "$(_timestamp)" \
    '
      .tickets[$id] = (
        (.tickets[$id] // {
          id: $id,
          title: $id,
          verification: {},
          history: [],
          phase_history: []
        })
        | .verification[$verification_kind] = {
            status: $verification_status,
            evidence_file: (if $evidence_file == "" then null else $evidence_file end),
            updated_at: $timestamp
          }
        | .next_action = (if $next_action == "" then .next_action else $next_action end)
        | .updated_at = $timestamp
        | .phase_history += [{
            phase: (.phase // "verify"),
            next_action: (if $next_action == "" then (.next_action // "") else $next_action end),
            timestamp: $timestamp
          }]
      )
    ' "$(_run_state_file)" | _atomic_replace_canonical_file "$(_run_state_file)" 'run state'
}

_state_increment_ticket_capability_grants() {
  local ticket_id="$1"
  [[ -f "$(_run_state_file)" ]] || _state_init

  jq \
    --arg id "$ticket_id" \
    --arg timestamp "$(_timestamp)" \
    '
      .tickets[$id] = (
        (.tickets[$id] // {id:$id,title:$id,verification:{},history:[],phase_history:[]})
        | .capability_grant_count = ((.capability_grant_count // 0) + 1)
        | .updated_at = $timestamp
      )
    ' "$(_run_state_file)" | _atomic_replace_canonical_file "$(_run_state_file)" 'run state'
  jq -r --arg id "$ticket_id" '.tickets[$id].capability_grant_count' "$(_run_state_file)"
}

_state_sync_result_metadata() {
  local ticket_id="$1" result_file="$2"
  [[ -f "$(_run_state_file)" ]] || _state_init

  jq \
    --arg id "$ticket_id" \
    --arg timestamp "$(_timestamp)" \
    --argjson result "$(jq -c '.' "$result_file")" \
    '
      .tickets[$id] = (
        (.tickets[$id] // {
          id: $id,
          title: ($result.title // $id),
          verification: {},
          history: [],
          phase_history: []
        })
        | .title = ($result.title // .title)
        | .completion_verdict = ($result.completion_verdict // null)
        | .unmet_acceptance = ($result.unmet_acceptance // [])
        | .unmet_proof = ($result.unmet_proof // [])
        | .proof_status = ($result.proof_status // null)
        | .implementation_status = ($result.implementation_status // null)
        | .local_verification_status = ($result.local_verification_status // null)
        | .cleanup_status = ($result.cleanup_status // null)
        | .block_classification = ($result.block_classification // null)
        | .provisional_integration = ($result.provisional_integration // false)
        | .pending_proof = ($result.pending_proof // false)
        | .completion_report_file = ($result.completion_report_file // null)
        | .verification_contract = ($result.verification_contract // null)
        | .verification_level = ($result.verification_level // null)
        | .quality_review = ($result.quality_review // null)
        | .independent_verification = ($result.independent_verification // null)
        | .execution_policy = (.execution_policy // $result.execution_policy // null)
        | .updated_at = $timestamp
      )
    ' "$(_run_state_file)" | _atomic_replace_canonical_file "$(_run_state_file)" 'run state'
}

# ── Run Outcome Writes ────────────────────────────────────────────────────────
_state_prepare_run_finalization() {
  [[ -f "$(_run_state_file)" ]] || _state_init

  jq \
    --arg timestamp "$(_timestamp)" \
    '
      .ready_for_pr = false
      | .finalization_pending = true
      | .updated_at = $timestamp
    ' "$(_run_state_file)" | _atomic_replace_canonical_file "$(_run_state_file)" 'run state'
}

_state_record_run_final_outcome() {
  local reevaluation_json="$1" goal_status="$2" ready_for_pr="$3" recovery_json="$4"
  [[ -f "$(_run_state_file)" ]] || _state_init

  jq \
    --arg timestamp "$(_timestamp)" \
    --arg goal_status "$goal_status" \
    --argjson ready_for_pr "$(if [[ "$ready_for_pr" == 'true' ]]; then printf 'true'; else printf 'false'; fi)" \
    --argjson reevaluation "$reevaluation_json" \
    --argjson recovery "$recovery_json" \
    '
      .run_verification.spec_reevaluation = ($reevaluation + {updated_at: $timestamp})
      | .goal_status = $goal_status
      | .ready_for_pr = $ready_for_pr
      | .recovery = $recovery
      | del(.finalization_pending)
      | .updated_at = $timestamp
    ' "$(_run_state_file)" | _atomic_replace_canonical_file "$(_run_state_file)" 'run state'
}

_state_mark_ticket_phase() {
  local ticket_id="$1" phase="$2" next_action="$3" max_duration_seconds="${4:-}"
  [[ -f "$(_run_state_file)" ]] || _state_init

  jq \
    --arg id "$ticket_id" \
    --arg phase "$phase" \
    --arg next_action "$next_action" \
    --arg max_duration_seconds "$max_duration_seconds" \
    --arg timestamp "$(_timestamp)" \
    '
      .tickets[$id] = (
        (.tickets[$id] // {
          id: $id,
          title: $id,
          verification: {},
          history: [],
          phase_history: []
        })
        | .phase = $phase
        | .next_action = $next_action
        | .updated_at = $timestamp
        | .phase_history += [{
            phase: $phase,
            next_action: $next_action,
            timestamp: $timestamp,
            max_duration_seconds: (
              if ($max_duration_seconds | test("^[0-9]+$")) and ($max_duration_seconds | tonumber) > 0
              then ($max_duration_seconds | tonumber)
              else null end
            )
          }]
      )
    ' "$(_run_state_file)" | _atomic_replace_canonical_file "$(_run_state_file)" 'run state'
}

# ── Recovery Writes ───────────────────────────────────────────────────────────
_state_record_recovery() {
  local ticket_id="$1" recovery_status="$2" reason="$3" summary="$4" commit_sha="${5:-}" integrated_commit_sha="${6:-}"
  [[ -f "$(_run_state_file)" ]] || _state_init

  jq \
    --arg id "$ticket_id" \
    --arg recovery_status "$recovery_status" \
    --arg reason "$reason" \
    --arg summary "$summary" \
    --arg commit_sha "$commit_sha" \
    --arg integrated_commit_sha "$integrated_commit_sha" \
    --arg timestamp "$(_timestamp)" \
    '
      .tickets[$id] = (
        (.tickets[$id] // {
          id: $id,
          title: $id,
          verification: {},
          history: [],
          phase_history: []
        })
        | .updated_at = $timestamp
        | .history += [{
            phase: "recover",
            status: $recovery_status,
            reason: $reason,
            summary: $summary,
            commit_sha: (if $commit_sha == "" then null else $commit_sha end),
            integrated_commit_sha: (if $integrated_commit_sha == "" then null else $integrated_commit_sha end),
            timestamp: $timestamp
          }]
      )
    ' "$(_run_state_file)" | _atomic_replace_canonical_file "$(_run_state_file)" 'run state'
}
