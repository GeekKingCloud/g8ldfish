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
  local root="${2:-}" next_id next_num attempts=0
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
    next_num=1
  else
    next_num=$((10#$next_id + 1))
  fi
  while :; do
    next_id="$(printf '%03d' "$next_num")"
    if mkdir "$root/$next_id" 2>/dev/null; then
      printf '%s/%s\n' "$root" "$next_id"
      return 0
    fi
    next_num=$((next_num + 1))
    attempts=$((attempts + 1))
    [[ "$attempts" -lt 1000 ]] || _error "Could not allocate agent task directory under $root"
  done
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
_agent_task_physical_path() {
  local path="$1" dir

  if [[ -d "$path" ]]; then
    (cd "$path" 2>/dev/null && pwd -P)
    return 0
  fi

  dir="$(dirname "$path")"
  if [[ -d "$dir" ]]; then
    printf '%s/%s\n' "$(cd "$dir" 2>/dev/null && pwd -P)" "$(basename "$path")"
    return 0
  fi

  printf '%s\n' "$path"
}

_agent_task_git_status_snapshot() {
  local worktree="$1"
  shift || true
  local git_root ignored_path rel_path status_line status_path
  local -a ignored_exact=() ignored_dirs=()

  if git_root="$(git -C "$worktree" rev-parse --show-toplevel 2>/dev/null)"; then
    worktree="$(_agent_task_physical_path "$git_root")"
  fi

  for ignored_path in "${@}"; do
    [[ -n "$ignored_path" ]] || continue
    ignored_path="$(_agent_task_physical_path "$ignored_path")"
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
  local output_path project_path output_parent

  if [[ -n "$task_ticket_file" ]]; then
    [[ -n "${SELECTED_CODING_AGENT:-}" ]] || _error 'Set CODING_AGENT_DEFAULT in .g8ldfish/config.env to execute ticket-scoped coding-agent tasks.'
  else
    [[ -n "${SELECTED_CODING_AGENT:-}" || -n "${ORCHESTRATOR_CODING_AGENT_DEFAULT:-}" ]] || _error 'Set CODING_AGENT_DEFAULT or ORCHESTRATOR_CODING_AGENT_DEFAULT in .g8ldfish/config.env to execute orchestrator agent tasks.'
  fi
  output_path="$(_normalize_realpath_input "$output_file")"
  project_path="$(_normalize_realpath_input "$PROJECT_ROOT")"
  output_parent="$(dirname "$output_file")"
  [[ ! -L "$output_parent" ]] \
    || _error "Refusing to use an agent-task output through a symbolic-link path: $output_file"
  if [[ "$output_path" == "$project_path"/* ]] \
    && _path_has_symlink_component_below_project "$output_file"; then
    _error "Refusing to use an agent-task output through a symbolic-link path: $output_file"
  fi
  [[ ! -L "$output_file" ]] \
    || _error "Refusing to use a symbolic-link agent-task output: $output_file"
  if [[ -e "$output_file" && ! -f "$output_file" ]]; then
    _error "Refusing to replace a non-file agent-task output: $output_file"
  fi
  mkdir -p "$(dirname "$output_file")" "$(dirname "$prompt_file")" "$(dirname "$log_file")"
  output_path="$(_normalize_realpath_input "$output_file")"
  project_path="$(_normalize_realpath_input "$PROJECT_ROOT")"
  output_parent="$(dirname "$output_file")"
  [[ ! -L "$output_parent" ]] \
    || _error "Refusing to use an agent-task output through a symbolic-link path: $output_file"
  if [[ "$output_path" == "$project_path"/* ]] \
    && _path_has_symlink_component_below_project "$output_file"; then
    _error "Refusing to use an agent-task output through a symbolic-link path: $output_file"
  fi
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
    unset ORCHESTRATOR_CONFIG_ROOT ORCHESTRATOR_RUN_DIR
    unset ORCHESTRATOR_REQUESTS_DIR ORCHESTRATOR_TEMP_ROOT ORCHESTRATOR_TICKET_SCRATCHPAD_DIR
    unset ORCHESTRATOR_AGENT_CHANGELOG_FILE ORCHESTRATOR_AGENT_LESSONS_FILE ORCHESTRATOR_COMPLETION_REPORT_FILE
    unset ORCHESTRATOR_VERIFY_REPORT_FILE ORCHESTRATOR_SYNTHESIS_FILE ORCHESTRATOR_REEVALUATION_JSON_FILE
    export ORCHESTRATOR_ACTIVE_POLICY_MODE='approval-aware'
    export ORCHESTRATOR_PROJECT_ROOT="$worktree"
    export ORCHESTRATOR_RUN_ID="${RUN_ID:-}"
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
    _export_git_safe_directories "$worktree"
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
    reason_code:null,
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
       and ((.status // "") as $status
         | (.reason_code // "") as $reason_code
         | ($status == "success" or $status == "blocked" or $status == "failed")
         and (
           ($status == "success" and $reason_code == "") or
           (($status == "blocked" or $status == "failed") and (
             $reason_code == "acceptance_incomplete" or
             $reason_code == "proof_harness_failure" or
             $reason_code == "proof_inconclusive" or
             $reason_code == "product_behavior_failed" or
             $reason_code == "external_blocker"
           ))
         )
       )
       and ((.reason // "") | type == "string")
       and (if .status == "success" then (.reason // "") == "" else ((.reason // "") | length) > 0 end)
       and ((.recommended_fix // "") | type == "string")
       and ((.agent_fix_prompt // "") | type == "string")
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
       and ((.summary // "") | type == "string")
       and (if .status == "success" then
          .recommended_next_step == "integrate"
          and (.proof_status == "not_required" or .proof_status == "passed")
          and ((.unmet_acceptance // []) | length) == 0
          and ((.unmet_proof // []) | length) == 0
        elif (.reason_code == "proof_harness_failure" or .reason_code == "proof_inconclusive") then
          .status == "blocked"
          and .recommended_next_step == "retry_continue"
          and (.proof_status == "failed" or .proof_status == "blocked")
          and ((.unmet_acceptance // []) | length) == 0
          and ((.unmet_proof // []) | length) > 0
        elif (.reason_code == "acceptance_incomplete" or .reason_code == "product_behavior_failed") then
          .status == "failed"
          and .recommended_next_step == "retry_continue"
        elif .reason_code == "external_blocker" then
          .status == "blocked"
          and .recommended_next_step == "manual_review"
          and .proof_status == "blocked"
        else true end))
    )
  ' "$output_file" > /dev/null 2>&1; then
    _agent_task_completion_default_json
    return 0
  fi
  jq -c '.' "$output_file"
}

# ── Quality Review Validation ─────────────────────────────────────────────────
_agent_task_quality_review_default_json() {
  local candidate_sha="${1:-}"
  jq -nc --arg candidate_sha "$candidate_sha" '{
    ok:false,
    candidate_sha:$candidate_sha,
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
  local output_file="$1" profile="${2:-medium}" expected_candidate_sha="${3:-}" output_bytes
  if [[ ! -s "$output_file" ]]; then
    _agent_task_quality_review_default_json "$expected_candidate_sha"
    return 0
  fi
  output_bytes="$(wc -c < "$output_file" 2>/dev/null || printf '0')"
  if [[ ! "$output_bytes" =~ ^[0-9]+$ || "$output_bytes" -gt 65536 ]]; then
    _agent_task_quality_review_default_json "$expected_candidate_sha"
    return 0
  fi
  if jq -e '
    type == "object"
    and .ok == false
    and ((.error // "") | type == "string" and length > 0 and length <= 2000)
  ' "$output_file" > /dev/null 2>&1; then
    _agent_task_quality_review_default_json "$expected_candidate_sha" \
      | jq -c --arg error "$(jq -r '.error' "$output_file")" '.error=$error | .summary=$error'
    return 0
  fi
  if ! jq -e '
    type == "object"
    and ((.ok // false) | type == "boolean")
    and ((.error // "") == "")
    and ((.candidate_sha // "") | type == "string" and length > 0)
       and ((.status // "") as $status | ($status == "passed" or $status == "failed" or $status == "blocked"))
       and ((.highest_severity // "none") as $severity | (
          $severity == "none" or $severity == "critical" or $severity == "high" or
          $severity == "medium" or $severity == "low" or $severity == "nit"
       ))
       and ((.findings // []) | type == "array")
       and ((.findings // []) | length <= 5)
       and all(.findings[]?;
          type == "object"
          and ((.severity // "") as $severity | (
            $severity == "critical" or $severity == "high" or $severity == "medium" or
            $severity == "low" or $severity == "nit"
          ))
          and ((.category // "") as $category | (
            $category == "security" or $category == "correctness" or $category == "verification" or
            $category == "tests" or $category == "integration" or $category == "cleanup" or $category == "docs" or
            $category == "maintainability"
          ))
          and ((.evidence // "") | type == "string" and length > 0 and length <= 4000)
          and ((.impact // "") | type == "string" and length > 0 and length <= 2000)
          and ((.fix // "") | type == "string" and length > 0 and length <= 2000)
          and ((.closure_condition // "") | type == "string" and length > 0 and length <= 2000)
       )
       and ((.summary // "") | type == "string" and length > 0 and length <= 2000)
       and ((.cap_reason // "") | type == "string" and length <= 500)
       and ((.recommended_next_step // "") as $next | (
          $next == "integrate" or $next == "retry_continue" or $next == "retry_fresh" or
          $next == "await_target_runtime" or $next == "await_approval" or
          $next == "await_bootstrap" or $next == "await_runtime" or
          $next == "manual_target_proof" or $next == "manual_review"
       ))
  ' "$output_file" > /dev/null 2>&1; then
    _agent_task_quality_review_default_json "$expected_candidate_sha"
    return 0
  fi
  jq -c --arg profile "$profile" --arg expected_candidate_sha "$expected_candidate_sha" '
    def severity_rank:
      if . == "critical" then 5
      elif . == "high" then 4
      elif . == "medium" then 3
      elif . == "low" then 2
      elif . == "nit" then 1
      else 0 end;
    def severity_name:
      if . == 5 then "critical"
      elif . == 4 then "high"
      elif . == 3 then "medium"
      elif . == 2 then "low"
      elif . == 1 then "nit"
      else "none" end;
    ([.findings[]?.severity | severity_rank] | max // 0) as $max_rank
    | ($max_rank | severity_name) as $derived_severity
    | (($profile == "low" and $max_rank >= 4)
       or ($profile == "medium" and $max_rank >= 3)
       or ($profile == "heavy" and $max_rank >= 2)) as $blocking
    | ((.candidate_sha // "") != $expected_candidate_sha) as $candidate_mismatch
    | ((.highest_severity // "none") != $derived_severity) as $severity_mismatch
    | .reported_ok = (.ok // false)
    | .reported_status = (.status // "failed")
    | .reported_highest_severity = (.highest_severity // "none")
    | .highest_severity = $derived_severity
    | .status = (if $candidate_mismatch or $severity_mismatch then "failed"
                  elif (.status // "failed") == "blocked" then "blocked"
                  elif $blocking then "failed"
                  else "passed" end)
    | .ok = (if $candidate_mismatch or $severity_mismatch then false else true end)
    | .error = (if $candidate_mismatch then "Quality review candidate SHA did not match the requested candidate."
                elif $severity_mismatch then "Quality review highest_severity did not match its findings."
                else (.error // "") end)
    | .recommended_next_step = (if .status == "passed" then "integrate"
                                elif (.recommended_next_step // "") == "integrate" then "retry_fresh"
                                else (.recommended_next_step // "retry_fresh") end)
    | . + {
    findings: (.findings // []),
    summary: (if ((.summary // "") | length) > 0 then .summary else (.error // "") end),
    cap_reason: (.cap_reason // ""),
    candidate_sha: (.candidate_sha // $expected_candidate_sha)
  }' "$output_file"
}

# ── Independent Verification Validation ──────────────────────────────────────
_agent_task_independent_verify_default_json() {
  local candidate_sha="${1:-}" error="${2:-Independent verification did not produce a usable result.}"
  jq -nc --arg candidate_sha "$candidate_sha" --arg error "$error" '{
    ok:false,
    candidate_sha:$candidate_sha,
    status:"failed",
    checks:[{
      claim:"Independent verification produced a valid, immutable-candidate verdict.",
      status:"failed",
      evidence:$error
    }],
    findings:[],
    summary:$error,
    error:$error,
    recommended_next_step:"retry_fresh"
  }'
}

_agent_task_validate_independent_verify() {
  local output_file="$1" expected_candidate_sha="$2" output_bytes
  if [[ ! -s "$output_file" ]]; then
    _agent_task_independent_verify_default_json "$expected_candidate_sha"
    return 0
  fi
  output_bytes="$(wc -c < "$output_file" 2>/dev/null || printf '0')"
  if [[ ! "$output_bytes" =~ ^[0-9]+$ || "$output_bytes" -gt 65536 ]]; then
    _agent_task_independent_verify_default_json "$expected_candidate_sha" 'Independent verification output exceeded the 65536-byte contract limit.'
    return 0
  fi
  if jq -e --arg expected_candidate_sha "$expected_candidate_sha" '
    type == "object"
    and .ok == false
    and .candidate_sha == $expected_candidate_sha
    and ((.error // "") | type == "string" and length > 0 and length <= 2000)
  ' "$output_file" > /dev/null 2>&1; then
    _agent_task_independent_verify_default_json "$expected_candidate_sha" "$(jq -r '.error' "$output_file")"
    return 0
  fi
  if ! jq -e --arg expected_candidate_sha "$expected_candidate_sha" '
    type == "object"
    and ((.ok // false) == true)
    and (.candidate_sha == $expected_candidate_sha)
    and ((.status // "") as $status | ($status == "passed" or $status == "failed" or $status == "blocked"))
    and ((.checks // []) | type == "array" and length <= 20)
    and all(.checks[]?;
      type == "object"
      and ((.claim // "") | type == "string" and length > 0 and length <= 1000)
      and ((.status // "") as $status | ($status == "passed" or $status == "failed" or $status == "not_run"))
      and ((.evidence // "") | type == "string" and length > 0 and length <= 4000))
    and ((.findings // []) | type == "array" and length <= 20)
    and all(.findings[]?;
      type == "object"
      and ((.severity // "") as $severity | (
        $severity == "critical" or $severity == "high" or $severity == "medium" or
        $severity == "low" or $severity == "nit"))
      and ((.category // "") as $category | (
        $category == "security" or $category == "correctness" or $category == "verification" or
        $category == "tests" or $category == "integration" or $category == "cleanup" or
        $category == "docs" or $category == "maintainability"))
      and ((.evidence // "") | type == "string" and length > 0 and length <= 4000)
      and ((.impact // "") | type == "string" and length > 0 and length <= 2000)
      and ((.fix // "") | type == "string" and length > 0 and length <= 2000)
      and ((.closure_condition // "") | type == "string" and length > 0 and length <= 2000))
    and ((.summary // "") | type == "string" and length > 0 and length <= 2000)
    and ((.recommended_next_step // "") as $next | (
      $next == "integrate" or $next == "retry_continue" or $next == "retry_fresh" or
      $next == "await_target_runtime" or $next == "manual_review"))
    and (if .status == "passed" then
      ((.checks | length) > 0)
      and all(.checks[]; .status == "passed")
      and all(.findings[]?; .severity == "low" or .severity == "nit")
      and .recommended_next_step == "integrate"
    elif .status == "blocked" then
      any(.checks[]?; .status == "not_run")
      and .recommended_next_step != "integrate"
    else
      (any(.checks[]?; .status == "failed") or any(.findings[]?; .severity == "critical" or .severity == "high" or .severity == "medium"))
      and .recommended_next_step != "integrate"
    end)
  ' "$output_file" > /dev/null 2>&1; then
    _agent_task_independent_verify_default_json "$expected_candidate_sha"
    return 0
  fi
  jq -c '. + {
    checks:(.checks // []),
    findings:(.findings // []),
    summary:(.summary // ""),
    error:(.error // ""),
    recommended_next_step:(.recommended_next_step // "retry_fresh")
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

# ── Orchestrator Brief Validation ─────────────────────────────────────────────
_agent_task_orchestrator_brief_default_json() {
  jq -nc '{
    ok:false,
    error:"Orchestrator brief unavailable.",
    summary:"Normal worker prompt context will be used.",
    development_role:"Development Specialist",
    brief_markdown:"",
    binding_requirements:[],
    implementation_assumptions:[],
    architecture_constraints:[],
    owner_decisions:[],
    owner_questions:[],
    read_first:[],
    implementation_focus:[],
    verification_focus:[],
    risks:[]
  }'
}

_agent_task_validate_orchestrator_brief() {
  local output_file="$1"
  if [[ ! -s "$output_file" ]]; then
    _agent_task_orchestrator_brief_default_json
    return 0
  fi
  if ! jq -e '
    type == "object"
    and ((.ok // false) | type == "boolean")
    and (
      (.ok == false and ((.error // "") | type == "string"))
      or
      (.ok == true
       and ((.summary // "") | type == "string")
       and ((.summary // "") | length <= 500)
       and ((.development_role // "") | type == "string" and length > 0 and length <= 200)
       and ((.brief_markdown // "") | type == "string")
       and ((.brief_markdown // "") | length > 0)
       and ((.brief_markdown // "") | length <= 4000)
       and ((.binding_requirements // []) | type == "array" and length <= 12)
       and all(.binding_requirements[]?; type == "string" and length <= 500)
       and ((.implementation_assumptions // []) | type == "array" and length <= 12)
       and all(.implementation_assumptions[]?; type == "string" and length <= 500)
       and ((.architecture_constraints // []) | type == "array" and length <= 12)
       and all(.architecture_constraints[]?; type == "string" and length <= 500)
       and ((.owner_decisions // []) | type == "array" and length <= 12)
       and all(.owner_decisions[]?; type == "string" and length <= 500)
       and ((.owner_questions // []) | type == "array" and length <= 12)
       and all(.owner_questions[]?; type == "string" and length <= 500)
       and ((.read_first // []) | type == "array")
       and ((.read_first // []) | length <= 12)
       and all(.read_first[]?; type == "string" and length <= 500)
       and ((.implementation_focus // []) | type == "array")
       and ((.implementation_focus // []) | length <= 12)
       and all(.implementation_focus[]?; type == "string" and length <= 500)
       and ((.verification_focus // []) | type == "array")
       and ((.verification_focus // []) | length <= 12)
       and all(.verification_focus[]?; type == "string" and length <= 500)
       and ((.risks // []) | type == "array")
       and ((.risks // []) | length <= 12)
       and all(.risks[]?; type == "string" and length <= 500))
    )
  ' "$output_file" > /dev/null 2>&1; then
    _agent_task_orchestrator_brief_default_json
    return 0
  fi
  jq -c '. + {
    summary: (.summary // ""),
    development_role: (.development_role // "Development Specialist"),
    brief_markdown: (.brief_markdown // ""),
    binding_requirements: (.binding_requirements // []),
    implementation_assumptions: (.implementation_assumptions // []),
    architecture_constraints: (.architecture_constraints // []),
    owner_decisions: (.owner_decisions // []),
    owner_questions: (.owner_questions // []),
    read_first: (.read_first // []),
    implementation_focus: (.implementation_focus // []),
    verification_focus: (.verification_focus // []),
    risks: (.risks // [])
  }' "$output_file"
}

_agent_task_write_orchestrator_brief_request() {
  local request_file="$1" ticket_file="$2" worktree="$3" attempt="$4" retry_mode="$5" execution_phase="$6"
  local previous_result_file="${7:-}" verification_contract_json="${8:-}" coding_agent_selection_json="${9:-}"
  local previous_result_json='null' synthesis_source synthesis_placeholder=''

  [[ -n "$verification_contract_json" ]] || verification_contract_json='{}'
  [[ -n "$coding_agent_selection_json" ]] || coding_agent_selection_json='{}'
  if [[ -f "$previous_result_file" ]]; then
    previous_result_json="$(jq -c '{status,phase,reason,summary,recommended_fix,agent_fix_prompt,recommended_next_step,implementation_status,local_verification_status,proof_status,cleanup_status,unmet_acceptance:(.unmet_acceptance // []),unmet_proof:(.unmet_proof // [])}' "$previous_result_file")"
  fi
  synthesis_source="$(_run_synthesis_file)"
  if [[ ! -f "$synthesis_source" ]]; then
    synthesis_placeholder="${request_file}.empty-synthesis"
    : > "$synthesis_placeholder"
    synthesis_source="$synthesis_placeholder"
  fi

  jq -n \
    --slurpfile ticket "$ticket_file" \
    --arg project_root "$worktree" \
    --arg run_id "${RUN_ID:-}" \
    --arg worktree "$worktree" \
    --arg attempt "$attempt" \
    --arg retry_mode "$retry_mode" \
    --arg execution_phase "$execution_phase" \
    --rawfile project_context "$(_shared_project_context_current_file)" \
    --slurpfile project_context_metadata "$(_shared_project_context_metadata_file)" \
    --rawfile spec "$(_shared_spec_file)" \
    --rawfile research_context "$(_shared_research_file)" \
    --rawfile synthesis "$synthesis_source" \
    --argjson previous_result "$previous_result_json" \
    --argjson verification_contract "$verification_contract_json" \
    --argjson coding_agent_selection "$coding_agent_selection_json" \
    '{
      task:"orchestrator_brief",
      project_root:$project_root,
      run_id:$run_id,
      worktree:$worktree,
      attempt:($attempt | tonumber),
      retry_mode:$retry_mode,
      execution_phase:$execution_phase,
      previous_result:$previous_result,
      project_context:$project_context,
      project_context_metadata:($project_context_metadata[0] // {}),
      spec:$spec,
      research_context:$research_context,
      synthesis:$synthesis,
      ticket:$ticket[0],
      verification_contract:$verification_contract,
      worker_coding_agent_selection:$coding_agent_selection
    }' > "$request_file"
  [[ -z "$synthesis_placeholder" ]] || rm -f "$synthesis_placeholder"
}

_orchestrator_brief_json() {
  local ticket_file="$1" worktree="$2" attempt="$3" retry_mode="$4" execution_phase="$5" previous_result_file="$6" verification_contract_json="$7" coding_agent_selection_json="$8"
  local report_dir request_file output_file prompt_file log_file validated_json

  if [[ "${ORCHESTRATOR_BRIEF_ENABLED:-1}" == '0' ]]; then
    _agent_task_orchestrator_brief_default_json
    return 0
  fi

  report_dir="$(_agent_task_next_dir 'orchestrator_brief')"
  request_file="$report_dir/request.json"
  output_file="$report_dir/output.json"
  prompt_file="$report_dir/prompt.md"
  log_file="$report_dir/task.log"
  mkdir -p "$report_dir"
  if ! _agent_task_write_orchestrator_brief_request \
    "$request_file" \
    "$ticket_file" \
    "$worktree" \
    "$attempt" \
    "$retry_mode" \
    "$execution_phase" \
    "$previous_result_file" \
    "$verification_contract_json" \
    "$coding_agent_selection_json" \
    2> "$log_file"; then
    validated_json="$(_agent_task_orchestrator_brief_default_json)"
    printf '%s\n' "$validated_json" > "$output_file"
    printf '%s\n' "$validated_json" \
      | jq -c --arg request_file "$request_file" --arg output_file "$output_file" --arg prompt_file "$prompt_file" --arg log_file "$log_file" \
          '. + {request_file:$request_file, output_file:$output_file, prompt_file:$prompt_file, log_file:$log_file}'
    return 0
  fi

  if ! _agent_task_run \
    'orchestrator_brief' \
    "$(_agent_task_orchestrator_brief_prompt_asset)" \
    "$request_file" \
    "$output_file" \
    "$prompt_file" \
    "$log_file" \
    "$worktree" \
    "${SYNTHESIS_TIMEOUT:-300}"; then
    validated_json="$(_agent_task_orchestrator_brief_default_json)"
    printf '%s\n' "$validated_json" > "$output_file"
    printf '%s\n' "$validated_json" \
      | jq -c --arg request_file "$request_file" --arg output_file "$output_file" --arg prompt_file "$prompt_file" --arg log_file "$log_file" \
          '. + {request_file:$request_file, output_file:$output_file, prompt_file:$prompt_file, log_file:$log_file}'
    return 0
  fi

  validated_json="$(_agent_task_validate_orchestrator_brief "$output_file")"
  printf '%s\n' "$validated_json" > "$output_file"
  printf '%s\n' "$validated_json" \
    | jq -c --arg request_file "$request_file" --arg output_file "$output_file" --arg prompt_file "$prompt_file" --arg log_file "$log_file" \
        '. + {request_file:$request_file, output_file:$output_file, prompt_file:$prompt_file, log_file:$log_file}'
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

_agent_task_orchestrator_brief_prompt_asset() {
  printf '%s\n' 'prompts/tasks/ORCHESTRATOR_BRIEF.md'
}

_agent_task_source_resolve_prompt_asset() {
  printf '%s\n' 'prompts/tasks/SOURCE_RESOLVE.md'
}
