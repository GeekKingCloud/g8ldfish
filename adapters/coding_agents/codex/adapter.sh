#!/usr/bin/env bash
# adapter.sh — Codex coding-agent adapter for g8ldfish workers

set -euo pipefail

source "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/coding_agent_boot.sh"

G8LDFISH_CODING_AGENT_MANAGED=true
G8LDFISH_CODING_AGENT_JSON_STREAM=true
G8LDFISH_CODING_AGENT_SESSION_RESUME=true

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

g8ldfish_coding_agent_launch() {
  local -a policy_args=()
  local -a prompt_args=()
  local -a model_args=()

  if g8ldfish_coding_agent_is_dangerous; then
    policy_args+=(--dangerously-bypass-approvals-and-sandbox --ignore-rules)
  fi

  if g8ldfish_coding_agent_is_resume; then
    prompt_args=(resume "$G8LDFISH_BOOT_RESUME_SESSION_ID")
    _codex_run_filtered codex exec "${prompt_args[@]}" --skip-git-repo-check --json --disable plugins --disable general_analytics --color never \
      ${policy_args[@]+"${policy_args[@]}"} \
      -
    exit $?
  fi

  if [[ -n "$G8LDFISH_BOOT_MODEL" ]]; then
    model_args+=(--model "$G8LDFISH_BOOT_MODEL")
  fi

  _codex_run_filtered codex exec \
    ${model_args[@]+"${model_args[@]}"} \
    --skip-git-repo-check --json --disable plugins --disable general_analytics --color never \
    ${policy_args[@]+"${policy_args[@]}"} \
    - < "$G8LDFISH_BOOT_PROMPT_FILE"
}

g8ldfish_coding_agent_boot "$@"
