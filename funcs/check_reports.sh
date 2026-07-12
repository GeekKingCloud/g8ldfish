#!/usr/bin/env bash
# check_reports.sh — read-only run health reporting helpers for g8ldfish

# ── Run Selection ─────────────────────────────────────────────────────────────
_check_normalize_run_selector() {
  local selector="${1:-latest}"
  case "$selector" in
    latest)
      printf 'latest\n'
      ;;
    ''|*[!0-9]*)
      return 1
      ;;
    *)
      printf '%03d\n' "$((10#$selector))"
      ;;
  esac
}

_check_run_selector() {
  local selector="${1:-latest}" run_id

  if [[ "$selector" == 'latest' ]]; then
    run_id="$(_latest_run_id)"
    [[ -n "$run_id" ]] || _error 'No previous runs found.'
    printf '%s\n' "$run_id"
    return 0
  fi

  printf '%s\n' "$selector"
}

# ── Deterministic Next Steps ──────────────────────────────────────────────────
# `g8ldfish check` may include agent-written diagnosis, but the command
# recommendations stay deterministic so JSON consumers get predictable actions.
_check_issue_next_step() {
  local run_id="$1" issue_json="$2"
  local id reason recommended category

  id="$(printf '%s\n' "$issue_json" | jq -r '.id // empty')"
  reason="$(printf '%s\n' "$issue_json" | jq -r '.reason // empty')"
  recommended="$(printf '%s\n' "$issue_json" | jq -r '.recommended_next_step // empty')"
  category="$(printf '%s\n' "$issue_json" | jq -r '.category // empty')"

  case "$recommended:$reason:$category" in
    *timeout*:*:*|*:agent_timed_out:*|*:worker_verify_timed_out:*|*:independent_verify_timed_out:*|*:integration_verify_timed_out:*)
      printf 'g8ldfish retry %s --tickets %s --scale' "$run_id" "$id"
      ;;
    retry_continue:*:*|retry_fresh:*:*)
      printf 'g8ldfish retry %s --tickets %s' "$run_id" "$id"
      ;;
    fix_coding_agent_access:*:*|*:coding_agent_unavailable:*)
      printf 'Fix the configured coding-agent access or route, then g8ldfish retry %s --tickets %s' "$run_id" "$id"
      ;;
    await_dependencies:*:*|*:await_dependencies:*)
      printf 'Finish or rerun unfinished dependencies, then g8ldfish resume %s' "$run_id"
      ;;
    await_approval:*:*|*:capability_request_pending:*)
      printf 'Resolve the pending approval, then g8ldfish resume %s' "$run_id"
      ;;
    await_runtime:*:*|await_target_runtime:*:*)
      printf 'Grant or attach the required target runtime, then g8ldfish resume %s' "$run_id"
      ;;
    manual_review:*:*|*:manual_review:*)
      printf 'g8ldfish retry %s --tickets %s' "$run_id" "$id"
      ;;
    repair_then_retry:*:*)
      printf 'g8ldfish retry %s --tickets %s' "$run_id" "$id"
      ;;
    *)
      if [[ "$category" == 'blocked' ]]; then
        printf 'Clear the blocker, then g8ldfish resume %s' "$run_id"
      elif [[ -n "$id" ]]; then
        printf 'g8ldfish retry %s --tickets %s' "$run_id" "$id"
      else
        printf 'Inspect run %s artifacts' "$run_id"
      fi
      ;;
  esac
}

# ── Run Report Assembly ───────────────────────────────────────────────────────
_check_next_steps_json() {
  local run_id="$1" summary_json="$2"
  local steps_json='[]' issue_json step root_issue_count issue_reason

  root_issue_count="$(printf '%s\n' "$summary_json" | jq '[.issues[]? | select((.reason // "") != "await_dependencies")] | length')"

  while IFS= read -r issue_json; do
    [[ -n "$issue_json" ]] || continue
    issue_reason="$(printf '%s\n' "$issue_json" | jq -r '.reason // empty')"
    if [[ "$root_issue_count" -gt 0 && "$issue_reason" == 'await_dependencies' ]]; then
      continue
    fi
    step="$(_check_issue_next_step "$run_id" "$issue_json")"
    steps_json="$(jq -nc \
      --argjson existing "$steps_json" \
      --argjson issue "$issue_json" \
      --arg command "$step" \
      '$existing + [{
        ticket_id: ($issue.id // null),
        category: ($issue.category // "issue"),
        reason: ($issue.reason // ""),
        recommended_next_step: ($issue.recommended_next_step // ""),
        command: $command
      }]')"
  done < <(printf '%s\n' "$summary_json" | jq -c '.issues[]?')

  if [[ "$(printf '%s\n' "$steps_json" | jq 'length')" -eq 0 ]]; then
    case "$(printf '%s\n' "$summary_json" | jq -r '.status // empty')" in
      completed_pending_proof)
        steps_json="$(jq -nc --argjson pending "$(printf '%s\n' "$summary_json" | jq -c '.pending_proof // []')" '[{ticket_id:null,category:"run",reason:"pending_target_runtime_proof",recommended_next_step:"manual_target_proof",command:("Complete target-runtime proof for ticket(s): " + ($pending | join(", ")))}]')"
        ;;
      completed)
        if [[ "$(printf '%s\n' "$summary_json" | jq -r '.ready_for_pr // false')" == 'true' ]]; then
          steps_json="$(jq -nc --arg pr_message "$(printf '%s\n' "$summary_json" | jq -r '.pr_message_file // empty')" '[{ticket_id:null,category:"run",reason:"completed",recommended_next_step:"review_pr",command:(if $pr_message == "" then "Review the completed run summary." else "Review PR message: " + $pr_message end)}]')"
        elif [[ "$(printf '%s\n' "$summary_json" | jq -r '.spec_reevaluation.status // empty')" == 'unconfirmed' ]]; then
          steps_json="$(jq -nc \
            --arg run_id "$run_id" \
            '[{ticket_id:null,category:"run",reason:"final_review_unconfirmed",recommended_next_step:"final_review_recovery",command:("g8ldfish check " + $run_id + " --fix")}]')"
        else
          steps_json='[{"ticket_id":null,"category":"run","reason":"completed","recommended_next_step":"none","command":"No retry needed."}]'
        fi
        ;;
      active)
        steps_json="$(jq -nc --arg run_id "$run_id" '[{ticket_id:null,category:"run",reason:"active",recommended_next_step:"continue_run",command:("g8ldfish resume " + $run_id)}]')"
        ;;
      *)
        steps_json="$(jq -nc --arg run_id "$run_id" '[{ticket_id:null,category:"run",reason:"unknown","recommended_next_step":"inspect_run","command:"Inspect run " + $run_id + " artifacts."}]')"
        ;;
    esac
  fi

  printf '%s\n' "$steps_json"
}

