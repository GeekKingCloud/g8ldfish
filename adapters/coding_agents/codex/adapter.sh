#!/usr/bin/env bash
# adapter.sh — Codex coding-agent adapter for g8ldfish workers

set -euo pipefail

source "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/coding_agent_boot.sh"

G8LDFISH_CODING_AGENT_MANAGED=true
G8LDFISH_CODING_AGENT_JSON_STREAM=true
G8LDFISH_CODING_AGENT_SESSION_RESUME=true
G8LDFISH_CODING_AGENT_READ_ONLY_CONTAINMENT=true
G8LDFISH_CODING_AGENT_READ_ONLY_CONTAINMENT_KIND=codex_isolated_home_read_only_sandbox

_codex_filter_stderr() {
  sed '/ERROR codex_core::session: failed to record rollout items: thread .* not found[[:space:]]*$/d' >&2
}

_codex_run_filtered() (
  local fifo filter_pid fifo_root fifo_parent
  local status=0
  fifo_root="${ORCHESTRATOR_TEMP_ROOT:-${TMPDIR:-/tmp}}"
  mkdir -p "$fifo_root"
  fifo_parent="$(mktemp -d "${fifo_root%/}/g8ldfish-codex-stderr.XXXXXX")"
  fifo="$fifo_parent/stderr.fifo"
  trap 'rm -rf "$fifo_parent"' EXIT
  trap 'rm -rf "$fifo_parent"; exit 130' INT
  trap 'rm -rf "$fifo_parent"; exit 143' TERM
  mkfifo "$fifo"

  _codex_filter_stderr < "$fifo" &
  filter_pid=$!

  "$@" 2> "$fifo" || status=$?
  wait "$filter_pid" || true
  rm -rf "$fifo_parent"
  trap - EXIT INT TERM
  return "$status"
)

