#!/usr/bin/env bash
# capabilities.sh — orchestration runtime capability helpers for g8ldfish

# Capability request, approval-pending, and follow-up comment helpers.

# ── Capability Artifact Paths ─────────────────────────────────────────────────
_run_request_artifacts_dir() {
  printf '%s/requests\n' "$RUN_DIR"
}

_run_decisions_dir() {
  printf '%s/decisions\n' "$RUN_DIR"
}

_capability_request_artifact_file() {
  local request_id="$1"
  printf '%s/%s.json\n' "$(_run_request_artifacts_dir)" "$request_id"
}

_capability_decision_artifact_file() {
  local request_id="$1"
  printf '%s/%s.json\n' "$(_run_decisions_dir)" "$request_id"
}

# ── Request Classification ────────────────────────────────────────────────────
_capability_request_next_action() {
  local request_type="$1"
  case "$request_type" in
    permission) printf 'await_approval\n' ;;
    bootstrap) printf 'await_bootstrap\n' ;;
    runtime) printf 'await_runtime\n' ;;
    *) printf 'manual_review\n' ;;
  esac
}

_capability_request_block_classification() {
  local request_type="$1"
  case "$request_type" in
    permission) printf 'permission_required\n' ;;
    bootstrap) printf 'bootstrap_required\n' ;;
    runtime) printf 'runtime_required\n' ;;
    *) printf 'external_blocker\n' ;;
  esac
}

# ── Approval Decisions ────────────────────────────────────────────────────────
_approval_decision_mode() {
  local ticket_id="${1:-}"
  local mode=""

  if [[ -n "$ticket_id" ]]; then
    mode="$(_ticket_effective_execution_mode "$ticket_id")"
  else
    mode="$(_orchestrator_active_policy_mode)"
  fi
  if [[ "$mode" == 'dangerous' ]]; then
    printf 'dangerous\n'
    return 0
  fi

  printf 'cli\n'
}

# ── Request Normalization ─────────────────────────────────────────────────────
# Worker-submitted capability requests are treated as untrusted input until they
# pass this schema and enum normalization.
_capability_request_json() {
  local ticket_id="$1" attempt="$2" request_type="$3" request_subtype="$4" source="$5" summary="$6" justification="$7" requested_action="$8" risk="$9"
  local extra_json="${10-}"
  local request_id timestamp

  if [[ -z "$extra_json" ]]; then
    extra_json='{}'
  fi

  timestamp="$(_timestamp)"
  request_id="$(printf '%s-%s-a%s-%s-%s-%s' "$RUN_ID" "$ticket_id" "$attempt" "$request_type" "$request_subtype" "$(date +%s%N 2>/dev/null || date +%s)")"
  jq -n \
    --arg id "$request_id" \
    --arg ticket_id "$ticket_id" \
    --argjson attempt "$attempt" \
    --arg type "$request_type" \
    --arg subtype "$request_subtype" \
    --arg source "$source" \
    --arg summary "$summary" \
    --arg justification "$justification" \
    --arg requested_action "$requested_action" \
    --arg risk "$risk" \
    --arg status 'pending' \
    --arg timestamp "$timestamp" \
    --argjson extra "$extra_json" \
    '{
      id:$id,
      ticket_id:$ticket_id,
      attempt:$attempt,
      type:$type,
      subtype:$subtype,
      source:$source,
      summary:$summary,
      justification:$justification,
      requested_action:$requested_action,
      risk:$risk,
      status:$status,
      created_at:$timestamp
    } + $extra'
}