_check_adapter_artifacts_json() {
  local run_id="$1"
  local adapter_dir file artifact_json

  adapter_dir="$(_orchestrator_runs_root)/$run_id/runtime/adapter"
  [[ -d "$adapter_dir" ]] || {
    printf '[]\n'
    return 0
  }

  for file in "$adapter_dir"/*-output.json; do
    [[ -f "$file" ]] || continue
    if artifact_json="$(jq -c --arg file "$file" --arg name "$(basename "$file")" '{
      file: $file,
      name: $name,
      ok: (.ok // null),
      error: (.error // null),
      tickets_type: (if has("tickets") then (.tickets | type) else null end),
      ticket_count: (if (.tickets | type) == "array" then (.tickets | length) else null end),
      nested_ticket_array_count: (if (.tickets | type) == "array" then ([.tickets[]? | select(type == "array")] | length) else 0 end),
      ticket_has_canonical_shape: (if (.ticket | type) == "object" then (.ticket | has("id") and has("title") and has("status")) else null end)
    }' "$file" 2>/dev/null)"; then
      printf '%s\n' "$artifact_json"
    else
      jq -nc --arg file "$file" --arg name "$(basename "$file")" '{file:$file,name:$name,parse_error:true}'
    fi
  done | jq -s -c '.[-10:]'
}

_check_pre_summary_report_json() {
  local run_id="$1" run_dir="$2" state_file="$3"
  local state_json='null' adapter_artifacts_json issue_json next_steps_json

  if [[ -f "$state_file" ]]; then
    state_json="$(jq -c '.' "$state_file")"
  fi
  adapter_artifacts_json="$(_check_adapter_artifacts_json "$run_id")"
  issue_json="$(jq -nc \
    --arg run_id "$run_id" \
    --arg run_dir "$run_dir" \
    --arg state_file "$state_file" \
    --argjson adapter_artifacts "$adapter_artifacts_json" \
    '{
      id: null,
      title: "Run stopped before summary creation",
      category: "failed",
      status: "failed",
      phase: "startup",
      reason: "summary_missing",
      summary: "This run stopped before summary.json was written. The failure happened before normal finalization, so check is using state and runtime artifacts instead.",
      what_goldfish_tried: "Goldfish preserved startup state and inspected available adapter artifacts.",
      recommended_fix: "Correct the startup or adapter error shown by g8ldfish check --json, then resume this run.",
      agent_fix_prompt: ("Diagnose g8ldfish run " + $run_id + " before summary creation. Inspect state.json and runtime/adapter output artifacts, correct the startup or adapter failure without weakening schema checks, then run: g8ldfish resume " + $run_id),
      recommended_next_step: "inspect_pre_summary_failure",
      unmet_acceptance: ["Run startup must complete and write summary.json."],
      unmet_proof: [],
      run_dir: $run_dir,
      state_file: (if $state_file == "" then null else $state_file end),
      evidence: {
        adapter_artifacts: $adapter_artifacts,
        adapter_output_count: ($adapter_artifacts | length),
        nested_ticket_output_count: ($adapter_artifacts | map(select((.nested_ticket_array_count // 0) > 0)) | length),
        adapter_error_count: ($adapter_artifacts | map(select((.ok // true) == false or ((.error // "") != ""))) | length)
      }
    }')"
  next_steps_json="$(jq -nc --arg run_id "$run_id" '[{
    ticket_id: null,
    category: "run",
    reason: "summary_missing",
    recommended_next_step: "inspect_pre_summary_failure",
    command: ("g8ldfish resume " + $run_id)
  }]')"

  jq -nc \
    --arg run_id "$run_id" \
    --arg run_dir "$run_dir" \
    --arg state_file "$state_file" \
    --argjson state "$state_json" \
    --argjson issue "$issue_json" \
    --argjson next_steps "$next_steps_json" \
    --argjson adapter_artifacts "$adapter_artifacts_json" \
    '{
      ok: true,
      run_id: $run_id,
      run_dir: $run_dir,
      summary_file: null,
      state_file: (if $state_file == "" then null else $state_file end),
      status: "pre_summary_failure",
      goal_status: null,
      ready_for_pr: false,
      verification_level: null,
      processed: [],
      failed: [],
      blocked: [],
      pending_proof: [],
      approval_needed: [],
      issues: [$issue],
      next_steps: $next_steps,
      summary: null,
      state: $state,
      adapter_artifacts: $adapter_artifacts
    }'
}

_check_report_json() {
  local run_id="$1" run_dir summary_file state_file summary_json next_steps_json

  run_dir="$(_orchestrator_runs_root)/$run_id"
  summary_file="$(_run_summary_file_for_id "$run_id")"
  state_file="$run_dir/state.json"
  if [[ ! -f "$summary_file" ]]; then
    _check_pre_summary_report_json "$run_id" "$run_dir" "$state_file"
    return 0
  fi

  summary_json="$(jq -c '.' "$summary_file")"
  next_steps_json="$(_check_next_steps_json "$run_id" "$summary_json")"

  jq -nc \
    --arg run_id "$run_id" \
    --arg run_dir "$run_dir" \
    --arg summary_file "$summary_file" \
    --arg state_file "$state_file" \
    --argjson summary "$summary_json" \
    --argjson next_steps "$next_steps_json" \
    '{
      ok: true,
      run_id: $run_id,
      run_dir: $run_dir,
      summary_file: $summary_file,
      state_file: (if $state_file == "" then null else $state_file end),
      status: ($summary.status // "unknown"),
      goal_status: ($summary.goal_status // null),
      ready_for_pr: ($summary.ready_for_pr // false),
      spec_reevaluation: ($summary.spec_reevaluation // null),
      recovery: ($summary.recovery // null),
      verification_level: ($summary.verification_level // null),
      processed: ($summary.processed // []),
      failed: ($summary.failed // []),
      blocked: ($summary.blocked // []),
      pending_proof: ($summary.pending_proof // []),
      approval_needed: ($summary.approval_needed // []),
      issues: ($summary.issues // []),
      next_steps: $next_steps,
      summary: $summary
    }'
}

# ── Ticket Evidence Collection ────────────────────────────────────────────────
_check_ticket_log_files_json() {
  local run_id="$1" ticket_id="$2" run_dir

  run_dir="$(_orchestrator_runs_root)/$run_id"
  find "$run_dir/logs" -maxdepth 1 -type f -name "${ticket_id}.attempt-*.log" 2>/dev/null \
    | sort \
    | jq -R -s -c 'split("\n") | map(select(. != ""))'
}

_check_ticket_completion_report_file() {
  local run_id="$1" ticket_id="$2" result_file completion_report_file run_dir

  run_dir="$(_orchestrator_runs_root)/$run_id"
  result_file="$run_dir/results/${ticket_id}.json"
  if [[ -f "$result_file" ]]; then
    completion_report_file="$(jq -r '.completion_report_file // empty' "$result_file")"
    if [[ -n "$completion_report_file" && -f "$completion_report_file" ]]; then
      printf '%s\n' "$completion_report_file"
      return 0
    fi
  fi

  find "$run_dir/notes" -maxdepth 1 -type f -name "${ticket_id}.attempt-*.completion.json" 2>/dev/null | sort | tail -n 1
}

_check_ticket_report_json() {
  local run_id="$1" ticket_id="$2"
  local run_dir state_file summary_file ticket_file result_file completion_report_file
  local state_ticket_json='null' summary_json='null' ticket_json='null' result_json='null' completion_report_json='null'
  local log_files_json latest_log_file issue_json next_steps_json status reason summary recommended category pending_proof

  run_dir="$(_orchestrator_runs_root)/$run_id"
  state_file="$run_dir/state.json"
  summary_file="$run_dir/summary.json"
  ticket_file="$run_dir/tickets/${ticket_id}.json"
  result_file="$run_dir/results/${ticket_id}.json"
  completion_report_file="$(_check_ticket_completion_report_file "$run_id" "$ticket_id")"
  log_files_json="$(_check_ticket_log_files_json "$run_id" "$ticket_id")"
  latest_log_file="$(printf '%s\n' "$log_files_json" | jq -r '.[-1] // ""')"

  if [[ -f "$state_file" ]]; then
    state_ticket_json="$(jq -c --arg id "$ticket_id" '.tickets[$id] // null' "$state_file")"
  fi
  if [[ -f "$summary_file" ]]; then
    summary_json="$(jq -c '.' "$summary_file")"
  else
    summary_file=''
  fi
  if [[ -f "$ticket_file" ]]; then
    ticket_json="$(jq -c '.' "$ticket_file")"
  fi
  if [[ -f "$result_file" ]]; then
    result_json="$(jq -c '.' "$result_file")"
  else
    result_file=''
  fi
  if [[ -n "$completion_report_file" && -f "$completion_report_file" ]]; then
    completion_report_json="$(jq -c '.' "$completion_report_file")"
  else
    completion_report_file=''
  fi

  if [[ "$state_ticket_json" == "null" && "$ticket_json" == "null" && "$result_json" == "null" ]]; then
    _error "Ticket $ticket_id was not found in run $run_id."
  fi

  status="$(jq -nr --argjson result "$result_json" --argjson state "$state_ticket_json" '$result.status // $state.phase // "unknown"')"
  reason="$(jq -nr --argjson result "$result_json" --argjson state "$state_ticket_json" '$result.reason // $state.history[-1].reason // ""')"
  summary="$(jq -nr --argjson result "$result_json" --argjson state "$state_ticket_json" '$result.summary // $state.history[-1].summary // ""')"
  recommended="$(jq -nr --argjson result "$result_json" --argjson state "$state_ticket_json" '$result.recommended_next_step // $state.next_action // ""')"
  pending_proof="$(jq -nr --argjson result "$result_json" --argjson state "$state_ticket_json" '($result.pending_proof // $state.pending_proof // false)')"
  category='ticket'
  case "$status:$reason:$pending_proof" in
    failed:*:*) category='failed' ;;
    blocked:*:*) category='blocked' ;;
    *:*:true) category='pending_proof' ;;
    completed:*:*) category='completed' ;;
  esac

  issue_json="$(jq -nc \
    --arg id "$ticket_id" \
    --arg category "$category" \
    --arg status "$status" \
    --arg reason "$reason" \
    --arg summary "$summary" \
    --arg recommended_next_step "$recommended" \
    --arg log_file "$latest_log_file" \
    --arg completion_report_file "$completion_report_file" \
    --argjson result "$result_json" \
    --argjson ticket "$ticket_json" \
    --argjson state "$state_ticket_json" \
    '{
      id:$id,
      title: ($result.title // $ticket.title // $state.title // ""),
      category:$category,
      status:$status,
      phase: ($result.phase // $state.phase // ""),
      reason:$reason,
      summary:$summary,
      error: ($result.error // null),
      attempt: ($result.attempt // $state.worker.attempt // 0),
      recommended_fix: ($result.recommended_fix // null),
      agent_fix_prompt: ($result.agent_fix_prompt // null),
      recommended_next_step:$recommended_next_step,
      unmet_acceptance: ($result.unmet_acceptance // []),
      unmet_proof: ($result.unmet_proof // []),
      log_file:$log_file,
      completion_report_file:$completion_report_file,
      verification_level: ($result.verification_level // $state.verification_level // null),
      quality_review: ($result.quality_review // $state.quality_review // null),
      independent_verification: ($result.independent_verification // $state.independent_verification // null),
      evidence: ($result.evidence // {})
    }')"
  next_steps_json="$(jq -nc --argjson issue "$issue_json" --arg command "$(_check_issue_next_step "$run_id" "$issue_json")" '[{
    ticket_id: ($issue.id // null),
    category: ($issue.category // "ticket"),
    reason: ($issue.reason // ""),
    recommended_next_step: ($issue.recommended_next_step // ""),
    command: $command
  }]')"

  jq -nc \
    --arg run_id "$run_id" \
    --arg ticket_id "$ticket_id" \
    --arg run_dir "$run_dir" \
    --arg summary_file "$summary_file" \
    --arg state_file "$state_file" \
    --arg ticket_file "$ticket_file" \
    --arg result_file "$result_file" \
    --arg completion_report_file "$completion_report_file" \
    --argjson summary "$summary_json" \
    --argjson state_ticket "$state_ticket_json" \
    --argjson ticket "$ticket_json" \
    --argjson result "$result_json" \
    --argjson completion_report "$completion_report_json" \
    --argjson log_files "$log_files_json" \
    --argjson issue "$issue_json" \
    --argjson next_steps "$next_steps_json" \
    '{
      ok: true,
      scope: "ticket",
      run_id: $run_id,
      ticket_id: $ticket_id,
      run_dir: $run_dir,
      summary_file: (if $summary_file == "" then null else $summary_file end),
      state_file: (if $state_file == "" then null else $state_file end),
      ticket_file: (if $ticket_file == "" then null else $ticket_file end),
      result_file: (if $result_file == "" then null else $result_file end),
      completion_report_file: (if $completion_report_file == "" then null else $completion_report_file end),
      status: ($issue.status // "unknown"),
      goal_status: null,
      ready_for_pr: false,
      verification_level: ($summary.verification_level // null),
      processed: [],
      failed: (if $issue.category == "failed" then [$ticket_id] else [] end),
      blocked: (if $issue.category == "blocked" then [$ticket_id] else [] end),
      pending_proof: (if $issue.category == "pending_proof" then [$ticket_id] else [] end),
      approval_needed: (if ($issue.reason == "capability_request_pending") then [$ticket_id] else [] end),
      issues: [$issue],
      next_steps: $next_steps,
      summary: $summary,
      ticket: $ticket,
      state_ticket: $state_ticket,
      result: $result,
      completion_report: $completion_report,
      log_files: $log_files
    }'
}

# ── Check Report Storage ──────────────────────────────────────────────────────
_check_reports_root() {
  local run_id="$1"
  printf '%s/check_reports\n' "$(_orchestrator_runs_root)/$run_id"
}

_check_latest_report_dir() {
  local run_id="$1"
  local ticket_id="${2:-}"
  local root report_dir

  root="$(_check_reports_root "$run_id")"
  [[ -d "$root" ]] || return 1
  report_dir="$(find "$root" -mindepth 1 -maxdepth 1 -type d -name '[0-9][0-9][0-9]' 2>/dev/null | while IFS= read -r dir; do
    [[ -s "$dir/report.md" && -s "$dir/input.json" ]] || continue
    if [[ -n "$ticket_id" ]]; then
      jq -e --arg ticket_id "$ticket_id" '(.scope // "run") == "ticket" and (.ticket_id // "") == $ticket_id' "$dir/input.json" > /dev/null 2>&1 && printf '%s\n' "$dir"
    else
      jq -e '(.scope // "run") != "ticket"' "$dir/input.json" > /dev/null 2>&1 && printf '%s\n' "$dir"
    fi
  done | sort | tail -n 1)"
  [[ -n "$report_dir" ]] || return 1
  printf '%s\n' "$report_dir"
}

_check_next_report_dir() {
  local run_id="$1"
  local root latest_name next_id

  root="$(_check_reports_root "$run_id")"
  mkdir -p "$root"
  latest_name="$(find "$root" -mindepth 1 -maxdepth 1 -type d -name '[0-9][0-9][0-9]' 2>/dev/null | sed 's#.*/##' | sort | tail -n 1)"
  if [[ -z "$latest_name" ]]; then
    next_id="001"
  else
    next_id="$(printf '%03d' "$((10#$latest_name + 1))")"
  fi
  printf '%s/%s\n' "$root" "$next_id"
}

# ── Agent Diagnosis And Fix Prompts ───────────────────────────────────────────
_check_write_agent_report_prompt() {
  local run_id="$1"
  local report_json="$2"
  local report_file="$3"
  local prompt_file="$4"
  local scope ticket_id focus

  scope="$(printf '%s\n' "$report_json" | jq -r '.scope // "run"')"
  ticket_id="$(printf '%s\n' "$report_json" | jq -r '.ticket_id // empty')"
  if [[ "$scope" == "ticket" ]]; then
    focus="Focus only on ticket ${ticket_id}. Diagnose why that ticket is failed, blocked, pending proof, or otherwise interesting. Use the ticket logs, result JSON, completion report, and state history before making recommendations."
  else
    focus='Focus on the run as a whole: current run status, affected tickets, important errors or blockers, likely cause, and exact recommended next steps.'
  fi

  _prompt_write_base_file "$prompt_file" 'prompts/check/CHECK_REPORT.md'
  _prompt_append_repository_instructions "$prompt_file"
  {
    printf '\n\n## Report File\n\n`%s`\n\n' "$report_file"
  } >> "$prompt_file"
  _prompt_append_file_with_replacements "$prompt_file" 'prompts/check/CHECK_REPORT_FOCUS.md' '__FOCUS_TEXT__' "$focus"
  {
    printf '\n\n'
    printf '## Run\n\n'
    printf -- '- Run ID: %s\n' "$run_id"
    printf -- '- Run directory: %s/%s\n\n' "$(_orchestrator_runs_root)" "$run_id"
    printf '## Deterministic Check JSON\n\n'
    printf '```json\n%s\n```\n' "$report_json"
  } >> "$prompt_file"
}

_check_write_agent_fix_prompt() {
  local run_id="$1"
  local report_file="$2"
  local fix_file="$3"
  local report_json="$4"
  local prompt_file="$5"

  _prompt_write_base_file "$prompt_file" 'prompts/check/CHECK_FIX.md'
  _prompt_append_repository_instructions "$prompt_file"
  {
    printf '\n\n## Check Report\n\n`%s`\n\n' "$report_file"
    printf '## Fix Summary File\n\n`%s`\n\n' "$fix_file"
    printf '## Run\n\n'
    printf -- '- Run ID: %s\n' "$run_id"
    printf -- '- Run directory: %s/%s\n\n' "$(_orchestrator_runs_root)" "$run_id"
    printf '## Deterministic Check JSON\n\n'
    printf '```json\n%s\n```\n' "$report_json"
  } >> "$prompt_file"
}

_check_run_agent_prompt() {
  local run_id="$1"
  local report_dir="$2"
  local prompt_file="$3"
  local log_file="$4"
  local agent_id="$5"
  local phase="$6"
  local primary_report_file="$7"
  local label="$8"
  local timeout_seconds="${CHECK_TIMEOUT:-300}"

  mkdir -p "$report_dir" "$(dirname "$log_file")"
  [[ -n "${SELECTED_CODING_AGENT:-}" || -n "${ORCHESTRATOR_CODING_AGENT_DEFAULT:-}" ]] || _error 'Set CODING_AGENT_DEFAULT or ORCHESTRATOR_CODING_AGENT_DEFAULT in .g8ldfish/config.env to run check reports.'
  _load_orchestrator_coding_agent

  (
    export ORCHESTRATOR_PROJECT_ROOT="$PROJECT_ROOT"
    export ORCHESTRATOR_CONFIG_ROOT="$CONFIG_ROOT"
    export ORCHESTRATOR_RUN_ID="$run_id"
    export ORCHESTRATOR_RUN_DIR="$(_orchestrator_runs_root)/$run_id"
    export ORCHESTRATOR_PROMPT_FILE="$prompt_file"
    export ORCHESTRATOR_AGENT_ID="$agent_id"
    export ORCHESTRATOR_CODING_AGENT ORCHESTRATOR_CODING_AGENT_MODEL
    export ORCHESTRATOR_EXECUTION_PHASE="$phase"
    export ORCHESTRATOR_TEMP_ROOT="$(_agent_temp_root)"
    _run_ai_agent_command "$timeout_seconds" "$log_file" "$agent_id" "$phase" "$primary_report_file" '' "$label"
  )
}

_check_generate_agent_report() {
  local run_id="$1"
  local report_json="$2"
  local report_dir="$3"
  local report_file input_file prompt_file log_file agent_id

  mkdir -p "$report_dir/logs"
  report_file="${report_dir}/report.md"
  input_file="${report_dir}/input.json"
  prompt_file="${report_dir}/prompt.md"
  log_file="${report_dir}/logs/report.log"
  agent_id="check-${run_id}-$(basename "$report_dir")"
  printf '%s\n' "$report_json" > "$input_file"
  _check_write_agent_report_prompt "$run_id" "$report_json" "$report_file" "$prompt_file"
  _check_run_agent_prompt "$run_id" "$report_dir" "$prompt_file" "$log_file" "$agent_id" "check" "$report_file" "Check run $run_id"
  [[ -s "$report_file" ]] || _error "Coding agent check did not write ${report_file}."
}

_check_ensure_agent_report_json() {
  local run_id="$1"
  local report_json="$2"
  local reuse_existing="${3:-false}"
  local ticket_id="${4:-}"
  local report_dir reused=false report_file input_file log_file

  if [[ "$reuse_existing" == "true" ]] && report_dir="$(_check_latest_report_dir "$run_id" "$ticket_id")"; then
    reused=true
  else
    report_dir="$(_check_next_report_dir "$run_id")"
    _check_generate_agent_report "$run_id" "$report_json" "$report_dir"
  fi

  report_file="${report_dir}/report.md"
  input_file="${report_dir}/input.json"
  log_file="${report_dir}/logs/report.log"
  jq -nc \
    --arg dir "$report_dir" \
    --arg report_file "$report_file" \
    --arg input_file "$input_file" \
    --arg log_file "$log_file" \
    --argjson reused "$reused" \
    '{dir:$dir, report_file:$report_file, input_file:$input_file, log_file:$log_file, reused:$reused}'
}

_check_run_agent_fix_json() {
  local run_id="$1"
  local report_json="$2"
  local report_meta_json="$3"
  local report_dir report_file fix_file prompt_file log_file agent_id

  report_dir="$(printf '%s\n' "$report_meta_json" | jq -r '.dir')"
  report_file="$(printf '%s\n' "$report_meta_json" | jq -r '.report_file')"
  fix_file="${report_dir}/fix.md"
  prompt_file="${report_dir}/fix-prompt.md"
  log_file="${report_dir}/logs/fix.log"
  agent_id="check-fix-${run_id}-$(basename "$report_dir")"
  _check_write_agent_fix_prompt "$run_id" "$report_file" "$fix_file" "$report_json" "$prompt_file"
  _check_run_agent_prompt "$run_id" "$report_dir" "$prompt_file" "$log_file" "$agent_id" "check_fix" "$fix_file" "Fix check run $run_id"
  [[ -s "$fix_file" ]] || _error "Coding agent check fix did not write ${fix_file}."
  jq -nc --arg fix_file "$fix_file" --arg log_file "$log_file" '{fix_file:$fix_file, log_file:$log_file}'
}

# ── Output Rendering ──────────────────────────────────────────────────────────
_check_human_run_status() {
  case "${1:-}" in
    completed) printf 'completed' ;;
    active) printf 'in progress' ;;
    blocked|partial_failure) printf 'needs attention' ;;
    awaiting_approval) printf 'waiting for approval' ;;
    completed_pending_proof) printf 'waiting for proof' ;;
    no_ready_tickets) printf 'no ready tickets' ;;
    pre_summary_failure) printf 'stopped before startup completed' ;;
    '') printf '-' ;;
    *) printf '%s' "${1//_/ }" ;;
  esac
}

