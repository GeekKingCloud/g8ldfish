#!/usr/bin/env bash
# tasks.sh — reusable non-ticket coding-agent task helpers for g8ldfish

# ── Task Artifacts ────────────────────────────────────────────────────────────
# Agent tasks are advisory/non-ticket jobs. Each task gets its own request,
# prompt, output, and log artifacts so shell can validate or fall back safely.
_agent_task_root() {
  if [[ -n "${ORCHESTRATOR_AGENT_TASK_ROOT:-}" ]]; then
    printf '%s\n' "$ORCHESTRATOR_AGENT_TASK_ROOT"
  else
    printf '%s/agent_tasks\n' "$ORCHESTRATOR_ROOT"
  fi
}

_agent_task_next_dir() {
  local task_name="$1"
  local root="${2:-}" next_id
  [[ -n "$root" ]] || root="$(_agent_task_root)"
  root="$root/$task_name"
  mkdir -p "$root"
  next_id="$(
    find "$root" -maxdepth 1 -mindepth 1 -type d -name '[0-9][0-9][0-9]' 2>/dev/null \
      | sed 's#.*/##' \
      | sort -n \
      | tail -n 1
  )"
  if [[ -z "$next_id" ]]; then
    next_id='001'
  else
    next_id="$(printf '%03d' "$((10#$next_id + 1))")"
  fi
  printf '%s/%s\n' "$root" "$next_id"
}

# ── Prompt Assembly ───────────────────────────────────────────────────────────
_agent_task_write_prompt() {
  local prompt_file="$1" prompt_asset="$2" request_file="$3" output_file="$4"

  _prompt_write_base_file "$prompt_file" "$prompt_asset"
  _prompt_append_repository_instructions "$prompt_file"
  {
    printf '\n\n## Task Files\n\n'
    printf -- '- Request JSON: `%s`\n' "$request_file"
    printf -- '- Output JSON: `%s`\n' "$output_file"
    printf '\nRead the request JSON exactly as written. Write exactly one JSON object to the output file. Do not mutate g8ldfish state files, adapter state, git branches, or run lifecycle artifacts unless this prompt explicitly names a writable output file.\n'
  } >> "$prompt_file"
}

# ── Agent Launch ──────────────────────────────────────────────────────────────
# The coding agent may draft or assess, but it must write only the requested
# output JSON. g8ldfish core remains responsible for state, git, and lifecycle
# decisions after validation.
_agent_task_git_status_snapshot() {
  local worktree="$1"
  shift || true
  local ignored_path rel_path status_line status_path
  local -a ignored_exact=() ignored_dirs=()

  for ignored_path in "${@}"; do
    [[ -n "$ignored_path" ]] || continue
    case "$ignored_path" in
      "$worktree")
        ignored_dirs+=('.')
        ;;
      "$worktree"/*)
        rel_path="${ignored_path#"$worktree"/}"
        if [[ -d "$ignored_path" ]]; then
          ignored_dirs+=("$rel_path")
        else
          ignored_exact+=("$rel_path")
        fi
        ;;
    esac
  done

  git -C "$worktree" status --porcelain --untracked-files=all 2>/dev/null \
    | while IFS= read -r status_line; do
        status_path="${status_line:3}"
        for rel_path in "${ignored_exact[@]}"; do
          [[ "$status_path" == "$rel_path" ]] && continue 2
        done
        for rel_path in "${ignored_dirs[@]}"; do
          [[ "$rel_path" == '.' || "$status_path" == "$rel_path" || "$status_path" == "$rel_path"/* ]] && continue 2
        done
        printf '%s\n' "$status_line"
      done \
    | sort
}

_agent_task_run() {
  local task_name="$1" prompt_asset="$2" request_file="$3" output_file="$4" prompt_file="$5" log_file="$6" worktree="$7" timeout_seconds="${8:-${SYNTHESIS_TIMEOUT:-300}}"
  local task_ticket_file="${9:-}"
  local agent_id cleanup_worktree='false' mutation_guard='false' status_before='' status_after='' rc=0

  if [[ -n "$task_ticket_file" ]]; then
    [[ -n "${SELECTED_CODING_AGENT:-}" ]] || _error 'Set CODING_AGENT_DEFAULT in .g8ldfish/config.env to execute ticket-scoped coding-agent tasks.'
  else
    [[ -n "${SELECTED_CODING_AGENT:-}" || -n "${ORCHESTRATOR_CODING_AGENT_DEFAULT:-}" ]] || _error 'Set CODING_AGENT_DEFAULT or ORCHESTRATOR_CODING_AGENT_DEFAULT in .g8ldfish/config.env to execute orchestrator agent tasks.'
  fi
  mkdir -p "$(dirname "$output_file")" "$(dirname "$prompt_file")" "$(dirname "$log_file")"
  : > "$output_file"
  _agent_task_write_prompt "$prompt_file" "$prompt_asset" "$request_file" "$output_file"
  G8LDFISH_AGENT_TASK_SEQUENCE="${G8LDFISH_AGENT_TASK_SEQUENCE:-0}"
  G8LDFISH_AGENT_TASK_SEQUENCE=$((G8LDFISH_AGENT_TASK_SEQUENCE + 1))
  agent_id="agent-task-${task_name}-${G8LDFISH_AGENT_TASK_SEQUENCE}-$$"
  case "$worktree" in
    "$ORCHESTRATOR_ROOT"/worktrees/*/integration)
      cleanup_worktree='true'
      ;;
  esac
  if [[ "$cleanup_worktree" != 'true' ]] && git -C "$worktree" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    mutation_guard='true'
    status_before="$(_agent_task_git_status_snapshot "$worktree" "${CONFIG_ROOT:-}" "$request_file" "$output_file" "$prompt_file" "$log_file")"
  fi

  (
    if [[ -n "$task_ticket_file" ]]; then
      _load_coding_agent_for_ticket "$task_ticket_file"
    else
      _load_orchestrator_coding_agent
    fi
    export ORCHESTRATOR_PROJECT_ROOT="$PROJECT_ROOT"
    export ORCHESTRATOR_CONFIG_ROOT="$CONFIG_ROOT"
    export ORCHESTRATOR_RUN_ID="${RUN_ID:-}"
    export ORCHESTRATOR_RUN_DIR="${RUN_DIR:-}"
    export ORCHESTRATOR_WORKTREE="$worktree"
    export ORCHESTRATOR_PROMPT_FILE="$prompt_file"
    export ORCHESTRATOR_AGENT_ID="$agent_id"
    export ORCHESTRATOR_CODING_AGENT ORCHESTRATOR_CODING_AGENT_MODEL
    export ORCHESTRATOR_EXECUTION_PHASE="$task_name"
    export ORCHESTRATOR_TIMEOUT="$timeout_seconds"
    export ORCHESTRATOR_AGENT_TASK_REQUEST_FILE="$request_file"
    export ORCHESTRATOR_AGENT_TASK_OUTPUT_FILE="$output_file"
    export ORCHESTRATOR_PROJECT_CONTEXT_FILE="$(_shared_project_context_current_file)"
    export ORCHESTRATOR_PROJECT_CONTEXT_METADATA_FILE="$(_shared_project_context_metadata_file)"
    export ORCHESTRATOR_SPEC_FILE="$(_shared_spec_file)"
    export ORCHESTRATOR_RESEARCH_CONTEXT_FILE="$(_shared_research_file)"
    export ORCHESTRATOR_ADAPTER="$ADAPTER"
    export ORCHESTRATOR_ADAPTER_GUIDE_FILE="${SELECTED_ADAPTER_GUIDE_FILE:-}"
    export ORCHESTRATOR_ADAPTER_CONFIG_TEMPLATE="${SELECTED_ADAPTER_CONFIG_TEMPLATE:-}"
    export ORCHESTRATOR_ADAPTER_RUNTIME_CONFIG_FILE="${SELECTED_ADAPTER_RUNTIME_CONFIG_FILE:-}"
    _export_git_safe_directories "$PROJECT_ROOT" "$worktree" "${RUN_DIR:-}" "$ORCHESTRATOR_DIR"
    cd "$worktree"
    if _run_ai_agent_command "$timeout_seconds" "$log_file" "$agent_id" "$task_name" "$output_file" '' "Agent task $task_name"; then
      rc=0
    else
      rc=$?
    fi
    if [[ "$cleanup_worktree" == 'true' && ( -d .git || -f .git ) ]]; then
      git reset --hard HEAD > /dev/null 2>&1 || true
      git clean -fd > /dev/null 2>&1 || true
    fi
    if [[ "$mutation_guard" == 'true' ]]; then
      status_after="$(_agent_task_git_status_snapshot "$worktree" "${CONFIG_ROOT:-}" "$request_file" "$output_file" "$prompt_file" "$log_file")"
      if [[ "$status_after" != "$status_before" ]]; then
        printf 'Error: coding-agent task %s mutated non-disposable worktree files.\n' "$task_name" >&2
        rc=1
      fi
    fi
    exit "$rc"
  )
}