_codex_path_is_within_root() {
  local path="$1" root="$2"
  [[ "$path" == "$root" || "$path" == "$root"/* ]]
}

_codex_add_writable_dir() {
  local dir="${1:-}" existing_arg trusted_root logical_root physical_root physical_dir
  [[ -n "$dir" ]] || return 0
  if [[ -L "$dir" ]]; then
    printf 'Error: Goldfish refused a symbolic-link Codex writable directory: %s\n' "$dir" >&2
    return 1
  fi
  mkdir -p "$dir"
  if [[ -L "$dir" || ! -d "$dir" ]]; then
    printf 'Error: Goldfish could not validate a Codex writable directory: %s\n' "$dir" >&2
    return 1
  fi
  for trusted_root in \
    "${ORCHESTRATOR_PROJECT_ROOT:-}" \
    "${ORCHESTRATOR_WORKTREE:-}" \
    "${ORCHESTRATOR_RUN_DIR:-}"; do
    [[ -n "$trusted_root" && -d "$trusted_root" ]] || continue
    if _codex_path_is_within_root "$dir" "$trusted_root"; then
      physical_root="$(cd -P "$trusted_root" && pwd)" || return 1
      physical_dir="$(cd -P "$dir" && pwd)" || return 1
      if ! _codex_path_is_within_root "$physical_dir" "$physical_root"; then
        printf 'Error: Goldfish refused a Codex writable directory that escapes its trusted root: %s\n' "$dir" >&2
        return 1
      fi
      break
    fi
  done
  for existing_arg in "${workspace_args[@]:-}"; do
    [[ "$existing_arg" == "$dir" ]] && return 0
  done
  workspace_args+=(--add-dir "$dir")
}

_codex_add_writable_file_parent() {
  local file="${1:-}"
  [[ -n "$file" ]] || return 0
  _codex_add_writable_dir "$(dirname "$file")"
}

_codex_command_has_arg() {
  local wanted="$1" arg
  shift
  for arg in "$@"; do
    [[ "$arg" == "$wanted" ]] && return 0
  done
  return 1
}

_codex_command_has_pair() {
  local wanted_flag="$1" wanted_value="$2" previous='' arg
  shift 2
  for arg in "$@"; do
    if [[ "$previous" == "$wanted_flag" && "$arg" == "$wanted_value" ]]; then
      return 0
    fi
    previous="$arg"
  done
  return 1
}

_codex_build_final_review_command() {
  local isolated_home="$1" output_file="$2"
  local -a model_args=()
  if [[ -n "${G8LDFISH_BOOT_MODEL:-}" ]]; then
    model_args+=(--model "$G8LDFISH_BOOT_MODEL")
  fi
  CODEX_FINAL_REVIEW_COMMAND=(
    env "CODEX_HOME=$isolated_home"
    codex exec
    ${model_args[@]+"${model_args[@]}"}
    --skip-git-repo-check
    --json
    --color never
    --sandbox read-only
    --ephemeral
    --ignore-user-config
    --ignore-rules
    --output-last-message "$output_file"
    -
  )
}

_codex_prepare_final_review_home() {
  local source_home temp_root isolated_home

  source_home="${CODEX_HOME:-${HOME:?missing HOME}/.codex}"
  temp_root="${ORCHESTRATOR_TEMP_ROOT:-${TMPDIR:-/tmp}}"
  mkdir -p "$temp_root"
  isolated_home="$(mktemp -d "${temp_root%/}/g8ldfish-codex-final-review-home.XXXXXX")" || return 1
  chmod 700 "$isolated_home" 2>/dev/null || true

  if [[ -z "${CODEX_API_KEY:-}" ]]; then
    if [[ ! -d "$source_home" || -L "$source_home" || ! -f "$source_home/auth.json" || -L "$source_home/auth.json" ]]; then
      rm -rf "$isolated_home"
      printf 'Error: Codex final review requires CODEX_API_KEY or a regular non-linked CODEX_HOME/auth.json for isolated authentication.\n' >&2
      return 1
    fi
    if ! cp "$source_home/auth.json" "$isolated_home/auth.json"; then
      rm -rf "$isolated_home"
      return 1
    fi
    chmod 600 "$isolated_home/auth.json" 2>/dev/null || true
  fi

  printf '%s\n' "$isolated_home"
}

g8ldfish_coding_agent_capabilities_json() {
  local command_json read_only_containment=false containment_kind=none

  _codex_build_final_review_command '<isolated-auth-only-home>' '<coordinator-output-file>'
  if _codex_command_has_pair '--sandbox' 'read-only' "${CODEX_FINAL_REVIEW_COMMAND[@]}" \
    && _codex_command_has_arg '--ephemeral' "${CODEX_FINAL_REVIEW_COMMAND[@]}" \
    && _codex_command_has_arg '--ignore-user-config' "${CODEX_FINAL_REVIEW_COMMAND[@]}" \
    && _codex_command_has_arg '--ignore-rules' "${CODEX_FINAL_REVIEW_COMMAND[@]}" \
    && _codex_command_has_arg 'CODEX_HOME=<isolated-auth-only-home>' "${CODEX_FINAL_REVIEW_COMMAND[@]}" \
    && ! _codex_command_has_arg '--add-dir' "${CODEX_FINAL_REVIEW_COMMAND[@]}" \
    && ! _codex_command_has_arg '--dangerously-bypass-approvals-and-sandbox' "${CODEX_FINAL_REVIEW_COMMAND[@]}"; then
    read_only_containment=true
    containment_kind="$G8LDFISH_CODING_AGENT_READ_ONLY_CONTAINMENT_KIND"
  fi
  command_json="$(printf '%s\n' "${CODEX_FINAL_REVIEW_COMMAND[@]}" | jq -R -s -c 'split("\n") | map(select(. != ""))')"

  jq -nc \
    --argjson read_only_containment "$read_only_containment" \
    --arg containment_kind "$containment_kind" \
    --argjson effective_command "$command_json" \
    '{
      managed:true,
      json_stream:true,
      session_resume:true,
      read_only_containment:$read_only_containment,
      read_only_containment_kind:$containment_kind,
      read_only_attestation:{
        effective_command:$effective_command,
        isolated_codex_home:true,
        isolated_home_contents:"auth_only",
        project_trust_state:false
      }
    }'
}

g8ldfish_coding_agent_launch() {
  local -a policy_args=()
  local -a workspace_args=()
  local -a prompt_args=()
  local -a model_args=()
  local -a output_args=()
  local isolated_home='' status=0

  if [[ "${ORCHESTRATOR_EXECUTION_PHASE:-}" == "reevaluate" ]]; then
    if g8ldfish_coding_agent_is_resume; then
      printf 'Error: Codex final review must use a fresh isolated session.\n' >&2
      return 2
    fi
    isolated_home="$(_codex_prepare_final_review_home)" || return 2
    trap 'rm -rf "$isolated_home"' EXIT
    trap 'rm -rf "$isolated_home"; exit 130' INT
    trap 'rm -rf "$isolated_home"; exit 143' TERM
    _codex_build_final_review_command "$isolated_home" "${ORCHESTRATOR_REEVALUATION_JSON_FILE:?missing reevaluation output file}"
    _codex_run_filtered "${CODEX_FINAL_REVIEW_COMMAND[@]}" < "$G8LDFISH_BOOT_PROMPT_FILE" || status=$?
    rm -rf "$isolated_home" || status=2
    trap - EXIT INT TERM
    return "$status"
  elif g8ldfish_coding_agent_is_dangerous; then
    policy_args+=(--dangerously-bypass-approvals-and-sandbox --ignore-rules)
  else
    workspace_args+=(--sandbox workspace-write)
    _codex_add_writable_dir "${ORCHESTRATOR_REQUESTS_DIR:-}"
    _codex_add_writable_dir "${ORCHESTRATOR_TEMP_ROOT:-}"
    _codex_add_writable_dir "${ORCHESTRATOR_TICKET_SCRATCHPAD_DIR:-}"
    _codex_add_writable_file_parent "${ORCHESTRATOR_AGENT_CHANGELOG_FILE:-}"
    _codex_add_writable_file_parent "${ORCHESTRATOR_AGENT_LESSONS_FILE:-}"
    _codex_add_writable_file_parent "${ORCHESTRATOR_COMPLETION_REPORT_FILE:-}"
    _codex_add_writable_file_parent "${ORCHESTRATOR_AGENT_TASK_OUTPUT_FILE:-}"
    _codex_add_writable_file_parent "${ORCHESTRATOR_VERIFY_REPORT_FILE:-}"
    _codex_add_writable_file_parent "${ORCHESTRATOR_SYNTHESIS_FILE:-}"
  fi

  if g8ldfish_coding_agent_is_resume; then
    prompt_args=(resume "$G8LDFISH_BOOT_RESUME_SESSION_ID")
    _codex_run_filtered codex exec \
      ${workspace_args[@]+"${workspace_args[@]}"} \
      ${policy_args[@]+"${policy_args[@]}"} \
      "${prompt_args[@]}" --skip-git-repo-check --json \
      ${output_args[@]+"${output_args[@]}"} \
      -
    exit $?
  fi

  if [[ -n "$G8LDFISH_BOOT_MODEL" ]]; then
    model_args+=(--model "$G8LDFISH_BOOT_MODEL")
  fi

  _codex_run_filtered codex exec \
    ${model_args[@]+"${model_args[@]}"} \
    --skip-git-repo-check --json --color never \
    ${workspace_args[@]+"${workspace_args[@]}"} \
    ${policy_args[@]+"${policy_args[@]}"} \
    ${output_args[@]+"${output_args[@]}"} \
    - < "$G8LDFISH_BOOT_PROMPT_FILE"
}

g8ldfish_coding_agent_boot "$@"