_check_human_review_status() {
  case "${1:-}" in
    accomplished) printf 'passed' ;;
    partially_accomplished) printf 'incomplete' ;;
    not_accomplished) printf 'failed' ;;
    unconfirmed) printf 'not confirmed' ;;
    not_run|'') printf 'not started' ;;
    *) printf '%s' "${1//_/ }" ;;
  esac
}

_print_check_report() {
  local report_json="$1"
  local summary_file raw_status raw_review

  print_banner 'g8ldfish check'
  print_field 'Run' "$(printf '%s\n' "$report_json" | jq -r '.run_id')"
  if [[ "$(printf '%s\n' "$report_json" | jq -r '.scope // "run"')" == "ticket" ]]; then
    print_field 'Ticket' "$(printf '%s\n' "$report_json" | jq -r '.ticket_id')"
  fi
  raw_status="$(printf '%s\n' "$report_json" | jq -r '.status // empty')"
  raw_review="$(printf '%s\n' "$report_json" | jq -r '.spec_reevaluation.status // empty')"
  print_field 'Status' "$(_check_human_run_status "$raw_status")"
  print_field 'Final review' "$(_check_human_review_status "$raw_review")"
  print_field 'PR readiness' "$(printf '%s\n' "$report_json" | jq -r 'if .ready_for_pr == true then "ready" elif .ready_for_pr == false then "not ready" else "-" end')"
  print_field 'Completed' "$(printf '%s\n' "$report_json" | jq -r 'if ((.processed // []) | length) == 0 then "-" else ((.processed // []) | join(", ")) end')"
  print_field 'Failed' "$(printf '%s\n' "$report_json" | jq -r 'if ((.failed // []) | length) == 0 then "-" else ((.failed // []) | join(", ")) end')"
  print_field 'Blocked' "$(printf '%s\n' "$report_json" | jq -r 'if ((.blocked // []) | length) == 0 then "-" else ((.blocked // []) | join(", ")) end')"
  print_field 'Pending proof' "$(printf '%s\n' "$report_json" | jq -r 'if ((.pending_proof // []) | length) == 0 then "-" else ((.pending_proof // []) | join(", ")) end')"
  print_field 'Awaiting approval' "$(printf '%s\n' "$report_json" | jq -r 'if ((.approval_needed // []) | length) == 0 then "-" else ((.approval_needed // []) | join(", ")) end')"
  summary_file="$(printf '%s\n' "$report_json" | jq -r '.summary_file // empty')"
  [[ -n "$summary_file" ]] || summary_file='not written'
  print_field 'Summary' "$summary_file"
  if [[ "$(printf '%s\n' "$report_json" | jq -r 'has("check_report")')" == "true" ]]; then
    print_field 'Check report' "$(printf '%s\n' "$report_json" | jq -r '.check_report.report_file')"
  fi
  if [[ "$(printf '%s\n' "$report_json" | jq -r 'has("fix")')" == "true" ]]; then
    print_field 'Fix report' "$(printf '%s\n' "$report_json" | jq -r '.fix.fix_file')"
  fi
  if [[ "$(printf '%s\n' "$report_json" | jq -r '.recovery.status // "not_needed"')" != 'not_needed' ]]; then
    _print_check_recovery_guidance "$report_json"
  fi

  _print_check_issues "$report_json"
  _print_check_next_steps "$report_json"
}

