#!/usr/bin/env bash
# adapter.sh — Claude coding-agent adapter for g8ldfish workers

set -euo pipefail

source "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/coding_agent_boot.sh"

G8LDFISH_CODING_AGENT_MANAGED=true
G8LDFISH_CODING_AGENT_JSON_STREAM=true
G8LDFISH_CODING_AGENT_SESSION_RESUME=true
G8LDFISH_CODING_AGENT_READ_ONLY_CONTAINMENT=false
G8LDFISH_CODING_AGENT_READ_ONLY_CONTAINMENT_KIND=none

g8ldfish_coding_agent_launch() {
  local -a policy_args=()
  local -a resume_args=()
  local -a model_args=()

  if g8ldfish_coding_agent_is_dangerous; then
    policy_args+=(--permission-mode bypassPermissions)
  fi

  if g8ldfish_coding_agent_is_resume; then
    resume_args+=(--resume "$G8LDFISH_BOOT_RESUME_SESSION_ID")
  elif [[ -n "$G8LDFISH_BOOT_MODEL" ]]; then
    model_args+=(--model "$G8LDFISH_BOOT_MODEL")
  fi

  exec claude --print --verbose --output-format stream-json \
    ${model_args[@]+"${model_args[@]}"} \
    ${policy_args[@]+"${policy_args[@]}"} \
    ${resume_args[@]+"${resume_args[@]}"} \
    < "$G8LDFISH_BOOT_PROMPT_FILE"
}

g8ldfish_coding_agent_boot "$@"