_normalize_worker_capability_request_json() {
  local request_file="$1" ticket_id="$2" attempt="$3"
  local request_type="" request_subtype="" summary="" justification="" requested_action="" risk="" extra_json='{}'

  jq -e '
    type == "object"
    and ((.type // "") | type == "string")
    and ((.subtype // "") | type == "string")
  ' "$request_file" > /dev/null 2>&1 || return 3

  request_type="$(jq -r '.type // empty' "$request_file")"
  request_subtype="$(jq -r '.subtype // empty' "$request_file")"
  case "$request_type/$request_subtype" in
    permission/command_escalation|bootstrap/git_safe_directory|bootstrap/temp_root|bootstrap/project_runtime|runtime/target_runtime_access) ;;
    *) return 4 ;;
  esac
  summary="$(jq -r '.summary // "Worker requested a missing g8ldfish capability."' "$request_file")"
  justification="$(jq -r '.justification // "The worker reported it cannot continue honestly without this capability."' "$request_file")"
  requested_action="$(jq -r '.requested_action // "Resolve the requested capability and retry the preserved worktree."' "$request_file")"
  risk="$(jq -r '.risk // "medium"' "$request_file")"
  case "$risk" in
    low|medium|high) ;;
    *) return 5 ;;
  esac
  extra_json="$(jq -c '
    {
      target_runtime: (.target_runtime // empty)
    }
    | if .target_runtime == "" then {} else . end
  ' "$request_file")"
  _capability_request_json "$ticket_id" "$attempt" "$request_type" "$request_subtype" 'worker' "$summary" "$justification" "$requested_action" "$risk" "$extra_json"
}

_latest_capability_request_from_inbox() {
  local ticket_id="$1" attempt="$2"
  local inbox_dir="" request_file="" request_count=0

  inbox_dir="$(_ticket_request_inbox_dir "$ticket_id" "$attempt")"
  [[ -d "$inbox_dir" ]] || return 1

  request_count="$(find "$inbox_dir" -maxdepth 1 -type f -name '*.json' 2>/dev/null | wc -l | tr -d '[:space:]')"
  [[ "$request_count" =~ ^[0-9]+$ ]] || return 2
  [[ "$request_count" -gt 0 ]] || return 1
  [[ "$request_count" -eq 1 ]] || return 2
  request_file="$(find "$inbox_dir" -maxdepth 1 -type f -name '*.json' 2>/dev/null | head -n 1)"
  _normalize_worker_capability_request_json "$request_file" "$ticket_id" "$attempt"
}

_capability_consecutive_grant_count() {
  local result_file="$1" previous_result_file="${2:-}"
  local current_fingerprint previous_fingerprint previous_count=0

  current_fingerprint="$(jq -c '.active_request | {type:(.type // ""),subtype:(.subtype // ""),target_runtime:(.target_runtime // ""),requested_action:(.requested_action // ""),risk:(.risk // "")}' "$result_file")"
  if [[ -n "$previous_result_file" && -f "$previous_result_file" ]]; then
    previous_fingerprint="$(jq -c '.active_request | {type:(.type // ""),subtype:(.subtype // ""),target_runtime:(.target_runtime // ""),requested_action:(.requested_action // ""),risk:(.risk // "")}' "$previous_result_file")"
    previous_count="$(jq -r '.evidence.consecutive_capability_grants // 0' "$previous_result_file")"
  else
    previous_fingerprint=''
  fi
  if [[ "$current_fingerprint" == "$previous_fingerprint" && "$previous_count" =~ ^[0-9]+$ ]]; then
    printf '%s\n' "$((previous_count + 1))"
  else
    printf '1\n'
  fi
}

_approval_cli_reply_decision_json() {
  local reply="${1:-}" read_status="${2:-0}"
  local decision='pending' decision_reason='The CLI approval prompt left the request pending.'

  if [[ "$read_status" -ne 0 ]]; then
    decision_reason='The CLI approval prompt could not read a decision and left the request pending.'
  else
    case "$(printf '%s' "$reply" | tr '[:upper:]' '[:lower:]')" in
      y|yes|grant|granted)
        decision='granted'
        decision_reason='A human approved the request through the CLI approval prompt.'
        ;;
      n|no|deny|denied)
        decision='denied'
        decision_reason='A human denied the request through the CLI approval prompt.'
        ;;
      *)
        ;;
    esac
  fi

  jq -n     --arg decision "$decision"     --arg decision_reason "$decision_reason"     '{
      decision:$decision,
      decision_reason:$decision_reason
    }'
}