# ── Common Output Readers ─────────────────────────────────────────────────────
_agent_task_read_json_or_empty() {
  local output_file="$1"
  if [[ -s "$output_file" ]] && jq -e 'type == "object"' "$output_file" > /dev/null 2>&1; then
    jq -c '.' "$output_file"
  else
    jq -nc '{ok:false,error:"Agent task did not write a valid JSON object."}'
  fi
}

# ── Ticket Contract Assessment Validation ─────────────────────────────────────
_agent_task_ticket_contract_default_json() {
  jq -nc '{
    ok:false,
    error:"Ticket contract assessment unavailable.",
    verification_contract:null,
    execution_policy:null,
    dependency_gates:[],
    allows_empty_commit:null,
    summary:"Deterministic ticket parsing will be used."
  }'
}

_agent_task_validate_ticket_contract_assessment() {
  local output_file="$1"
  if [[ ! -s "$output_file" ]]; then
    _agent_task_ticket_contract_default_json
    return 0
  fi
  if ! jq -e '
    type == "object"
    and ((.ok // false) | type == "boolean")
    and (
      (.ok == false and ((.error // "") | type == "string"))
      or
      (.ok == true
       and (.verification_contract | type == "object")
       and ((.verification_contract.required // false) | type == "boolean")
       and ((.verification_contract.completion_mode // "local_only") as $mode | ($mode == "local_only" or $mode == "target_runtime_required"))
       and ((.verification_contract.target_runtime // "") | type == "string")
       and (if ((.verification_contract.completion_mode // "local_only") == "target_runtime_required") then
          ((.verification_contract.target_runtime // "") | length > 0)
        else
          true
        end)
       and ((.verification_contract.required_proof // []) | type == "array")
       and all(.verification_contract.required_proof[]?; type == "string")
       and ((.verification_contract.disallowed_substitutions // []) | type == "array")
       and all(.verification_contract.disallowed_substitutions[]?; type == "string")
       and ((.execution_policy // {}) | type == "object")
       and ((.dependency_gates // []) | type == "array")
       and ((.allows_empty_commit // false) | type == "boolean")
       and ((.summary // "") | type == "string"))
    )
  ' "$output_file" > /dev/null 2>&1; then
    _agent_task_ticket_contract_default_json
    return 0
  fi
  jq -c '.' "$output_file"
}

# ── Completion Assessment Validation ──────────────────────────────────────────
_agent_task_completion_default_json() {
  jq -nc '{
    ok:false,
    error:"Completion assessment unavailable.",
    status:null,
    reason:null,
    recommended_next_step:null,
    proof_status:null,
    unmet_acceptance:[],
    unmet_proof:[],
    summary:"Deterministic completion gate will be used."
  }'
}

_agent_task_validate_completion_assessment() {
  local output_file="$1"
  if [[ ! -s "$output_file" ]]; then
    _agent_task_completion_default_json
    return 0
  fi
  if ! jq -e '
    type == "object"
    and ((.ok // false) | type == "boolean")
    and (
      (.ok == false and ((.error // "") | type == "string"))
      or
      (.ok == true
       and ((.status // "") as $status | ($status == "success" or $status == "blocked" or $status == "failed"))
       and ((.reason // "") | type == "string")
       and ((.recommended_next_step // "") as $next | (
          $next == "integrate" or $next == "retry_continue" or $next == "retry_fresh" or
          $next == "await_target_runtime" or $next == "await_approval" or $next == "await_bootstrap" or
          $next == "await_runtime" or $next == "manual_target_proof" or $next == "manual_review"
       ))
       and ((.proof_status // "not_required") as $proof | (
          $proof == "not_required" or $proof == "passed" or $proof == "failed" or
          $proof == "blocked" or $proof == "pending_target_runtime"
       ))
       and ((.unmet_acceptance // []) | type == "array")
       and all(.unmet_acceptance[]?; type == "string")
       and ((.unmet_proof // []) | type == "array")
       and all(.unmet_proof[]?; type == "string")
       and ((.summary // "") | type == "string"))
    )
  ' "$output_file" > /dev/null 2>&1; then
    _agent_task_completion_default_json
    return 0
  fi
  jq -c '.' "$output_file"
}

# ── Quality Review Validation ─────────────────────────────────────────────────
_agent_task_quality_review_default_json() {
  jq -nc '{
    ok:false,
    status:"failed",
    error:"Quality review unavailable.",
    highest_severity:"none",
    findings:[],
    summary:"Quality review did not produce a usable result.",
    cap_reason:"review_unavailable",
    recommended_next_step:"retry_fresh"
  }'
}

_agent_task_validate_quality_review() {
  local output_file="$1"
  if [[ ! -s "$output_file" ]]; then
    _agent_task_quality_review_default_json
    return 0
  fi
  if ! jq -e '
    type == "object"
    and ((.ok // false) | type == "boolean")
    and (
      (.ok == false and ((.error // "") | type == "string"))
      or
      (.ok == true
       and ((.status // "") as $status | ($status == "passed" or $status == "failed" or $status == "blocked"))
       and ((.highest_severity // "none") as $severity | (
          $severity == "none" or $severity == "critical" or $severity == "high" or
          $severity == "medium" or $severity == "low" or $severity == "nit"
       ))
       and ((.findings // []) | type == "array")
       and all(.findings[]?;
          type == "object"
          and ((.severity // "") as $severity | (
            $severity == "critical" or $severity == "high" or $severity == "medium" or
            $severity == "low" or $severity == "nit"
          ))
          and ((.category // "") as $category | (
            $category == "security" or $category == "correctness" or $category == "verification" or
            $category == "tests" or $category == "cleanup" or $category == "docs" or
            $category == "maintainability"
          ))
          and ((.evidence // "") | type == "string")
          and ((.impact // "") | type == "string")
          and ((.fix // "") | type == "string")
       )
       and ((.summary // "") | type == "string")
       and ((.cap_reason // "") | type == "string")
       and ((.recommended_next_step // "") as $next | (
          $next == "integrate" or $next == "retry_continue" or $next == "retry_fresh" or
          $next == "await_target_runtime" or $next == "await_approval" or
          $next == "await_bootstrap" or $next == "await_runtime" or
          $next == "manual_target_proof" or $next == "manual_review"
       )))
    )
  ' "$output_file" > /dev/null 2>&1; then
    _agent_task_quality_review_default_json
    return 0
  fi
  jq -c '. + {
    status: (.status // "failed"),
    highest_severity: (.highest_severity // "none"),
    findings: (.findings // []),
    summary: (.summary // ""),
    cap_reason: (.cap_reason // ""),
    recommended_next_step: (.recommended_next_step // "retry_fresh")
  }' "$output_file"
}

# ── Scan sufficiency review validation ────────────────────────────────────────
_agent_task_scan_sufficiency_default_json() {
  jq -nc '{
    ok:false,
    status:"failed",
    error:"Scan sufficiency review unavailable.",
    summary:"Scan sufficiency review could not run.",
    questions:[],
    missing_context:[]
  }'
}

_agent_task_validate_scan_sufficiency_review() {
  local output_file="$1"
  if [[ ! -s "$output_file" ]]; then
    _agent_task_scan_sufficiency_default_json
    return 0
  fi
  if ! jq -e '
    type == "object"
    and ((.ok // false) | type == "boolean")
    and (
      (.ok == false
       and ((.status // "failed") == "failed")
       and ((.error // "") | type == "string"))
      or
      (.ok == true
       and ((.status // "") as $status | (
        $status == "sufficient" or $status == "needs_input" or $status == "failed"
       ))
       and ((.summary // "") | type == "string")
       and ((.questions // []) | type == "array")
       and all(.questions[]?; type == "string")
       and ((.missing_context // []) | type == "array")
       and all(.missing_context[]?; type == "string"))
    )
  ' "$output_file" > /dev/null 2>&1; then
    _agent_task_scan_sufficiency_default_json
    return 0
  fi
  jq -c '. + {
    status: (.status // "failed"),
    error: (.error // ""),
    questions: (.questions // []),
    missing_context: (.missing_context // []),
    summary: (.summary // "")
  }' "$output_file"
}

# ── Markdown Draft Validation ─────────────────────────────────────────────────
_agent_task_validate_markdown_result() {
  local output_file="$1" field_name="$2"
  if [[ ! -s "$output_file" ]]; then
    jq -nc --arg field "$field_name" '{ok:false,error:("Agent task did not write " + $field + ".")}'
    return 0
  fi
  if ! jq -e --arg field "$field_name" '
    type == "object"
    and ((.ok // false) | type == "boolean")
    and (
      (.ok == false and ((.error // "") | type == "string"))
      or
      (.ok == true and (.[$field] | type == "string") and ((.[$field] // "") | length > 0))
    )
  ' "$output_file" > /dev/null 2>&1; then
    jq -nc --arg field "$field_name" '{ok:false,error:("Agent task wrote invalid " + $field + " output.")}'
    return 0
  fi
  jq -c '.' "$output_file"
}

# ── Prompt Asset Handles ──────────────────────────────────────────────────────
_agent_task_pr_draft_prompt_asset() {
  printf '%s\n' 'prompts/tasks/PR_DRAFT.md'
}

_agent_task_follow_up_comment_prompt_asset() {
  printf '%s\n' 'prompts/tasks/FOLLOW_UP_COMMENT.md'
}

_agent_task_ticket_contract_prompt_asset() {
  printf '%s\n' 'prompts/tasks/TICKET_CONTRACT_ASSESS.md'
}

_agent_task_completion_prompt_asset() {
  printf '%s\n' 'prompts/tasks/COMPLETION_ASSESS.md'
}

_agent_task_quality_review_prompt_asset() {
  printf '%s\n' 'prompts/tasks/QUALITY_REVIEW.md'
}

_agent_task_scan_sufficiency_prompt_asset() {
  printf '%s\n' 'prompts/tasks/SCAN_SUFFICIENCY.md'
}