_print_check_recovery_guidance() {
  local report_json="$1"
  local attempts what_remains next_command

  _out ''
  print_section 'Recovery Guidance'
  if [[ "$(printf '%s\n' "$report_json" | jq -r '.recovery.reason // empty')" != '' ]]; then
    print_field 'What happened' "$(printf '%s\n' "$report_json" | jq -r '.recovery.reason')"
  fi
  if [[ "$(printf '%s\n' "$report_json" | jq -r '.recovery.error // empty')" != '' ]]; then
    print_field 'Error' "$(printf '%s\n' "$report_json" | jq -r '.recovery.error')"
  fi
  attempts="$(printf '%s\n' "$report_json" | jq -r '.spec_reevaluation.final_review_attempts // .recovery.round // 0')"
  if [[ "$attempts" =~ ^[0-9]+$ && "$attempts" -gt 0 ]]; then
    print_field 'What Goldfish tried' "$attempts final-review attempt(s)"
  else
    print_field 'What Goldfish tried' 'Goldfish preserved the run artifacts and generated recovery guidance.'
  fi
  what_remains="$(printf '%s\n' "$report_json" | jq -r '((.spec_reevaluation.why_not // []) | first) // .recovery.reason // "Final review still needs confirmation."')"
  print_field 'What remains' "$what_remains"
  if [[ "$(printf '%s\n' "$report_json" | jq -r '.recovery.recommended_fix // empty')" != '' ]]; then
    print_field 'Recommended fix' "$(printf '%s\n' "$report_json" | jq -r '.recovery.recommended_fix')"
  fi
  if [[ "$(printf '%s\n' "$report_json" | jq -r '.recovery.agent_fix_prompt // empty')" != '' ]]; then
    _out ''
    print_section 'Reusable Agent Prompt'
    printf '%s\n' "$report_json" | jq -r '.recovery.agent_fix_prompt'
  fi
  next_command="$(printf '%s\n' "$report_json" | jq -r '.next_steps[0].command // empty')"
  [[ -z "$next_command" ]] || print_field 'Next command' "$next_command"
}