_approval_cli_prompt_request() {
  local request_json="$1"

  printf '
[orchestrator] Ticket %s requests %s/%s
'     "$(printf '%s
' "$request_json" | jq -r '.ticket_id')"     "$(printf '%s
' "$request_json" | jq -r '.type')"     "$(printf '%s
' "$request_json" | jq -r '.subtype')" >&2
  printf '[orchestrator] %s
' "$(printf '%s
' "$request_json" | jq -r '.summary')" >&2
  printf '[orchestrator] Approve? [y]es / [n]o / [p]ending: ' >&2
}

_capability_request_decision_json() {
  local request_json="$1"
  local decision_mode="" decision="" decided_by="" decision_reason="" applied_action=""
  local request_type="" request_id="" ticket_id=""
  local timestamp=""

  request_type="$(printf '%s\n' "$request_json" | jq -r '.type')"
  request_id="$(printf '%s\n' "$request_json" | jq -r '.id')"
  ticket_id="$(printf '%s\n' "$request_json" | jq -r '.ticket_id // empty')"
  decision_mode="$(_approval_decision_mode "$ticket_id")"
  timestamp="$(_timestamp)"

  case "$decision_mode" in
    dangerous)
      decided_by='dangerous'
      if [[ "$request_type" == 'runtime' ]]; then
        decision='pending'
        decision_reason='Dangerous mode can bypass approvals, but it cannot provide a missing target runtime.'
      else
        decision='granted'
        decision_reason='Run-wide dangerous mode auto-granted this capability request.'
      fi
      ;;
    cli)
      if [[ -t 0 ]]; then
        local reply="" read_status=0 cli_decision_json='{}'
        _approval_cli_prompt_request "$request_json"
        if read -r reply; then
          read_status=0
        else
          read_status=$?
        fi
        cli_decision_json="$(_approval_cli_reply_decision_json "$reply" "$read_status")"
        decision="$(printf '%s
' "$cli_decision_json" | jq -r '.decision')"
        decision_reason="$(printf '%s
' "$cli_decision_json" | jq -r '.decision_reason')"
        decided_by='cli'
      else
        decision='pending'
        decided_by='cli'
        decision_reason='The CLI approval prompt requires an interactive terminal, so the request remains pending.'
      fi
      ;;
  esac

  if [[ "$decision" == 'granted' ]]; then
    case "$request_type" in
      permission)
        applied_action='dangerous_retry'
        ;;
      bootstrap)
        applied_action='retry_with_bootstrap_context'
        ;;
      runtime)
        applied_action='grant_runtime_capability'
        ;;
    esac
  fi

  jq -n     --arg request_id "$request_id"     --arg decision "$decision"     --arg decided_by "$decided_by"     --arg decision_reason "$decision_reason"     --arg applied_action "$applied_action"     --arg timestamp "$timestamp"     '{
      request_id:$request_id,
      decision:$decision,
      decided_by:$decided_by,
      decision_reason:$decision_reason,
      applied_action:(if $applied_action == "" then null else $applied_action end),
      timestamp:$timestamp
    }'
}

# ── Persistence And Result Projection ─────────────────────────────────────────
_persist_capability_request_json() {
  local request_json="$1"
  local artifact_file=""
  artifact_file="$(_capability_request_artifact_file "$(printf '%s\n' "$request_json" | jq -r '.id')")"
  printf '%s\n' "$request_json" > "$artifact_file"
  printf '%s\n' "$artifact_file"
}

_persist_capability_decision_json() {
  local decision_json="$1"
  local artifact_file=""
  artifact_file="$(_capability_decision_artifact_file "$(printf '%s\n' "$decision_json" | jq -r '.request_id')")"
  printf '%s\n' "$decision_json" > "$artifact_file"
  printf '%s\n' "$artifact_file"
}

_write_capability_request_result() {
  local result_file="$1" ticket_id="$2" ticket_title="$3" attempt="$4" branch="$5" worktree="$6" agent_id="$7" log_file="$8"
  local agent_changelog_file="$9" agent_lessons_file="${10}" completion_report_file="${11}" retry_mode="${12}" verification_contract_json="${13}"
  local completion_report_json="${14}" implementation_status="${15}" local_verification_status="${16}" cleanup_status="${17}" request_json="${18}" decision_json="${19}"
  local request_type="" request_subtype="" request_status="" result_status="" reason="" summary="" recommended_fix="" agent_fix_prompt="" recommended_next_step="" block_classification=""
  local proof_status='not_required'
  local unmet_proof_json='[]'
  local decision_value=""
  local commit_sha="${20:-}"
  local commit_failure_reason="${21:-}"
  local assigned_base_sha="${22:-}"
  local commit_candidate='false'

  request_type="$(printf '%s\n' "$request_json" | jq -r '.type')"
  request_subtype="$(printf '%s\n' "$request_json" | jq -r '.subtype')"
  request_status="$(printf '%s\n' "$request_json" | jq -r '.status // "pending"')"
  decision_value="$(printf '%s\n' "$decision_json" | jq -r '.decision // "pending"')"
  recommended_next_step="$(_capability_request_next_action "$request_type")"
  block_classification="$(_capability_request_block_classification "$request_type")"
  recommended_fix="$(printf '%s\n' "$request_json" | jq -r '.requested_action // "Provide the requested capability, then retry this ticket."')"
  agent_fix_prompt="$(printf 'Prepare this machine so g8ldfish ticket %s can continue. The worker requested capability %s/%s. Request: %s Justification: %s Do not change product code to bypass the missing capability. Confirm the capability is actually available, then run g8ldfish resume %s.' \
    "$ticket_id" "$request_type" "$request_subtype" \
    "$(printf '%s\n' "$request_json" | jq -r '.requested_action // "Resolve the requested capability."')" \
    "$(printf '%s\n' "$request_json" | jq -r '.justification // "The worker cannot continue honestly without it."')" \
    "$RUN_ID")"

  if [[ "$request_type" == 'runtime' || "$(printf '%s\n' "$verification_contract_json" | jq -r '.completion_mode // "local_only"')" == 'target_runtime_required' ]]; then
    proof_status='pending_target_runtime'
    unmet_proof_json="$(printf '%s\n' "$verification_contract_json" | jq -c '.required_proof // []')"
  fi

  case "$request_status:$decision_value" in
    granted:granted)
      result_status='blocked'
      reason='capability_request_granted'
      summary="Granted g8ldfish capability request ${request_type}/${request_subtype}. Retrying the preserved worktree next."
      recommended_next_step='retry_continue'
      ;;
    denied:denied)
      result_status='failed'
      reason='capability_request_denied'
      summary="g8ldfish denied capability request ${request_type}/${request_subtype}. The requested access must be resolved before retrying."
      recommended_next_step='manual_review'
      ;;
    failed:failed)
      result_status='failed'
      reason='capability_request_resolution_failed'
      summary="g8ldfish could not resolve capability request ${request_type}/${request_subtype} automatically."
      recommended_next_step='manual_review'
      ;;
    *)
      result_status='blocked'
      reason='capability_request_pending'
      summary="$(printf '%s\n' "$request_json" | jq -r '.summary')"
      ;;
  esac

  if [[ -n "$commit_failure_reason" ]]; then
    result_status='failed'
    reason="$commit_failure_reason"
    summary="$(_result_summary_for_reason "$commit_failure_reason" 'implement')"
    recommended_next_step="$(_recommended_next_step_for_reason "$commit_failure_reason")"
  fi

  if [[ "$request_type" == 'runtime' \
    && -z "$commit_failure_reason" \
    && "$decision_value" == 'pending' \
    && "$proof_status" == 'pending_target_runtime' \
    && "$implementation_status" == 'complete' \
    && "$local_verification_status" == 'passed' \
    && "$cleanup_status" == 'complete' \
    && -n "$commit_sha" ]]; then
    result_status='blocked'
    reason='target_runtime_verification_missing'
    summary='Implementation and local verification passed, but target-runtime proof is unavailable on this host.'
    recommended_next_step='manual_target_proof'
    commit_candidate='true'
  fi

  jq -n \
    --arg id "$ticket_id" \
    --arg title "$ticket_title" \
    --arg status "$result_status" \
    --arg reason "$reason" \
    --arg agent_id "$agent_id" \
    --arg branch "$branch" \
    --arg worktree "$worktree" \
    --arg commit_sha "$commit_sha" \
    --arg assigned_base_sha "$assigned_base_sha" \
    --arg log_file "$log_file" \
    --arg agent_changelog_file "$agent_changelog_file" \
    --arg agent_lessons_file "$agent_lessons_file" \
    --arg completion_report_file "$completion_report_file" \
    --arg phase 'blocked' \
    --arg summary "$summary" \
    --arg recommended_fix "$recommended_fix" \
    --arg agent_fix_prompt "$agent_fix_prompt" \
    --arg recommended_next_step "$recommended_next_step" \
    --arg retry_mode "$retry_mode" \
    --arg completion_verdict 'blocked' \
    --arg proof_status "$proof_status" \
    --arg implementation_status "$implementation_status" \
    --arg local_verification_status "$local_verification_status" \
    --arg cleanup_status "$cleanup_status" \
    --arg block_classification "$block_classification" \
    --argjson attempt "$attempt" \
    --argjson commit_candidate "$commit_candidate" \
    --argjson provisional_integration 'false' \
    --argjson verification_contract "$verification_contract_json" \
    --argjson completion_report "$completion_report_json" \
    --argjson unmet_acceptance '[]' \
    --argjson unmet_proof "$unmet_proof_json" \
    --argjson request "$request_json" \
    --argjson decision "$decision_json" \
    '{
      id:$id,
      title:$title,
      status:$status,
      reason:$reason,
      agent_id:$agent_id,
      branch:$branch,
      worktree:$worktree,
      commit_sha:$commit_sha,
      assigned_base_sha:$assigned_base_sha,
      log_file:$log_file,
      agent_changelog_file:$agent_changelog_file,
      agent_lessons_file:$agent_lessons_file,
      completion_report_file:$completion_report_file,
      phase:$phase,
      attempt:$attempt,
      summary:$summary,
      recommended_fix:$recommended_fix,
      agent_fix_prompt:$agent_fix_prompt,
      recommended_next_step:$recommended_next_step,
      retry_mode:$retry_mode,
      completion_verdict:$completion_verdict,
      unmet_acceptance:$unmet_acceptance,
      unmet_proof:$unmet_proof,
      proof_status:$proof_status,
      implementation_status:$implementation_status,
      local_verification_status:$local_verification_status,
      cleanup_status:$cleanup_status,
      block_classification:(if $block_classification == "" then null else $block_classification end),
      commit_candidate:$commit_candidate,
      provisional_integration:$provisional_integration,
      verification_contract:$verification_contract,
      completion_report:$completion_report,
      active_request:$request,
      request_decision:$decision
    }' > "$result_file"
}