_print_check_issues() {
  local report_json="$1"
  local issue_count dependency_count

  issue_count="$(printf '%s\n' "$report_json" | jq '.issues | length')"
  if [[ "$issue_count" -gt 0 ]]; then
    _out ''
    print_section 'Issues'
    if [[ "${VERBOSE_OUTPUT:-false}" == 'true' ]]; then
      printf '%s\n' "$report_json" | jq -r '
        .issues[]
          | "  " + (if (.id // null) == null then "Run" else "Ticket " + (.id | tostring) end) + " (" + (.category // "issue") + ")"
          + "\n    Reason: " + ((.reason // "") | if . == "" then "unknown" else . end)
          + "\n    Summary: " + ((.summary // "") | if . == "" then "No summary captured." else . end)
          + (if ((.error // "") != "") then "\n    Error: " + .error else "" end)
          + (if ((.recommended_fix // "") != "") then "\n    Recommended fix: " + .recommended_fix else "" end)
          + (if ((.agent_fix_prompt // "") != "") then "\n    Agent fix prompt:\n      " + (.agent_fix_prompt | gsub("\n"; "\n      ")) else "" end)
          + (if ((.recommended_next_step // "") != "") then "\n    Next: " + .recommended_next_step else "" end)
          + (if ((.quality_review.status // "") != "") then
              "\n    Quality: " + (.quality_review.status // "unknown")
              + (if ((.quality_review.highest_severity // "") != "") then " (" + (.quality_review.highest_severity // "") + ")" else "" end)
              + (if ((.quality_review.report_file // "") != "") then "\n    Quality report: " + .quality_review.report_file else "" end)
              + (if (((.quality_review.findings // []) | length) > 0) then
                  "\n    Findings:"
                  + ((.quality_review.findings // [])
                    | map("\n      - [" + (.severity // "unknown") + "/" + (.category // "unknown") + "] " + (.evidence // ""))
                    | join(""))
                else "" end)
            else "" end)
          + (if ((.independent_verification.status // "") != "") then
              "\n    Independent verification: " + (.independent_verification.status // "unknown")
              + (if ((.independent_verification.candidate_sha // "") != "") then "\n    Verified candidate: " + .independent_verification.candidate_sha else "" end)
              + (if (((.independent_verification.findings // []) | length) > 0) then
                  "\n    Verification findings:"
                  + ((.independent_verification.findings // [])
                    | map("\n      - [" + (.severity // "unknown") + "/" + (.category // "unknown") + "] " + (.evidence // ""))
                    | join(""))
                else "" end)
            else "" end)
          + (if ((.log_file // "") != "") then "\n    Log: " + .log_file else "" end)
          + (if (.evidence.worker_exit_code? != null) then "\n    Exit: " + (.evidence.worker_exit_code | tostring) else "" end)
          + (if ((.completion_report_file // "") != "") then "\n    Completion: " + .completion_report_file else "" end)
          + "\n"
      ' | while IFS= read -r line; do
        _out "$line"
      done
    else
      printf '%s\n' "$report_json" | jq -r '
        . as $report
        | $report.issues[]
          | select((.reason // "") != "await_dependencies")
          | . as $issue
          | (($report.next_steps // []) | map(select((.ticket_id // null) == ($issue.id // null))) | first | .command // "") as $command
          | ((.evidence.automated_repair_attempts // .attempt // 0) | tonumber) as $attempts
          | "  " + (if (.id // null) == null then "Run needs attention" else "Ticket " + (.id | tostring) + " needs attention" end)
          + "\n    What happened: " + ((.summary // "") | if . == "" then "No summary was captured." else . end)
          + (if $attempts > 0 then
              "\n    What Goldfish tried: " + ($attempts | tostring) + " automatic attempt" + (if $attempts == 1 then "." else "s." end)
              + (if (.evidence.automated_repair_exhausted // false) then " The configured retry limit was reached." else "" end)
            elif ((.what_goldfish_tried // "") != "") then "\n    What Goldfish tried: " + .what_goldfish_tried
            else "\n    What Goldfish tried: Goldfish preserved the failure artifacts for diagnosis." end)
          + "\n    What remains:"
          + (if (((.unmet_acceptance // []) | length) + ((.unmet_proof // []) | length)) > 0 then
              ((.unmet_acceptance // []) | map("\n      - " + .) | join(""))
              + ((.unmet_proof // []) | map("\n      - " + .) | join(""))
            elif ((.recommended_fix // "") != "") then "\n      - " + .recommended_fix
            else "\n      - The recorded ticket failure still needs to be corrected." end)
          + (if ((.error // "") != "") then "\n    Error: " + .error else "" end)
          + (if ((.recommended_fix // "") != "") then "\n    Recommended fix: " + .recommended_fix else "" end)
          + (if ((.agent_fix_prompt // "") != "") then "\n\n    Reusable agent prompt:\n      " + (.agent_fix_prompt | gsub("\n"; "\n      ")) else "" end)
          + (if $command != "" then "\n\n    Next command: " + $command else "" end)
          + "\n"
      ' | while IFS= read -r line; do
        _out "$line"
      done
      dependency_count="$(printf '%s\n' "$report_json" | jq '[.issues[] | select((.reason // "") == "await_dependencies")] | length')"
      if [[ "$dependency_count" -gt 0 ]]; then
        _outf '  Waiting: %s ticket(s) will continue after the issue above is fixed.\n' "$dependency_count"
      fi
    fi
  fi
}

_print_check_next_steps() {
  local report_json="$1"
  local next_count root_issue_count

  next_count="$(printf '%s\n' "$report_json" | jq '.next_steps | length')"
  [[ "$next_count" -gt 0 ]] || return 0
  root_issue_count="$(printf '%s\n' "$report_json" | jq '[.issues[]? | select((.reason // "") != "await_dependencies")] | length')"
  if [[ "${VERBOSE_OUTPUT:-false}" != 'true' && ( "$root_issue_count" -gt 0 || "$(printf '%s\n' "$report_json" | jq -r '.recovery.status // "not_needed"')" != 'not_needed' ) ]]; then
    return 0
  fi
  _out ''
  print_section 'Recommended Steps'
  printf '%s\n' "$report_json" | jq -r '
    .next_steps[]
    | if (.ticket_id // null) == null then
        "  - " + .command
      else
        "  - Ticket " + (.ticket_id | tostring) + ": " + .command
      end
  ' | while IFS= read -r line; do
    _out "$line"
  done
}