_state_record_request_from_result() {
  local ticket_id="$1" result_file="$2"
  local state_file="" request_json=""

  state_file="$(_run_state_file)"
  [[ -f "$state_file" ]] || return 0
  request_json="$(jq -c '.active_request // null' "$result_file")"
  [[ "$request_json" != 'null' ]] || return 0

  jq --arg ticket_id "$ticket_id" --argjson request "$request_json" '
    .tickets[$ticket_id].requests = (((.tickets[$ticket_id].requests // []) | map(select(.id != $request.id))) + [$request])
    | .tickets[$ticket_id].active_request = (if (($request.status // "pending") == "pending") then $request else null end)
  ' "$state_file" > "$state_file.tmp"
  mv "$state_file.tmp" "$state_file"
}

_apply_result_capability_decision() {
  local result_file="$1"
  local request_json="" decision="" request_type="" ticket_id="" target_runtime="" file=""

  decision="$(jq -r '.request_decision.decision // empty' "$result_file")"
  [[ "$decision" == 'granted' ]] || return 0

  request_json="$(jq -c '.active_request // null' "$result_file")"
  [[ "$request_json" != 'null' ]] || return 0
  request_type="$(printf '%s\n' "$request_json" | jq -r '.type')"
  ticket_id="$(jq -r '.id' "$result_file")"

  case "$request_type" in
    permission)
      file="$(_policy_grants_file)"
      if [[ ! -f "$file" ]] || ! jq -e 'type == "object"' "$file" > /dev/null 2>&1; then
        printf '%s\n' '{"dangerous_tickets":[]}' > "$file"
      fi
      jq --arg ticket_id "$ticket_id" '.dangerous_tickets = (((.dangerous_tickets // []) + [$ticket_id]) | unique)' "$file" > "$file.tmp"
      mv "$file.tmp" "$file"
      ;;
    runtime)
      target_runtime="$(printf '%s\n' "$request_json" | jq -r '.target_runtime // empty')"
      if [[ -z "$target_runtime" ]]; then
        target_runtime="$(jq -r '.verification_contract.target_runtime // empty' "$result_file")"
      fi
      [[ -n "$target_runtime" ]] || return 0
      file="$(_runtime_capability_grants_file)"
      if [[ -f "$file" ]] && jq -e 'type == "object"' "$file" > /dev/null 2>&1; then
        jq --arg runtime "$target_runtime" '.grants = (((.grants // []) + [$runtime]) | unique)' "$file" > "$file.tmp"
        mv "$file.tmp" "$file"
        return 0
      fi
      if [[ ! -f "$file" ]] || ! jq -e 'type == "array"' "$file" > /dev/null 2>&1; then
        printf '[]\n' > "$file"
      fi
      jq --arg runtime "$target_runtime" '(. + [$runtime]) | unique' "$file" > "$file.tmp"
      mv "$file.tmp" "$file"
      ;;
  esac
}

# ── Approval Pending List ─────────────────────────────────────────────────────
_pending_remove_id() {
  local pending_json="$1" ticket_id="$2"
  printf '%s\n' "$pending_json" | jq --arg id "$ticket_id" 'map(select(. != $id))'
}

_pending_add_id() {
  local pending_json="$1" ticket_id="$2"
  printf '%s\n' "$pending_json" | jq --arg id "$ticket_id" 'if index($id) == null then . + [$id] else . end'
}

_pending_prepend_id() {
  local pending_json="$1" ticket_id="$2"
  printf '%s\n' "$pending_json" | jq --arg id "$ticket_id" '[$id] + map(select(. != $id))'
}

_approval_pending_file() {
  printf '%s/approval-pending.json' "$ORCHESTRATOR_ROOT"
}

_approval_pending_ids_json() {
  local file
  file="$(_approval_pending_file)"
  if [[ -f "$file" ]]; then
    jq -c '[.tickets[]? | (.id // empty) | tostring | select(length > 0)]' "$file" 2>/dev/null || printf '[]\n'
  else
    printf '[]\n'
  fi
}

_current_approval_pending_ids_json() {
  _approval_pending_ids_json
}

_approval_pending_bypass_enabled() {
  if [[ "$(_approval_decision_mode)" == 'dangerous' ]]; then
    printf 'true\n'
  else
    printf 'false\n'
  fi
}

_approval_pending_has_id() {
  local ticket_id="$1"
  if printf '%s\n' "$(_approval_pending_ids_json)" | jq -e --arg id "$ticket_id" 'index($id) != null' > /dev/null 2>&1; then
    printf 'true\n'
  else
    printf 'false\n'
  fi
}

_approval_pending_add() {
  local ticket_id="$1" result_file="${2:-}"
  local file existing added_at reason summary next_step request_type request_subtype ready_status

  file="$(_approval_pending_file)"
  existing='{"tickets":[]}'
  [[ -f "$file" ]] && existing="$(cat "$file")"
  added_at="$(_timestamp)"
  if [[ -f "$result_file" ]]; then
    reason="$(jq -r '.reason // empty' "$result_file")"
    summary="$(jq -r '.summary // empty' "$result_file")"
    next_step="$(jq -r '.recommended_next_step // empty' "$result_file")"
    request_type="$(jq -r '.active_request.type // empty' "$result_file")"
    request_subtype="$(jq -r '.active_request.subtype // empty' "$result_file")"
  else
    reason=''
    summary=''
    next_step=''
    request_type=''
    request_subtype=''
  fi
  ready_status="$(_adapter_operation_ready_status)"

  printf '%s\n' "$existing" | jq \
    --arg id "$ticket_id" \
    --arg run_id "$RUN_ID" \
    --arg added_at "$added_at" \
    --arg reason "$reason" \
    --arg summary "$summary" \
    --arg next_step "$next_step" \
    --arg request_type "$request_type" \
    --arg request_subtype "$request_subtype" \
    --arg ready_status "$ready_status" '
    .tickets = ((.tickets // []) | map(select((.id // "") != $id)) + [{
      id: $id,
      run_id: $run_id,
      added_at: $added_at,
      worker_status: "Awaiting Approval",
      ticket_status: $ready_status,
      reason: (if $reason == "" then null else $reason end),
      summary: (if $summary == "" then null else $summary end),
      next_step: (if $next_step == "" then null else $next_step end),
      request_type: (if $request_type == "" then null else $request_type end),
      request_subtype: (if $request_subtype == "" then null else $request_subtype end)
    }])
  ' > "$file"
}

_approval_pending_remove() {
  local ticket_id="$1"
  local file existing

  file="$(_approval_pending_file)"
  [[ -f "$file" ]] || return 0
  existing="$(cat "$file")"
  printf '%s\n' "$existing" | jq --arg id "$ticket_id" '.tickets = ((.tickets // []) | map(select((.id // "") != $id)))' > "$file"
}

# ── Follow-Up Comments ────────────────────────────────────────────────────────
_result_needs_approval_follow_up() {
  local result_file="$1"
  local reason next_step request_status decision request_type

  [[ -f "$result_file" ]] || {
    printf 'false\n'
    return 0
  }

  reason="$(jq -r '.reason // empty' "$result_file")"
  next_step="$(jq -r '.recommended_next_step // empty' "$result_file")"
  request_status="$(jq -r '.active_request.status // empty' "$result_file")"
  decision="$(jq -r '.request_decision.decision // empty' "$result_file")"
  request_type="$(jq -r '.active_request.type // empty' "$result_file")"

  case "$request_status:$decision:$reason:$next_step:$request_type" in
    pending:pending:capability_request_pending:*:permission|pending:pending:capability_request_pending:*:bootstrap|pending::capability_request_pending:*:permission|pending::capability_request_pending:*:bootstrap|pending:*:*:await_approval:*|pending:*:*:await_bootstrap:*)
      printf 'true\n'
      ;;
    *)
      printf 'false\n'
      ;;
  esac
}

_post_result_approval_comment() {
  local ticket_id="$1" result_file="$2" fallback_body="${3:-}"
  local comment_body="" actor=""
  actor="$(_adapter_operation_mutation_actor_from_result_file "$result_file")"

  if comment_body="$(_result_capability_request_comment "$result_file")"; then
    _adapter_operation_post_ticket_comment "$ticket_id" "$comment_body" "$actor"
  elif [[ -n "$fallback_body" ]]; then
    _adapter_operation_post_ticket_comment "$ticket_id" "$fallback_body" "$actor"
  fi
}
